import SwiftUI
import SwiftData
import ChromaRSSCore

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

enum ChromaClipboard {
    static func copy(_ value: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = value
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        #endif
    }
}

struct FeedPropertiesSheet: View {
    let feed: Feed
    var onUnfollow: ((Feed) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaAccent) private var accent
    @Environment(ProfileManager.self) private var profileManager
    @Environment(FeedSyncService.self) private var sync
    @Query(sort: \Feed.title) private var rawAllFeeds: [Feed]

    private var allFeeds: [Feed] {
        let pid = feed.profileID
        return rawAllFeeds.filter { $0.profileID == pid }
    }

    @State private var titleInput = ""
    @State private var selectedFolder: String?
    @State private var customFolderName = ""
    @State private var preferExtensionBrowser = true
    @State private var isPinned = false
    @State private var copiedNotice: String?
    @State private var isRefreshing = false
    @State private var confirmUnfollow = false
    @State private var hasLoaded = false
    @State private var hasStoredSiteSession = false
    @State private var useWebSessionForFeed = false
    @State private var showSiteLoginSheet = false

    private var siteAuthURL: URL? {
        [feed.siteURL?.nilIfEmpty, feed.feedURL]
            .compactMap { $0 }
            .compactMap(URL.init(string:))
            .first {
                let s = $0.scheme?.lowercased()
                return s == "http" || s == "https"
            }
    }

    private var existingFolders: [String] {
        FeedGrouping.existingFolderNames(from: allFeeds)
    }

    private var unreadCount: Int {
        feed.articles.reduce(0) { $0 + ($1.isRead ? 0 : 1) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: ChromaSpacing.l) {
                    identityCard
                    rssInfoCard
                    siteAuthCard
                    actionsCard
                }
                .padding(ChromaSpacing.m)
            }
            .chromaCanvasBackground()
            .navigationTitle("Feed Properties")
            .chromaInlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { saveChanges() }
                        .fontWeight(.semibold)
                }
            }
            .overlay(alignment: .bottom) {
                if let copiedNotice {
                    Text(copiedNotice)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.82), in: Capsule())
                        .padding(.bottom, ChromaSpacing.m)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .alert("Unfollow \"\(feed.title)\"?", isPresented: $confirmUnfollow) {
                Button("Unfollow", role: .destructive) {
                    performUnfollow()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes the subscription and its cached articles from \(profileManager.activeProfile.name).")
            }
            .onAppear {
                guard !hasLoaded else { return }
                hasLoaded = true
                titleInput = feed.title
                selectedFolder = feed.folderName?.nilIfEmpty
                preferExtensionBrowser = feed.preferExtensionBrowser
                isPinned = profileManager.isFeedPinned(feed.feedURL)
            }
            .task {
                await refreshAuthState()
            }
            .sheet(isPresented: $showSiteLoginSheet) {
                if let url = siteAuthURL {
                    SiteLoginSheet(siteURL: url, siteTitle: feed.title) {
                        useWebSessionForFeed = true
                        Task { await refreshAuthState() }
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 560)
        #else
        .presentationDetents([.large])
        #endif
    }

    private var identityCard: some View {
        VStack(alignment: .leading, spacing: ChromaSpacing.m) {
            HStack(spacing: ChromaSpacing.s) {
                FeedAvatarView(
                    title: feed.title,
                    siteURL: feed.siteURL,
                    feedURL: feed.feedURL,
                    iconURL: feed.iconURL,
                    size: 48
                )
                VStack(alignment: .leading, spacing: 4) {
                    Text("Display Name")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    TextField("Feed title", text: $titleInput)
                        .textFieldStyle(.plain)
                        .padding(.horizontal, ChromaSpacing.s)
                        .padding(.vertical, 8)
                        .background(theme.elevatedColor.opacity(0.75), in: RoundedRectangle(cornerRadius: ChromaRadius.m))
                        .overlay(
                            RoundedRectangle(cornerRadius: ChromaRadius.m)
                                .strokeBorder(theme.borderColor, lineWidth: 1)
                        )
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: ChromaSpacing.xs) {
                Text("Folder")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: ChromaSpacing.xs) {
                        folderChip(title: "Ungrouped", value: nil)
                        ForEach(existingFolders, id: \.self) { folder in
                            folderChip(title: folder, value: folder)
                        }
                    }
                }

                HStack(spacing: ChromaSpacing.xs) {
                    Image(systemName: "folder.badge.plus")
                        .foregroundStyle(accent.color)
                    TextField("Or type new folder name…", text: $customFolderName)
                        .textFieldStyle(.plain)
                }
                .padding(.horizontal, ChromaSpacing.s)
                .padding(.vertical, 8)
                .background(theme.elevatedColor.opacity(0.75), in: RoundedRectangle(cornerRadius: ChromaRadius.m))
                .overlay(
                    RoundedRectangle(cornerRadius: ChromaRadius.m)
                        .strokeBorder(theme.borderColor, lineWidth: 1)
                )
            }

            Divider()

            Toggle(isOn: $isPinned) {
                Label("Pin to Top of Sidebar", systemImage: "pin.fill")
                    .font(.subheadline.weight(.medium))
            }
            .tint(ChromaPalette.starAmber)

            Toggle(isOn: $preferExtensionBrowser) {
                Label("Open Articles in Extension Browser", systemImage: "puzzlepiece.extension")
                    .font(.subheadline.weight(.medium))
            }
            .tint(accent.color)
        }
        .padding(ChromaSpacing.m)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l)
    }

    private func folderChip(title: String, value: String?) -> some View {
        let isSelected = customFolderName.nilIfEmpty == nil && selectedFolder == value
        return Button {
            customFolderName = ""
            selectedFolder = value
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .chromaPillSurface(theme: theme, isSelected: isSelected)
        }
        .buttonStyle(.plain)
    }

    private var rssInfoCard: some View {
        VStack(alignment: .leading, spacing: ChromaSpacing.s) {
            Text("Feed Details")
                .font(.headline)

            let isRSSHub = RSSHubResolver.isRSSHubScheme(feed.feedURL)
            copyableURLRow(title: isRSSHub ? "RSSHub Route" : "RSS URL", value: feed.feedURL)

            if isRSSHub,
               let resolvedURL = RSSHubResolver.resolveFetchURL(
                   for: feed.feedURL,
                   instanceBaseURL: AppSettings.currentRSSHubInstanceURL()
               )?.absoluteString {
                Divider()
                copyableURLRow(title: "Resolved Endpoint", value: resolvedURL)
            }

            if let siteURL = feed.siteURL?.nilIfEmpty {
                Divider()
                copyableURLRow(title: "Website", value: siteURL)
            }

            Divider()

            HStack {
                statPill(label: "Articles", value: "\(feed.articles.count)")
                statPill(label: "Unread", value: "\(unreadCount)")
                if let updated = feed.lastUpdated {
                    statPill(label: "Updated", value: CompactDateFormatter.relativeString(from: updated))
                }
            }

            if let lastErr = sync.errorMessage(for: feed) {
                HStack(alignment: .top, spacing: ChromaSpacing.xs) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(ChromaPalette.coral)
                    Text("Last refresh failed: \(lastErr)")
                        .font(.caption)
                        .foregroundStyle(ChromaPalette.coral)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, ChromaSpacing.s)
                .padding(.vertical, 8)
                .background(ChromaPalette.coral.opacity(0.10), in: RoundedRectangle(cornerRadius: ChromaRadius.m))
            }
        }
        .padding(ChromaSpacing.m)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l)
    }

    private func copyableURLRow(title: String, value: String) -> some View {
        HStack(spacing: ChromaSpacing.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
            Button {
                ChromaClipboard.copy(value)
                showCopiedNotice("Copied \(title)")
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private func statPill(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, ChromaSpacing.s)
        .padding(.vertical, 8)
        .background(theme.elevatedColor.opacity(0.6), in: RoundedRectangle(cornerRadius: ChromaRadius.m))
    }

    @ViewBuilder
    private var siteAuthCard: some View {
        if let targetURL = siteAuthURL {
            VStack(alignment: .leading, spacing: ChromaSpacing.s) {
                HStack {
                    Label("Site Login & Full Text", systemImage: "person.badge.key.fill")
                        .font(.headline)
                    Spacer()
                    Text(hasStoredSiteSession || useWebSessionForFeed ? "Session Active" : "Not Signed In")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(hasStoredSiteSession || useWebSessionForFeed ? ChromaPalette.emerald : .secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            (hasStoredSiteSession || useWebSessionForFeed ? ChromaPalette.emerald : Color.secondary).opacity(0.14),
                            in: Capsule()
                        )
                }

                Text("Sign in once to reuse cookies and web login state automatically when extracting paywalled or member-only articles in Native Reader.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle(isOn: Binding(
                    get: { useWebSessionForFeed },
                    set: { newValue in
                        useWebSessionForFeed = newValue
                        SiteAuthSessionManager.shared.setUsesWebSession(newValue, for: targetURL)
                    }
                )) {
                    Text("Use Web Session for Full Text")
                        .font(.subheadline.weight(.medium))
                }
                .tint(accent.color)

                Button {
                    showSiteLoginSheet = true
                } label: {
                    Label(hasStoredSiteSession ? "Manage Site Sign-In…" : "Sign In to Site…", systemImage: "rectangle.and.pencil.and.ellipsis")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

                if hasStoredSiteSession || useWebSessionForFeed {
                    Button(role: .destructive) {
                        Task {
                            await SiteAuthSessionManager.shared.clearSession(for: targetURL)
                            await refreshAuthState()
                            showCopiedNotice("Cleared site session")
                        }
                    } label: {
                        Label("Sign Out & Clear Site Session", systemImage: "person.crop.circle.badge.xmark")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(ChromaSpacing.m)
            .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l)
        }
    }

    private func refreshAuthState() async {
        guard let url = siteAuthURL else {
            hasStoredSiteSession = false
            useWebSessionForFeed = false
            return
        }
        useWebSessionForFeed = SiteAuthSessionManager.shared.usesWebSession(for: url)
        hasStoredSiteSession = await SiteAuthSessionManager.shared.hasStoredCookies(for: url)
    }

    private var actionsCard: some View {
        VStack(spacing: ChromaSpacing.s) {
            Button {
                Task {
                    isRefreshing = true
                    defer { isRefreshing = false }
                    do {
                        try await sync.refresh(feed: feed, in: modelContext)
                        showCopiedNotice("Feed refreshed")
                    } catch {
                        showCopiedNotice("Couldn't refresh: \(error.localizedDescription)")
                    }
                }
            } label: {
                HStack {
                    if isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                    Text(isRefreshing ? "Refreshing…" : "Refresh Feed Now")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isRefreshing)

            if let url = URL(string: feed.feedURL) {
                ShareLink(item: url, subject: Text(feed.title)) {
                    Label("Share Feed URL", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }

            Button(role: .destructive) {
                confirmUnfollow = true
            } label: {
                Label("Unfollow Feed", systemImage: "trash")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
        .padding(ChromaSpacing.m)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l)
    }

    private func saveChanges() {
        let trimmedTitle = titleInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty {
            feed.title = trimmedTitle
        }
        feed.folderName = customFolderName.nilIfEmpty ?? selectedFolder?.nilIfEmpty
        feed.preferExtensionBrowser = preferExtensionBrowser
        if isPinned != profileManager.isFeedPinned(feed.feedURL) {
            profileManager.togglePin(feedURL: feed.feedURL)
        }
        try? modelContext.save()
        dismiss()
    }

    private func performUnfollow() {
        if let onUnfollow {
            dismiss()
            onUnfollow(feed)
        } else {
            profileManager.removePin(feedURL: feed.feedURL)
            modelContext.delete(feed)
            try? modelContext.save()
            dismiss()
        }
    }

    private func showCopiedNotice(_ message: String) {
        withAnimation(.snappy(duration: 0.2)) {
            copiedNotice = message
        }
        Task {
            try? await Task.sleep(for: .seconds(1.8))
            withAnimation(.snappy(duration: 0.2)) {
                if copiedNotice == message {
                    copiedNotice = nil
                }
            }
        }
    }
}

struct ChooseFeedFolderSheet: View {
    let feed: Feed

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaAccent) private var accent
    @Query(sort: \Feed.title) private var rawAllFeeds: [Feed]

    private var allFeeds: [Feed] {
        let pid = feed.profileID
        return rawAllFeeds.filter { $0.profileID == pid }
    }

    @State private var newFolderName = ""

    private var existingFolders: [String] {
        FeedGrouping.existingFolderNames(from: allFeeds)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: ChromaSpacing.m) {
                    newFolderCard
                    existingFoldersCard
                }
                .padding(ChromaSpacing.m)
            }
            .chromaCanvasBackground()
            .navigationTitle("Choose Folder")
            .chromaInlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, idealWidth: 420, minHeight: 380)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }

    private var newFolderCard: some View {
        VStack(alignment: .leading, spacing: ChromaSpacing.xs) {
            Text("Move \"\(feed.title)\"")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)

            HStack(spacing: ChromaSpacing.xs) {
                Image(systemName: "folder.badge.plus")
                    .foregroundStyle(accent.color)
                TextField("New folder name", text: $newFolderName, prompt: Text("Create new folder…"))
                    .textFieldStyle(.plain)
                    .onSubmit {
                        if let trimmed = newFolderName.nilIfEmpty {
                            assignFolder(trimmed)
                        }
                    }
                Button("Move") {
                    if let trimmed = newFolderName.nilIfEmpty {
                        assignFolder(trimmed)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(newFolderName.nilIfEmpty == nil)
            }
            .padding(.horizontal, ChromaSpacing.s)
            .padding(.vertical, 8)
            .background(theme.elevatedColor.opacity(0.75), in: RoundedRectangle(cornerRadius: ChromaRadius.m))
            .overlay(
                RoundedRectangle(cornerRadius: ChromaRadius.m)
                    .strokeBorder(theme.borderColor, lineWidth: 1)
            )
        }
        .padding(ChromaSpacing.m)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l)
    }

    private var existingFoldersCard: some View {
        let folders = existingFolders
        return VStack(spacing: 0) {
            ForEach(Array(folders.enumerated()), id: \.offset) { index, folder in
                let isCurrent = feed.folderName?.nilIfEmpty == folder
                Button {
                    assignFolder(folder)
                } label: {
                    HStack(spacing: ChromaSpacing.s) {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(accent.color)
                        Text(folder)
                            .font(.body)
                            .foregroundStyle(.primary)
                        Spacer()
                        if isCurrent {
                            Image(systemName: "checkmark")
                                .font(.subheadline.bold())
                                .foregroundStyle(accent.color)
                        }
                    }
                    .padding(.horizontal, ChromaSpacing.m)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if index < folders.count - 1 {
                    Divider().padding(.leading, 44)
                }
            }

            if !folders.isEmpty {
                Divider()
            }

            Button {
                assignFolder(nil)
            } label: {
                HStack(spacing: ChromaSpacing.s) {
                    Image(systemName: "tray")
                        .foregroundStyle(.secondary)
                    Text(FeedGrouping.ungroupedName)
                        .font(.body)
                        .foregroundStyle(.primary)
                    Spacer()
                    if feed.folderName?.nilIfEmpty == nil {
                        Image(systemName: "checkmark")
                            .font(.subheadline.bold())
                            .foregroundStyle(accent.color)
                    }
                }
                .padding(.horizontal, ChromaSpacing.m)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l)
    }

    private func assignFolder(_ folder: String?) {
        feed.folderName = folder?.nilIfEmpty
        try? modelContext.save()
        dismiss()
    }
}
