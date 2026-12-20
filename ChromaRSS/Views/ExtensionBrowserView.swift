import SwiftUI
import SwiftData
import WebKit
import ChromaRSSCore

struct ExtensionBrowserView: View {
    let target: BrowserTarget
    var isEmbedded: Bool = false
    var existingSession: BrowserSession? = nil

    @Environment(ExtensionManager.self) private var manager
    @Environment(ProfileManager.self) private var profileManager
    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaSurfaceStyle) private var surfaceStyle
    @Environment(\.chromaAccent) private var accent
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var session: BrowserSession?
    @State private var showTabs = false
    @State private var showSummary = false
    @State private var showReaderMode = false
    @State private var bookmarkDraft: BookmarkDraft?
    @State private var editingBookmark: BookmarkItem?
    @State private var copiedURL = false

    var body: some View {
        VStack(spacing: 0) {
            if let session {
                browser(session)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(theme.canvasColor)
            }
        }
        .onAppear {
            guard session == nil else { return }
            if let existingSession {
                existingSession.onSaveSnippetAction = {
                    Task { @MainActor in
                        await presentSnippetBookmarkDraft(from: existingSession)
                    }
                }
                session = existingSession
            } else {
                let s = BrowserSession(manager: manager)
                s.onSaveSnippetAction = {
                    Task { @MainActor in
                        await presentSnippetBookmarkDraft(from: s)
                    }
                }
                session = s
                s.start(initialURL: target.url)
            }
        }
        .onChange(of: target.url) { _, newURL in
            showReaderMode = false
            session?.navigateActiveTab(to: newURL)
        }
        .onDisappear { session?.end() }
        .onChange(of: session?.shouldDismiss ?? false) { _, newValue in
            if newValue && !isEmbedded { dismiss() }
        }
        .sheet(item: $bookmarkDraft) { AddBookmarkSheet(draft: $0) }
        .sheet(item: $editingBookmark) { AddBookmarkSheet(existingBookmark: $0) }
    }

    @ViewBuilder
    private func browser(_ session: BrowserSession) -> some View {
        let tab = session.activeTab
        topBar(session, tab)
        Group {
            if showReaderMode, let article = target.article {
                ArticleReaderView(article: article, showLaunchBrowserButton: false)
            } else {
                ZStack {
                    if let tab {
                        WebViewContainer(webView: tab.webView)
                    } else {
                        Color.clear
                    }
                    if let err = tab?.loadError, !(tab?.isLoading ?? false) {
                        loadErrorOverlay(err, tab: tab)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        Divider()
        bottomBar(session, tab)
    }

    private func loadErrorOverlay(_ errorText: String, tab: BrowserTabAdapter?) -> some View {
        VStack(spacing: ChromaSpacing.m) {
            Image(systemName: "exclamationmark.icloud.fill")
                .font(.system(size: 36))
                .foregroundStyle(ChromaPalette.coral)

            VStack(spacing: ChromaSpacing.xxs) {
                Text("Page Couldn't Load")
                    .font(.headline)
                Text(errorText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if let article = target.article {
                let excerpt = HTMLTextExtractor.plainText(from: article.contentHTML ?? article.summary ?? "", maxLength: 260)
                if !excerpt.isEmpty {
                    Text(excerpt)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(ChromaSpacing.s)
                        .background(theme.elevatedColor, in: RoundedRectangle(cornerRadius: ChromaRadius.m))
                }
            }

            HStack(spacing: ChromaSpacing.s) {
                if target.article != nil {
                    Button {
                        showReaderMode = true
                    } label: {
                        Label("Switch to Reader View", systemImage: "doc.text.fill")
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button {
                    tab?.load(target.url)
                } label: {
                    Label("Retry", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                Button {
                    PlatformSupport.openExternalURL(target.url)
                } label: {
                    Label("Open in Browser", systemImage: "safari")
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(ChromaSpacing.l)
        .frame(maxWidth: 460)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.xl)
        .padding(ChromaSpacing.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.canvasColor)
    }

    private func topBar(_ session: BrowserSession, _ tab: BrowserTabAdapter?) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: ChromaSpacing.s) {
                if !isEmbedded {
                    Button("Close Browser", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 34, height: 34)
                        .background(theme.elevatedColor, in: Circle())
                        .buttonStyle(.plain)
                }

                // Floating URL / Title capsule
                HStack(spacing: ChromaSpacing.xs) {
                    Image(systemName: (tab?.effectiveURL ?? target.url).scheme == "https" ? "lock.fill" : "globe")
                        .font(.caption)
                        .foregroundStyle((tab?.effectiveURL ?? target.url).scheme == "https" ? ChromaPalette.emerald : .secondary)
                        .accessibilityHidden(true)

                    Button {
                        copyActiveURL(tab?.effectiveURL ?? target.url)
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text((tab?.title.isEmpty ?? true) ? target.title : (tab?.title ?? ""))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(tab?.effectiveURL?.host ?? target.url.host ?? "")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Copy current URL")

                    Button {
                        copyActiveURL(tab?.effectiveURL ?? target.url)
                    } label: {
                        Image(systemName: copiedURL ? "checkmark" : "doc.on.doc")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(copiedURL ? ChromaPalette.emerald : .secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Copy URL")

                    Button((tab?.isLoading ?? false) ? "Stop Loading" : "Reload Page",
                           systemImage: (tab?.isLoading ?? false) ? "xmark" : "arrow.clockwise") {
                        tab?.stopOrReload()
                    }
                    .labelStyle(.iconOnly)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(theme.elevatedColor, in: Capsule())
                .overlay(Capsule().strokeBorder(theme.borderColor, lineWidth: 1))

                if target.article != nil {
                    Button {
                        showReaderMode.toggle()
                    } label: {
                        Label(
                            showReaderMode ? "Web + Plugins" : "Reader",
                            systemImage: showReaderMode ? "puzzlepiece.extension.fill" : "doc.text.fill"
                        )
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(showReaderMode ? ChromaPalette.unreadIndigo : theme.elevatedColor, in: Capsule())
                        .foregroundStyle(showReaderMode ? .white : .primary)
                        .fixedSize()
                    }
                    .buttonStyle(.plain)
                }

                Button { showTabs = true } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.on.square")
                            .font(.caption)
                        Text("\(session.tabs.count)")
                            .font(.caption.bold())
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(theme.elevatedColor, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open Tabs, \(session.tabs.count)")
            }
            .padding(.horizontal, ChromaSpacing.m)
            .padding(.vertical, ChromaSpacing.xs)

            if session.tabs.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: ChromaSpacing.xs) {
                        ForEach(session.tabs) { t in
                            let isActive = t.id == session.activeTabID
                            HStack(spacing: 4) {
                                Button {
                                    session.select(t)
                                } label: {
                                    Text(t.title.isEmpty ? (t.url?.host ?? "Tab") : t.title)
                                        .font(.caption.weight(isActive ? .semibold : .regular))
                                        .lineLimit(1)
                                        .frame(maxWidth: 160, alignment: .leading)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    session.close(t)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption2.bold())
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Close Tab")
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(isActive ? ChromaPalette.unreadIndigo.opacity(0.16) : theme.elevatedColor, in: Capsule())
                            .overlay(
                                Capsule()
                                    .strokeBorder(isActive ? ChromaPalette.unreadIndigo.opacity(0.45) : theme.borderColor, lineWidth: 1)
                            )
                        }
                    }
                    .padding(.horizontal, ChromaSpacing.m)
                    .padding(.bottom, ChromaSpacing.xs)
                }
            }

            if let tab, tab.isLoading {
                ProgressView(value: tab.progress)
                    .progressViewStyle(.linear)
                    .tint(accent.color)
            }
        }
        .background {
            if surfaceStyle == .solid {
                theme.surfaceColor
            } else {
                Rectangle().fill(.ultraThinMaterial)
            }
        }
        .sheet(isPresented: $showTabs) { tabSwitcher(session) }
    }

    private func bottomBar(_ session: BrowserSession, _ tab: BrowserTabAdapter?) -> some View {
        let _ = manager.revision
        return HStack(spacing: ChromaSpacing.s) {
            HStack(spacing: 14) {
                Button("Back", systemImage: "chevron.left") { tab?.goBack() }
                    .labelStyle(.iconOnly)
                    .disabled(!(tab?.canGoBack ?? false))
                Button("Forward", systemImage: "chevron.right") { tab?.goForward() }
                    .labelStyle(.iconOnly)
                    .disabled(!(tab?.canGoForward ?? false))
            }
            .font(.body.weight(.semibold))
            .buttonStyle(.plain)

            // Chrome Extension Strip inside a prominent pill
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: ChromaSpacing.s) {
                    ForEach(manager.enabledRecords) { record in
                        let translateCmd = manager.translateCommand(for: record.id)
                        extensionButton(record, tab, compact: translateCmd != nil)
                        if let cmd = translateCmd {
                            Button {
                                manager.performCommand(cmd, for: record.id, in: tab)
                            } label: {
                                Label("Translate", systemImage: "character.bubble.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(accent.color, in: Capsule())
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Translate page with \(record.name)")
                        }
                    }
                    if manager.enabledRecords.isEmpty {
                        Label("No Plugins", systemImage: "puzzlepiece.extension")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            .frame(height: 34)
            .background(ChromaPalette.unreadIndigo.opacity(0.08), in: Capsule())
            .overlay(Capsule().strokeBorder(ChromaPalette.unreadIndigo.opacity(0.24), lineWidth: 1))

            Menu {
                Button {
                    Task {
                        let currentURL = tab?.effectiveURL ?? target.url
                        let targetProfileID = target.article?.profileID ?? profileManager.activeProfileID
                        if let existing = QuickBookmarkHelper.findPageBookmark(for: currentURL.absoluteString, profileID: targetProfileID, in: modelContext) {
                            editingBookmark = existing
                            return
                        }
                        let currentTitle = tab?.title.nilIfEmpty ?? target.title
                        let capturedHTML = await captureReadableHTML(tab: tab, url: currentURL, fallback: target.article?.contentHTML ?? target.article?.summary)
                        bookmarkDraft = BookmarkDraft(
                            url: currentURL.absoluteString,
                            title: currentTitle,
                            sourceName: target.article?.feed?.title ?? currentURL.host,
                            imageURL: target.article?.imageURL,
                            cachedContentHTML: capturedHTML,
                            isSnippetMode: false,
                            linkedArticle: target.article
                        )
                    }
                } label: {
                    Label("Bookmark Page with Tags…", systemImage: "bookmark.badge.plus")
                }
                Button {
                    Task {
                        await presentSnippetBookmarkDraft(from: session)
                    }
                } label: {
                    Label("Save Selected Snippet…", systemImage: "text.quote")
                }
            } label: {
                Image(systemName: "bookmark.badge.plus")
                    .font(.body)
                    .foregroundStyle(target.article?.isStarred == true ? ChromaPalette.starAmber : .primary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Bookmark Page or Snippet")

            Menu {
                if let url = tab?.effectiveURL ?? Optional(target.url) {
                    Button {
                        copyActiveURL(url)
                    } label: {
                        Label("Copy Link URL", systemImage: "doc.on.doc")
                    }
                    ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                    Button { PlatformSupport.openExternalURL(url) } label: { Label("Open in Safari", systemImage: "safari") }
                    Button {
                        let chrome = url.absoluteString
                            .replacingOccurrences(of: "https://", with: "googlechromes://")
                            .replacingOccurrences(of: "http://", with: "googlechrome://")
                        if let u = URL(string: chrome) { PlatformSupport.openExternalURL(u) }
                    } label: { Label("Open in Chrome App", systemImage: "globe") }
                }
                if target.article != nil {
                    Button { showSummary = true } label: { Label("Article Summary", systemImage: "text.alignleft") }
                }
            } label: {
                Label("Browser Actions", systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
                    .font(.title3)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.horizontal, ChromaSpacing.m)
        .padding(.vertical, ChromaSpacing.xs)
        .background {
            if surfaceStyle == .solid {
                theme.surfaceColor
            } else {
                Rectangle().fill(.ultraThinMaterial)
            }
        }
        .sheet(isPresented: $showSummary) { summarySheet }
    }

    private func extensionButton(_ record: InstalledExtensionRecord, _ tab: BrowserTabAdapter?, compact: Bool = false) -> some View {
        let badge = manager.badge(for: record.id, tab: tab)
        let shortTitle = record.name
            .split(whereSeparator: { $0 == ":" || $0 == "|" || $0 == "-" })
            .first
            .map { String($0).trimmingCharacters(in: .whitespaces) } ?? record.name
        return Button {
            manager.performAction(for: record.id, in: tab)
        } label: {
            HStack(spacing: 5) {
                ZStack(alignment: .topTrailing) {
                    if let image = manager.icon(for: record.id) {
                        PlatformSupport.image(from: image)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 22, height: 22)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                    } else {
                        Image(systemName: "puzzlepiece.extension.fill")
                            .font(.subheadline)
                            .foregroundStyle(accent.color)
                            .frame(width: 22, height: 22)
                    }
                    if !badge.isEmpty {
                        Text(badge)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .background(ChromaPalette.coral, in: Capsule())
                            .offset(x: 6, y: -5)
                    }
                }
                Text(compact ? "Popup" : shortTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(badge.isEmpty ? record.name : "\(record.name), \(badge)")
        .contextMenu {
            Text(record.name)
            Button { manager.openOptions(for: record.id) } label: { Label("Sign In / Options", systemImage: "slider.horizontal.3") }
            Button { Task { await manager.reload(id: record.id) } } label: { Label("Reload Extension", systemImage: "arrow.clockwise") }
        }
    }

    private func tabSwitcher(_ session: BrowserSession) -> some View {
        NavigationStack {
            List {
                ForEach(session.tabs) { tab in
                    Button {
                        session.select(tab)
                        showTabs = false
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(tab.title.isEmpty ? (tab.url?.host ?? "New Tab") : tab.title).lineLimit(1)
                                Text(tab.url?.absoluteString ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if tab.id == session.activeTabID {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(ChromaPalette.unreadIndigo)
                            }
                        }
                    }
                }
                .onDelete { offsets in
                    let doomed = offsets.map { session.tabs[$0] }
                    doomed.forEach { session.close($0) }
                }
            }
            .navigationTitle("Open Tabs")
            .chromaInlineTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showTabs = false } } }
        }
        .presentationDetents([.medium, .large])
    }

    private var summarySheet: some View {
        NavigationStack {
            ScrollView {
                if let article = target.article {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(article.title).font(.title3.bold())
                        Text(HTMLTextExtractor.plainText(from: article.summary ?? article.contentHTML ?? "", maxLength: 0, preserveParagraphs: true))
                            .lineSpacing(5)
                    }
                    .padding()
                }
            }
            .navigationTitle("Article Summary")
            .chromaInlineTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showSummary = false } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func presentSnippetBookmarkDraft(from session: BrowserSession) async {
        let tab = session.activeTab
        var selected = session.selectedText
        if let webView = tab?.webView,
           let raw = try? await webView.evaluateJavaScript("window.getSelection()?.toString()?.trim() || ''") as? String {
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty { selected = cleaned }
        }
        let currentURL = tab?.url ?? target.url
        let currentTitle = tab?.title.nilIfEmpty ?? target.title
        let capturedHTML = await captureReadableHTML(
            tab: tab,
            url: currentURL,
            fallback: target.article?.contentHTML ?? target.article?.summary
        )
        bookmarkDraft = BookmarkDraft(
            url: currentURL.absoluteString,
            title: currentTitle,
            sourceName: target.article?.feed?.title ?? currentURL.host,
            snippetText: selected,
            imageURL: target.article?.imageURL,
            cachedContentHTML: capturedHTML,
            isSnippetMode: true,
            linkedArticle: target.article
        )
    }

    private func copyActiveURL(_ url: URL) {
        ChromaClipboard.copy(url.absoluteString)
        copiedURL = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.4))
            copiedURL = false
        }
    }

    private func captureReadableHTML(tab: BrowserTabAdapter?, url: URL, fallback: String?) async -> String? {
        let fallbackPlainLength = fallback.map { HTMLTextExtractor.plainText(from: $0, maxLength: 0).count } ?? 0
        if fallbackPlainLength < 360 || url != target.url,
           let webView = tab?.webView,
           let rawHTML = try? await webView.evaluateJavaScript("document.documentElement ? document.documentElement.outerHTML : ''") as? String,
           !rawHTML.isEmpty,
           let extracted = await DefuddleExtractor.shared.extract(rawHTML: rawHTML, pageURL: url) {
            return extracted.contentHTML
        }
        return fallback
    }
}
