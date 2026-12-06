import SwiftUI
import SwiftData

struct RootTabView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ExtensionManager.self) private var manager
    @Environment(ProfileManager.self) private var profileManager
    @Environment(\.horizontalSizeClass) private var sizeClass

    @Query(sort: \Feed.title) private var feeds: [Feed]

    @State private var streamSelection: WorkspaceSidebarItem = RootTabView.initialStreamSelection()
    @State private var isDrawerOpen: Bool = CommandLine.arguments.contains("--sim-open-drawer")
    @State private var isDetailPresented = false
    @State private var hasAppliedLaunchTab = false

    var body: some View {
        @Bindable var m = manager
        @Bindable var p = profileManager
        Group {
            #if os(macOS)
            InoreaderWorkspaceView()
            #else
            if sizeClass == .regular {
                InoreaderWorkspaceView()
            } else {
                compactWithDrawer
                    .sheet(item: $m.optionsRequest) { request in
                        ExtensionOptionsSheet(extensionContext: request.context)
                    }
                    .chromaBrowserPresentation(item: $m.standaloneBrowser) { req in
                        ExtensionBrowserView(target: req.target, existingSession: req.session)
                    }
            }
            #endif
        }
        .sheet(item: $p.presentedSheetMode) { mode in
            ManageProfilesSheet(initialMode: mode)
        }
        .onAppear {
            guard !hasAppliedLaunchTab else { return }
            hasAppliedLaunchTab = true
            if CommandLine.arguments.contains("--sim-open-bookmarks") {
                profileManager.activeTab = "bookmarks"
            }
        }
        .environment(\.chromaTheme, settings.readerTheme)
        .environment(\.chromaHeadlineDesign, settings.headlineDesign)
        .environment(\.chromaSurfaceStyle, settings.surfaceStyle)
        .environment(\.chromaAccent, settings.accentStyle)
        .tint(settings.accentStyle.color)
        .preferredColorScheme(settings.readerTheme.colorScheme)
    }

    private var compactWithDrawer: some View {
        GeometryReader { proxy in
            let drawerWidth = min(proxy.size.width * 0.84, 340)
            ZStack(alignment: .leading) {
                compactTabs

                // Narrow leading-edge swipe zone to open the sidebar without interfering with vertical scroll
                // or NativeArticleReaderView's left-edge interactive pop gesture.
                if !isDrawerOpen && !isDetailPresented && profileManager.activeTab == "stream" {
                    Color.clear
                        .frame(width: 20)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 12, coordinateSpace: .local)
                                .onEnded { value in
                                    if value.translation.width > 36 && abs(value.translation.width) > abs(value.translation.height) {
                                        openDrawer()
                                    }
                                }
                        )
                }

                if isDrawerOpen {
                    Color.black.opacity(0.45)
                        .ignoresSafeArea()
                        .onTapGesture { closeDrawer() }
                        .transition(.opacity)
                        .zIndex(1)

                    DrawerOverlayHost(
                        drawerWidth: drawerWidth,
                        streamSelection: $streamSelection,
                        isDrawerOpen: $isDrawerOpen,
                        onSelectTab: { tab in
                            profileManager.activeTab = tab
                        },
                        onClose: closeDrawer
                    )
                    .zIndex(2)
                }
            }
        }
    }

    private var compactTabs: some View {
        @Bindable var p = profileManager
        return TabView(selection: $p.activeTab) {
            Tab("Stream", systemImage: "newspaper.fill", value: "stream") {
                NavigationStack {
                    streamDestinationView
                        .id(streamSelection)
                }
            }
            Tab("Bookmarks", systemImage: "bookmark.fill", value: "bookmarks") {
                NavigationStack {
                    BookmarksView(onOpenDrawer: openDrawer)
                }
            }
            Tab("Library", systemImage: "square.grid.2x2.fill", value: "library") {
                FeedsListView()
            }
            Tab("Plugins", systemImage: "puzzlepiece.extension.fill", value: "plugins") {
                ExtensionManagerView()
            }
            Tab("Settings", systemImage: "gearshape.fill", value: "settings") {
                SettingsView()
            }
        }
        .onChange(of: streamSelection) { _, _ in
            isDetailPresented = false
        }
        .onChange(of: p.activeTab) { _, _ in
            isDetailPresented = false
        }
    }

    @ViewBuilder
    private var streamDestinationView: some View {
        switch streamSelection {
        case .unread:
            ArticleListView(
                scope: .unread,
                title: "Unread",
                showEmptyStarterButton: true,
                onOpenDrawer: openDrawer,
                onDetailPresentationChanged: handleDetailPresentationChanged
            )
        case .today:
            ArticleListView(
                scope: .today,
                title: "Today",
                showEmptyStarterButton: true,
                onOpenDrawer: openDrawer,
                onDetailPresentationChanged: handleDetailPresentationChanged
            )
        case .saved:
            BookmarksView(
                onOpenDrawer: openDrawer,
                onDetailPresentationChanged: handleDetailPresentationChanged
            )
        case .folder(let folderName):
            ArticleListView(
                scope: .folder(folderName),
                title: folderName,
                onOpenDrawer: openDrawer,
                onFeedDeleted: { _ in
                    let stillHasFeeds = feeds.contains { FeedGrouping.folderName(for: $0) == folderName }
                    if !stillHasFeeds {
                        streamSelection = .all
                    }
                },
                onDetailPresentationChanged: handleDetailPresentationChanged
            )
        case .feed(let url):
            let feedTitle = feeds.first(where: { $0.feedURL == url })?.title ?? "Feed"
            ArticleListView(
                scope: .feed(url),
                title: feedTitle,
                onOpenDrawer: openDrawer,
                onFeedDeleted: { deletedURL in
                    if deletedURL == url {
                        streamSelection = .all
                    }
                },
                onDetailPresentationChanged: handleDetailPresentationChanged
            )
        default:
            ArticleListView(
                scope: .all,
                title: "ChromaRSS",
                showEmptyStarterButton: true,
                enableGroupSwitcher: true,
                onOpenDrawer: openDrawer,
                onDetailPresentationChanged: handleDetailPresentationChanged
            )
        }
    }

    private func handleDetailPresentationChanged(_ presented: Bool) {
        isDetailPresented = presented
        if presented && isDrawerOpen {
            isDrawerOpen = false
        }
    }

    private func openDrawer() {
        withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
            isDrawerOpen = true
        }
    }

    private func closeDrawer() {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) {
            isDrawerOpen = false
        }
    }

    private static func initialStreamSelection() -> WorkspaceSidebarItem {
        if let folder = AppSettings.launchValue("--sim-drawer-folder") {
            return .folder(folder)
        }
        if let feedURL = AppSettings.launchValue("--sim-drawer-feed") {
            return .feed(feedURL)
        }
        return .all
    }
}

/// Isolates active drag translation state so swiping the drawer does not re-render the main tab hierarchy.
private struct DrawerOverlayHost: View {
    let drawerWidth: CGFloat
    @Binding var streamSelection: WorkspaceSidebarItem
    @Binding var isDrawerOpen: Bool
    var onSelectTab: (String) -> Void
    var onClose: () -> Void

    @State private var dragOffset: CGFloat = 0
    @State private var isRowSwipeActive = false
    @State private var hasExpandedFeedActions = false
    @State private var blockDrawerDrag = false

    var body: some View {
        InoreaderDrawerView(
            selection: $streamSelection,
            isPresented: $isDrawerOpen,
            onSelectTab: onSelectTab,
            isRowSwipeActive: $isRowSwipeActive,
            hasExpandedActions: $hasExpandedFeedActions
        )
        .frame(width: drawerWidth)
        .offset(x: min(0, dragOffset))
        .simultaneousGesture(
            DragGesture(minimumDistance: 28, coordinateSpace: .local)
                .onChanged { value in
                    if isRowSwipeActive || hasExpandedFeedActions {
                        blockDrawerDrag = true
                        dragOffset = 0
                        return
                    }
                    guard !blockDrawerDrag else { return }
                    let dx = value.translation.width
                    let dy = value.translation.height
                    guard dx < 0, abs(dx) > abs(dy) * 1.4 else { return }
                    dragOffset = dx
                }
                .onEnded { value in
                    defer { blockDrawerDrag = false }
                    if blockDrawerDrag || isRowSwipeActive || hasExpandedFeedActions {
                        dragOffset = 0
                        return
                    }
                    if value.translation.width < -90 {
                        dragOffset = 0
                        onClose()
                    } else {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.88)) {
                            dragOffset = 0
                        }
                    }
                }
        )
        .transition(.move(edge: .leading))
    }
}

#Preview {
    RootTabView()
        .chromaPreviewEnvironment()
}
