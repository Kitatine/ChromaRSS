import SwiftUI
import SwiftData

struct FeedsListView: View {
    let profileID: String

    @Environment(\.modelContext) private var modelContext
    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaAccent) private var accent
    @Environment(FeedSyncService.self) private var sync
    @Environment(AppSettings.self) private var settings
    @Environment(ProfileManager.self) private var profileManager

    @Query private var feeds: [Feed]
    @Query private var allArticles: [Article]

    init(profileID: String = FeedProfile.defaultID) {
        self.profileID = profileID
        let pid = profileID
        _feeds = Query(filter: #Predicate { $0.profileID == pid }, sort: \Feed.title)
        _allArticles = Query(filter: #Predicate { $0.profileID == pid }, sort: \Article.sortDate, order: .reverse)
    }

    @State private var showAdd = false
    @State private var importing = false
    @State private var exporting = false
    @State private var exportDoc = OPMLDocument(text: "")
    @State private var message: String?
    @State private var collapsedFolders: Set<String> = []
    @State private var selectedGroup: String?
    @State private var isEditingFeeds = CommandLine.arguments.contains("--sim-edit-feeds")
    @State private var manageGroupTarget: ManageGroupTarget?
    @State private var hasAppliedLaunchArgs = false

    var body: some View {
        NavigationStack {
            Group {
                if feeds.isEmpty {
                    emptyState
                } else {
                    feedsDashboard
                }
            }
            .chromaCanvasBackground()
            .navigationTitle("Library")
            .toolbar {
                if #available(iOS 26.0, macOS 26.0, *) {
                    ToolbarItem(placement: .chromaLeading) {
                        HStack(spacing: ChromaSpacing.xs) {
                            ProfileSwitcherButton()
                            if sync.isRefreshing {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                    }
                    .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .chromaLeading) {
                        HStack(spacing: ChromaSpacing.xs) {
                            ProfileSwitcherButton()
                            if sync.isRefreshing {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                    }
                }
                ToolbarItemGroup(placement: .chromaTrailing) {
                    AppearanceMenuButton()
                    Menu {
                        Button { manageGroupTarget = .createNew } label: {
                            Label("New Feed Group…", systemImage: "folder.badge.plus")
                        }
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                isEditingFeeds.toggle()
                            }
                        } label: {
                            Label(isEditingFeeds ? "Done Managing Feeds" : "Manage & Delete Feeds",
                                  systemImage: isEditingFeeds ? "checkmark.circle" : "trash")
                        }
                        Divider()
                        Button { Task { await sync.refreshAll(feeds: feeds, isUserInitiated: true, in: modelContext) } } label: {
                            Label("Refresh All Feeds", systemImage: "arrow.clockwise")
                        }
                        Button { importing = true } label: {
                            Label("Import OPML…", systemImage: "square.and.arrow.down")
                        }
                        Button {
                            exportDoc = OPMLDocument(text: sync.exportOPML(feeds: feeds))
                            exporting = true
                        } label: {
                            Label("Export OPML…", systemImage: "square.and.arrow.up")
                        }
                        .disabled(feeds.isEmpty)
                    } label: {
                        Label("Feed Options", systemImage: "ellipsis.circle")
                            .labelStyle(.iconOnly)
                    }
                    Button("Add Feed", systemImage: "plus") { showAdd = true }
                        .labelStyle(.iconOnly)
                }
            }
            .sheet(isPresented: $showAdd) { AddFeedSheet() }
            .sheet(item: $manageGroupTarget) { ManageGroupSheet(target: $0) }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.xml, .plainText, .data]) { result in
                Task { await importOPML(result) }
            }
            .fileExporter(isPresented: $exporting, document: exportDoc, contentType: .xml,
                          defaultFilename: "ChromaRSS-Subscriptions.opml") { _ in }
            .alert("ChromaRSS", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(message ?? "") }
            .onAppear {
                guard !hasAppliedLaunchArgs else { return }
                hasAppliedLaunchArgs = true
                if let launchGroup = AppSettings.launchValue("--sim-group") {
                    selectedGroup = launchGroup
                }
            }
        }
    }

    private var emptyState: some View {
        let activeProfile = profileManager.activeProfile
        return ScrollView {
            VStack(spacing: ChromaSpacing.l) {
                VStack(spacing: ChromaSpacing.s) {
                    ProfileAvatarView(
                        profile: activeProfile,
                        size: 72,
                        cornerRadius: ChromaRadius.xl,
                        overrideIcon: activeProfile.isDefault ? "dot.radiowaves.up.forward" : activeProfile.icon,
                        isFilledBadge: true
                    )

                    Text("\(activeProfile.name) Workspace")
                        .font(.title2.bold())
                    Text(activeProfile.isDefault
                         ? "Subscribe to blogs, news, and foreign-language feeds. Every article opens with your Chrome extensions ready."
                         : "This profile starts blank with its own feeds and groups. Chrome extensions like Immersive Translate stay active across every profile.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, ChromaSpacing.xl)

                VStack(spacing: ChromaSpacing.s) {
                    if activeProfile.isDefault {
                        Button {
                            Task {
                                await sync.addStarterFeeds(
                                    preferExtensionBrowser: settings.defaultOpenInExtensionBrowser,
                                    profileID: profileID,
                                    in: modelContext
                                )
                            }
                        } label: {
                            Label("Add Starter Feeds (Includes Bilingual Feeds)", systemImage: "sparkles")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)

                        HStack(spacing: ChromaSpacing.s) {
                            Button { showAdd = true } label: {
                                Label("Subscribe URL", systemImage: "plus")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.large)

                            Button { importing = true } label: {
                                Label("Import OPML", systemImage: "square.and.arrow.down")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                        }
                    } else {
                        Button { showAdd = true } label: {
                            Label("Subscribe to URL", systemImage: "plus.circle.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)

                        HStack(spacing: ChromaSpacing.s) {
                            Button { importing = true } label: {
                                Label("Import OPML", systemImage: "square.and.arrow.down")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.large)

                            Button {
                                Task {
                                    await sync.addStarterFeeds(
                                        preferExtensionBrowser: settings.defaultOpenInExtensionBrowser,
                                        profileID: profileID,
                                        in: modelContext
                                    )
                                }
                            } label: {
                                Label("Starter Feeds", systemImage: "sparkles")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                        }
                    }
                }
            }
            .padding(ChromaSpacing.l)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
    }

    private struct LibraryArticleStats {
        var unreadCount = 0
        var todayCount = 0
        var savedCount = 0
        var unreadByFeedURL: [String: Int] = [:]
    }

    private func computeStats() -> LibraryArticleStats {
        let startOfToday = Calendar.current.startOfDay(for: Date())
        var stats = LibraryArticleStats()
        for article in allArticles {
            if !article.isRead {
                stats.unreadCount += 1
                stats.unreadByFeedURL[article.feedURL, default: 0] += 1
            }
            if article.sortDate >= startOfToday {
                stats.todayCount += 1
            }
            if article.isStarred {
                stats.savedCount += 1
            }
        }
        return stats
    }

    private var feedsDashboard: some View {
        let stats = computeStats()
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: ChromaSpacing.l) {
                smartGrid(stats: stats)
                subscriptionsSection(stats: stats)
            }
            .padding(ChromaSpacing.m)
            .frame(maxWidth: 960)
            .frame(maxWidth: .infinity)
        }
        .refreshable { await sync.refreshAll(feeds: feeds, isUserInitiated: true, in: modelContext) }
    }

    private func smartGrid(stats: LibraryArticleStats) -> some View {
        FoldAwareCardGrid(
            baseSpacing: ChromaSpacing.s,
            rowSpacing: ChromaSpacing.s,
            minTwoColumnWidth: 320,
            allowOnCompactWidth: true,
            uniformRowHeights: true
        ) {
            NavigationLink {
                ArticleListView(scope: .unread, title: "Unread", profileID: profileID)
            } label: {
                SmartStreamTile(title: "Unread", subtitle: "Waiting to read", systemImage: "circle.inset.filled",
                                tint: ChromaPalette.unreadIndigo, count: stats.unreadCount)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
            }
            .buttonStyle(.plain)

            NavigationLink {
                ArticleListView(scope: .today, title: "Today", profileID: profileID)
            } label: {
                SmartStreamTile(title: "Today", subtitle: "Fresh stories", systemImage: "sun.max.fill",
                                tint: ChromaPalette.teal, count: stats.todayCount)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
            }
            .buttonStyle(.plain)

            NavigationLink {
                ArticleListView(scope: .starred, title: "Saved", profileID: profileID)
            } label: {
                SmartStreamTile(title: "Saved", subtitle: "Bookmarks", systemImage: "bookmark.fill",
                                tint: ChromaPalette.starAmber, count: stats.savedCount)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
            }
            .buttonStyle(.plain)

            NavigationLink {
                ArticleListView(scope: .all, title: "All Articles", profileID: profileID)
            } label: {
                SmartStreamTile(title: "All Articles", subtitle: "\(feeds.count) \(feeds.count == 1 ? "feed" : "feeds")", systemImage: "tray.full.fill",
                                tint: ChromaPalette.plum, count: allArticles.count)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
            }
            .buttonStyle(.plain)
        }
    }

    private func subscriptionsSection(stats: LibraryArticleStats) -> some View {
        let groups = Dictionary(grouping: feeds) { FeedGrouping.folderName(for: $0) }
        let allFolders = groups.keys.sorted()
        let existingFolderList = FeedGrouping.existingFolderNames(from: feeds)
        let visibleFolders: [String] = if let selectedGroup, allFolders.contains(selectedGroup) {
            [selectedGroup]
        } else {
            allFolders
        }

        return VStack(alignment: .leading, spacing: ChromaSpacing.m) {
            HStack(spacing: ChromaSpacing.s) {
                Text("Subscriptions")
                    .font(.headline)
                Spacer()
                Button {
                    manageGroupTarget = .createNew
                } label: {
                    Label("New Group", systemImage: "folder.badge.plus")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        isEditingFeeds.toggle()
                    }
                } label: {
                    Label(isEditingFeeds ? "Done" : "Edit",
                          systemImage: isEditingFeeds ? "checkmark.circle.fill" : "slider.horizontal.3")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(isEditingFeeds ? ChromaPalette.coral : accent.color)
            }

            // Group switcher bar so selecting a group displays only that group's feeds
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: ChromaSpacing.xs) {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            selectedGroup = nil
                        }
                    } label: {
                        Text("All Groups (\(feeds.count))")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .chromaPillSurface(theme: theme, isSelected: selectedGroup == nil)
                    }
                    .buttonStyle(.plain)

                    ForEach(allFolders, id: \.self) { folder in
                        let isSelected = selectedGroup == folder
                        let count = (groups[folder] ?? []).count
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                selectedGroup = isSelected ? nil : folder
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "folder.fill")
                                    .font(.caption2)
                                Text("\(folder) (\(count))")
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .chromaPillSurface(theme: theme, isSelected: isSelected)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            ForEach(visibleFolders, id: \.self) { folder in
                let folderFeeds = groups[folder] ?? []
                let folderUnread = folderFeeds.reduce(0) { $0 + (stats.unreadByFeedURL[$1.feedURL] ?? 0) }
                let isCollapsed = collapsedFolders.contains(folder) && selectedGroup == nil

                VStack(spacing: 0) {
                    HStack(spacing: ChromaSpacing.xs) {
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                if isCollapsed { collapsedFolders.remove(folder) } else { collapsedFolders.insert(folder) }
                            }
                        } label: {
                            HStack(spacing: ChromaSpacing.xs) {
                                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                                    .font(.caption.bold())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 16)
                                Image(systemName: "folder.fill")
                                    .foregroundStyle(accent.color)
                                Text(folder)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                            }
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        Button {
                            manageGroupTarget = .editGroup(folder)
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(6)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Edit Group \(folder)")

                        NavigationLink {
                            ArticleListView(scope: .folder(folder), title: folder, profileID: profileID)
                        } label: {
                            HStack(spacing: 4) {
                                Text("Read")
                                    .font(.caption.weight(.semibold))
                                if folderUnread > 0 {
                                    Text("\(folderUnread)")
                                        .font(.caption.bold())
                                }
                                Image(systemName: "chevron.forward")
                                    .font(.caption2.bold())
                            }
                            .foregroundStyle(accent.color)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(accent.color.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, ChromaSpacing.m)
                    .padding(.vertical, ChromaSpacing.s)

                    if !isCollapsed {
                        Divider()
                        ForEach(Array(folderFeeds.enumerated()), id: \.element.id) { index, feed in
                            feedRowContainer(
                                feed,
                                unreadCount: stats.unreadByFeedURL[feed.feedURL] ?? 0,
                                existingFolders: existingFolderList
                            )
                            if index < folderFeeds.count - 1 {
                                Divider().padding(.leading, 56)
                            }
                        }
                    }
                }
                .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l)
            }
        }
    }

    private func feedRowContainer(_ feed: Feed, unreadCount: Int, existingFolders: [String]) -> some View {
        HStack(spacing: 0) {
            if isEditingFeeds {
                Button(role: .destructive) {
                    deleteFeed(feed)
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.title3)
                        .foregroundStyle(ChromaPalette.coral)
                        .frame(width: 40, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .padding(.leading, ChromaSpacing.xs)
                .accessibilityLabel("Delete \(feed.title)")
                .transition(.move(edge: .leading).combined(with: .opacity))
            }

            NavigationLink {
                ArticleListView(scope: .feed(feed.feedURL), title: feed.title, profileID: profileID)
            } label: {
                feedRow(feed, unreadCount: unreadCount)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)

            Menu {
                feedActionsMenu(feed, existingFolders: existingFolders)
            } label: {
                Image(systemName: "ellipsis.circle.fill")
                    .font(.body)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .padding(.trailing, ChromaSpacing.s)
            .accessibilityLabel("Manage \(feed.title)")
        }
        .contextMenu {
            feedActionsMenu(feed, existingFolders: existingFolders)
        }
    }

    @ViewBuilder
    private func feedActionsMenu(_ feed: Feed, existingFolders: [String]) -> some View {
        Menu("Move to Group", systemImage: "folder") {
            ForEach(existingFolders, id: \.self) { folder in
                Button {
                    feed.folderName = folder
                    try? modelContext.save()
                } label: {
                    if feed.folderName?.nilIfEmpty == folder {
                        Label(folder, systemImage: "checkmark")
                    } else {
                        Text(folder)
                    }
                }
            }
            Divider()
            Button {
                feed.folderName = nil
                try? modelContext.save()
            } label: {
                if feed.folderName?.nilIfEmpty == nil {
                    Label("Ungrouped", systemImage: "checkmark")
                } else {
                    Text("Ungrouped")
                }
            }
            Button {
                manageGroupTarget = .createNewForFeed(feed.feedURL)
            } label: {
                Label("New Group…", systemImage: "folder.badge.plus")
            }
        }
        Button {
            feed.preferExtensionBrowser.toggle()
            try? modelContext.save()
        } label: {
            Label(feed.preferExtensionBrowser ? "Open in Reader Instead" : "Open in Extension Browser",
                  systemImage: feed.preferExtensionBrowser ? "doc.text" : "puzzlepiece.extension")
        }
        Button {
            Task { try? await sync.refresh(feed: feed, in: modelContext) }
        } label: {
            Label("Refresh Feed", systemImage: "arrow.clockwise")
        }
        Divider()
        Button(role: .destructive) {
            deleteFeed(feed)
        } label: {
            Label("Delete Feed", systemImage: "trash")
        }
    }

    private func deleteFeed(_ feed: Feed) {
        withAnimation(.snappy(duration: 0.2)) {
            modelContext.delete(feed)
            try? modelContext.save()
            if let group = selectedGroup,
               !feeds.contains(where: { $0.feedURL != feed.feedURL && FeedGrouping.folderName(for: $0) == group }) {
                selectedGroup = nil
            }
        }
    }

    private func feedRow(_ feed: Feed, unreadCount: Int) -> some View {
        HStack(spacing: ChromaSpacing.s) {
            FeedAvatarView(title: feed.title, siteURL: feed.siteURL, feedURL: feed.feedURL, iconURL: feed.iconURL, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(feed.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let host = URL(string: feed.siteURL ?? feed.feedURL)?.host {
                    Text(host)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if unreadCount > 0 {
                Text("\(unreadCount)")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(theme.elevatedColor.opacity(0.85), in: Capsule())
            }
        }
        .padding(.leading, isEditingFeeds ? ChromaSpacing.xs : ChromaSpacing.m)
        .padding(.trailing, ChromaSpacing.xs)
        .padding(.vertical, ChromaSpacing.s)
        .contentShape(Rectangle())
    }

    private func importOPML(_ result: Result<URL, Error>) async {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            let n = try await sync.importOPML(
                data: data,
                preferExtensionBrowser: settings.defaultOpenInExtensionBrowser,
                profileID: profileID,
                in: modelContext
            )
            message = "Imported \(n) new feed(s)."
        } catch {
            message = error.localizedDescription
        }
    }
}

#Preview {
    FeedsListView()
        .chromaPreviewEnvironment()
}
