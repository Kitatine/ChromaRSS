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
    var selectedArticle: Binding<Article?>? = nil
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
    @Query(sort: \Feed.title) private var allFeeds: [Feed]
    @Query(sort: \BookmarkItem.createdAt, order: .reverse) private var bookmarks: [BookmarkItem]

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
    @State private var showReadingHeatmap = false
    @State private var hasAppliedLaunchGroup = false

    private struct QuickBookmarkToastState: Identifiable {
        let id = UUID()
        let message: String
        let bookmark: BookmarkItem?
    }

    private struct FeedResumeTarget {
        let feedProgress: FeedReadingProgress
        let article: Article
        let articleProgress: ArticleReadingProgress?
    }

    init(
        scope: Scope,
        title: String,
        selectedArticle: Binding<Article?>? = nil,
        showEmptyStarterButton: Bool = false,
        enableGroupSwitcher: Bool = false,
        onOpenDrawer: (() -> Void)? = nil,
        onFeedDeleted: ((String) -> Void)? = nil
    ) {
        self.scope = scope
        self.title = title
        self.selectedArticle = selectedArticle
        self.showEmptyStarterButton = showEmptyStarterButton
        self.enableGroupSwitcher = enableGroupSwitcher
        self.onOpenDrawer = onOpenDrawer
        self.onFeedDeleted = onFeedDeleted
        let sort = [SortDescriptor(\Article.sortDate, order: .reverse)]
        switch scope {
        case .all, .today, .folder, .unread:
            _articles = Query(sort: sort)
        case .starred:
            _articles = Query(filter: #Predicate<Article> { $0.isStarred }, sort: sort)
        case .feed(let url):
            _articles = Query(filter: #Predicate<Article> { $0.feedURL == url }, sort: sort)
        }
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

    var body: some View {
        let _ = ReadingProgressStore.shared.revision
        let startOfToday = Calendar.current.startOfDay(for: Date())
        let scoped = computeScopedArticles(startOfToday: startOfToday)
        let unreadCount = scoped.reduce(0) { $0 + ($1.isRead ? 0 : 1) }
        let visible = computeVisibleArticles(from: scoped, startOfToday: startOfToday)
        let bookmarkedURLs = Set(
            bookmarks
                .filter { !$0.isSnippet }
                .map { $0.url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        )
        let resumeTarget = resolveFeedResumeTarget(visibleArticles: visible)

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
                FilterPillBar(selection: $filter, unreadCount: unreadCount)
            }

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

            ScrollView {
                if visible.isEmpty {
                    emptyView(scopedIsEmpty: scoped.isEmpty)
                        .padding(.top, 48)
                } else {
                    LazyVStack(spacing: settings.streamLayout == .compact ? ChromaSpacing.xs : ChromaSpacing.s) {
                        if let resumeTarget {
                            continueReadingBanner(resumeTarget)
                        }

                        ForEach(visible) { article in
                            let isBookmarked = isArticleBookmarked(article, in: bookmarkedURLs)
                            Group {
                                if settings.streamLayout == .cards {
                                    HeroCardArticleView(
                                        article: article,
                                        isSelected: selectedArticle?.wrappedValue?.uniqueKey == article.uniqueKey,
                                        isBookmarked: isBookmarked,
                                        onOpen: { open(article) },
                                        onToggleRead: { toggleReadState(for: article) },
                                        onToggleStar: { quickToggleBookmark(for: article) }
                                    )
                                } else {
                                    rowView(for: article, isBookmarked: isBookmarked)
                                        .contentShape(Rectangle())
                                        .onTapGesture { open(article) }
                                        .accessibilityAddTraits(.isButton)
                                }
                            }
                            .contextMenu { articleActions(article) }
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
            } else if enableGroupSwitcher {
                ToolbarItem(placement: .chromaLeading) {
                    ProfileSwitcherButton()
                }
            }
            ToolbarItemGroup(placement: .chromaTrailing) {
                heatmapToolbarButton
                Button("Add Feed", systemImage: "plus") { showAddFeed = true }
                    .labelStyle(.iconOnly)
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
                        let startOfToday = Calendar.current.startOfDay(for: Date())
                        for article in computeScopedArticles(startOfToday: startOfToday) { article.isRead = true }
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
        .navigationDestination(item: $readerArticle) { NativeArticleReaderView(article: $0) }
        .overlay(alignment: .bottom) {
            if let toast = quickBookmarkToast {
                quickBookmarkToastView(toast)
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
                readerArticle = match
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
    private func rowView(for article: Article, isBookmarked: Bool) -> some View {
        let isSelected = selectedArticle?.wrappedValue?.uniqueKey == article.uniqueKey
        switch settings.streamLayout {
        case .magazine:
            MagazineArticleRow(
                article: article,
                isSelected: isSelected,
                isBookmarked: isBookmarked,
                onQuickBookmark: { quickToggleBookmark(for: article) }
            )
        case .cards:
            HeroCardArticleView(
                article: article,
                isSelected: isSelected,
                isBookmarked: isBookmarked,
                onToggleRead: { toggleReadState(for: article) },
                onToggleStar: { quickToggleBookmark(for: article) }
            )
        case .compact:
            CompactArticleRow(
                article: article,
                isSelected: isSelected,
                isBookmarked: isBookmarked,
                onQuickBookmark: { quickToggleBookmark(for: article) }
            )
        }
    }

    @ViewBuilder
    private func articleActions(_ article: Article) -> some View {
        Button {
            toggleReadState(for: article)
        } label: {
            Label(article.isRead ? "Mark as Unread" : "Mark as Read",
                  systemImage: article.isRead ? "circle" : "checkmark.circle")
        }
        Button {
            bookmarkDraft = BookmarkDraft(
                url: article.resolvedURL?.absoluteString ?? article.link,
                title: article.title,
                sourceName: article.feed?.title,
                imageURL: article.imageURL,
                cachedContentHTML: article.contentHTML ?? article.summary,
                isSnippetMode: false,
                linkedArticle: article
            )
        } label: {
            Label("Bookmark with Tags…", systemImage: "bookmark.badge.plus")
        }
        Button {
            article.isStarred.toggle()
        } label: {
            Label(article.isStarred ? "Remove Bookmark" : "Save for Later",
                  systemImage: article.isStarred ? "bookmark.slash" : "bookmark")
        }
        if let url = article.resolvedURL {
            Button {
                browserTarget = BrowserTarget(url: url, title: article.title, article: article)
            } label: {
                Label("Open in Extension Browser", systemImage: "puzzlepiece.extension")
            }
        }
    }

    @ViewBuilder
    private func emptyView(scopedIsEmpty: Bool) -> some View {
        if sync.isRefreshing {
            ContentUnavailableView {
                VStack(spacing: ChromaSpacing.s) {
                    ProgressView()
                    Text("Loading articles…")
                }
            } description: {
                Text("Fetching your subscribed feeds.")
            }
        } else if !search.isEmpty {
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
                    Button("Subscribe to URL…") {
                        showAddFeed = true
                    }
                    .buttonStyle(.borderedProminent)

                    Button("Add Starter Feeds") {
                        Task { await sync.addStarterFeeds(preferExtensionBrowser: settings.defaultOpenInExtensionBrowser, in: modelContext) }
                    }
                    .buttonStyle(.bordered)
                }
            }
        } else if case .feed = scope {
            ContentUnavailableView {
                Label("No Articles Yet", systemImage: "tray")
            } description: {
                Text("This feed doesn't have any loaded articles yet.")
            } actions: {
                Button("Refresh Feed") {
                    Task { await refresh() }
                }
                .buttonStyle(.borderedProminent)
            }
        } else {
            ContentUnavailableView("No Matching Articles", systemImage: "tray", description: Text("Try switching filters or pulling down to refresh."))
        }
    }

    private var heatmapToolbarButton: some View {
        let activity = ReadingActivityStore.shared.summary(weeks: 1)
        let green = ReadingHeatmapPalette.vibrantGreen
        return Button {
            showReadingHeatmap = true
        } label: {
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

    private func toggleReadState(for article: Article) {
        article.isRead.toggle()
        if article.isRead {
            ReadingActivityStore.shared.recordRead(itemKey: article.uniqueKey, title: article.title)
        } else {
            ReadingActivityStore.shared.removeRead(itemKey: article.uniqueKey)
        }
    }

    private func open(_ article: Article) {
        article.isRead = true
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

    private func resolveFeedResumeTarget(visibleArticles: [Article]) -> FeedResumeTarget? {
        let retention = settings.readingProgressRetention.timeInterval
        guard retention > 0,
              let feedProgress = ReadingProgressStore.shared.feedProgress(
                  for: activeProgressScopeKey,
                  retention: retention
              ),
              let matchedArticle = visibleArticles.first(where: { $0.uniqueKey == feedProgress.lastArticleKey }) else {
            return nil
        }
        let articleProgress = ReadingProgressStore.shared.articleProgress(
            for: "article-\(matchedArticle.uniqueKey)",
            retention: retention
        )
        return FeedResumeTarget(
            feedProgress: feedProgress,
            article: matchedArticle,
            articleProgress: articleProgress
        )
    }

    private func continueReadingBanner(_ target: FeedResumeTarget) -> some View {
        let percentText: String? = {
            guard let articleProgress = target.articleProgress,
                  articleProgress.scrollRatio >= 0.03 else {
                return nil
            }
            let pct = max(1, min(99, Int(round(articleProgress.scrollRatio * 100))))
            return "\(pct)% read"
        }()

        return HStack(spacing: ChromaSpacing.s) {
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
                        Text("· \(target.feedProgress.updatedAt, style: .relative)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Text(target.article.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button("Resume") {
                open(target.article)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(accent.color, in: Capsule())
            .buttonStyle(.plain)

            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    ReadingProgressStore.shared.clearFeed(scopeKey: activeProgressScopeKey)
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

    private func isArticleBookmarked(_ article: Article, in bookmarkedURLs: Set<String>) -> Bool {
        if article.isStarred { return true }
        let normalized = QuickBookmarkHelper.normalizedURLString(for: article).lowercased()
        return !normalized.isEmpty && bookmarkedURLs.contains(normalized)
    }

    private func quickToggleBookmark(for article: Article) {
        let result = QuickBookmarkHelper.toggleQuickBookmark(for: article, in: modelContext)
        let toast = QuickBookmarkToastState(
            message: result.isBookmarked ? "Saved to Bookmarks" : "Removed Bookmark",
            bookmark: result.bookmark
        )
        withAnimation(.snappy(duration: 0.2)) {
            quickBookmarkToast = toast
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.4))
            if quickBookmarkToast?.id == toast.id {
                withAnimation(.snappy(duration: 0.2)) {
                    quickBookmarkToast = nil
                }
            }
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

    private func refresh() async {
        if case .feed(let url) = scope {
            var d = FetchDescriptor<Feed>(predicate: #Predicate { $0.feedURL == url })
            d.fetchLimit = 1
            if let feed = try? modelContext.fetch(d).first { try? await sync.refresh(feed: feed, in: modelContext) }
        } else {
            let feeds = (try? modelContext.fetch(FetchDescriptor<Feed>())) ?? []
            await sync.refreshAll(feeds: feeds, in: modelContext)
        }
    }
}

#Preview {
    NavigationStack {
        ArticleListView(scope: .all, title: "Stream")
    }
    .chromaPreviewEnvironment()
}
