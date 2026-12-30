import SwiftUI
import SwiftData

struct RootTabView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ExtensionManager.self) private var manager
    @Environment(ProfileManager.self) private var profileManager
    @Environment(\.horizontalSizeClass) private var sizeClass

    @Query(sort: \Feed.title) private var allFeeds: [Feed]

    private var feeds: [Feed] {
        let pid = profileManager.activeProfileID
        return allFeeds.filter { $0.profileID == pid }
    }

    @State private var navState = WorkspaceNavigationState(initialSelection: RootTabView.initialStreamSelection())
    @State private var isDrawerOpen: Bool = CommandLine.arguments.contains("--sim-open-drawer")
    @State private var hasAppliedLaunchTab = false

    var body: some View {
        @Bindable var m = manager
        @Bindable var p = profileManager
        Group {
            #if os(macOS)
            InoreaderWorkspaceView(profileID: profileManager.activeProfileID, navState: navState)
                .id(profileManager.activeProfileID)
            #else
            if sizeClass == .regular {
                InoreaderWorkspaceView(profileID: profileManager.activeProfileID, navState: navState)
                    .id(profileManager.activeProfileID)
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
        .onAppear {
            guard !hasAppliedLaunchTab else { return }
            hasAppliedLaunchTab = true
            if CommandLine.arguments.contains("--sim-open-bookmarks") {
                profileManager.activeTab = "bookmarks"
                navState.syncFromCompactTab("bookmarks")
            } else if sizeClass == .regular {
                navState.syncFromCompactTab(profileManager.activeTab)
            }
        }
        .onChange(of: profileManager.activeTab) { _, newTab in
            navState.syncFromCompactTab(newTab)
        }
        .onChange(of: navState.sidebarSelection) { _, newSelection in
            if WorkspaceNavigationState.isStreamItem(newSelection) {
                navState.lastStreamSelection = newSelection
            }
        }
        .onChange(of: profileManager.activeProfileID) { _, _ in
            isDrawerOpen = false
            navState.activeArticle = nil
            navState.activeBookmark = nil
            switch navState.sidebarSelection {
            case .feed, .folder:
                navState.sidebarSelection = .all
                navState.lastStreamSelection = .all
            default:
                break
            }
        }
        .onChange(of: sizeClass) { _, newSizeClass in
            if newSizeClass == .regular {
                isDrawerOpen = false
                navState.syncFromCompactTab(profileManager.activeTab)
            } else {
                navState.syncToCompactTab(for: navState.sidebarSelection, profileManager: profileManager)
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

                if isDrawerOpen {
                    Color.black.opacity(0.45)
                        .ignoresSafeArea()
                        .onTapGesture { closeDrawer() }
                        #if os(iOS)
                        .gesture(
                            HorizontalPanGesture(
                                direction: .leftward,
                                onChanged: { _, _ in },
                                onEnded: { dx, _, vx in
                                    if dx < -30 || vx < -300 {
                                        closeDrawer()
                                    }
                                },
                                onCancelled: {}
                            )
                        )
                        #endif
                        .transition(.opacity)
                        .zIndex(1)

                    DrawerOverlayHost(
                        drawerWidth: drawerWidth,
                        streamSelection: $navState.sidebarSelection,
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
                        .id("\(profileManager.activeProfileID)|\(navState.sidebarSelection)")
                        .overlay(alignment: .leading) {
                            // Placed inside NavigationStack's root view so pushing a reader detail
                            // view covers and removes this swipe zone from hit-testing.
                            if !isDrawerOpen {
                                #if os(iOS)
                                Color.clear
                                    .frame(width: 36)
                                    .frame(maxHeight: .infinity)
                                    .contentShape(Rectangle())
                                    .gesture(
                                        HorizontalPanGesture(
                                            direction: .rightward,
                                            horizontalBias: 1.25,
                                            onChanged: { dx, _ in
                                                guard !isDrawerOpen, dx > 36 else { return }
                                                openDrawer()
                                            },
                                            onEnded: { dx, _, vx in
                                                guard !isDrawerOpen else { return }
                                                if dx > 28 || (dx > 12 && vx > 320) {
                                                    openDrawer()
                                                }
                                            },
                                            onCancelled: {}
                                        )
                                    )
                                #else
                                Color.clear
                                    .frame(width: 36)
                                    .frame(maxHeight: .infinity)
                                    .contentShape(Rectangle())
                                    .simultaneousGesture(
                                        DragGesture(minimumDistance: 18, coordinateSpace: .local)
                                            .onEnded { value in
                                                let dx = value.translation.width
                                                let dy = value.translation.height
                                                if dx > 40 && abs(dx) > abs(dy) * 1.8 && abs(dy) < 36 {
                                                    openDrawer()
                                                }
                                            }
                                    )
                                #endif
                            }
                        }
                }
            }
            Tab("Bookmarks", systemImage: "bookmark.fill", value: "bookmarks") {
                NavigationStack {
                    BookmarksView(
                        profileID: profileManager.activeProfileID,
                        pushedBookmark: $navState.activeBookmark,
                        onOpenDrawer: openDrawer
                    )
                    .id(profileManager.activeProfileID)
                }
            }
            Tab("Library", systemImage: "square.grid.2x2.fill", value: "library") {
                FeedsListView(profileID: profileManager.activeProfileID)
                    .id(profileManager.activeProfileID)
            }
            Tab("Plugins", systemImage: "puzzlepiece.extension.fill", value: "plugins") {
                ExtensionManagerView()
            }
            Tab("Settings", systemImage: "gearshape.fill", value: "settings") {
                SettingsView()
            }
        }
    }

    @ViewBuilder
    private var streamDestinationView: some View {
        let pid = profileManager.activeProfileID
        switch navState.sidebarSelection {
        case .unread:
            ArticleListView(
                scope: .unread,
                title: "Unread",
                profileID: pid,
                pushedArticle: $navState.activeArticle,
                showEmptyStarterButton: true,
                onOpenDrawer: openDrawer
            )
        case .today:
            ArticleListView(
                scope: .today,
                title: "Today",
                profileID: pid,
                pushedArticle: $navState.activeArticle,
                showEmptyStarterButton: true,
                onOpenDrawer: openDrawer
            )
        case .saved:
            BookmarksView(profileID: pid, pushedBookmark: $navState.activeBookmark, onOpenDrawer: openDrawer)
        case .folder(let folderName):
            ArticleListView(
                scope: .folder(folderName),
                title: folderName,
                profileID: pid,
                pushedArticle: $navState.activeArticle,
                onOpenDrawer: openDrawer,
                onFeedDeleted: { _ in
                    let stillHasFeeds = feeds.contains { FeedGrouping.folderName(for: $0) == folderName }
                    if !stillHasFeeds {
                        navState.sidebarSelection = .all
                    }
                }
            )
        case .feed(let url):
            let feedTitle = feeds.first(where: { $0.feedURL == url })?.title ?? "Feed"
            ArticleListView(
                scope: .feed(url),
                title: feedTitle,
                profileID: pid,
                pushedArticle: $navState.activeArticle,
                onOpenDrawer: openDrawer,
                onFeedDeleted: { deletedURL in
                    if deletedURL == url {
                        navState.sidebarSelection = .all
                    }
                }
            )
        default:
            ArticleListView(
                scope: .all,
                title: "ChromaRSS",
                profileID: pid,
                pushedArticle: $navState.activeArticle,
                showEmptyStarterButton: true,
                enableGroupSwitcher: true,
                onOpenDrawer: openDrawer
            )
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

/// Non-observable gesture coordination box so row swipe state changes never trigger drawer/host body re-renders.
@MainActor
final class DrawerGestureGate {
    var isRowSwipeActive: Bool = false
    var hasExpandedActions: Bool = false
}

/// Isolates active drag translation state so swiping the drawer does not re-render the main tab hierarchy.
private struct DrawerOverlayHost: View {
    let drawerWidth: CGFloat
    @Binding var streamSelection: WorkspaceSidebarItem
    @Binding var isDrawerOpen: Bool
    var onSelectTab: (String) -> Void
    var onClose: () -> Void

    @Environment(ProfileManager.self) private var profileManager
    @State private var dragOffset: CGFloat = 0
    @State private var gestureGate = DrawerGestureGate()

    var body: some View {
        InoreaderDrawerView(
            profileID: profileManager.activeProfileID,
            selection: $streamSelection,
            isPresented: $isDrawerOpen,
            onSelectTab: onSelectTab,
            gestureGate: gestureGate
        )
        .id(profileManager.activeProfileID)
        .frame(width: drawerWidth)
        .offset(x: min(0, dragOffset))
        #if os(iOS)
        .gesture(
            HorizontalPanGesture(
                direction: .leftward,
                allowSimultaneous: true,
                shouldBegin: {
                    !gestureGate.isRowSwipeActive && !gestureGate.hasExpandedActions
                },
                onChanged: { dx, _ in
                    guard !gestureGate.isRowSwipeActive && !gestureGate.hasExpandedActions else {
                        dragOffset = 0
                        return
                    }
                    dragOffset = min(0, dx)
                },
                onEnded: { dx, _, vx in
                    guard !gestureGate.isRowSwipeActive && !gestureGate.hasExpandedActions else {
                        withAnimation(.interactiveSpring(response: 0.25, dampingFraction: 0.88)) {
                            dragOffset = 0
                        }
                        return
                    }
                    if dx < -90 || (dx < -40 && vx < -450) {
                        dragOffset = 0
                        onClose()
                    } else {
                        withAnimation(.interactiveSpring(response: 0.25, dampingFraction: 0.88)) {
                            dragOffset = 0
                        }
                    }
                },
                onCancelled: {
                    withAnimation(.interactiveSpring(response: 0.25, dampingFraction: 0.88)) {
                        dragOffset = 0
                    }
                }
            )
        )
        #endif
        .transition(.move(edge: .leading))
    }
}

#Preview {
    RootTabView()
        .chromaPreviewEnvironment()
}
