import SwiftUI
import SwiftData
import ChromaRSSCore

struct BrowserTarget: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
    let article: Article?
}

struct ArticleListView: View {
    enum Scope: Hashable {
        case all, unread, starred, today
        case folder(String)
        case feed(String)
    }

    let scope: Scope
    let title: String
    let profileID: String
    var selectedArticle: Binding<Article?>? = nil
    var pushedArticle: Binding<Article?>? = nil
    var showEmptyStarterButton: Bool = false
    var enableGroupSwitcher: Bool = false
    var onOpenDrawer: (() -> Void)? = nil
    var onFeedDeleted: ((String) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaAccent) private var accent
    @Environment(FeedSyncService.self) private var sync
    @Environment(AppSettings.self) private var settings
    @Environment(ProfileManager.self) private var profileManager
    @Query private var articles: [Article]
    @Query private var allFeeds: [Feed]
    @Query private var bookmarks: [BookmarkItem]

    @State private var search = ""
    @State private var filter: StreamFilter = .all
    @State private var browserTarget: BrowserTarget?
    @State private var readerArticle: Article?
    @State private var showAddFeed = false
    @State private var selectedGroup: String?
    @State private var selectedFeedURLInGroup: String?
    @State private var manageGroupTarget: ManageGroupTarget?
    @State private var bookmarkDraft: BookmarkDraft?
    @State private var editingQuickBookmark: BookmarkItem?
    @State private var quickBookmarkToast: QuickBookmarkToastState?
    @State private var quickBookmarkSuggestedTags: [String] = []
    @State private var quickBookmarkToastTask: Task<Void, Never>?
    @State private var undoMarkReadKeys: [String] = []
    @State private var undoMarkReadTask: Task<Void, Never>?
    @State private var showReadingHeatmap = false
    @State private var hasAppliedLaunchGroup = false

    private struct QuickBookmarkToastState: Identifiable {
        let id = UUID()
        let message: String
        let bookmark: BookmarkItem?
    }

    init(
        scope: Scope,
        title: String,
        profileID: String = FeedProfile.defaultID,
        selectedArticle: Binding<Article?>? = nil,
        pushedArticle: Binding<Article?>? = nil,
        showEmptyStarterButton: Bool = false,
        enableGroupSwitcher: Bool = false,
        onOpenDrawer: (() -> Void)? = nil,
        onFeedDeleted: ((String) -> Void)? = nil
    ) {
        self.scope = scope
        self.title = title
        self.profileID = profileID
        self.selectedArticle = selectedArticle
        self.pushedArticle = pushedArticle
        self.showEmptyStarterButton = showEmptyStarterButton
        self.enableGroupSwitcher = enableGroupSwitcher
        self.onOpenDrawer = onOpenDrawer
        self.onFeedDeleted = onFeedDeleted
        let pid = profileID
        let sort = [SortDescriptor(\Article.sortDate, order: .reverse)]
        switch scope {
        case .all, .today, .folder, .unread:
            _articles = Query(filter: #Predicate<Article> { $0.profileID == pid }, sort: sort)
        case .starred:
            _articles = Query(filter: #Predicate<Article> { $0.profileID == pid && $0.isStarred }, sort: sort)
        case .feed(let url):
            _articles = Query(filter: #Predicate<Article> { $0.profileID == pid && $0.feedURL == url }, sort: sort)
        }
        _allFeeds = Query(filter: #Predicate<Feed> { $0.profileID == pid }, sort: \Feed.title)
        _bookmarks = Query(filter: #Predicate<BookmarkItem> { $0.profileID == pid }, sort: \BookmarkItem.createdAt, order: .reverse)
    }

    private var activeGroupFeedURLs: Set<String>? {
        if case .folder(let name) = scope {
            if let feedURL = selectedFeedURLInGroup {
                return [feedURL]
            }
            return Set(allFeeds.filter { FeedGrouping.folderName(for: $0) == name }.map(\.feedURL))
        }
        if enableGroupSwitcher, let group = selectedGroup {
            if let feedURL = selectedFeedURLInGroup {
                return [feedURL]
            }
            return Set(allFeeds.filter { FeedGrouping.folderName(for: $0) == group }.map(\.feedURL))
        }
        return nil
    }

    private var activeSingleFeed: Feed? {
        if case .feed(let url) = scope {
            return allFeeds.first(where: { $0.feedURL == url })
        }
        if let url = selectedFeedURLInGroup {
            return allFeeds.first(where: { $0.feedURL == url })
        }
        return nil
    }

    private func computeScopedArticles(startOfToday: Date) -> [Article] {
        switch scope {
        case .unread:
            let activeKey = selectedArticle?.wrappedValue?.uniqueKey
            return articles.filter { !$0.isRead || $0.uniqueKey == activeKey }
        case .today:
            return articles.filter { $0.sortDate >= startOfToday }
        case .folder(let name):
            let allowed = activeGroupFeedURLs ?? Set(allFeeds.filter { FeedGrouping.folderName(for: $0) == name }.map(\.feedURL))
            return articles.filter { allowed.contains($0.feedURL) }
        case .all:
            if let allowed = activeGroupFeedURLs {
                return articles.filter { allowed.contains($0.feedURL) }
            }
            return articles
        default:
            return articles
        }
    }

    private func computeVisibleArticles(from scoped: [Article], startOfToday: Date) -> [Article] {
        let activeKey = selectedArticle?.wrappedValue?.uniqueKey
        return scoped.filter { article in
            let matchesFilter: Bool
            switch filter {
            case .all: matchesFilter = true
            case .unread: matchesFilter = !article.isRead || article.uniqueKey == activeKey
            case .saved: matchesFilter = article.isStarred
            case .today: matchesFilter = article.sortDate >= startOfToday
            }
            guard matchesFilter else { return false }
            if search.isEmpty { return true }
            return article.title.localizedStandardContains(search)
                || (article.summary ?? "").localizedStandardContains(search)
        }
    }

    private var enablesCrossSourceDedup: Bool {
        switch scope {
        case .all, .unread, .today:
            return selectedFeedURLInGroup == nil
        case .folder:
            return selectedFeedURLInGroup == nil
        case .feed, .starred:
            return false
        }
    }

    private struct DeduplicatedStreamResult {
        let articles: [Article]
        let duplicatesByPrimaryID: [String: [Article]]
        let duplicateSourceTitlesByPrimaryID: [String: [String]]
        let mergedCommentsByPrimaryID: [String: String]
    }

    private func computeDeduplicatedStream(
        from visible: [Article],
        feedsByURL: [String: FeedDisplayMeta]
    ) -> DeduplicatedStreamResult {
        guard enablesCrossSourceDedup, visible.count > 1 else {
            return DeduplicatedStreamResult(
                articles: visible,
                duplicatesByPrimaryID: [:],
                duplicateSourceTitlesByPrimaryID: [:],
                mergedCommentsByPrimaryID: [:]
            )
        }

        let byID = Dictionary(visible.map { ($0.uniqueKey, $0) }, uniquingKeysWith: { first, _ in first })
        let candidates = visible.map { article in
            CrossSourceArticleCandidate(
                id: article.uniqueKey,
                canonicalURL: CanonicalURLCache.shared.key(for: article.link),
                feedURL: article.feedURL,
                feedTitle: feedsByURL[article.feedURL]?.title ?? "",
                sortDate: article.sortDate,
                isRead: article.isRead,
                isStarred: article.isStarred,
                contentLength: max(article.contentHTML?.utf8.count ?? 0, article.summary?.utf8.count ?? 0),
                commentsURL: article.commentsURL
            )
        }

        let entries = ArticleCrossSourceDeduplicator.deduplicate(candidates)
        var displayed: [Article] = []
        displayed.reserveCapacity(entries.count)
        var duplicatesByPrimaryID: [String: [Article]] = [:]
        var sourceTitlesByPrimaryID: [String: [String]] = [:]
        var commentsByPrimaryID: [String: String] = [:]

        for entry in entries {
            guard let primary = byID[entry.primaryID] else { continue }
            displayed.append(primary)
            if !entry.duplicateIDs.isEmpty {
                duplicatesByPrimaryID[entry.primaryID] = entry.duplicateIDs.compactMap { byID[$0] }
            }
            if !entry.duplicateSourceTitles.isEmpty {
                sourceTitlesByPrimaryID[entry.primaryID] = entry.duplicateSourceTitles
            }
            if let comments = entry.mergedCommentsURL, !comments.isEmpty {
                commentsByPrimaryID[entry.primaryID] = comments
            }
        }

        return DeduplicatedStreamResult(
            articles: displayed,
            duplicatesByPrimaryID: duplicatesByPrimaryID,
            duplicateSourceTitlesByPrimaryID: sourceTitlesByPrimaryID,
            mergedCommentsByPrimaryID: commentsByPrimaryID
        )
    }

    var body: some View {
        let startOfToday = Calendar.current.startOfDay(for: Date())
        let scoped = computeScopedArticles(startOfToday: startOfToday)
        let unreadCount = scoped.reduce(0) { $0 + ($1.isRead ? 0 : 1) }
        let visible = computeVisibleArticles(from: scoped, startOfToday: startOfToday)
        let feedsByURL: [String: FeedDisplayMeta] = Dictionary(
            allFeeds.map { feed in
                (feed.feedURL, FeedDisplayMeta(
                    title: feed.title,
                    folderName: feed.folderName,
                    siteURL: feed.siteURL,
                    iconURL: feed.iconURL
                ))
            },
            uniquingKeysWith: { first, _ in first }
        )
        let deduped = computeDeduplicatedStream(from: visible, feedsByURL: feedsByURL)
        let bookmarkedURLs = Set(
            bookmarks
                .filter { !$0.isSnippet }
                .map { item in
                    item.canonicalURL.isEmpty
                        ? CanonicalURLCache.shared.key(for: item.url)
                        : item.canonicalURL
                }
                .filter { !$0.isEmpty }
        )

        VStack(spacing: 0) {
            if enableGroupSwitcher && !allFeeds.isEmpty {
                FeedGroupBar(
                    feeds: allFeeds,
                    selectedGroup: $selectedGroup,
                    selectedFeedURL: $selectedFeedURLInGroup,
                    onManageGroup: { manageGroupTarget = $0 },
                    onMoveFeed: { feed, folder in
                        feed.folderName = folder
                        try? modelContext.save()
                    },
                    onDeleteFeed: { deleteFeed($0) }
                )
            } else if case .folder(let folderName) = scope {
                let folderFeeds = allFeeds.filter { FeedGrouping.folderName(for: $0) == folderName }
                if !folderFeeds.isEmpty {
                    GroupFeedsChipStrip(
                        groupName: folderName,
                        groupFeeds: folderFeeds,
                        allFolderNames: FeedGrouping.existingFolderNames(from: allFeeds),
                        selectedFeedURL: $selectedFeedURLInGroup,
                        onEditGroup: { manageGroupTarget = .editGroup(folderName) },
                        onMoveFeed: { feed, folder in
                            feed.folderName = folder
                            try? modelContext.save()
                        },
                        onDeleteFeed: { deleteFeed($0) }
                    )
                    .padding(.top, ChromaSpacing.xs)
                }
            }

            if !scoped.isEmpty {
                FilterPillBar(
                    selection: $filter,
                    unreadCount: unreadCount,
                    onMarkAllRead: markAllScopedAsRead
                )
            }

            SyncErrorBannerHost()

            ScrollView {
                if visible.isEmpty {
                    EmptyArticlesView(
                        searchIsEmpty: search.isEmpty,
                        showEmptyStarterButton: showEmptyStarterButton,
                        scopedIsEmpty: scoped.isEmpty,
                        isFeedScope: { if case .feed = scope { return true }; return false }(),
                        profileID: profileID,
                        onChoosePreset: { profileManager.isShowingOnboarding = true },
                        onShowAddFeed: { showAddFeed = true },
                        onAddStarterFeeds: {
                            Task {
                                await sync.addStarterFeeds(
                                    preferExtensionBrowser: settings.defaultOpenInExtensionBrowser,
                                    profileID: profileID,
                                    in: modelContext
                                )
                            }
                        },
                        onRefresh: { Task { await refresh() } }
                    )
                    .padding(.top, 48)
                } else {
                    LazyVStack(spacing: settings.streamLayout == .compact ? ChromaSpacing.xs : ChromaSpacing.s) {
                        ContinueReadingBannerHost(
                            scopeKey: activeProgressScopeKey,
                            visibleArticles: deduped.articles,
                            retention: settings.readingProgressRetention.timeInterval,
                            onResume: {
                                open(
                                    $0,
                                    foldedDuplicates: deduped.duplicatesByPrimaryID[$0.uniqueKey] ?? [],
                                    mergedCommentsURL: deduped.mergedCommentsByPrimaryID[$0.uniqueKey]
                                )
                            }
                        )

                        ForEach(deduped.articles, id: \.uniqueKey) { article in
                            let foldedDuplicates = deduped.duplicatesByPrimaryID[article.uniqueKey] ?? []
                            let mergedComments = deduped.mergedCommentsByPrimaryID[article.uniqueKey] ?? article.commentsURL
                            ArticleStreamRow(
                                article: article,
                                feedMeta: feedsByURL[article.feedURL],
                                layout: settings.streamLayout,
                                isSelected: selectedArticle?.wrappedValue?.uniqueKey == article.uniqueKey,
                                isBookmarked: isArticleBookmarked(article, in: bookmarkedURLs),
                                duplicateSources: deduped.duplicateSourceTitlesByPrimaryID[article.uniqueKey] ?? [],
                                hasComments: !(mergedComments?.isEmpty ?? true),
                                onOpen: {
                                    open(
                                        article,
                                        foldedDuplicates: foldedDuplicates,
                                        mergedCommentsURL: mergedComments
                                    )
                                },
                                onToggleRead: {
                                    toggleReadState(for: article, foldedDuplicates: foldedDuplicates)
                                },
                                onToggleBookmark: { quickToggleBookmark(for: article) }
                            )
                            .contextMenu {
                                articleActions(
                                    article,
                                    foldedDuplicates: foldedDuplicates,
                                    mergedCommentsURL: mergedComments
                                )
                            }
                        }
                    }
                    .padding(.horizontal, ChromaSpacing.m)
                    .padding(.vertical, ChromaSpacing.xs)
                }
            }
        }
        .chromaCanvasBackground()
        .navigationTitle(navigationTitleText)
        .chromaInlineTitle()
        .searchable(text: $search, prompt: "Search articles")
        .refreshable { await refresh() }
        .toolbar {
            if let onOpenDrawer {
                if #available(iOS 26.0, macOS 26.0, *) {
                    ToolbarItem(placement: .chromaLeading) {
                        Button {
                            onOpenDrawer()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "line.3.horizontal")
                                    .font(.subheadline.weight(.semibold))
                                ProfileAvatarView(profile: profileManager.activeProfile, size: 22)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .chromaPillSurface(theme: theme, isSelected: false)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Open Subscriptions Sidebar")
                    }
                    .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .chromaLeading) {
                        Button {
                            onOpenDrawer()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "line.3.horizontal")
                                    .font(.subheadline.weight(.semibold))
                                ProfileAvatarView(profile: profileManager.activeProfile, size: 22)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .chromaPillSurface(theme: theme, isSelected: false)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Open Subscriptions Sidebar")
                    }
                }
            } else if enableGroupSwitcher {
                if #available(iOS 26.0, macOS 26.0, *) {
                    ToolbarItem(placement: .chromaLeading) {
                        ProfileSwitcherButton()
                    }
                    .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .chromaLeading) {
                        ProfileSwitcherButton()
                    }
                }
            }
            ToolbarItemGroup(placement: .chromaTrailing) {
                ReadingHeatmapToolbarButton {
                    showReadingHeatmap = true
                }
                AddFeedToolbarButton()
                AppearanceMenuButton()
                Menu {
                    Button { showAddFeed = true } label: {
                        Label("Subscribe to Feed…", systemImage: "plus.circle")
                    }
                    if enableGroupSwitcher {
                        Button { manageGroupTarget = .createNew } label: {
                            Label("New Feed Group…", systemImage: "folder.badge.plus")
                        }
                        if let selectedGroup {
                            Button { manageGroupTarget = .editGroup(selectedGroup) } label: {
                                Label("Edit Group \"\(selectedGroup)\"…", systemImage: "slider.horizontal.3")
                            }
                        }
                    } else if case .folder(let folderName) = scope {
                        Button { manageGroupTarget = .editGroup(folderName) } label: {
                            Label("Edit Group \"\(folderName)\"…", systemImage: "slider.horizontal.3")
                        }
                    }
                    Divider()
                    Button {
                        markAllScopedAsRead()
                    } label: {
                        Label("Mark All as Read", systemImage: "checkmark.circle")
                    }
                    Button { Task { await refresh() } } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    if let activeFeed = activeSingleFeed {
                        Divider()
                        Menu("Move Feed to Group") {
                            ForEach(FeedGrouping.existingFolderNames(from: allFeeds), id: \.self) { folder in
                                Button {
                                    activeFeed.folderName = folder
                                    try? modelContext.save()
                                } label: {
                                    if activeFeed.folderName?.nilIfEmpty == folder {
                                        Label(folder, systemImage: "checkmark")
                                    } else {
                                        Text(folder)
                                    }
                                }
                            }
                            Divider()
                            Button("Remove from Group") {
                                activeFeed.folderName = nil
                                try? modelContext.save()
                            }
                        }
                        Button(role: .destructive) {
                            deleteFeed(activeFeed)
                        } label: {
                            Label("Delete \"\(activeFeed.title)\"", systemImage: "trash")
                        }
                    }
                } label: {
                    Label("Stream Options", systemImage: "ellipsis.circle")
                        .labelStyle(.iconOnly)
                }
            }
        }
        .sheet(isPresented: $showAddFeed) { AddFeedSheet() }
        .sheet(isPresented: $showReadingHeatmap) { ReadingHeatmapSheet() }
        .sheet(item: $manageGroupTarget) { ManageGroupSheet(target: $0) }
        .sheet(item: $bookmarkDraft) { AddBookmarkSheet(draft: $0) }
        .sheet(item: $editingQuickBookmark) { AddBookmarkSheet(existingBookmark: $0) }
        .chromaBrowserPresentation(item: $browserTarget) { ExtensionBrowserView(target: $0) }
        .navigationDestination(item: pushedArticle ?? $readerArticle) { NativeArticleReaderView(article: $0) }
        .overlay(alignment: .bottom) {
            if let toast = quickBookmarkToast {
                Group {
                    if let bookmark = toast.bookmark {
                        QuickBookmarkTagBar(
                            bookmark: bookmark,
                            headline: toast.message,
                            suggestedTags: quickBookmarkSuggestedTags,
                            showRemoveButton: false,
                            onToggleTag: { tag in
                                QuickBookmarkHelper.toggleTag(tag, on: bookmark, in: modelContext)
                                scheduleQuickBookmarkToastDismiss(for: toast.id, delay: .seconds(6))
                            },
                            onEditMore: {
                                dismissQuickBookmarkToast()
                                editingQuickBookmark = bookmark
                            },
                            onDismiss: {
                                dismissQuickBookmarkToast()
                            }
                        )
                    } else {
                        quickBookmarkToastView(toast)
                    }
                }
                .frame(maxWidth: 520)
                .padding(.horizontal, ChromaSpacing.m)
                .padding(.bottom, ChromaSpacing.m)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if !undoMarkReadKeys.isEmpty {
                HStack(spacing: ChromaSpacing.s) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(ChromaPalette.emerald)
                    Text("Marked \(undoMarkReadKeys.count) as read")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                    Spacer(minLength: 8)
                    Button("Undo") {
                        undoLastMarkAllRead()
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(accent.color)
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.black.opacity(0.88), in: Capsule())
                .frame(maxWidth: 420)
                .padding(.horizontal, ChromaSpacing.m)
                .padding(.bottom, ChromaSpacing.m)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onAppear {
            guard !hasAppliedLaunchGroup else { return }
            hasAppliedLaunchGroup = true
            if enableGroupSwitcher, let launchGroup = AppSettings.launchValue("--sim-group") {
                selectedGroup = launchGroup
            }
            if CommandLine.arguments.contains("--sim-open-add-feed") {
                showAddFeed = true
            }
            if CommandLine.arguments.contains("--sim-open-heatmap") {
                showReadingHeatmap = true
            }
            if CommandLine.arguments.contains("--sim-seed-progress") {
                seedSimulatorResumeProgressIfPossible()
            }
            if let readerQuery = AppSettings.launchValue("--sim-open-reader"),
               let match = articles.first(where: {
                   $0.title.localizedCaseInsensitiveContains(readerQuery)
                   || ($0.feed?.title.localizedCaseInsensitiveContains(readerQuery) ?? false)
               }) {
                if let pushedArticle {
                    pushedArticle.wrappedValue = match
                } else {
                    readerArticle = match
                }
            }
        }
    }

    private var navigationTitleText: String {
        if enableGroupSwitcher, let group = selectedGroup {
            return group
        }
        return title
    }

    private func deleteFeed(_ feed: Feed) {
        let deletedURL = feed.feedURL
        withAnimation(.snappy(duration: 0.2)) {
            if selectedFeedURLInGroup == deletedURL {
                selectedFeedURLInGroup = nil
            }
            if selectedArticle?.wrappedValue?.feedURL == deletedURL {
                selectedArticle?.wrappedValue = nil
            }
            modelContext.delete(feed)
            try? modelContext.save()
        }
        onFeedDeleted?(deletedURL)
        if case .feed = scope, onOpenDrawer == nil {
            dismiss()
        }
    }

    @ViewBuilder
    private func articleActions(
        _ article: Article,
        foldedDuplicates: [Article] = [],
        mergedCommentsURL: String? = nil
    ) -> some View {
        Button {
            toggleReadState(for: article, foldedDuplicates: foldedDuplicates)
        } label: {
            Label(article.isRead ? "Mark as Unread" : "Mark as Read",
                  systemImage: article.isRead ? "circle" : "checkmark.circle")
        }
        Button {
            let articleURL = QuickBookmarkHelper.normalizedURLString(for: article)
            if let existing = QuickBookmarkHelper.findPageBookmark(for: articleURL, profileID: profileID, in: modelContext) {
                editingQuickBookmark = existing
            } else {
                bookmarkDraft = BookmarkDraft(
                    url: articleURL,
                    title: article.title,
                    sourceName: article.feed?.title,
                    imageURL: article.imageURL,
                    cachedContentHTML: article.contentHTML ?? article.summary,
                    isSnippetMode: false,
                    linkedArticle: article
                )
            }
        } label: {
            Label("Bookmark with Tags…", systemImage: "bookmark.badge.plus")
        }
        Button {
            quickToggleBookmark(for: article)
        } label: {
            Label(article.isStarred ? "Remove Bookmark" : "Save for Later",
                  systemImage: article.isStarred ? "bookmark.slash" : "bookmark")
        }
        if let rawComments = mergedCommentsURL,
           let commentsURL = URL(string: rawComments),
           commentsURL != article.resolvedURL {
            Button {
                browserTarget = BrowserTarget(url: commentsURL, title: "Discussion · \(article.title)", article: article)
            } label: {
                Label("Open Discussion", systemImage: "bubble.left.and.bubble.right")
            }
        }
        if let url = article.resolvedURL {
            Button {
                browserTarget = BrowserTarget(url: url, title: article.title, article: article)
            } label: {
                Label("Open in Extension Browser", systemImage: "puzzlepiece.extension")
            }
        }
    }

    private func toggleReadState(for article: Article, foldedDuplicates: [Article] = []) {
        article.isRead.toggle()
        if article.isRead {
            for duplicate in foldedDuplicates {
                duplicate.isRead = true
            }
            ReadingActivityStore.shared.recordRead(itemKey: article.uniqueKey, title: article.title)
        } else {
            ReadingActivityStore.shared.removeRead(itemKey: article.uniqueKey)
        }
    }

    private func open(
        _ article: Article,
        foldedDuplicates: [Article] = [],
        mergedCommentsURL: String? = nil
    ) {
        if article.commentsURL == nil, let mergedCommentsURL, !mergedCommentsURL.isEmpty {
            article.commentsURL = mergedCommentsURL
        }
        article.isRead = true
        for duplicate in foldedDuplicates {
            duplicate.isRead = true
        }
        ReadingActivityStore.shared.recordRead(itemKey: article.uniqueKey, title: article.title)

        let retention = settings.readingProgressRetention.timeInterval
        if retention > 0 {
            ReadingProgressStore.shared.saveFeed(
                scopeKey: activeProgressScopeKey,
                articleKey: article.uniqueKey,
                articleTitle: article.title,
                feedTitle: article.feed?.title,
                retention: retention
            )
            let feedScopeKey = "feed:\(article.feedURL)"
            if feedScopeKey != activeProgressScopeKey {
                ReadingProgressStore.shared.saveFeed(
                    scopeKey: feedScopeKey,
                    articleKey: article.uniqueKey,
                    articleTitle: article.title,
                    feedTitle: article.feed?.title,
                    retention: retention
                )
            }
        }

        if let selectedArticle {
            selectedArticle.wrappedValue = article
            return
        }
        if let pushedArticle {
            pushedArticle.wrappedValue = article
            return
        }
        readerArticle = article
    }

    private var activeProgressScopeKey: String {
        if let singleFeed = activeSingleFeed {
            return "feed:\(singleFeed.feedURL)"
        }
        if case .folder(let folderName) = scope {
            return "folder:\(folderName)"
        }
        if enableGroupSwitcher, let group = selectedGroup {
            return "folder:\(group)"
        }
        switch scope {
        case .all: return "scope:all"
        case .unread: return "scope:unread"
        case .starred: return "scope:starred"
        case .today: return "scope:today"
        case .folder(let name): return "folder:\(name)"
        case .feed(let url): return "feed:\(url)"
        }
    }

    private func isArticleBookmarked(_ article: Article, in bookmarkedURLs: Set<String>) -> Bool {
        if article.isStarred { return true }
        guard !bookmarkedURLs.isEmpty else { return false }
        let key = CanonicalURLCache.shared.key(for: article.link)
        return !key.isEmpty && bookmarkedURLs.contains(key)
    }

    private func quickToggleBookmark(for article: Article) {
        let result = QuickBookmarkHelper.toggleQuickBookmark(for: article, in: modelContext)
        let toast = QuickBookmarkToastState(
            message: result.isBookmarked ? "Saved to Bookmarks" : "Removed Bookmark",
            bookmark: result.bookmark
        )
        if result.bookmark != nil {
            quickBookmarkSuggestedTags = QuickBookmarkHelper.suggestedTags(profileID: profileID, in: modelContext)
        }
        withAnimation(.snappy(duration: 0.22)) {
            quickBookmarkToast = toast
        }
        scheduleQuickBookmarkToastDismiss(for: toast.id, delay: result.bookmark != nil ? .seconds(6) : .seconds(2.0))
    }

    private func scheduleQuickBookmarkToastDismiss(for toastID: UUID, delay: Duration) {
        quickBookmarkToastTask?.cancel()
        quickBookmarkToastTask = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            if quickBookmarkToast?.id == toastID {
                withAnimation(.snappy(duration: 0.22)) {
                    quickBookmarkToast = nil
                }
            }
        }
    }

    private func dismissQuickBookmarkToast() {
        quickBookmarkToastTask?.cancel()
        quickBookmarkToastTask = nil
        withAnimation(.snappy(duration: 0.22)) {
            quickBookmarkToast = nil
        }
    }

    private func quickBookmarkToastView(_ toast: QuickBookmarkToastState) -> some View {
        HStack(spacing: ChromaSpacing.s) {
            Image(systemName: toast.bookmark != nil ? "bookmark.fill" : "bookmark.slash")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(toast.bookmark != nil ? ChromaPalette.starAmber : .secondary)
            Text(toast.message)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
            if let bookmark = toast.bookmark {
                Spacer(minLength: 4)
                Button("Add Tags") {
                    quickBookmarkToast = nil
                    editingQuickBookmark = bookmark
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(accent.color, in: Capsule())
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.pill)
        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
    }

    private func seedSimulatorResumeProgressIfPossible() {
        let startOfToday = Calendar.current.startOfDay(for: Date())
        let scoped = computeScopedArticles(startOfToday: startOfToday)
        guard let candidate = scoped.first else { return }
        ReadingProgressStore.shared.seedDemoProgress(
            articleKey: candidate.uniqueKey,
            articleTitle: candidate.title,
            feedTitle: candidate.feed?.title,
            scopeKey: activeProgressScopeKey
        )
    }

    private func markAllScopedAsRead() {
        let startOfToday = Calendar.current.startOfDay(for: Date())
        let unread = computeScopedArticles(startOfToday: startOfToday).filter { !$0.isRead }
        guard !unread.isEmpty else { return }

        let keys = unread.map(\.uniqueKey)
        for article in unread {
            article.isRead = true
        }
        try? modelContext.save()

        undoMarkReadTask?.cancel()
        withAnimation(.snappy(duration: 0.22)) {
            undoMarkReadKeys = keys
        }
        undoMarkReadTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withAnimation(.snappy(duration: 0.2)) {
                undoMarkReadKeys = []
            }
        }
    }

    private func undoLastMarkAllRead() {
        undoMarkReadTask?.cancel()
        undoMarkReadTask = nil
        let targetKeys = Set(undoMarkReadKeys)
        if !targetKeys.isEmpty {
            for article in articles where targetKeys.contains(article.uniqueKey) {
                article.isRead = false
            }
            try? modelContext.save()
        }
        withAnimation(.snappy(duration: 0.2)) {
            undoMarkReadKeys = []
        }
    }

    private func refresh() async {
        let pid = profileID
        if case .feed(let url) = scope {
            var d = FetchDescriptor<Feed>(predicate: #Predicate { $0.profileID == pid && $0.feedURL == url })
            d.fetchLimit = 1
            if let feed = try? modelContext.fetch(d).first { try? await sync.refresh(feed: feed, in: modelContext) }
        } else {
            let feeds = (try? modelContext.fetch(FetchDescriptor<Feed>(predicate: #Predicate { $0.profileID == pid }))) ?? []
            await sync.refreshAll(feeds: feeds, isUserInitiated: true, in: modelContext)
        }
    }
}

#if os(iOS)
@available(iOS 27.1, *)
private struct AdaptiveHeatmapToolbarButton: View {
    let checkedInToday: Bool
    let todayCount: Int
    let color: Color
    let action: () -> Void

    @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge

    var body: some View {
        Button(action: action) {
            if toolbarVerticalEdge != nil {
                Label("Reading Check-In", systemImage: checkedInToday ? "checkmark.square.fill" : "square.grid.2x2")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(checkedInToday ? color : .secondary)
            } else {
                HStack(spacing: 4) {
                    Image(systemName: checkedInToday ? "checkmark.square.fill" : "square.grid.2x2")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(checkedInToday ? color : .secondary)
                    if todayCount > 0 {
                        Text("\(todayCount)")
                            .font(.caption2.bold())
                            .foregroundStyle(color)
                    }
                }
                .padding(.horizontal, todayCount > 0 ? 7 : 4)
                .padding(.vertical, 3)
                .background(
                    todayCount > 0 ? color.opacity(0.14) : Color.clear,
                    in: Capsule()
                )
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Reading Check-In Heatmap")
    }
}
#endif

/// Single concrete row wrapper so `LazyVStack` sees a constant views-per-element count.
private struct ArticleStreamRow: View {
    let article: Article
    let feedMeta: FeedDisplayMeta?
    let layout: StreamLayoutMode
    let isSelected: Bool
    let isBookmarked: Bool
    var duplicateSources: [String] = []
    var hasComments: Bool = false
    let onOpen: () -> Void
    let onToggleRead: () -> Void
    let onToggleBookmark: () -> Void

    var body: some View {
        switch layout {
        case .cards:
            HeroCardArticleView(
                article: article,
                feedMeta: feedMeta,
                isSelected: isSelected,
                isBookmarked: isBookmarked,
                duplicateSources: duplicateSources,
                hasComments: hasComments,
                onOpen: onOpen,
                onToggleRead: onToggleRead,
                onToggleStar: onToggleBookmark
            )
        case .magazine:
            MagazineArticleRow(
                article: article,
                feedMeta: feedMeta,
                isSelected: isSelected,
                isBookmarked: isBookmarked,
                duplicateSources: duplicateSources,
                hasComments: hasComments,
                onQuickBookmark: onToggleBookmark
            )
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            .accessibilityAddTraits(.isButton)
        case .compact:
            CompactArticleRow(
                article: article,
                feedMeta: feedMeta,
                isSelected: isSelected,
                isBookmarked: isBookmarked,
                duplicateSources: duplicateSources,
                hasComments: hasComments,
                onQuickBookmark: onToggleBookmark
            )
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            .accessibilityAddTraits(.isButton)
        }
    }
}

private struct SyncErrorBannerHost: View {
    @Environment(FeedSyncService.self) private var sync

    var body: some View {
        if let err = sync.lastError {
            HStack(spacing: ChromaSpacing.xs) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(ChromaPalette.coral)
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Spacer(minLength: 0)
                Button {
                    sync.lastError = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss Error")
            }
            .padding(.horizontal, ChromaSpacing.m)
            .padding(.vertical, ChromaSpacing.xs)
            .background(ChromaPalette.coral.opacity(0.12))
        }
    }
}

private struct ContinueReadingBannerHost: View {
    let scopeKey: String
    let visibleArticles: [Article]
    let retention: TimeInterval
    let onResume: (Article) -> Void

    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaAccent) private var accent

    var body: some View {
        let _ = ReadingProgressStore.shared.revision
        if retention > 0,
           let feedProgress = ReadingProgressStore.shared.feedProgress(for: scopeKey, retention: retention),
           let matchedArticle = visibleArticles.first(where: { $0.uniqueKey == feedProgress.lastArticleKey }) {
            let articleProgress = ReadingProgressStore.shared.articleProgress(
                for: "article-\(matchedArticle.uniqueKey)",
                retention: retention
            )
            let percentText: String? = {
                guard let articleProgress, articleProgress.scrollRatio >= 0.03 else { return nil }
                let pct = max(1, min(99, Int(round(articleProgress.scrollRatio * 100))))
                return "\(pct)% read"
            }()

            HStack(spacing: ChromaSpacing.s) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(accent.color)
                    .frame(width: 30, height: 30)
                    .background(accent.color.opacity(0.14), in: Circle())

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text("Continue Reading")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(accent.color)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        if let percentText {
                            Text("· \(percentText)")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else {
                            Text("· \(CompactDateFormatter.relativeString(from: feedProgress.updatedAt))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Text(matchedArticle.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Button("Resume") {
                    onResume(matchedArticle)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(accent.color, in: Capsule())
                .buttonStyle(.plain)

                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        ReadingProgressStore.shared.clearFeed(scopeKey: scopeKey)
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss Continue Reading")
            }
            .padding(.horizontal, ChromaSpacing.s)
            .padding(.vertical, ChromaSpacing.s)
            .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l)
            .overlay(
                RoundedRectangle(cornerRadius: ChromaRadius.l)
                    .strokeBorder(accent.color.opacity(0.28), lineWidth: 1)
            )
        }
    }
}

private struct ReadingHeatmapToolbarButton: View {
    let action: () -> Void

    var body: some View {
        let activity = ReadingActivityStore.shared.summary(weeks: 1)
        let green = ReadingHeatmapPalette.vibrantGreen
        #if os(iOS)
        if #available(iOS 27.1, *) {
            AdaptiveHeatmapToolbarButton(
                checkedInToday: activity.checkedInToday,
                todayCount: activity.todayCount,
                color: green,
                action: action
            )
        } else {
            fallbackButton(activity: activity, green: green)
        }
        #else
        fallbackButton(activity: activity, green: green)
        #endif
    }

    private func fallbackButton(activity: ReadingHeatmapSummary, green: Color) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: activity.checkedInToday ? "checkmark.square.fill" : "square.grid.2x2")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(activity.checkedInToday ? green : .secondary)
                if activity.todayCount > 0 {
                    Text("\(activity.todayCount)")
                        .font(.caption2.bold())
                        .foregroundStyle(green)
                }
            }
            .padding(.horizontal, activity.todayCount > 0 ? 7 : 4)
            .padding(.vertical, 3)
            .background(
                activity.todayCount > 0 ? green.opacity(0.14) : Color.clear,
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Reading Check-In Heatmap")
    }
}

private struct EmptyArticlesView: View {
    let searchIsEmpty: Bool
    let showEmptyStarterButton: Bool
    let scopedIsEmpty: Bool
    let isFeedScope: Bool
    let profileID: String
    let onChoosePreset: () -> Void
    let onShowAddFeed: () -> Void
    let onAddStarterFeeds: () -> Void
    let onRefresh: () -> Void

    @Environment(FeedSyncService.self) private var sync
    @Environment(ProfileManager.self) private var profileManager

    var body: some View {
        if sync.isRefreshing {
            ContentUnavailableView {
                VStack(spacing: ChromaSpacing.s) {
                    ProgressView()
                    Text("Loading articles…")
                }
            } description: {
                Text("Fetching your subscribed feeds.")
            }
        } else if !searchIsEmpty {
            ContentUnavailableView.search
        } else if showEmptyStarterButton && scopedIsEmpty {
            let activeProfile = profileManager.activeProfile
            ContentUnavailableView {
                VStack(spacing: ChromaSpacing.xs) {
                    if profileManager.avatarImage(for: activeProfile) != nil {
                        ProfileAvatarView(profile: activeProfile, size: 60)
                    } else {
                        Image(systemName: activeProfile.isDefault ? "newspaper" : activeProfile.icon)
                            .font(.system(size: 42, weight: .semibold))
                            .foregroundStyle(activeProfile.accentStyle.color)
                    }
                    Text("\(activeProfile.name) is Empty")
                }
            } description: {
                Text(activeProfile.isDefault
                     ? "Load starter feeds—including tech blogs and foreign-language sites—to start reading with Chrome extensions."
                     : "This profile has completely separate feeds and groups. Subscribe to feeds to start building it.")
            } actions: {
                VStack(spacing: ChromaSpacing.xs) {
                    Button("Choose Preset Profile…", action: onChoosePreset)
                        .buttonStyle(.borderedProminent)
                    Button("Subscribe to URL…", action: onShowAddFeed)
                        .buttonStyle(.bordered)
                    Button("Add Starter Feeds", action: onAddStarterFeeds)
                        .buttonStyle(.bordered)
                }
            }
        } else if isFeedScope {
            ContentUnavailableView {
                Label("No Articles Yet", systemImage: "tray")
            } description: {
                Text("This feed doesn't have any loaded articles yet.")
            } actions: {
                Button("Refresh Feed", action: onRefresh)
                    .buttonStyle(.borderedProminent)
            }
        } else {
            ContentUnavailableView("No Matching Articles", systemImage: "tray", description: Text("Try switching filters or pulling down to refresh."))
        }
    }
}

#Preview {
    NavigationStack {
        ArticleListView(scope: .all, title: "Stream")
    }
    .chromaPreviewEnvironment()
}
