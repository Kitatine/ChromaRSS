import SwiftUI
import SwiftData
import UniformTypeIdentifiers

enum WorkspaceSidebarItem: Hashable {
    case unread
    case today
    case all
    case saved
    case folder(String)
    case feed(String)
    case extensions
    case settings
}

struct InoreaderWorkspaceView: View {
    let profileID: String
    var initialSelectedArticle: Article? = nil
    var navState: WorkspaceNavigationState? = nil

    @Environment(\.modelContext) private var modelContext
    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaAccent) private var accent
    @Environment(AppSettings.self) private var settings
    @Environment(ExtensionManager.self) private var manager
    @Environment(FeedSyncService.self) private var sync
    @Environment(ProfileManager.self) private var profileManager

    @Query private var feeds: [Feed]
    @Query private var allArticles: [Article]
    @Query private var bookmarks: [BookmarkItem]

    init(
        profileID: String = FeedProfile.defaultID,
        initialSelectedArticle: Article? = nil,
        navState: WorkspaceNavigationState? = nil
    ) {
        self.profileID = profileID
        self.initialSelectedArticle = initialSelectedArticle
        self.navState = navState
        let pid = profileID
        _feeds = Query(filter: #Predicate { $0.profileID == pid }, sort: \Feed.title)
        _allArticles = Query(filter: #Predicate { $0.profileID == pid }, sort: \Article.sortDate, order: .reverse)
        _bookmarks = Query(filter: #Predicate { $0.profileID == pid }, sort: \BookmarkItem.createdAt, order: .reverse)
    }

    @State private var fallbackNavState = WorkspaceNavigationState(initialSelection: .unread)
    @State private var showAddFeed = false
    @State private var manageGroupTarget: ManageGroupTarget?
    @State private var propertiesFeed: Feed?
    @State private var chooseFolderFeed: Feed?
    @State private var collapsedFolders: Set<String> = []
    @State private var draggedFolder: String?
    @State private var showReadingHeatmap = false

    private var activeNavState: WorkspaceNavigationState {
        navState ?? fallbackNavState
    }

    private var selectionBinding: Binding<WorkspaceSidebarItem?> {
        Binding(
            get: { activeNavState.sidebarSelection },
            set: { newValue in
                guard let newValue else { return }
                activeNavState.sidebarSelection = newValue
                if navState != nil {
                    activeNavState.syncToCompactTab(for: newValue, profileManager: profileManager)
                }
            }
        )
    }

    private var selectedArticleBinding: Binding<Article?> {
        Binding(
            get: { activeNavState.activeArticle },
            set: { activeNavState.activeArticle = $0 }
        )
    }

    private var selectedBookmarkBinding: Binding<BookmarkItem?> {
        Binding(
            get: { activeNavState.activeBookmark },
            set: { activeNavState.activeBookmark = $0 }
        )
    }

    private var columnVisibilityBinding: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { activeNavState.splitColumnVisibility },
            set: { activeNavState.splitColumnVisibility = $0 }
        )
    }

    private var selection: WorkspaceSidebarItem {
        activeNavState.sidebarSelection
    }

    var body: some View {
        @Bindable var m = manager
        NavigationSplitView(columnVisibility: columnVisibilityBinding) {
            sidebar
                #if os(macOS)
                .navigationSplitViewColumnWidth(min: 220, ideal: 255, max: 300)
                #else
                // Avoid capping `max:` so fold-aligned poses on iPhone Duo can widen cleanly to the fold.
                .navigationSplitViewColumnWidth(min: 220, ideal: 260)
                #endif
        } content: {
            middleColumn
                #if os(macOS)
                .navigationSplitViewColumnWidth(min: 340, ideal: 410, max: 520)
                #else
                .navigationSplitViewColumnWidth(min: 300, ideal: 380)
                #endif
        } detail: {
            detailColumn
        }
        .sheet(isPresented: $showAddFeed) {
            AddFeedSheet { feed in
                handleSubscribedFeed(feed)
            }
        }
        .sheet(item: $manageGroupTarget) { ManageGroupSheet(target: $0) }
        .sheet(item: $propertiesFeed) { feed in
            FeedPropertiesSheet(feed: feed) { target in
                deleteSidebarFeed(target)
            }
        }
        .sheet(item: $chooseFolderFeed) { ChooseFeedFolderSheet(feed: $0) }
        .sheet(isPresented: $showReadingHeatmap) { ReadingHeatmapSheet() }
        .sheet(item: $m.optionsRequest) { request in
            ExtensionOptionsSheet(extensionContext: request.context)
        }
        .chromaBrowserPresentation(item: $m.standaloneBrowser) { req in
            ExtensionBrowserView(target: req.target, existingSession: req.session)
        }
        .onAppear {
            if activeNavState.activeArticle == nil {
                activeNavState.activeArticle = initialSelectedArticle
                    ?? allArticles.first(where: { !$0.isRead })
                    ?? allArticles.first
            }
            if selection == .saved, activeNavState.activeBookmark == nil {
                activeNavState.activeBookmark = bookmarks.first
            }
        }
        .onChange(of: allArticles.count) { _, _ in
            if activeNavState.activeArticle == nil {
                activeNavState.activeArticle = initialSelectedArticle
                    ?? allArticles.first(where: { !$0.isRead })
                    ?? allArticles.first
            }
        }
    }

    private func handleSubscribedFeed(_ feed: Feed) {
        let folder = FeedGrouping.folderName(for: feed)
        collapsedFolders.remove(folder)
        activeNavState.sidebarSelection = .feed(feed.feedURL)
        activeNavState.lastStreamSelection = .feed(feed.feedURL)
        if activeNavState.activeArticle == nil {
            activeNavState.activeArticle = feed.articles.sorted(by: { $0.sortDate > $1.sortDate }).first
        }
    }

    private var sidebar: some View {
        let unreadCount = allArticles.filter { !$0.isRead }.count
        let todayCount = allArticles.filter { Calendar.current.isDateInToday($0.sortDate) }.count
        let groups = Dictionary(grouping: feeds) { FeedGrouping.folderName(for: $0) }

        return List(selection: selectionBinding) {
            if settings.showReadingActivity {
                Section {
                    ReadingHeatmapCompactCard {
                        showReadingHeatmap = true
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6))
                    .listRowBackground(Color.clear)
                }
            }

            Section("Smart Streams") {
                sidebarBadgeRow(title: "Unread", systemImage: "circle.inset.filled", tint: accent.color, count: unreadCount)
                    .tag(WorkspaceSidebarItem.unread)
                sidebarBadgeRow(title: "Today", systemImage: "sun.max.fill", tint: ChromaPalette.teal, count: todayCount)
                    .tag(WorkspaceSidebarItem.today)
                sidebarBadgeRow(title: "All Articles", systemImage: "tray.full.fill", tint: ChromaPalette.plum, count: allArticles.count)
                    .tag(WorkspaceSidebarItem.all)
                sidebarBadgeRow(title: "Bookmarks", systemImage: "bookmark.fill", tint: ChromaPalette.starAmber, count: bookmarks.count)
                    .tag(WorkspaceSidebarItem.saved)
            }

            Section {
                if feeds.isEmpty {
                    Button {
                        showAddFeed = true
                    } label: {
                        Label("Subscribe to a Feed…", systemImage: "plus.circle")
                    }
                } else {
                    let sortedFolders = profileManager.orderedFolders(from: groups.keys)
                    ForEach(Array(sortedFolders.enumerated()), id: \.element) { folderIndex, folder in
                        let folderFeeds = groups[folder] ?? []
                        let folderUnread = folderFeeds.reduce(0) { $0 + $1.unreadCount }
                        let isCollapsed = collapsedFolders.contains(folder)

                        HStack(spacing: ChromaSpacing.xs) {
                            Button {
                                if isCollapsed { collapsedFolders.remove(folder) }
                                else { collapsedFolders.insert(folder) }
                            } label: {
                                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                                    .font(.caption2.bold())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 14, height: 14)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)

                            Image(systemName: "folder.fill")
                                .foregroundStyle(accent.color)
                            Text(folder)
                                .fontWeight(.medium)
                                .lineLimit(1)
                            Spacer()
                            if folderUnread > 0 {
                                Text("\(folderUnread)")
                                    .font(.caption.bold())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
                        .tag(WorkspaceSidebarItem.folder(folder))
                        .opacity(draggedFolder == folder ? 0.45 : 1.0)
                        .onDrag {
                            draggedFolder = folder
                            return NSItemProvider(object: folder as NSString)
                        }
                        .onDrop(
                            of: [.plainText],
                            delegate: FolderReorderDropDelegate(
                                targetFolder: folder,
                                draggedFolder: $draggedFolder
                            ) { from, to in
                                profileManager.moveFolder(from, to: to, within: sortedFolders)
                            }
                        )
                        .contextMenu {
                            if folderIndex > 0 {
                                Button {
                                    withAnimation(.snappy(duration: 0.22)) {
                                        profileManager.moveFolder(folder, offset: -1, within: sortedFolders)
                                    }
                                } label: {
                                    Label("Move Group Up", systemImage: "arrow.up")
                                }
                            }
                            if folderIndex < sortedFolders.count - 1 {
                                Button {
                                    withAnimation(.snappy(duration: 0.22)) {
                                        profileManager.moveFolder(folder, offset: 1, within: sortedFolders)
                                    }
                                } label: {
                                    Label("Move Group Down", systemImage: "arrow.down")
                                }
                            }
                            if sortedFolders.count > 1 {
                                Divider()
                            }
                            Button {
                                manageGroupTarget = .editGroup(folder)
                            } label: {
                                Label("Edit Group Feeds…", systemImage: "slider.horizontal.3")
                            }
                            Button {
                                manageGroupTarget = .createNew
                            } label: {
                                Label("New Group…", systemImage: "folder.badge.plus")
                            }
                        }

                        if !isCollapsed {
                            let pinnedSet = Set(profileManager.activePinnedFeedURLs)
                            let sortedFolderFeeds = folderFeeds.sorted { lhs, rhs in
                                let lPinned = pinnedSet.contains(lhs.feedURL)
                                let rPinned = pinnedSet.contains(rhs.feedURL)
                                if lPinned != rPinned { return lPinned }
                                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
                            }
                            ForEach(sortedFolderFeeds) { feed in
                                HStack(spacing: ChromaSpacing.xs) {
                                    FeedAvatarView(title: feed.title, siteURL: feed.siteURL, feedURL: feed.feedURL, iconURL: feed.iconURL, size: 20)
                                    Text(feed.title).lineLimit(1)
                                    if pinnedSet.contains(feed.feedURL) {
                                        Image(systemName: "pin.fill")
                                            .font(.caption2)
                                            .foregroundStyle(ChromaPalette.starAmber)
                                    }
                                    Spacer()
                                    if feed.unreadCount > 0 {
                                        Text("\(feed.unreadCount)")
                                            .font(.caption.bold())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.leading, 18)
                                .contentShape(Rectangle())
                                .tag(WorkspaceSidebarItem.feed(feed.feedURL))
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        deleteSidebarFeed(feed)
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                                .contextMenu {
                                    let isPinned = pinnedSet.contains(feed.feedURL)
                                    Button {
                                        profileManager.togglePin(feedURL: feed.feedURL)
                                    } label: {
                                        Label(isPinned ? "Unpin" : "Pin to Top", systemImage: isPinned ? "pin.slash" : "pin")
                                    }
                                    Button {
                                        chooseFolderFeed = feed
                                    } label: {
                                        Label("Choose Folder…", systemImage: "folder.badge.gearshape")
                                    }
                                    Button {
                                        propertiesFeed = feed
                                    } label: {
                                        Label("Feed Properties…", systemImage: "info.circle")
                                    }
                                    Button {
                                        ChromaClipboard.copy(feed.feedURL)
                                    } label: {
                                        Label("Copy RSS URL", systemImage: "doc.on.doc")
                                    }
                                    if let shareURL = URL(string: feed.feedURL) {
                                        ShareLink(item: shareURL, subject: Text(feed.title)) {
                                            Label("Share Feed…", systemImage: "square.and.arrow.up")
                                        }
                                    }
                                    Divider()
                                    Button {
                                        let pid = profileID
                                        let url = feed.feedURL
                                        let descriptor = FetchDescriptor<Article>(
                                            predicate: #Predicate { $0.profileID == pid && $0.feedURL == url && !$0.isRead }
                                        )
                                        let unread = (try? modelContext.fetch(descriptor)) ?? []
                                        guard !unread.isEmpty else { return }
                                        for article in unread { article.isRead = true }
                                        try? modelContext.save()
                                    } label: {
                                        Label("Mark All as Read", systemImage: "checkmark.circle")
                                    }
                                    Button {
                                        Task { try? await sync.refresh(feed: feed, in: modelContext) }
                                    } label: {
                                        Label("Refresh Feed", systemImage: "arrow.clockwise")
                                    }
                                    Button {
                                        feed.preferExtensionBrowser.toggle()
                                        try? modelContext.save()
                                    } label: {
                                        Label(feed.preferExtensionBrowser ? "Default to Reader View" : "Default to Extension Browser",
                                              systemImage: feed.preferExtensionBrowser ? "doc.text" : "puzzlepiece.extension")
                                    }
                                    Divider()
                                    Button(role: .destructive) {
                                        deleteSidebarFeed(feed)
                                    } label: {
                                        Label("Unfollow", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Feeds")
                    Spacer()
                    Button {
                        manageGroupTarget = .createNew
                    } label: {
                        Image(systemName: "folder.badge.plus")
                            .foregroundStyle(accent.color)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("New Feed Group")

                    Button {
                        showAddFeed = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .foregroundStyle(accent.color)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add Feed")
                }
            }

            Section("Workspace") {
                Button {
                    profileManager.presentedSheetMode = .manage
                } label: {
                    HStack(spacing: ChromaSpacing.xs) {
                        ProfileAvatarView(profile: profileManager.activeProfile, size: 20)
                        Text("Profile: \(profileManager.activeProfile.name)")
                            .lineLimit(1)
                        Spacer()
                        Text("\(profileManager.profiles.count)")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(theme.elevatedColor, in: Capsule())
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if settings.showPlugins {
                    sidebarBadgeRow(
                        title: "Chrome Plugins",
                        systemImage: "puzzlepiece.extension.fill",
                        tint: ChromaPalette.emerald,
                        count: manager.enabledRecords.count
                    )
                    .tag(WorkspaceSidebarItem.extensions)
                }

                Label("Settings", systemImage: "gearshape.fill")
                    .contentShape(Rectangle())
                    .tag(WorkspaceSidebarItem.settings)
            }
        }
        .navigationTitle("ChromaRSS")
        .toolbar {
            ToolbarItem(placement: .chromaLeading) {
                ProfileSwitcherButton()
            }
            ToolbarItem(placement: .chromaTrailing) {
                AddFeedToolbarButton { feed in
                    handleSubscribedFeed(feed)
                }
            }
        }
        .chromaSafeAreaBar(edge: .bottom) {
            VStack(spacing: 0) {
                Divider()
                Button {
                    showAddFeed = true
                } label: {
                    Label("Subscribe to Feed", systemImage: "plus.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut("n", modifiers: .command)
                .padding(ChromaSpacing.s)
            }
            #if !os(iOS)
            .background(.bar)
            #endif
        }
        .onChange(of: selection) { _, newValue in
            switch newValue {
            case .saved:
                if activeNavState.activeBookmark == nil {
                    activeNavState.activeBookmark = bookmarks.first
                }
            case .extensions, .settings:
                break
            case .feed(let url):
                if activeNavState.activeArticle?.feedURL != url {
                    activeNavState.activeArticle = allArticles.first(where: { $0.feedURL == url && !$0.isRead })
                        ?? allArticles.first(where: { $0.feedURL == url })
                }
            case .folder(let name):
                let currentFolder = FeedGrouping.folderName(for: activeNavState.activeArticle?.feed)
                if activeNavState.activeArticle == nil || currentFolder != name {
                    activeNavState.activeArticle = allArticles.first(where: { FeedGrouping.folderName(for: $0.feed) == name && !$0.isRead })
                        ?? allArticles.first(where: { FeedGrouping.folderName(for: $0.feed) == name })
                }
            default:
                break
            }
        }
    }

    private func deleteSidebarFeed(_ feed: Feed) {
        if selection == .feed(feed.feedURL) {
            activeNavState.sidebarSelection = .all
            activeNavState.lastStreamSelection = .all
        }
        if activeNavState.activeArticle?.feedURL == feed.feedURL {
            activeNavState.activeArticle = nil
        }
        profileManager.removePin(feedURL: feed.feedURL)
        modelContext.delete(feed)
        try? modelContext.save()
    }

    private func sidebarBadgeRow(title: String, systemImage: String, tint: Color, count: Int) -> some View {
        HStack {
            Label {
                Text(title)
            } icon: {
                Image(systemName: systemImage)
                    .foregroundStyle(tint)
            }
            Spacer()
            if count > 0 {
                Text("\(count)")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(theme.elevatedColor, in: Capsule())
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var middleColumn: some View {
        Group {
            switch selection {
            case .unread:
                ArticleListView(scope: .unread, title: "Unread", profileID: profileID, selectedArticle: selectedArticleBinding, showEmptyStarterButton: true)
            case .today:
                ArticleListView(scope: .today, title: "Today", profileID: profileID, selectedArticle: selectedArticleBinding, showEmptyStarterButton: true)
            case .all:
                ArticleListView(scope: .all, title: "All Articles", profileID: profileID, selectedArticle: selectedArticleBinding, showEmptyStarterButton: true)
            case .saved:
                BookmarksView(profileID: profileID, selectedBookmark: selectedBookmarkBinding)
            case .folder(let name):
                ArticleListView(scope: .folder(name), title: name, profileID: profileID, selectedArticle: selectedArticleBinding)
            case .feed(let url):
                let feedTitle = feeds.first(where: { $0.feedURL == url })?.title ?? "Feed"
                ArticleListView(scope: .feed(url), title: feedTitle, profileID: profileID, selectedArticle: selectedArticleBinding)
            case .extensions:
                ExtensionManagerView(embedsNavigationStack: false)
            case .settings:
                SettingsView(embedsNavigationStack: false)
            }
        }
        .id(selection)
    }

    @ViewBuilder
    private var detailColumn: some View {
        if selection == .extensions {
            ContentUnavailableView(
                "Chrome Plugin Studio",
                systemImage: "puzzlepiece.extension.fill",
                description: Text("Install Immersive Translate or any .crx/.zip plugin on the left, then select an article from any feed to read with it.")
            )
            .chromaCanvasBackground()
        } else if selection == .saved {
            if let bm = activeNavState.activeBookmark {
                NativeArticleReaderView(bookmark: bm, isEmbedded: true)
                    .id(bm.id)
            } else {
                ContentUnavailableView(
                    "Select a Bookmark",
                    systemImage: "bookmark.fill",
                    description: Text("Choose a saved page or snippet, or click + to add a URL with custom tags.")
                )
                .chromaCanvasBackground()
            }
        } else if let article = activeNavState.activeArticle {
            NativeArticleReaderView(article: article, isEmbedded: true)
                .id(article.uniqueKey)
        } else {
            ContentUnavailableView {
                Label("Select an Article", systemImage: "newspaper")
            } description: {
                Text("Articles open inside the embedded Chrome-Extension Browser (\(manager.enabledRecords.count) plugin active) so tools like Immersive Translate work directly inline.")
            } actions: {
                if feeds.isEmpty {
                    HStack(spacing: ChromaSpacing.s) {
                        Button("Subscribe to Feed") {
                            showAddFeed = true
                        }
                        .buttonStyle(.borderedProminent)

                        Button("Load Starter Feeds") {
                            Task {
                                await sync.addStarterFeeds(
                                    preferExtensionBrowser: settings.defaultOpenInExtensionBrowser,
                                    profileID: profileID,
                                    in: modelContext
                                )
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            .chromaCanvasBackground()
        }
    }
}

#Preview {
    InoreaderWorkspaceView()
        .chromaPreviewEnvironment()
        .frame(width: 1180, height: 760)
}
