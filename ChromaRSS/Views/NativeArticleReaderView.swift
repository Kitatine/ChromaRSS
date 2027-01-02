import SwiftUI
import SwiftData
import WebKit
import CryptoKit
import ChromaRSSCore

private final class ReaderScrollTracker {
    var y: Double = 0
    var ratio: Double = 0
}

enum ReaderDisplayMode: Hashable {
    case nativeReader
    case webPage
}

/// Native Reeder-style article reading experience powered under the hood by `LocalReaderServer`
/// and `WKWebExtensionController`, allowing extensions like Immersive Translate to inject
/// directly into clean typography without a Chrome-style browser shell.
struct NativeArticleReaderView: View {
    let article: Article?
    let bookmark: BookmarkItem?
    var isEmbedded: Bool = false

    init(article: Article, isEmbedded: Bool = false) {
        self.article = article
        self.bookmark = nil
        self.isEmbedded = isEmbedded
    }

    init(bookmark: BookmarkItem, isEmbedded: Bool = false) {
        self.article = nil
        self.bookmark = bookmark
        self.isEmbedded = isEmbedded
    }

    @Environment(ExtensionManager.self) private var manager
    @Environment(AppSettings.self) private var settings
    @Environment(ProfileManager.self) private var profileManager
    @Environment(\.modelContext) private var modelContext
    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaHeadlineDesign) private var headlineDesign
    @Environment(\.chromaAccent) private var accent
    @Environment(\.colorScheme) private var systemColorScheme

    @State private var session: BrowserSession?
    @State private var mode: ReaderDisplayMode = .nativeReader
    @State private var readerURL: URL?
    @State private var originalArticleReaderURL: URL?
    @State private var originalArticleHTML: String = ""
    @State private var originalTabID: UUID?
    @State private var activeExternalReaderURL: URL?
    @State private var copiedLinkURL = false
    @State private var activeBodyHTML: String = ""
    @State private var isFetchingFullText = false
    @State private var hasTriggeredAutoTranslate = false
    @State private var showingTranslationSetup = false
    @State private var isTranslationActive = false
    @State private var statusBanner: String?
    @State private var showSiteLogin = false
    @State private var accessNotice: ArticleAccessNotice? = nil
    @State private var dismissedAccessNotice = false
    @State private var bookmarkDraft: BookmarkDraft?
    @State private var editingBookmark: BookmarkItem?
    @State private var quickBookmarkedItem: BookmarkItem?
    @State private var quickBookmarkBarItem: BookmarkItem?
    @State private var quickBookmarkBarHeadline: String = "Saved to Bookmarks"
    @State private var quickBookmarkSuggestedTags: [String] = []
    @State private var quickBookmarkDismissTask: Task<Void, Never>?
    @State private var isSavedSnippetExpanded = true
    @State private var copiedSavedSnippet = false
    @State private var lastRenderedHTML: String = ""
    @State private var loopbackRecoveryAttempts: Int = 0
    @State private var didDisappear = false
    @State private var renderWatchdogTask: Task<Void, Never>?
    @State private var hasRestoredScrollForCurrentLoad = false
    @State private var scrollTracker = ReaderScrollTracker()
    @State private var hasShownResumeToast = false

    private var itemUniqueKey: String {
        if let article { return "article-\(article.uniqueKey)" }
        if let bookmark { return "bookmark-\(bookmark.id.uuidString)" }
        return "empty"
    }

    private var itemTitle: String {
        article?.title ?? bookmark?.title ?? "Article"
    }

    private var itemResolvedURL: URL? {
        article?.resolvedURL ?? bookmark?.resolvedURL
    }

    private var itemCommentsURL: URL? {
        guard let commentsURL = article?.resolvedCommentsURL,
              commentsURL != itemResolvedURL else {
            return nil
        }
        return commentsURL
    }

    private var isPopupTabActive: Bool {
        guard let activeTab = session?.activeTab,
              let originalTabID else { return false }
        return activeTab.id != originalTabID && !activeTab.isExtensionPage
    }

    private var activeExternalWebURL: URL? {
        guard let activeTab = session?.activeTab,
              !activeTab.isExtensionPage,
              let url = activeTab.effectiveURL,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != "127.0.0.1" else {
            return nil
        }
        return url
    }

    private var isViewingLinkedPage: Bool {
        guard session?.activeTab?.isExtensionPage != true else { return false }
        return isPopupTabActive || activeExternalReaderURL != nil || activeExternalWebURL != nil
    }

    private var currentDisplayedURL: URL? {
        activeExternalWebURL ?? activeExternalReaderURL ?? itemResolvedURL
    }

    private var itemSourceTitle: String {
        article?.feed?.title ?? bookmark?.sourceName?.nilIfEmpty ?? bookmark?.displayHost ?? "Site"
    }

    private var bookmarkCachedHTML: String {
        bookmark?.cachedContentHTML?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var itemInitialHTML: String {
        if let article {
            return article.contentHTML ?? article.summary ?? ""
        }
        if bookmark != nil {
            return bookmarkCachedHTML
        }
        return ""
    }

    private var readerBackgroundColor: Color {
        switch settings.readerTheme {
        case .light: .white
        case .sepia: Color(red: 0.984, green: 0.969, blue: 0.937)
        case .dark: Color(red: 0.075, green: 0.086, blue: 0.118)
        case .system: systemColorScheme == .dark ? Color(red: 0.075, green: 0.086, blue: 0.118) : .white
        }
    }

    var body: some View {
        let _ = manager.revision
        let activeTab = session?.activeTab
        let currentSelection = session?.selectedText ?? ""

        readerWithLifecycle(activeTab: activeTab, currentSelection: currentSelection)
            .sheet(isPresented: $showingTranslationSetup) {
                NavigationStack {
                    ExtensionManagerView(embedsNavigationStack: false)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { showingTranslationSetup = false }
                            }
                        }
                }
                #if os(macOS)
                .frame(minWidth: 540, minHeight: 540)
                #endif
            }
            .sheet(isPresented: $showSiteLogin) {
                if let url = itemResolvedURL {
                    SiteLoginSheet(siteURL: url, siteTitle: itemSourceTitle) {
                        Task { await fetchFullArticleAndReload(force: true) }
                    }
                }
            }
            .sheet(item: $bookmarkDraft) { draft in
                AddBookmarkSheet(draft: draft) { saved in
                    if !saved.isSnippet {
                        quickBookmarkedItem = saved
                    }
                    showStatus(saved.isSnippet ? "Snippet saved to Bookmarks" : "Page saved to Bookmarks")
                }
            }
            .sheet(item: $editingBookmark) { item in
                AddBookmarkSheet(existingBookmark: item) { saved in
                    quickBookmarkedItem = saved
                    showStatus("Bookmark updated")
                }
            }
    }

    private func readerWithLifecycle(activeTab: BrowserTabAdapter?, currentSelection: String) -> some View {
        readerWithStyleObservers(
            readerWithRecoveryObservers(
                readerWithGestureObservers(
                    readerSurface(activeTab: activeTab, currentSelection: currentSelection),
                    activeTab: activeTab
                ),
                activeTab: activeTab
            )
        )
        .navigationTitle("")
        .chromaInlineTitle()
        #if os(iOS)
        .toolbar(isEmbedded ? .automatic : .hidden, for: .tabBar)
        #endif
        .toolbar {
            if #available(iOS 27.0, macOS 26.1, *) {
                ToolbarItemGroup(placement: .chromaTrailing) {
                    if settings.showTranslation { translatePillButton(tab: activeTab) }
                    if settings.showPlugins { pluginMenuButton(tab: activeTab) }
                }
                .visibilityPriority(.automatic)

                ToolbarItemGroup(placement: .chromaTrailing) {
                    if itemResolvedURL != nil {
                        modeToggleButton(tab: activeTab)
                    }
                    if let commentsURL = itemCommentsURL {
                        discussionButton(url: commentsURL, tab: activeTab)
                    }
                    quickBookmarkButton(tab: activeTab)
                    moreOptionsMenu(tab: activeTab)
                }
                .visibilityPriority(.high)
            } else {
                ToolbarItemGroup(placement: .chromaTrailing) {
                    if settings.showTranslation { translatePillButton(tab: activeTab) }
                    if settings.showPlugins { pluginMenuButton(tab: activeTab) }

                    if itemResolvedURL != nil {
                        modeToggleButton(tab: activeTab)
                    }

                    if let commentsURL = itemCommentsURL {
                        discussionButton(url: commentsURL, tab: activeTab)
                    }

                    quickBookmarkButton(tab: activeTab)

                    moreOptionsMenu(tab: activeTab)
                }
            }
        }
        .task(id: itemUniqueKey) {
            await prepareReader()
        }
        .onAppear {
            if didDisappear && session == nil {
                didDisappear = false
                Task { await prepareReader() }
            }
        }
        .onDisappear {
            didDisappear = true
            persistCurrentScrollProgress(flush: true)
            quickBookmarkDismissTask?.cancel()
            quickBookmarkDismissTask = nil
            renderWatchdogTask?.cancel()
            renderWatchdogTask = nil
            session?.end()
            session = nil
        }
    }

    private func readerWithGestureObservers<Content: View>(_ content: Content, activeTab: BrowserTabAdapter?) -> some View {
        content
            .onChange(of: activeTab?.isLoading ?? true) { _, isLoading in
                syncWebViewBackForwardGestures(for: activeTab)
                guard !isLoading else { return }
                maybeRestoreReadingProgress(tab: activeTab)
                maybeRunAutoTranslate(tab: activeTab)
            }
            .onChange(of: activeTab?.isExtensionPage ?? false) { _, _ in
                syncWebViewBackForwardGestures(for: activeTab)
            }
            .onChange(of: mode) { _, _ in
                syncWebViewBackForwardGestures(for: activeTab)
            }
            .onChange(of: activeTab?.canGoBack ?? false) { _, _ in
                syncWebViewBackForwardGestures(for: activeTab)
            }
            .onChange(of: activeTab?.url) { _, _ in
                syncWebViewBackForwardGestures(for: activeTab)
            }
            .onChange(of: activeTab?.pendingURL) { _, _ in
                syncWebViewBackForwardGestures(for: activeTab)
            }
            .onChange(of: session?.tabs.count ?? 0) { _, _ in
                syncWebViewBackForwardGestures(for: activeTab)
            }
            .onChange(of: activeTab?.id) { _, _ in
                syncWebViewBackForwardGestures(for: activeTab)
            }
    }

    private func readerWithRecoveryObservers<Content: View>(_ content: Content, activeTab: BrowserTabAdapter?) -> some View {
        let errorRevision = activeTab?.loadErrorRevision ?? 0
        let crashCount = activeTab?.webProcessTerminatedCount ?? 0
        return content
            .onChange(of: errorRevision) { _, _ in
                handleLoopbackLoadError(activeTab?.loadError, tab: activeTab)
            }
            .onChange(of: crashCount) { _, _ in
                handleWebProcessTermination(tab: activeTab)
            }
    }

    private func handleLoopbackLoadError(_ newError: String?, tab: BrowserTabAdapter?) {
        guard mode == .nativeReader,
              let newError, !newError.isEmpty,
              !lastRenderedHTML.isEmpty else { return }
        if loopbackRecoveryAttempts == 0 {
            loopbackRecoveryAttempts += 1
            LocalReaderServer.shared.restart()
            Task { await republishAfterLoopbackError(tab: tab) }
        } else {
            tab?.loadHTMLString(lastRenderedHTML, baseURL: itemResolvedURL)
        }
    }

    private func handleWebProcessTermination(tab: BrowserTabAdapter?) {
        guard mode == .nativeReader, !lastRenderedHTML.isEmpty else { return }
        Task { await republishAfterLoopbackError(tab: tab) }
    }

    private func readerWithStyleObservers<Content: View>(_ content: Content) -> some View {
        content
            .onChange(of: settings.readerFontScale) { _, newScale in
                applyLiveStyleJS("document.documentElement.style.setProperty('--reader-scale', '\(String(format: "%.2f", newScale))');")
            }
            .onChange(of: settings.readerTheme) { _, newTheme in
                applyLiveStyleJS("document.documentElement.dataset.theme = '\(newTheme.rawValue)';")
            }
            .onChange(of: settings.headlineDesign) { _, newDesign in
                applyLiveStyleJS("document.documentElement.dataset.font = '\(newDesign.rawValue)';")
            }
            .onChange(of: settings.accentStyle) { _, newAccent in
                applyLiveStyleJS("document.documentElement.style.setProperty('--accent', '\(NativeReaderHTMLBuilder.cssHex(newAccent))');")
            }
    }

    private func readerSurface(activeTab: BrowserTabAdapter?, currentSelection: String) -> some View {
        ZStack(alignment: .top) {
            readerBackgroundColor
                .ignoresSafeArea()

            VStack(spacing: 0) {
                if let bookmark, bookmark.isSnippet, let snippet = bookmark.snippetText?.nilIfEmpty {
                    savedSnippetBanner(bookmark: bookmark, snippet: snippet)
                }

                if activeTab?.isExtensionPage == true, let readerURL {
                    HStack(spacing: ChromaSpacing.s) {
                        Image(systemName: "puzzlepiece.extension.fill")
                            .foregroundStyle(accent.color)
                        Text("Extension Page")
                            .font(.caption.weight(.semibold))
                        Spacer()
                        Button("Back to Article") {
                            returnToOriginalArticle()
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, ChromaSpacing.m)
                    .padding(.vertical, ChromaSpacing.xs)
                    .background(.ultraThinMaterial)
                    .overlay(alignment: .bottom) {
                        Divider().opacity(0.45)
                    }
                    .accessibilityHidden(readerURL.absoluteString.isEmpty)
                } else if mode == .webPage, let loadError = activeTab?.loadError, !loadError.isEmpty {
                    HStack(spacing: ChromaSpacing.s) {
                        Image(systemName: "wifi.exclamationmark")
                            .foregroundStyle(ChromaPalette.coral)
                        Text(loadError)
                            .font(.caption)
                            .lineLimit(1)
                        Spacer()
                        Button("Retry") {
                            activeTab?.stopOrReload()
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        Button("Reader") {
                            if let localURL = readerURL {
                                mode = .nativeReader
                                activeTab?.load(localURL)
                            } else if !lastRenderedHTML.isEmpty {
                                mode = .nativeReader
                                activeTab?.loadHTMLString(lastRenderedHTML, baseURL: itemResolvedURL)
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, ChromaSpacing.m)
                    .padding(.vertical, ChromaSpacing.xs)
                    .background(.ultraThinMaterial)
                    .overlay(alignment: .bottom) {
                        Divider().opacity(0.45)
                    }
                } else if isViewingLinkedPage {
                    linkedPageNavigationBar(tab: activeTab)
                } else if mode == .nativeReader,
                          activeTab?.isExtensionPage != true,
                          !dismissedAccessNotice,
                          let notice = accessNotice {
                    articleAccessBanner(notice, tab: activeTab)
                }

                if let activeTab {
                    WebViewContainer(webView: activeTab.webView)
                        .ignoresSafeArea(edges: .bottom)
                } else {
                    ProgressView("Preparing Reader…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            if let statusBanner, activeTab?.isExtensionPage != true {
                Text(statusBanner)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color.black.opacity(0.78), in: Capsule())
                    .padding(.top, ChromaSpacing.xs)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottom) {
            if !currentSelection.isEmpty && activeTab?.isExtensionPage != true {
                Button {
                    Task { await captureAndPresentSnippetDraft(tab: activeTab) }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "quote.bubble.fill")
                            .foregroundStyle(accent.color)
                        Text("Save Snippet")
                            .font(.subheadline.weight(.semibold))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(accent.color.opacity(0.45), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
                }
                .buttonStyle(.plain)
                .padding(.bottom, ChromaSpacing.m)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let barBookmark = quickBookmarkBarItem {
                QuickBookmarkTagBar(
                    bookmark: barBookmark,
                    headline: quickBookmarkBarHeadline,
                    suggestedTags: quickBookmarkSuggestedTags,
                    showRemoveButton: article != nil,
                    onToggleTag: { tag in
                        QuickBookmarkHelper.toggleTag(tag, on: barBookmark, in: modelContext)
                        scheduleQuickBookmarkBarDismiss()
                    },
                    onEditMore: {
                        dismissQuickBookmarkBar()
                        editingBookmark = barBookmark
                    },
                    onRemove: {
                        if let article {
                            QuickBookmarkHelper.removePageBookmarks(for: article, in: modelContext)
                        } else {
                            modelContext.delete(barBookmark)
                            try? modelContext.save()
                        }
                        quickBookmarkedItem = nil
                        dismissQuickBookmarkBar()
                        showStatus("Removed Bookmark")
                    },
                    onDismiss: {
                        dismissQuickBookmarkBar()
                    }
                )
                .frame(maxWidth: 520)
                .padding(.horizontal, ChromaSpacing.m)
                .padding(.bottom, ChromaSpacing.m)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.2), value: currentSelection.isEmpty)
        .animation(.snappy(duration: 0.22), value: quickBookmarkBarItem?.id)
    }

    private func linkedPageNavigationBar(tab: BrowserTabAdapter?) -> some View {
        let displayURL = currentDisplayedURL
        let canStepBackInWebView = !isPopupTabActive && (tab?.canGoBack ?? false)

        return HStack(spacing: ChromaSpacing.xs) {
            if canStepBackInWebView {
                Button {
                    tab?.goBack()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.primary)
                        .frame(width: 28, height: 28)
                        .background(theme.elevatedColor, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Previous Web Page")
            }

            Button {
                returnToOriginalArticle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.caption2.weight(.bold))
                    Text(canStepBackInWebView ? "Article" : "Back to Article")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(accent.color, in: Capsule())
                .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to Feed Article")

            if let displayURL {
                Button {
                    copyCurrentURL()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: displayURL.scheme?.lowercased() == "https" ? "lock.fill" : "link")
                            .font(.caption2)
                            .foregroundStyle(displayURL.scheme?.lowercased() == "https" ? ChromaPalette.emerald : .secondary)
                        Text(displayURLSummary(displayURL))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(theme.elevatedColor, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy Link URL")
            } else {
                Spacer(minLength: 0)
            }

            if displayURL != nil {
                Button {
                    copyCurrentURL()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copiedLinkURL ? "checkmark" : "doc.on.doc")
                            .font(.caption2.weight(.bold))
                        if copiedLinkURL {
                            Text("Copied")
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                        }
                    }
                    .foregroundStyle(copiedLinkURL ? ChromaPalette.emerald : .primary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(
                        copiedLinkURL ? ChromaPalette.emerald.opacity(0.14) : theme.elevatedColor,
                        in: Capsule()
                    )
                    .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy URL")
            }
        }
        .padding(.horizontal, ChromaSpacing.s)
        .padding(.vertical, ChromaSpacing.xs)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Divider().opacity(0.45)
        }
    }

    private func displayURLSummary(_ url: URL) -> String {
        let host = (url.host ?? url.absoluteString).replacingOccurrences(of: "www.", with: "")
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.isEmpty { return host }
        return "\(host)/\(path)"
    }

    private func copyCurrentURL() {
        guard let url = currentDisplayedURL else { return }
        ChromaClipboard.copy(url.absoluteString)
        copiedLinkURL = true
        showStatus("Copied link URL")
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            copiedLinkURL = false
        }
    }

    private func returnToOriginalArticle() {
        guard let session else { return }
        if let originalTabID {
            let extraTabs = session.tabs.filter { $0.id != originalTabID }
            for extra in extraTabs {
                session.close(extra)
            }
            if let originalTab = session.tabs.first(where: { $0.id == originalTabID }) {
                session.select(originalTab)
            }
        }

        activeExternalReaderURL = nil
        mode = .nativeReader
        hasRestoredScrollForCurrentLoad = false

        guard let tab = session.activeTab else { return }
        let targetLocalURL = originalArticleReaderURL ?? readerURL
        if let targetLocalURL {
            let currentServerPort = Int(LocalReaderServer.shared.port)
            if targetLocalURL.host == "127.0.0.1",
               let urlPort = targetLocalURL.port,
               currentServerPort == 0 || urlPort != currentServerPort,
               !originalArticleHTML.isEmpty {
                let htmlSnapshot = originalArticleHTML
                let slug = Self.stableSlug(for: itemUniqueKey)
                Task { @MainActor in
                    if let republished = try? await LocalReaderServer.shared.publish(html: htmlSnapshot, slug: slug) {
                        readerURL = republished
                        originalArticleReaderURL = republished
                        tab.load(republished)
                    } else {
                        tab.loadHTMLString(htmlSnapshot, baseURL: itemResolvedURL)
                    }
                    syncWebViewBackForwardGestures(for: tab)
                }
                return
            }
            if tab.effectiveURL?.host == "127.0.0.1",
               tab.effectiveURL?.path == targetLocalURL.path {
                syncWebViewBackForwardGestures(for: tab)
                return
            }
            if let backItem = tab.webView.backForwardList.backList.reversed().first(where: {
                $0.url.host == "127.0.0.1" && $0.url.path == targetLocalURL.path
            }) {
                hasRestoredScrollForCurrentLoad = true
                tab.webView.go(to: backItem)
                syncWebViewBackForwardGestures(for: tab)
                return
            }
            readerURL = targetLocalURL
            tab.load(targetLocalURL)
        } else if !originalArticleHTML.isEmpty {
            tab.loadHTMLString(originalArticleHTML, baseURL: itemResolvedURL)
        }
        syncWebViewBackForwardGestures(for: tab)
    }

    private func savedSnippetBanner(bookmark: BookmarkItem, snippet: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: ChromaSpacing.xs) {
                Label("Saved Snippet", systemImage: "quote.opening")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accent.color)

                if !bookmark.tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(bookmark.tags, id: \.self) { tag in
                                Text("#\(tag)")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(accent.color)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(accent.color.opacity(0.12), in: Capsule())
                            }
                        }
                    }
                }

                Spacer(minLength: 4)

                Button {
                    ChromaClipboard.copy(snippet)
                    copiedSavedSnippet = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.4))
                        copiedSavedSnippet = false
                    }
                } label: {
                    Image(systemName: copiedSavedSnippet ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(copiedSavedSnippet ? ChromaPalette.emerald : .secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy Saved Snippet")

                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        isSavedSnippetExpanded.toggle()
                    }
                } label: {
                    Image(systemName: isSavedSnippetExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            if isSavedSnippetExpanded {
                ViewThatFits(in: .vertical) {
                    snippetQuoteBody(bookmark: bookmark, snippet: snippet)
                        .fixedSize(horizontal: false, vertical: true)
                    ScrollView(.vertical, showsIndicators: true) {
                        snippetQuoteBody(bookmark: bookmark, snippet: snippet)
                    }
                    .frame(height: 200)
                }
            }
        }
        .padding(.horizontal, ChromaSpacing.m)
        .padding(.vertical, ChromaSpacing.xs)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Divider().opacity(0.45)
        }
    }

    private func snippetQuoteBody(bookmark: BookmarkItem, snippet: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("“\(snippet)”")
                .font(.caption)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(accent.color)
                        .frame(width: 3)
                }
            if let note = bookmark.note?.nilIfEmpty {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "note.text")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func translatePillButton(tab: BrowserTabAdapter?) -> some View {
        if let record = manager.preferredTranslationExtensionRecord {
            #if os(iOS)
            if #available(iOS 27.1, *) {
                AdaptiveToolbarActionLabel(
                    title: "Translate",
                    systemImage: "character.bubble.fill",
                    isActive: isTranslationActive,
                    accentColor: accent.color,
                    elevatedBackground: nil
                ) {
                    triggerPrimaryTranslate(record: record, tab: tab)
                }
                .accessibilityLabel("Translate Article with \(record.name)")
            } else {
                translatePillButtonFallback(record: record, tab: tab)
            }
            #else
            translatePillButtonFallback(record: record, tab: tab)
            #endif
        } else {
            Button("Set Up Translation", systemImage: "character.bubble") { showingTranslationSetup = true }
                .labelStyle(.iconOnly)
        }
    }

    private func translatePillButtonFallback(record: InstalledExtensionRecord, tab: BrowserTabAdapter?) -> some View {
        Button {
            triggerPrimaryTranslate(record: record, tab: tab)
        } label: {
            Label("Translate", systemImage: "character.bubble.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(isTranslationActive ? .white : accent.color)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    isTranslationActive ? accent.color : accent.color.opacity(0.14),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Translate Article with \(record.name)")
    }

    @ViewBuilder
    private func pluginMenuButton(tab: BrowserTabAdapter?) -> some View {
        @Bindable var settings = settings
        if let record = manager.preferredTranslationExtensionRecord ?? manager.enabledRecords.first {
            let primaryCommands = manager.primaryTranslateCommands(for: record.id)
            let engineCommands = manager.engineTranslateCommands(for: record.id)

            Menu {
                Section(record.name) {
                    ForEach(primaryCommands) { item in
                        Button {
                            manager.performCommand(item.command, for: record.id, in: tab)
                            if item.id == "toggleTranslatePage" {
                                isTranslationActive.toggle()
                            }
                        } label: {
                            Label(item.title, systemImage: item.systemImage)
                        }
                    }

                    if !engineCommands.isEmpty {
                        Menu("Switch Engine", systemImage: "cpu") {
                            ForEach(engineCommands) { item in
                                Button {
                                    manager.performCommand(item.command, for: record.id, in: tab)
                                    isTranslationActive = true
                                } label: {
                                    Label(item.title, systemImage: item.systemImage)
                                }
                            }
                        }
                    }
                }

                if settings.showTranslation {
                    Section {
                        Toggle("Auto-Translate in Reader", isOn: $settings.autoTranslateInReader)
                    }
                }

                Section {
                    Button {
                        manager.performAction(for: record.id, in: tab)
                    } label: {
                        Label("Plugin Popup", systemImage: "rectangle.stack.badge.play")
                    }

                    Button {
                        manager.openOptions(for: record.id)
                    } label: {
                        Label("Sign In / Plugin Settings", systemImage: "person.crop.circle")
                    }
                }
            } label: {
                if let img = manager.icon(for: record.id, size: 22) {
                    PlatformSupport.image(from: img)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 22, height: 22)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                } else {
                    Image(systemName: "puzzlepiece.extension.fill")
                }
            }
            .accessibilityLabel("Plugin Controls")
        }
    }

    @ViewBuilder
    private func modeToggleButton(tab: BrowserTabAdapter?) -> some View {
        let title = mode == .nativeReader ? "Web" : "Reader"
        let icon = mode == .nativeReader ? "globe" : "doc.text.fill"
        #if os(iOS)
        if #available(iOS 27.1, *) {
            AdaptiveToolbarActionLabel(
                title: title,
                systemImage: icon,
                isActive: false,
                accentColor: accent.color,
                elevatedBackground: theme.elevatedColor
            ) {
                switchDisplayMode(tab: tab)
            }
            .accessibilityLabel(mode == .nativeReader ? "View Original Webpage in ChromaRSS" : "Back to Native Reader")
        } else {
            modeToggleButtonFallback(title: title, icon: icon, tab: tab)
        }
        #else
        modeToggleButtonFallback(title: title, icon: icon, tab: tab)
        #endif
    }

    private func modeToggleButtonFallback(title: String, icon: String, tab: BrowserTabAdapter?) -> some View {
        Button {
            switchDisplayMode(tab: tab)
        } label: {
            Label(title, systemImage: icon)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(theme.elevatedColor, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode == .nativeReader ? "View Original Webpage in ChromaRSS" : "Back to Native Reader")
    }

    private func discussionButton(url: URL, tab: BrowserTabAdapter?) -> some View {
        Button {
            openDiscussion(url: url, tab: tab)
        } label: {
            Label("Open Discussion", systemImage: "bubble.left.and.bubble.right")
                .labelStyle(.iconOnly)
                .font(.subheadline.weight(.semibold))
        }
        .accessibilityLabel("Open Community Discussion")
    }

    private func openDiscussion(url: URL, tab: BrowserTabAdapter?) {
        activeExternalReaderURL = nil
        mode = .webPage
        tab?.load(url)
    }

    private var isQuickBookmarked: Bool {
        bookmark != nil || quickBookmarkedItem != nil || (article?.isStarred ?? false)
    }

    private func quickBookmarkButton(tab: BrowserTabAdapter?) -> some View {
        let bookmarked = isQuickBookmarked
        return Button {
            handleQuickBookmarkTap()
        } label: {
            Label(
                bookmarked ? "Edit or Remove Bookmark" : "Quick Bookmark",
                systemImage: bookmarked ? "bookmark.fill" : "bookmark"
            )
            .labelStyle(.iconOnly)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(bookmarked ? ChromaPalette.starAmber : .primary)
        }
        .accessibilityLabel(bookmarked ? "Edit or Remove Bookmark" : "Quick Bookmark")
    }

    private func handleQuickBookmarkTap() {
        if let bookmark {
            editingBookmark = bookmark
            return
        }
        guard let article else { return }
        let normalizedURL = QuickBookmarkHelper.normalizedURLString(for: article)
        let targetProfileID = article.profileID
        if let existing = quickBookmarkedItem ?? QuickBookmarkHelper.findPageBookmark(
            for: normalizedURL,
            profileID: targetProfileID,
            in: modelContext
        ) {
            quickBookmarkedItem = existing
            presentQuickBookmarkBar(for: existing, headline: "Bookmarked")
            return
        }
        let cachedHTML = activeBodyHTML.nilIfEmpty ?? itemInitialHTML.nilIfEmpty
        let saved = QuickBookmarkHelper.upsertPageBookmark(
            url: normalizedURL,
            title: article.title,
            sourceName: article.feed?.title,
            imageURL: article.imageURL,
            cachedContentHTML: cachedHTML,
            mergeExistingTags: true,
            profileID: targetProfileID,
            in: modelContext
        )
        article.isStarred = true
        try? modelContext.save()
        quickBookmarkedItem = saved
        presentQuickBookmarkBar(for: saved, headline: "Saved to Bookmarks")
    }

    private var itemProfileID: String {
        article?.profileID ?? bookmark?.profileID ?? profileManager.activeProfileID
    }

    private func presentQuickBookmarkBar(for bookmark: BookmarkItem, headline: String) {
        quickBookmarkSuggestedTags = QuickBookmarkHelper.suggestedTags(profileID: itemProfileID, in: modelContext)
        quickBookmarkBarHeadline = headline
        withAnimation(.snappy(duration: 0.22)) {
            quickBookmarkBarItem = bookmark
        }
        scheduleQuickBookmarkBarDismiss()
    }

    private func scheduleQuickBookmarkBarDismiss() {
        quickBookmarkDismissTask?.cancel()
        quickBookmarkDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            withAnimation(.snappy(duration: 0.22)) {
                quickBookmarkBarItem = nil
            }
        }
    }

    private func dismissQuickBookmarkBar() {
        quickBookmarkDismissTask?.cancel()
        quickBookmarkDismissTask = nil
        withAnimation(.snappy(duration: 0.22)) {
            quickBookmarkBarItem = nil
        }
    }

    private func moreOptionsMenu(tab: BrowserTabAdapter?) -> some View {
        @Bindable var settings = settings
        return Menu {
            Section("Text Size") {
                Button {
                    settings.readerFontScale = max(0.8, settings.readerFontScale - 0.1)
                } label: {
                    Label("Smaller Text", systemImage: "textformat.size.smaller")
                }
                Button {
                    settings.readerFontScale = 1.0
                } label: {
                    Label("Default Size (100%)", systemImage: "arrow.counterclockwise")
                }
                Button {
                    settings.readerFontScale = min(1.5, settings.readerFontScale + 0.1)
                } label: {
                    Label("Larger Text", systemImage: "textformat.size.larger")
                }
            }

            Picker("Reading Theme", selection: $settings.readerTheme) {
                ForEach(ReaderTheme.allCases) { item in
                    Label(item.title, systemImage: item.systemImage).tag(item)
                }
            }

            Picker("Headline Font", selection: $settings.headlineDesign) {
                ForEach(HeadlineDesign.allCases) { design in
                    Text(design.title).tag(design)
                }
            }

            if let commentsURL = itemCommentsURL {
                Button {
                    openDiscussion(url: commentsURL, tab: tab)
                } label: {
                    Label("Open Discussion", systemImage: "bubble.left.and.bubble.right")
                }
            }

            if mode == .nativeReader, itemResolvedURL != nil {
                Button {
                    Task { await fetchFullArticleAndReload(force: true) }
                } label: {
                    Label(isFetchingFullText ? "Fetching Full Text…" : "Fetch Full Article", systemImage: "doc.text.magnifyingglass")
                }
                .disabled(isFetchingFullText)
            }

            Divider()

            Button {
                Task { await presentPageBookmarkDraft() }
            } label: {
                Label("Bookmark Page with Tags…", systemImage: "bookmark.badge.plus")
            }

            Button {
                Task { await captureAndPresentSnippetDraft(tab: tab) }
            } label: {
                Label("Save Selected Snippet…", systemImage: "text.quote")
            }

            if let bookmark {
                Button {
                    editingBookmark = bookmark
                } label: {
                    Label("Edit Tags & Note…", systemImage: "tag")
                }
            } else if article != nil {
                Button {
                    handleQuickBookmarkTap()
                } label: {
                    Label(isQuickBookmarked ? "Manage Bookmark & Tags" : "Quick Bookmark & Tag",
                          systemImage: isQuickBookmarked ? "bookmark.fill" : "bookmark")
                }
            }

            if let url = currentDisplayedURL {
                Button {
                    copyCurrentURL()
                } label: {
                    Label("Copy Link URL", systemImage: "doc.on.doc")
                }
                Button {
                    showSiteLogin = true
                } label: {
                    Label("Sign In for Full Article…", systemImage: "person.badge.key.fill")
                }
                ShareLink(item: url, subject: Text(itemTitle)) {
                    Label("Share Article", systemImage: "square.and.arrow.up")
                }
                Button {
                    PlatformSupport.openExternalURL(url)
                } label: {
                    Label("Open in Safari", systemImage: "safari")
                }
            }
        } label: {
            Label("Reader Options", systemImage: "ellipsis.circle")
                .labelStyle(.iconOnly)
        }
        .accessibilityLabel("Reader Options")
    }

    // MARK: Lifecycle & Extension Wiring

    private func buildHTMLForCurrentItem(
        bodyHTML: String,
        titleOverride: String? = nil,
        authorOverride: String? = nil,
        baseURLOverride: URL? = nil
    ) -> String {
        if let article {
            return NativeReaderHTMLBuilder.buildHTML(
                article: article,
                bodyHTML: bodyHTML,
                theme: settings.readerTheme,
                headlineDesign: settings.headlineDesign,
                accent: settings.accentStyle,
                fontScale: settings.readerFontScale,
                titleOverride: titleOverride,
                authorOverride: authorOverride,
                baseURLOverride: baseURLOverride
            )
        }
        if let bookmark {
            return NativeReaderHTMLBuilder.buildHTML(
                bookmark: bookmark,
                bodyHTML: bodyHTML,
                theme: settings.readerTheme,
                headlineDesign: settings.headlineDesign,
                accent: settings.accentStyle,
                fontScale: settings.readerFontScale,
                titleOverride: titleOverride,
                authorOverride: authorOverride,
                baseURLOverride: baseURLOverride,
                isLoadingFullText: isFetchingFullText
            )
        }
        return NativeReaderHTMLBuilder.buildHTML(
            title: titleOverride ?? "Article",
            sourceTitle: itemSourceTitle,
            folderName: nil,
            author: authorOverride,
            publishedAt: nil,
            summary: nil,
            imageURL: nil,
            baseURL: baseURLOverride,
            bodyHTML: bodyHTML,
            theme: settings.readerTheme,
            headlineDesign: settings.headlineDesign,
            accent: settings.accentStyle,
            fontScale: settings.readerFontScale
        )
    }

    private func prepareReader() async {
        renderWatchdogTask?.cancel()
        renderWatchdogTask = nil
        hasTriggeredAutoTranslate = false
        isTranslationActive = false
        mode = .nativeReader
        loopbackRecoveryAttempts = 0
        hasRestoredScrollForCurrentLoad = false
        scrollTracker.y = 0
        scrollTracker.ratio = 0
        hasShownResumeToast = false
        accessNotice = nil
        dismissedAccessNotice = false
        activeBodyHTML = itemInitialHTML
        syncQuickBookmarkedState()

        let recordedNewCheckIn: Bool
        if let article {
            if !article.isRead {
                article.isRead = true
            }
            recordedNewCheckIn = ReadingActivityStore.shared.recordRead(itemKey: article.uniqueKey, title: article.title)
        } else if let bookmark {
            recordedNewCheckIn = ReadingActivityStore.shared.recordRead(
                itemKey: "bookmark-\(bookmark.id.uuidString)",
                title: bookmark.title
            )
        } else {
            recordedNewCheckIn = false
        }
        if recordedNewCheckIn, ReadingActivityStore.shared.summary(weeks: 1).todayCount == 1 {
            showStatus("Checked in today · 1 article read")
        }

        let cachedPlainText = HTMLTextExtractor.plainText(from: activeBodyHTML, maxLength: 0)
        let hasStoredSession: Bool
        if let url = itemResolvedURL {
            let usesSession = SiteAuthSessionManager.shared.usesWebSession(for: url)
            let hasCookies = await SiteAuthSessionManager.shared.hasStoredCookies(for: url)
            hasStoredSession = usesSession || hasCookies
        } else {
            hasStoredSession = false
        }
        let shouldFetchFull = ArticleAccessPolicy.shouldAttemptFullTextFetch(
            existingPlainText: cachedPlainText,
            url: itemResolvedURL,
            isBookmark: bookmark != nil,
            hasStoredSession: hasStoredSession
        )

        if shouldFetchFull && bookmark != nil && bookmarkCachedHTML.isEmpty {
            isFetchingFullText = true
        } else {
            isFetchingFullText = false
        }

        let slug = Self.stableSlug(for: itemUniqueKey)
        let initialHTML = buildHTMLForCurrentItem(bodyHTML: activeBodyHTML)
        lastRenderedHTML = initialHTML
        originalArticleHTML = initialHTML
        activeExternalReaderURL = nil

        if let localURL = try? await LocalReaderServer.shared.publish(html: initialHTML, slug: slug) {
            readerURL = localURL
            originalArticleReaderURL = localURL
            let activeSession: BrowserSession
            if let existingSession = session {
                activeSession = existingSession
                configureSessionCallbacks(activeSession)
                existingSession.navigateActiveTab(to: localURL)
            } else {
                let newSession = BrowserSession(manager: manager)
                configureSessionCallbacks(newSession)
                session = newSession
                activeSession = newSession
                newSession.start(initialURL: localURL)
            }
            originalTabID = activeSession.activeTab?.id
            _ = activeSession
        } else {
            // Fall back directly to in-memory HTML so the reader never renders blank if loopback fails.
            readerURL = nil
            originalArticleReaderURL = nil
            if let existingSession = session {
                configureSessionCallbacks(existingSession)
                existingSession.loadHTMLString(initialHTML, baseURL: itemResolvedURL)
            } else {
                let newSession = BrowserSession(manager: manager)
                configureSessionCallbacks(newSession)
                session = newSession
                newSession.start(initialURL: itemResolvedURL ?? URL(string: "about:blank")!)
                newSession.loadHTMLString(initialHTML, baseURL: itemResolvedURL)
            }
            originalTabID = session?.activeTab?.id
        }
        configureWebViewAppearance(session?.activeTab?.webView)
        syncWebViewBackForwardGestures(for: session?.activeTab)
        scheduleRenderWatchdogIfNeeded()

        if shouldFetchFull {
            await fetchFullArticleAndReload(force: bookmark != nil && bookmarkCachedHTML.isEmpty, alreadyMarkedFetching: isFetchingFullText)
        }
    }

    private func articleAccessBanner(_ notice: ArticleAccessNotice, tab: BrowserTabAdapter?) -> some View {
        let isSubscription: Bool
        let iconName: String
        let iconColor: Color
        let title: String
        let subtitle: String
        let primaryTitle: String
        let secondaryTitle: String

        switch notice {
        case .subscriptionRequired(let host, let hasStoredSession):
            isSubscription = true
            iconName = "lock.doc.fill"
            iconColor = ChromaPalette.starAmber
            title = hasStoredSession
                ? "Preview Only · Session May Have Expired"
                : "Partial Content · Sign-In Required"
            subtitle = hasStoredSession
                ? "Only a preview loaded from \(host). Sign in again or open Web to read the full article."
                : "\(host) requires a subscription or sign-in for the full article."
            primaryTitle = hasStoredSession ? "Sign In Again" : "Sign In"
            secondaryTitle = "Web"
        case .excerptOnly(let host):
            isSubscription = false
            iconName = "doc.text.magnifyingglass"
            iconColor = accent.color
            title = "Showing Feed Excerpt"
            subtitle = "Full text from \(host) couldn’t be loaded automatically."
            primaryTitle = "Web"
            secondaryTitle = "Sign In"
        }

        return HStack(alignment: .center, spacing: ChromaSpacing.s) {
            Image(systemName: iconName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(iconColor)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                Button(primaryTitle) {
                    if isSubscription {
                        showSiteLogin = true
                    } else {
                        switchDisplayMode(tab: tab)
                    }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button(secondaryTitle) {
                    if isSubscription {
                        switchDisplayMode(tab: tab)
                    } else {
                        showSiteLogin = true
                    }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    dismissedAccessNotice = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss notice")
            }
        }
        .padding(.horizontal, ChromaSpacing.m)
        .padding(.vertical, ChromaSpacing.xs)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Divider().opacity(0.45)
        }
    }

    private func scheduleRenderWatchdogIfNeeded() {
        renderWatchdogTask?.cancel()
        let snapshotKey = itemUniqueKey
        renderWatchdogTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1800))
            guard !Task.isCancelled,
                  snapshotKey == itemUniqueKey,
                  mode == .nativeReader,
                  !isViewingLinkedPage,
                  !lastRenderedHTML.isEmpty,
                  let activeTab = session?.activeTab,
                  !activeTab.isExtensionPage else {
                return
            }
            if let textLength = try? await activeTab.webView.evaluateJavaScript(
                "document.querySelector('main.chroma-reader')?.innerText?.trim().length || 0"
            ) as? Int, textLength > 0, activeTab.loadError == nil {
                return
            }
            activeTab.loadHTMLString(lastRenderedHTML, baseURL: itemResolvedURL)
        }
    }

    private static func stableSlug(for key: String) -> String {
        let digest = SHA256.hash(data: Data(key.utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private func republishAfterLoopbackError(tab: BrowserTabAdapter?) async {
        let slug = Self.stableSlug(for: "\(itemUniqueKey)-\(loopbackRecoveryAttempts)")
        if let recoveredURL = try? await LocalReaderServer.shared.publish(html: lastRenderedHTML, slug: slug) {
            readerURL = recoveredURL
            tab?.load(recoveredURL)
        } else {
            tab?.loadHTMLString(lastRenderedHTML, baseURL: itemResolvedURL)
        }
    }

    private func fetchFullArticleAndReload(force: Bool, alreadyMarkedFetching: Bool = false) async {
        guard let url = itemResolvedURL else {
            isFetchingFullText = false
            return
        }
        if !alreadyMarkedFetching {
            guard !isFetchingFullText else { return }
            isFetchingFullText = true
        }
        defer { isFetchingFullText = false }

        let needsBookmarkBackfill = bookmark != nil && bookmarkCachedHTML.isEmpty
        let existingPlain = HTMLTextExtractor.plainText(from: activeBodyHTML, maxLength: 0)
        let usesSession = SiteAuthSessionManager.shared.usesWebSession(for: url)
        let hasCookies = await SiteAuthSessionManager.shared.hasStoredCookies(for: url)
        let hasStoredSession = usesSession || hasCookies
        let outcome = await ArticleContentFetcher.fetchExtractedArticleOutcome(
            from: url,
            existingPlainText: existingPlain,
            forceWebSession: force && hasStoredSession,
            allowRenderedFallback: bookmark != nil || force
        )
        accessNotice = outcome.accessNotice
        if outcome.accessNotice == nil {
            dismissedAccessNotice = false
        }

        if let extracted = outcome.article {
            let currentPlain = existingPlain.count
            let fetchedPlain = HTMLTextExtractor.plainText(from: extracted.contentHTML, maxLength: 0).count
            let shouldApply = outcome.shouldUseExtractedContent
                && (force || needsBookmarkBackfill || fetchedPlain > currentPlain + 140)
            if shouldApply {
                activeBodyHTML = extracted.contentHTML
                if let bookmark {
                    bookmark.cachedContentHTML = extracted.contentHTML
                    let trimmedTitle = bookmark.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmedTitle.isEmpty || trimmedTitle == bookmark.displayHost || trimmedTitle == bookmark.url,
                       let fetchedTitle = extracted.title?.nilIfEmpty {
                        bookmark.title = fetchedTitle
                    }
                    try? modelContext.save()
                } else if let article,
                          outcome.accessNotice == nil,
                          (article.contentHTML?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
                    article.contentHTML = extracted.contentHTML
                    try? modelContext.save()
                }

                isFetchingFullText = false
                let updatedHTML = buildHTMLForCurrentItem(bodyHTML: extracted.contentHTML)
                if let existingSlug = readerURL?.lastPathComponent, mode == .nativeReader {
                    let banner: String
                    if outcome.accessNotice != nil {
                        banner = "Loaded preview"
                    } else {
                        switch extracted.engine {
                        case "defuddle-auth": banner = "Full article · Signed-in Defuddle"
                        case "fallback-auth": banner = "Full article · Signed-in Session"
                        case "defuddle": banner = "Full article · Defuddle"
                        default: banner = "Loaded full article"
                        }
                    }
                    await publishAndShowHTML(updatedHTML, slug: existingSlug, tab: session?.activeTab, banner: banner)
                    originalArticleHTML = updatedHTML
                    originalArticleReaderURL = readerURL
                }
                return
            }
        }

        // Extraction returned nil or could not improve an empty bookmark body.
        isFetchingFullText = false
        if let bookmark, bookmarkCachedHTML.isEmpty {
            if !bookmark.isSnippet {
                mode = .webPage
                session?.activeTab?.load(url)
                showStatus("Opened live webpage")
            } else if let existingSlug = readerURL?.lastPathComponent, mode == .nativeReader {
                let updatedHTML = buildHTMLForCurrentItem(bodyHTML: activeBodyHTML)
                await publishAndShowHTML(updatedHTML, slug: existingSlug, tab: session?.activeTab, banner: "Showing saved snippet")
            }
        }
    }

    private func openWebpageInReader(url: URL, tab: BrowserTabAdapter?) async {
        guard !isFetchingFullText else { return }
        isFetchingFullText = true
        defer { isFetchingFullText = false }

        guard let extracted = await ArticleContentFetcher.fetchExtractedArticle(from: url) else {
            if let localURL = readerURL {
                mode = .nativeReader
                tab?.load(localURL)
            }
            showStatus("Could not extract article text")
            return
        }

        let html = buildHTMLForCurrentItem(
            bodyHTML: extracted.contentHTML,
            titleOverride: extracted.title ?? url.host,
            authorOverride: extracted.author,
            baseURLOverride: url
        )
        let slug = "web-\(UInt(bitPattern: url.absoluteString.hashValue))"
        let banner = extracted.engine == "defuddle" ? "Webpage converted · Defuddle" : "Webpage converted to Reader"
        activeExternalReaderURL = url
        await publishAndShowHTML(html, slug: slug, tab: tab, banner: banner)
    }

    private func publishAndShowHTML(_ html: String, slug: String, tab: BrowserTabAdapter?, banner: String) async {
        lastRenderedHTML = html
        mode = .nativeReader
        hasTriggeredAutoTranslate = false
        isTranslationActive = false
        hasRestoredScrollForCurrentLoad = false
        if let republishedURL = try? await LocalReaderServer.shared.publish(html: html, slug: slug) {
            readerURL = republishedURL
            tab?.load(republishedURL)
        } else {
            readerURL = nil
            tab?.loadHTMLString(html, baseURL: itemResolvedURL)
        }
        showStatus(banner)
    }

    private func configureWebViewAppearance(_ webView: WKWebView?) {
        guard let webView else { return }
        #if os(iOS)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        #endif
    }

    private func syncWebViewBackForwardGestures(for tab: BrowserTabAdapter?) {
        guard let webView = tab?.webView else { return }
        // Let NavigationStack's interactive pop gesture win in Native Reader mode
        // or when the web view has no in-page back history.
        webView.allowsBackForwardNavigationGestures = (tab?.canGoBack ?? false) && (mode == .webPage || isViewingLinkedPage)
    }

    private func switchDisplayMode(tab: BrowserTabAdapter?) {
        if mode == .nativeReader {
            guard let webURL = itemResolvedURL else { return }
            activeExternalReaderURL = nil
            mode = .webPage
            tab?.load(webURL)
        } else {
            if let currentURL = tab?.effectiveURL,
               currentURL.host != "127.0.0.1",
               isDifferentArticlePage(currentURL, from: itemResolvedURL) {
                Task { await openWebpageInReader(url: currentURL, tab: tab) }
            } else {
                returnToOriginalArticle()
            }
        }
    }

    private func presentPageBookmarkDraft() async {
        let activeTab = session?.activeTab
        let currentWebURL = activeTab?.effectiveURL?.host != "127.0.0.1" ? activeTab?.effectiveURL : nil
        let targetURL = (currentWebURL ?? itemResolvedURL)?.absoluteString ?? bookmark?.url ?? article?.link ?? ""
        if let existing = QuickBookmarkHelper.findPageBookmark(for: targetURL, profileID: itemProfileID, in: modelContext) {
            editingBookmark = existing
            return
        }
        let targetTitle = (currentWebURL != nil ? activeTab?.title.nilIfEmpty : nil) ?? itemTitle
        let cachedHTML = await resolvedBookmarkContentHTML(tab: activeTab, pageURL: currentWebURL ?? itemResolvedURL)
        bookmarkDraft = BookmarkDraft(
            url: targetURL,
            title: targetTitle,
            sourceName: itemSourceTitle,
            imageURL: article?.imageURL ?? bookmark?.imageURL,
            cachedContentHTML: cachedHTML,
            isSnippetMode: false,
            linkedArticle: article
        )
    }

    private func captureAndPresentSnippetDraft(tab: BrowserTabAdapter?) async {
        var resolvedSelection = session?.selectedText ?? ""
        if let webView = tab?.webView {
            if let raw = try? await webView.evaluateJavaScript("window.getSelection()?.toString()?.trim() || ''") as? String {
                let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    resolvedSelection = cleaned
                }
            }
        }
        await presentSnippetDraft(selectedText: resolvedSelection)
    }

    private func presentSnippetDraft(selectedText: String) async {
        let activeTab = session?.activeTab
        let currentWebURL = activeTab?.effectiveURL?.host != "127.0.0.1" ? activeTab?.effectiveURL : nil
        let targetURL = (currentWebURL ?? itemResolvedURL)?.absoluteString ?? bookmark?.url ?? article?.link ?? ""
        let targetTitle = (currentWebURL != nil ? activeTab?.title.nilIfEmpty : nil) ?? itemTitle
        let cachedHTML = await resolvedBookmarkContentHTML(tab: activeTab, pageURL: currentWebURL ?? itemResolvedURL)
        bookmarkDraft = BookmarkDraft(
            url: targetURL,
            title: targetTitle,
            sourceName: itemSourceTitle,
            snippetText: selectedText,
            imageURL: article?.imageURL ?? bookmark?.imageURL,
            cachedContentHTML: cachedHTML,
            isSnippetMode: true,
            linkedArticle: article
        )
    }

    private func resolvedBookmarkContentHTML(tab: BrowserTabAdapter?, pageURL: URL?) async -> String? {
        let existing = activeBodyHTML.nilIfEmpty ?? itemInitialHTML.nilIfEmpty
        let existingLength = existing.map { HTMLTextExtractor.plainText(from: $0, maxLength: 0).count } ?? 0
        if mode == .webPage || existingLength < 360,
           let webView = tab?.webView,
           let pageURL,
           let rawHTML = try? await webView.evaluateJavaScript("document.documentElement ? document.documentElement.outerHTML : ''") as? String,
           !rawHTML.isEmpty,
           let extracted = await DefuddleExtractor.shared.extract(rawHTML: rawHTML, pageURL: pageURL) {
            return extracted.contentHTML
        }
        return existing
    }

    private func isDifferentArticlePage(_ current: URL, from original: URL?) -> Bool {
        guard let original else { return true }
        let normHostA = current.host?.lowercased().replacingOccurrences(of: "www.", with: "")
        let normHostB = original.host?.lowercased().replacingOccurrences(of: "www.", with: "")
        let pathA = current.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let pathB = original.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return normHostA != normHostB || pathA != pathB
    }

    private func triggerPrimaryTranslate(record: InstalledExtensionRecord, tab: BrowserTabAdapter?) {
        if let cmd = manager.translateCommand(for: record.id) {
            manager.performCommand(cmd, for: record.id, in: tab)
            withAnimation(.snappy(duration: 0.2)) {
                isTranslationActive.toggle()
            }
        } else {
            manager.performAction(for: record.id, in: tab)
        }
    }

    private func maybeRunAutoTranslate(tab: BrowserTabAdapter?) {
        let forceSimTranslate = CommandLine.arguments.contains("--sim-reader-translate")
        guard ((settings.showTranslation && settings.autoTranslateInReader) || forceSimTranslate),
              mode == .nativeReader,
              !hasTriggeredAutoTranslate,
              let record = manager.preferredTranslationExtensionRecord,
              let tab,
              tab.url?.host == "127.0.0.1" else { return }

        hasTriggeredAutoTranslate = true
        Task { @MainActor in
            // Wait for content_guard.js + content_main.js to finish mounting command listeners.
            try? await Task.sleep(for: .milliseconds(1100))
            guard mode == .nativeReader, !isTranslationActive else { return }
            triggerPrimaryTranslate(record: record, tab: tab)
        }
    }

    private func applyLiveStyleJS(_ script: String) {
        guard mode == .nativeReader, let webView = session?.activeTab?.webView else { return }
        webView.evaluateJavaScript(script)
    }

    private func syncQuickBookmarkedState() {
        if let bookmark {
            quickBookmarkedItem = bookmark
        } else if let article {
            let normalizedURL = QuickBookmarkHelper.normalizedURLString(for: article)
            quickBookmarkedItem = QuickBookmarkHelper.findPageBookmark(for: normalizedURL, profileID: article.profileID, in: modelContext)
        } else {
            quickBookmarkedItem = nil
        }
    }

    private func configureSessionCallbacks(_ targetSession: BrowserSession) {
        let currentKey = itemUniqueKey
        targetSession.onSaveSnippetAction = { [weak targetSession] in
            Task { @MainActor in
                await captureAndPresentSnippetDraft(tab: targetSession?.activeTab)
            }
        }
        targetSession.onScrollProgress = { y, ratio in
            guard mode == .nativeReader, !isViewingLinkedPage else { return }
            scrollTracker.y = y
            scrollTracker.ratio = ratio
            guard y >= 16 || ratio >= 0.02 else { return }
            ReadingProgressStore.shared.saveArticle(
                itemKey: currentKey,
                scrollY: y,
                scrollRatio: ratio,
                retention: settings.readingProgressRetention.timeInterval
            )
        }
    }

    private func persistCurrentScrollProgress(flush: Bool) {
        guard mode == .nativeReader, !isViewingLinkedPage, (scrollTracker.y >= 16 || scrollTracker.ratio >= 0.02) else { return }
        ReadingProgressStore.shared.saveArticle(
            itemKey: itemUniqueKey,
            scrollY: scrollTracker.y,
            scrollRatio: scrollTracker.ratio,
            retention: settings.readingProgressRetention.timeInterval
        )
        if flush {
            ReadingProgressStore.shared.flushNow()
        }
    }

    private func maybeRestoreReadingProgress(tab: BrowserTabAdapter?) {
        guard mode == .nativeReader,
              !hasRestoredScrollForCurrentLoad,
              let tab,
              let saved = ReadingProgressStore.shared.articleProgress(
                  for: itemUniqueKey,
                  retention: settings.readingProgressRetention.timeInterval
              ),
              saved.scrollY >= 24 || saved.scrollRatio >= 0.03 else {
            return
        }

        hasRestoredScrollForCurrentLoad = true
        let ratioString = String(format: "%.6f", saved.scrollRatio)
        let yString = String(format: "%.2f", saved.scrollY)
        let percent = max(1, min(99, Int(round(saved.scrollRatio * 100))))
        let snapshotKey = itemUniqueKey

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(160))
            guard mode == .nativeReader, snapshotKey == itemUniqueKey else { return }
            let js = """
            (function() {
              var doc = document.documentElement;
              var maxScroll = Math.max(0, (doc ? doc.scrollHeight : 0) - window.innerHeight);
              if (maxScroll <= 0) return false;
              var target = Math.min(maxScroll, Math.max(0, \(ratioString) * maxScroll));
              if (target < 12 && \(yString) > 24) { target = Math.min(maxScroll, \(yString)); }
              window.scrollTo(0, target);
              return target >= 12;
            })();
            """
            let scrolled = (try? await tab.webView.evaluateJavaScript(js) as? Bool) ?? false
            if scrolled && !hasShownResumeToast {
                hasShownResumeToast = true
                showStatus("Resumed reading · \(percent)%")
            }
        }
    }

    private func showStatus(_ text: String) {
        withAnimation(.snappy(duration: 0.2)) {
            statusBanner = text
        }
        Task {
            try? await Task.sleep(for: .seconds(1.8))
            withAnimation(.snappy(duration: 0.2)) {
                if statusBanner == text {
                    statusBanner = nil
                }
            }
        }
    }
}

#if os(iOS)
@available(iOS 27.1, *)
private struct AdaptiveToolbarActionLabel: View {
    let title: String
    let systemImage: String
    let isActive: Bool
    let accentColor: Color
    let elevatedBackground: Color?
    let action: () -> Void

    @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge

    var body: some View {
        Button(action: action) {
            if toolbarVerticalEdge != nil {
                Label(title, systemImage: systemImage)
                    .labelStyle(.iconOnly)
                    .foregroundStyle(isActive ? accentColor : (elevatedBackground == nil ? accentColor : .primary))
            } else if let elevatedBackground {
                Label(title, systemImage: systemImage)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(elevatedBackground, in: Capsule())
            } else {
                Label(title, systemImage: systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isActive ? .white : accentColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        isActive ? accentColor : accentColor.opacity(0.14),
                        in: Capsule()
                    )
            }
        }
        .buttonStyle(.plain)
    }
}
#endif
