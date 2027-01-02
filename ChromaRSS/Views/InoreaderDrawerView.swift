import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import ChromaRSSCore
#if os(iOS)
import UIKit
#endif

/// Inoreader-inspired slide-out sidebar drawer with profile switcher, smart streams,
/// pinned feeds, collapsible folder accordions, and right-swipe 6-action feed controls.
struct InoreaderDrawerView: View {
    let profileID: String
    @Binding var selection: WorkspaceSidebarItem
    @Binding var isPresented: Bool
    var onSelectTab: (String) -> Void
    var gestureGate: DrawerGestureGate? = nil

    @Environment(\.modelContext) private var modelContext
    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaAccent) private var accent
    @Environment(\.chromaSurfaceStyle) private var surfaceStyle
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.guideShowsPlugins) private var guideShowsPlugins
    @Environment(SidebarLesson.self) private var lesson: SidebarLesson?
    @Environment(ProfileManager.self) private var profileManager
    @Environment(AppSettings.self) private var settings
    @Environment(ExtensionManager.self) private var manager
    @Environment(FeedSyncService.self) private var sync

    @Query private var feeds: [Feed]

    init(
        profileID: String = FeedProfile.defaultID,
        selection: Binding<WorkspaceSidebarItem>,
        isPresented: Binding<Bool>,
        onSelectTab: @escaping (String) -> Void,
        gestureGate: DrawerGestureGate? = nil
    ) {
        self.profileID = profileID
        self._selection = selection
        self._isPresented = isPresented
        self.onSelectTab = onSelectTab
        self.gestureGate = gestureGate
        let pid = profileID
        _feeds = Query(filter: #Predicate { $0.profileID == pid }, sort: \Feed.title)
    }

    @State private var isProfileDropdownOpen = false
    @State private var collapsedFolders: Set<String> = []
    @State private var isEditingFeeds = false
    @State private var expandedActionFeedURL: String?
    @State private var draggedFolder: String?

    @State private var showAddFeed = false
    @State private var manageGroupTarget: ManageGroupTarget?
    @State private var propertiesFeed: Feed?
    @State private var chooseFolderFeed: Feed?
    @State private var pendingUnfollowFeed: Feed?
    @State private var showReadingHeatmap = false
    @State private var toastMessage: String?
    @State private var hasAppliedLaunchArgs = false
    @State private var stats = DrawerArticleStats()

    private var isDark: Bool {
        theme == .dark || (theme == .system && systemColorScheme == .dark)
    }

    private var drawerFill: Color {
        if isDark {
            return Color(red: 0.118, green: 0.122, blue: 0.153)
        }
        return theme.surfaceColor
    }

    private struct DrawerArticleStats {
        var unreadCount = 0
        var todayCount = 0
        var bookmarkCount = 0
        var unreadByFeedURL: [String: Int] = [:]
    }

    private func refreshDrawerStats() {
        let pid = profileID
        let startOfToday = Calendar.current.startOfDay(for: Date())

        let todayCount = (try? modelContext.fetchCount(
            FetchDescriptor<Article>(predicate: #Predicate { $0.profileID == pid && $0.sortDate >= startOfToday })
        )) ?? 0
        let bookmarkCount = (try? modelContext.fetchCount(
            FetchDescriptor<BookmarkItem>(predicate: #Predicate { $0.profileID == pid })
        )) ?? 0

        var unreadDescriptor = FetchDescriptor<Article>(
            predicate: #Predicate { $0.profileID == pid && !$0.isRead }
        )
        unreadDescriptor.propertiesToFetch = [\.feedURL]
        let unreadArticles = (try? modelContext.fetch(unreadDescriptor)) ?? []

        var unreadByFeedURL: [String: Int] = [:]
        unreadByFeedURL.reserveCapacity(feeds.count)
        for article in unreadArticles {
            unreadByFeedURL[article.feedURL, default: 0] += 1
        }

        stats = DrawerArticleStats(
            unreadCount: unreadArticles.count,
            todayCount: todayCount,
            bookmarkCount: bookmarkCount,
            unreadByFeedURL: unreadByFeedURL
        )
    }

    var body: some View {
        let groups = Dictionary(grouping: feeds) { FeedGrouping.folderName(for: $0) }
        let sortedFolders = profileManager.orderedFolders(from: groups.keys)
        let currentStats = stats
        let pinnedURLs = profileManager.activePinnedFeedURLs
        let pinnedSet = Set(pinnedURLs)
        let pinnedFeeds = pinnedURLs.compactMap { url in feeds.first(where: { $0.feedURL == url }) }

        VStack(spacing: 0) {
            profileHeader
                .disabled(lesson != nil)
            if isProfileDropdownOpen {
                profileDropdownTray
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            Divider().opacity(isDark ? 0.35 : 0.65)

            ScrollView {
                // Materialize all rows during the guided lesson so ScrollViewReader can scroll to any target.
                if lesson != nil {
                    VStack(spacing: 0) {
                        drawerScrollContent(
                            currentStats: currentStats,
                            pinnedFeeds: pinnedFeeds,
                            sortedFolders: sortedFolders,
                            groups: groups,
                            pinnedSet: pinnedSet
                        )
                    }
                    .padding(.bottom, ChromaSpacing.l)
                } else {
                    LazyVStack(spacing: 0) {
                        drawerScrollContent(
                            currentStats: currentStats,
                            pinnedFeeds: pinnedFeeds,
                            sortedFolders: sortedFolders,
                            groups: groups,
                            pinnedSet: pinnedSet
                        )
                    }
                    .padding(.bottom, ChromaSpacing.l)
                }
            }
        }
        .background { drawerBackground }
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(isDark ? Color.white.opacity(0.08) : theme.borderColor)
                .frame(width: 0.5)
                .ignoresSafeArea()
        }
        .overlay(alignment: .bottom) {
            if let toastMessage {
                Text(toastMessage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.84), in: Capsule())
                    .padding(.bottom, ChromaSpacing.m)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .sheet(isPresented: $showAddFeed) { AddFeedSheet() }
        .sheet(isPresented: $showReadingHeatmap) { ReadingHeatmapSheet() }
        .sheet(item: $manageGroupTarget) { ManageGroupSheet(target: $0) }
        .sheet(item: $propertiesFeed) { feed in
            FeedPropertiesSheet(feed: feed) { target in
                performUnfollow(target)
            }
        }
        .sheet(item: $chooseFolderFeed) { feed in
            ChooseFeedFolderSheet(feed: feed)
        }
        .alert(
            "Unfollow Feed?",
            isPresented: Binding(
                get: { pendingUnfollowFeed != nil },
                set: { if !$0 { pendingUnfollowFeed = nil } }
            ),
            presenting: pendingUnfollowFeed
        ) { feed in
            Button("Unfollow \"\(feed.title)\"", role: .destructive) {
                performUnfollow(feed)
                pendingUnfollowFeed = nil
            }
            Button("Cancel", role: .cancel) {
                pendingUnfollowFeed = nil
            }
        } message: { feed in
            Text("This removes \"\(feed.title)\" and its cached articles from \(profileManager.activeProfile.name).")
        }
        .onAppear {
            guard !hasAppliedLaunchArgs else { return }
            hasAppliedLaunchArgs = true
            if lesson != nil {
                collapsedFolders = Set(sortedFolders)
                return
            }
            if let collapsed = AppSettings.launchValue("--sim-collapse-folder") {
                collapsedFolders.insert(collapsed)
            }
            if case .feed(let url) = selection,
               let feed = feeds.first(where: { $0.feedURL == url }) {
                collapsedFolders.remove(FeedGrouping.folderName(for: feed))
            }
            if let query = AppSettings.launchValue("--sim-expand-feed-actions"),
               let match = feeds.first(where: {
                   $0.title.localizedCaseInsensitiveContains(query) || $0.feedURL.localizedCaseInsensitiveContains(query)
               }) {
                let folder = FeedGrouping.folderName(for: match)
                if profileManager.isFeedPinned(match.feedURL) && collapsedFolders.contains(folder) {
                    expandedActionFeedURL = "pinned:\(match.feedURL)"
                } else {
                    collapsedFolders.remove(folder)
                    expandedActionFeedURL = match.feedURL
                }
            }
            gestureGate?.hasExpandedActions = (expandedActionFeedURL != nil)
            if let propQuery = AppSettings.launchValue("--sim-open-feed-properties"),
               let match = feeds.first(where: {
                   $0.title.localizedCaseInsensitiveContains(propQuery) || $0.feedURL.localizedCaseInsensitiveContains(propQuery)
               }) {
                propertiesFeed = match
            }
            if CommandLine.arguments.contains("--sim-edit-drawer") {
                isEditingFeeds = true
            }
        }
        .onChange(of: lesson?.step) { _, next in
            if next == .pin { expandedActionFeedURL = lesson?.target?.url }
        }
        .onChange(of: expandedActionFeedURL) { _, newValue in
            gestureGate?.hasExpandedActions = (newValue != nil)
            lesson?.revealActions(newValue != nil)
        }
        .task(id: "\(profileID)|\(feeds.count)|\(sync.isRefreshing)") {
            refreshDrawerStats()
        }
        .onDisappear {
            gestureGate?.isRowSwipeActive = false
            gestureGate?.hasExpandedActions = false
        }
    }

    @ViewBuilder
    private func drawerScrollContent(
        currentStats: DrawerArticleStats,
        pinnedFeeds: [Feed],
        sortedFolders: [String],
        groups: [String: [Feed]],
        pinnedSet: Set<String>
    ) -> some View {
        if settings.showReadingActivity {
            ReadingHeatmapCompactCard {
                showReadingHeatmap = true
            }
            .disabled(lesson != nil)
            .padding(.horizontal, ChromaSpacing.m)
            .padding(.top, ChromaSpacing.xs)
            .padding(.bottom, 4)
        }

        smartStreamsSection(stats: currentStats)

        Divider()
            .opacity(isDark ? 0.35 : 0.65)
            .padding(.vertical, 6)

        feedsSectionHeader
            .disabled(lesson != nil)

        if isEditingFeeds && sortedFolders.count > 1 {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.caption2.bold())
                    .foregroundStyle(accent.color)
                Text("Drag groups or tap arrows to reorder")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, ChromaSpacing.m)
            .padding(.bottom, 6)
        }

        if !pinnedFeeds.isEmpty {
            pinnedSection(pinnedFeeds: pinnedFeeds, unreadByFeedURL: currentStats.unreadByFeedURL)
        }

        if feeds.isEmpty {
            Button {
                showAddFeed = true
            } label: {
                HStack(spacing: ChromaSpacing.s) {
                    Image(systemName: "plus.circle.fill")
                        .foregroundStyle(accent.color)
                    Text("Subscribe to a Feed…")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                }
                .padding(.horizontal, ChromaSpacing.m)
                .padding(.vertical, ChromaSpacing.s)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            ForEach(Array(sortedFolders.enumerated()), id: \.element) { folderIndex, folder in
                let folderFeeds = (groups[folder] ?? []).sorted { lhs, rhs in
                    let lhsPinned = pinnedSet.contains(lhs.feedURL)
                    let rhsPinned = pinnedSet.contains(rhs.feedURL)
                    if lhsPinned != rhsPinned { return lhsPinned }
                    return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
                }
                folderAccordion(
                    folder: folder,
                    folderIndex: folderIndex,
                    totalFolders: sortedFolders.count,
                    allFolders: sortedFolders,
                    folderFeeds: folderFeeds,
                    unreadByFeedURL: currentStats.unreadByFeedURL,
                    pinnedSet: pinnedSet
                )
            }
        }

        Divider()
            .opacity(isDark ? 0.35 : 0.65)
            .padding(.vertical, 6)

        if guideShowsPlugins ?? settings.showPlugins {
            drawerUtilityRow(
                title: "Chrome Plugins",
                systemImage: "puzzlepiece.extension",
                badgeCount: manager.enabledRecords.count,
                badgeAccent: ChromaPalette.emerald
            ) {
                closeAndRun { onSelectTab("plugins") }
            }
        }

        drawerUtilityRow(
            title: "Settings",
            systemImage: "gearshape",
            badgeCount: 0,
            badgeAccent: accent.color
        ) {
            closeAndRun { onSelectTab("settings") }
        }
    }

    private var drawerBackground: some View {
        Rectangle()
            .fill(lesson != nil || surfaceStyle == .solid ? drawerFill : drawerFill.opacity(isDark ? 0.96 : 0.94))
            .ignoresSafeArea()
            .shadow(color: Color.black.opacity(isDark ? 0.45 : 0.16), radius: 22, x: 6, y: 0)
    }

    private var profileHeader: some View {
        let active = profileManager.activeProfile
        return Button {
            withAnimation(.snappy(duration: 0.22)) {
                isProfileDropdownOpen.toggle()
            }
        } label: {
            HStack(spacing: ChromaSpacing.s) {
                ProfileAvatarView(profile: active, size: 42)

                VStack(alignment: .leading, spacing: 2) {
                    Text(active.name)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(feeds.count) \(feeds.count == 1 ? "feed" : "feeds") · \(profileManager.profiles.count) \(profileManager.profiles.count == 1 ? "profile" : "profiles")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.down")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isProfileDropdownOpen ? 180 : 0))
            }
            .padding(.horizontal, ChromaSpacing.m)
            .padding(.vertical, ChromaSpacing.s)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Switch Reading Profile (\(active.name))")
    }

    private var profileDropdownTray: some View {
        VStack(spacing: 2) {
            ForEach(profileManager.profiles) { profile in
                let isCurrent = profile.id == profileManager.activeProfileID
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        profileManager.select(profile)
                        isProfileDropdownOpen = false
                    }
                } label: {
                    HStack(spacing: ChromaSpacing.s) {
                        ProfileAvatarView(profile: profile, size: 28)
                        Text(profile.name)
                            .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer()
                        if isCurrent {
                            Image(systemName: "checkmark")
                                .font(.caption.bold())
                                .foregroundStyle(profile.accentStyle.color)
                        }
                    }
                    .padding(.horizontal, ChromaSpacing.m)
                    .padding(.vertical, 8)
                    .background(isCurrent ? profile.accentStyle.color.opacity(0.10) : Color.clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: ChromaSpacing.xs) {
                Button {
                    isProfileDropdownOpen = false
                    profileManager.presentedSheetMode = .createBlank
                } label: {
                    Label("Blank Profile", systemImage: "person.crop.circle.badge.plus")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    isProfileDropdownOpen = false
                    profileManager.presentedSheetMode = .manage
                } label: {
                    Label("Manage", systemImage: "slider.horizontal.3")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, ChromaSpacing.m)
            .padding(.vertical, ChromaSpacing.xs)
        }
        .padding(.bottom, ChromaSpacing.xs)
        .background(isDark ? Color.white.opacity(0.035) : Color.black.opacity(0.03))
    }

    private func smartStreamsSection(stats: DrawerArticleStats) -> some View {
        VStack(spacing: 0) {
            smartStreamRow(title: "All Articles", systemImage: "newspaper", count: stats.unreadCount, item: .all)
            smartStreamRow(title: "Unread", systemImage: "circle.inset.filled", count: stats.unreadCount, item: .unread)
            smartStreamRow(title: "Today", systemImage: "sun.max", count: stats.todayCount, item: .today)
            smartStreamRow(title: "Bookmarks", systemImage: "bookmark.fill", count: stats.bookmarkCount, item: .saved)
            drawerUtilityRow(title: "Library", systemImage: "square.grid.2x2", badgeCount: 0, badgeAccent: accent.color) {
                closeAndRun { onSelectTab("library") }
            }
        }
        .padding(.vertical, 4)
    }

    private func smartStreamRow(
        title: String,
        systemImage: String,
        count: Int,
        item: WorkspaceSidebarItem
    ) -> some View {
        let isSelected = selection == item
        return Button {
            selectAndClose(item)
        } label: {
            HStack(spacing: 0) {
                Rectangle()
                    .fill(isSelected ? accent.color : Color.clear)
                    .frame(width: 4)

                HStack(spacing: ChromaSpacing.s) {
                    Image(systemName: systemImage)
                        .font(.body)
                        .foregroundStyle(isSelected ? accent.color : .secondary)
                        .frame(width: 24)

                    Text(title)
                        .font(.body.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(.primary)

                    Spacer(minLength: 0)

                    if count > 0 {
                        Text(formattedCount(count))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accent.color)
                    }
                }
                .padding(.leading, ChromaSpacing.s)
                .padding(.trailing, ChromaSpacing.m)
                .padding(.vertical, 11)
            }
            .background(isSelected ? accent.color.opacity(isDark ? 0.14 : 0.10) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(lesson != nil && (item != .saved || lesson?.step != .find))
        .sidebarTarget(.find, active: item == .saved && lesson?.step == .find)
    }

    private func drawerUtilityRow(
        title: String,
        systemImage: String,
        badgeCount: Int,
        badgeAccent: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 0) {
                Color.clear.frame(width: 4)
                HStack(spacing: ChromaSpacing.s) {
                    Image(systemName: systemImage)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .frame(width: 24)
                    Text(title)
                        .font(.body)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    if badgeCount > 0 {
                        Text("\(badgeCount)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(badgeAccent)
                    }
                }
                .padding(.leading, ChromaSpacing.s)
                .padding(.trailing, ChromaSpacing.m)
                .padding(.vertical, 11)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(lesson != nil)
    }

    private var feedsSectionHeader: some View {
        HStack(spacing: ChromaSpacing.xs) {
            Text("Feeds")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            Spacer()

            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    isEditingFeeds.toggle()
                }
            } label: {
                Image(systemName: isEditingFeeds ? "checkmark.circle.fill" : "pencil")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(isEditingFeeds ? ChromaPalette.coral : .secondary)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isEditingFeeds ? "Done Editing Feeds" : "Edit Feeds")

            Button {
                manageGroupTarget = .createNew
            } label: {
                Image(systemName: "folder.badge.plus")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("New Feed Group")

            AddFeedSheetButton {
                Image(systemName: "plus")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(accent.color)
                    .frame(width: 30, height: 30)
                    .background(accent.color.opacity(isDark ? 0.22 : 0.14), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Subscribe to Feed")
        }
        .padding(.horizontal, ChromaSpacing.m)
        .padding(.vertical, ChromaSpacing.xs)
    }

    private func pinnedSection(pinnedFeeds: [Feed], unreadByFeedURL: [String: Int]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: ChromaSpacing.xs) {
                Image(systemName: "pin.fill")
                    .font(.caption.bold())
                    .foregroundStyle(ChromaPalette.starAmber)
                Text("Pinned")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Spacer()
            }
            .padding(.horizontal, ChromaSpacing.m)
            .padding(.top, 4)
            .padding(.bottom, 4)

            ForEach(pinnedFeeds) { feed in
                feedRow(
                    feed,
                    unreadCount: unreadByFeedURL[feed.feedURL] ?? 0,
                    rowKey: "pinned:\(feed.feedURL)",
                    showPinBadge: false
                )
            }

            Divider()
                .opacity(isDark ? 0.28 : 0.45)
                .padding(.top, 4)
        }
    }

    @ViewBuilder
    private func folderAccordion(
        folder: String,
        folderIndex: Int,
        totalFolders: Int,
        allFolders: [String],
        folderFeeds: [Feed],
        unreadByFeedURL: [String: Int],
        pinnedSet: Set<String>
    ) -> some View {
        let folderUnread = folderFeeds.reduce(0) { $0 + (unreadByFeedURL[$1.feedURL] ?? 0) }
        let isCollapsed = collapsedFolders.contains(folder)
        let isFolderSelected = selection == .folder(folder)

        HStack(spacing: 0) {
                Rectangle()
                    .fill(isFolderSelected ? accent.color : Color.clear)
                    .frame(width: 4)

                HStack(spacing: ChromaSpacing.xs) {
                    Button {
                        withAnimation(.snappy(duration: 0.22)) {
                            if isCollapsed {
                                collapsedFolders.remove(folder)
                                if lesson?.step == .expand { lesson?.step = .swipe }
                            } else {
                                collapsedFolders.insert(folder)
                            }
                        }
                    } label: {
                        Image(systemName: isCollapsed ? "chevron.down.circle" : "chevron.up.circle")
                            .font(.system(size: 20, weight: .regular))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isCollapsed ? "Expand \(folder)" : "Collapse \(folder)")
                    .disabled(lesson != nil && (lesson?.step != .expand || folder != lesson?.target?.folder))
                    .sidebarTarget(.expand, active: lesson?.step == .expand && folder == lesson?.target?.folder)

                    Button {
                        selectAndClose(.folder(folder))
                    } label: {
                        HStack(spacing: ChromaSpacing.xs) {
                            Text(folder)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            Spacer(minLength: 0)

                            if !isEditingFeeds && folderUnread > 0 {
                                Text(formattedCount(folderUnread))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(accent.color)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(lesson != nil)

                    if isEditingFeeds {
                        if totalFolders > 1 {
                            Button {
                                withAnimation(.snappy(duration: 0.22)) {
                                    profileManager.moveFolder(folder, offset: -1, within: allFolders)
                                }
                            } label: {
                                Image(systemName: "arrow.up")
                                    .font(.caption.bold())
                                    .foregroundStyle(folderIndex > 0 ? .primary : .tertiary)
                                    .frame(width: 24, height: 24)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(folderIndex == 0)
                            .accessibilityLabel("Move \(folder) Up")

                            Button {
                                withAnimation(.snappy(duration: 0.22)) {
                                    profileManager.moveFolder(folder, offset: 1, within: allFolders)
                                }
                            } label: {
                                Image(systemName: "arrow.down")
                                    .font(.caption.bold())
                                    .foregroundStyle(folderIndex < totalFolders - 1 ? .primary : .tertiary)
                                    .frame(width: 24, height: 24)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(folderIndex >= totalFolders - 1)
                            .accessibilityLabel("Move \(folder) Down")
                        }

                        Button {
                            manageGroupTarget = .editGroup(folder)
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Edit Group \(folder)")

                        if totalFolders > 1 {
                            Image(systemName: "line.3.horizontal")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .padding(.leading, 2)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .padding(.leading, ChromaSpacing.xs)
                .padding(.trailing, ChromaSpacing.m)
                .padding(.vertical, 10)
            }
            .background(isFolderSelected ? accent.color.opacity(isDark ? 0.14 : 0.10) : Color.clear)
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
                    profileManager.moveFolder(from, to: to, within: allFolders)
                }
            )
            .contextMenu {
                if lesson == nil { folderContextMenu(folder, folderIndex, totalFolders, allFolders, folderFeeds) }
            }

            if !isCollapsed {
                ForEach(folderFeeds) { feed in
                    feedRow(
                        feed,
                        unreadCount: unreadByFeedURL[feed.feedURL] ?? 0,
                        rowKey: feed.feedURL,
                        showPinBadge: pinnedSet.contains(feed.feedURL)
                    )
                }
            }

            Divider()
                .opacity(isDark ? 0.28 : 0.45)
    }

    @ViewBuilder
    private func folderContextMenu(_ folder: String, _ folderIndex: Int, _ totalFolders: Int,
                                   _ allFolders: [String], _ folderFeeds: [Feed]) -> some View {
        if folderIndex > 0 {
            Button {
                withAnimation(.snappy(duration: 0.22)) {
                    profileManager.moveFolder(folder, offset: -1, within: allFolders)
                }
            } label: {
                Label("Move Group Up", systemImage: "arrow.up")
            }
        }
        if folderIndex < totalFolders - 1 {
            Button {
                withAnimation(.snappy(duration: 0.22)) {
                    profileManager.moveFolder(folder, offset: 1, within: allFolders)
                }
            } label: {
                Label("Move Group Down", systemImage: "arrow.down")
            }
        }
        if totalFolders > 1 {
            Divider()
        }
        Button {
            markFolderAsRead(folder, feeds: folderFeeds)
        } label: {
            Label("Mark Group as Read", systemImage: "checkmark.circle")
        }
        Divider()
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

    private func feedRow(
        _ feed: Feed,
        unreadCount: Int,
        rowKey: String,
        showPinBadge: Bool
    ) -> some View {
        let isSelected = selection == .feed(feed.feedURL)
        let isActionsOpen = expandedActionFeedURL == rowKey

        return DrawerFeedRowView(
            feed: feed,
            unreadCount: unreadCount,
            unreadLabel: unreadCount > 0 ? formattedCount(unreadCount) : nil,
            isSelected: isSelected,
            isActionsOpen: isActionsOpen,
            isEditingFeeds: isEditingFeeds,
            showPinBadge: showPinBadge,
            isDark: isDark,
            accentColor: accent.color,
            gestureGate: gestureGate,
            onSelect: {
                if let lesson {
                    lesson.revealActions(true)
                } else {
                    selectAndClose(.feed(feed.feedURL))
                }
            },
            onToggleActions: {
                if let lesson, rowKey != lesson.target?.url || lesson.step == .find { return }
                withAnimation(.snappy(duration: 0.22)) {
                    expandedActionFeedURL = isActionsOpen ? nil : rowKey
                }
            },
            onCloseActions: {
                withAnimation(.snappy(duration: 0.2)) {
                    expandedActionFeedURL = nil
                }
            },
            onRequestUnfollow: {
                pendingUnfollowFeed = feed
            },
            contextMenu: {
                if lesson == nil { feedContextMenu(feed) }
            },
            actionTray: {
                feedActionTray(for: feed)
            }
        )
        .disabled(lesson != nil && (rowKey != lesson?.target?.url || lesson?.step == .find))
        .sidebarTarget(.swipe, active: lesson?.step == .swipe && rowKey == lesson?.target?.url)
    }

    private func feedActionTray(for feed: Feed) -> some View {
        let isPinned = profileManager.isFeedPinned(feed.feedURL)

        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                trayActionButton(
                    title: isPinned ? "Unpin" : "Pin",
                    systemImage: isPinned ? "pin.slash.fill" : "pin.fill",
                    tint: isPinned ? ChromaPalette.starAmber : accent.color
                ) {
                    withAnimation(.snappy(duration: 0.22)) {
                        profileManager.togglePin(feedURL: feed.feedURL)
                        expandedActionFeedURL = nil
                    }
                    showToast(isPinned ? "Unpinned \(feed.title)" : "Pinned to top")
                    lesson?.step = .find
                }
                .sidebarTarget(.pin, active: lesson?.step == .pin)

                trayActionButton(
                    title: "Folders",
                    systemImage: "folder.badge.gearshape",
                    tint: accent.color
                ) {
                    expandedActionFeedURL = nil
                    chooseFolderFeed = feed
                }
                .disabled(lesson != nil)

                trayActionButton(
                    title: "Properties",
                    systemImage: "info.circle",
                    tint: accent.color
                ) {
                    expandedActionFeedURL = nil
                    propertiesFeed = feed
                }
                .disabled(lesson != nil)
            }

            HStack(spacing: 8) {
                trayActionButton(
                    title: "Mark Read",
                    systemImage: "checkmark.circle.fill",
                    tint: ChromaPalette.emerald
                ) {
                    withAnimation(.snappy(duration: 0.2)) {
                        expandedActionFeedURL = nil
                    }
                    markFeedAsRead(feed)
                }
                .disabled(lesson != nil)

                if let shareURL = URL(string: feed.feedURL) {
                    ShareLink(item: shareURL, subject: Text(feed.title)) {
                        trayActionLabel(title: "Share", systemImage: "square.and.arrow.up", tint: ChromaPalette.emerald)
                    }
                    .buttonStyle(.plain)
                    .disabled(lesson != nil)
                } else {
                    trayActionButton(title: "Share", systemImage: "square.and.arrow.up", tint: .secondary) {}
                        .disabled(true)
                }

                trayActionButton(
                    title: "Unfollow",
                    systemImage: "trash",
                    tint: ChromaPalette.coral
                ) {
                    expandedActionFeedURL = nil
                    pendingUnfollowFeed = feed
                }
                .disabled(lesson != nil)
            }
        }
        .padding(.horizontal, ChromaSpacing.m)
        .padding(.vertical, 10)
        .background(isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.035))
        .overlay(alignment: .bottom) {
            Divider().opacity(isDark ? 0.35 : 0.5)
        }
    }

    private func trayActionButton(
        title: String,
        systemImage: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            trayActionLabel(title: title, systemImage: systemImage, tint: tint)
        }
        .buttonStyle(.plain)
    }

    private func trayActionLabel(title: String, systemImage: String, tint: Color) -> some View {
        VStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(
            isDark ? Color.white.opacity(0.07) : Color.white.opacity(0.78),
            in: RoundedRectangle(cornerRadius: ChromaRadius.m)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ChromaRadius.m)
                .strokeBorder(isDark ? Color.white.opacity(0.09) : theme.borderColor, lineWidth: 0.75)
        )
    }

    @ViewBuilder
    private func feedContextMenu(_ feed: Feed) -> some View {
        let isPinned = profileManager.isFeedPinned(feed.feedURL)
        Button {
            withAnimation(.snappy(duration: 0.2)) {
                profileManager.togglePin(feedURL: feed.feedURL)
            }
            showToast(isPinned ? "Unpinned \(feed.title)" : "Pinned to top")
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
            showToast("Copied RSS URL")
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
            markFeedAsRead(feed)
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
            Label(
                feed.preferExtensionBrowser ? "Open in Reader Instead" : "Open in Extension Browser",
                systemImage: feed.preferExtensionBrowser ? "doc.text" : "puzzlepiece.extension"
            )
        }

        Divider()

        Button(role: .destructive) {
            pendingUnfollowFeed = feed
        } label: {
            Label("Unfollow", systemImage: "trash")
        }
    }

    private func selectAndClose(_ item: WorkspaceSidebarItem) {
        if let lesson {
            guard item == .saved else { return }
            selection = .saved
            isPresented = false
            lesson.step = .filter
            return
        }
        expandedActionFeedURL = nil
        let shouldSwitch = (selection != item)
        withAnimation(.snappy(duration: 0.22)) {
            isPresented = false
        }
        if shouldSwitch {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(120))
                selection = item
                onSelectTab("stream")
            }
        } else {
            onSelectTab("stream")
        }
    }

    private func closeAndRun(_ action: @escaping () -> Void) {
        expandedActionFeedURL = nil
        withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
            isPresented = false
        }
        action()
    }

    private func markFeedAsRead(_ feed: Feed) {
        let pid = profileID
        let url = feed.feedURL
        let descriptor = FetchDescriptor<Article>(
            predicate: #Predicate { $0.profileID == pid && $0.feedURL == url && !$0.isRead }
        )
        let unread = (try? modelContext.fetch(descriptor)) ?? []
        guard !unread.isEmpty else {
            showToast("Already caught up")
            return
        }
        for article in unread {
            article.isRead = true
        }
        try? modelContext.save()
        refreshDrawerStats()
        showToast("Marked \(unread.count) as read")
    }

    private func markFolderAsRead(_ folder: String, feeds folderFeeds: [Feed]) {
        let pid = profileID
        let feedURLs = Set(folderFeeds.map(\.feedURL))
        guard !feedURLs.isEmpty else { return }
        let descriptor = FetchDescriptor<Article>(
            predicate: #Predicate { $0.profileID == pid && !$0.isRead }
        )
        let unread = ((try? modelContext.fetch(descriptor)) ?? []).filter { feedURLs.contains($0.feedURL) }
        guard !unread.isEmpty else {
            showToast("Already caught up")
            return
        }
        for article in unread {
            article.isRead = true
        }
        try? modelContext.save()
        refreshDrawerStats()
        showToast("Marked \(unread.count) as read")
    }

    private func performUnfollow(_ feed: Feed) {
        let deletedURL = feed.feedURL
        let feedTitle = feed.title
        withAnimation(.snappy(duration: 0.2)) {
            if expandedActionFeedURL == deletedURL || expandedActionFeedURL == "pinned:\(deletedURL)" {
                expandedActionFeedURL = nil
            }
            if selection == .feed(deletedURL) {
                selection = .all
            }
            profileManager.removePin(feedURL: deletedURL)
            modelContext.delete(feed)
            try? modelContext.save()
        }
        refreshDrawerStats()
        showToast("Unfollowed \(feedTitle)")
    }

    private func showToast(_ message: String) {
        withAnimation(.snappy(duration: 0.2)) {
            toastMessage = message
        }
        Task {
            try? await Task.sleep(for: .seconds(1.8))
            withAnimation(.snappy(duration: 0.2)) {
                if toastMessage == message {
                    toastMessage = nil
                }
            }
        }
    }

    private func formattedCount(_ value: Int) -> String {
        value > 999 ? "1000+" : "\(value)"
    }
}

/// Isolated row owning its own `@GestureState` drag offset so swiping never re-renders the entire drawer.
private struct DrawerFeedRowView<MenuContent: View, TrayContent: View>: View {
    let feed: Feed
    let unreadCount: Int
    let unreadLabel: String?
    let isSelected: Bool
    let isActionsOpen: Bool
    let isEditingFeeds: Bool
    let showPinBadge: Bool
    let isDark: Bool
    let accentColor: Color
    let gestureGate: DrawerGestureGate?
    let onSelect: () -> Void
    let onToggleActions: () -> Void
    let onCloseActions: () -> Void
    let onRequestUnfollow: () -> Void
    @ViewBuilder let contextMenu: () -> MenuContent
    @ViewBuilder let actionTray: () -> TrayContent

    private static var dragResistance: Double { 0.55 }

    @State private var dragOffset: CGFloat = 0
    @State private var suppressTapUntil: Date = .distantPast

    /// Hint only reads fully opaque once releasing will actually toggle the tray.
    private var hintOpacity: Double {
        let progress = FeedRowSwipePolicy.commitProgress(
            dx: Double(abs(dragOffset)) / Self.dragResistance,
            isCurrentlyOpen: isActionsOpen
        )
        return progress < 1 ? 0.25 + 0.5 * progress : 1.0
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if dragOffset > 6 {
                    HStack {
                        swipeHint
                            .padding(.leading, 12)
                            .opacity(hintOpacity)
                        Spacer()
                    }
                } else if dragOffset < -6 {
                    HStack {
                        Spacer()
                        swipeHint
                            .padding(.trailing, 12)
                            .opacity(hintOpacity)
                    }
                }

                HStack(spacing: 0) {
                    Rectangle()
                        .fill(isSelected ? accentColor : Color.clear)
                        .frame(width: 4)

                    HStack(spacing: ChromaSpacing.s) {
                        if isEditingFeeds {
                            Button(role: .destructive, action: onRequestUnfollow) {
                                Image(systemName: "minus.circle.fill")
                                    .font(.body)
                                    .foregroundStyle(ChromaPalette.coral)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Unfollow \(feed.title)")
                        }

                        Button {
                            guard dragOffset == 0, Date() >= suppressTapUntil else { return }
                            if isActionsOpen {
                                onCloseActions()
                                return
                            }
                            onSelect()
                        } label: {
                            HStack(spacing: ChromaSpacing.s) {
                                FeedAvatarView(
                                    title: feed.title,
                                    siteURL: feed.siteURL,
                                    feedURL: feed.feedURL,
                                    iconURL: feed.iconURL,
                                    size: 26
                                )
                                Text(feed.title)
                                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                if showPinBadge {
                                    Image(systemName: "pin.fill")
                                        .font(.caption2)
                                        .foregroundStyle(ChromaPalette.starAmber)
                                }

                                Spacer(minLength: 0)

                                if let unreadLabel {
                                    Text(unreadLabel)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(accentColor)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if isEditingFeeds || isActionsOpen {
                            Button(action: onToggleActions) {
                                Image(systemName: isActionsOpen ? "xmark.circle.fill" : "ellipsis.circle")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(isActionsOpen ? "Close Feed Actions" : "Show Feed Actions")
                        }
                    }
                    .padding(.leading, showPinBadge || isEditingFeeds ? 18 : 22)
                    .padding(.trailing, ChromaSpacing.m)
                    .padding(.vertical, 9)
                }
                .background(
                    isActionsOpen
                        ? accentColor.opacity(isDark ? 0.18 : 0.12)
                        : (isSelected ? accentColor.opacity(isDark ? 0.16 : 0.11) : Color.clear)
                )
                .offset(x: dragOffset)
            }
            .contentShape(Rectangle())
            .contextMenu { contextMenu() }

            if isActionsOpen {
                actionTray()
                    .transition(.opacity)
            }
        }
        .clipped()
        .contentShape(Rectangle())
        #if os(iOS)
        .gesture(
            HorizontalPanGesture(
                direction: .any,
                horizontalBias: 1.25,
                onWillBegin: {
                    gestureGate?.isRowSwipeActive = true
                },
                onChanged: { dx, _ in
                    gestureGate?.isRowSwipeActive = true
                    let clamped = max(-64.0, min(64.0, Double(dx) * Self.dragResistance))
                    dragOffset = CGFloat(clamped)
                },
                onEnded: { dx, dy, vx in
                    let predictedDX = Double(dx) + Double(vx) * 0.15
                    let shouldToggle = FeedRowSwipePolicy.shouldToggleActions(
                        dx: Double(dx),
                        dy: Double(dy),
                        predictedDX: predictedDX,
                        isCurrentlyOpen: isActionsOpen
                    )
                    gestureGate?.isRowSwipeActive = false
                    withAnimation(.interactiveSpring(response: 0.26, dampingFraction: 0.86)) {
                        dragOffset = 0
                    }
                    if shouldToggle {
                        suppressTapUntil = Date().addingTimeInterval(0.35)
                        let toggle = onToggleActions
                        DispatchQueue.main.async {
                            toggle()
                        }
                    }
                },
                onCancelled: {
                    gestureGate?.isRowSwipeActive = false
                    withAnimation(.interactiveSpring(response: 0.26, dampingFraction: 0.86)) {
                        dragOffset = 0
                    }
                }
            )
        )
        #endif
        .onChange(of: isActionsOpen) { _, newValue in
            if !newValue {
                gestureGate?.isRowSwipeActive = false
            }
        }
    }

    private var swipeHint: some View {
        HStack(spacing: 4) {
            Image(systemName: isActionsOpen ? "xmark.circle.fill" : "ellipsis.circle.fill")
            Text(isActionsOpen ? "Close" : "Actions")
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(isActionsOpen ? Color.secondary : accentColor)
    }
}

struct FolderReorderDropDelegate: DropDelegate {
    let targetFolder: String
    @Binding var draggedFolder: String?
    let onReorder: (_ from: String, _ to: String) -> Void

    func dropEntered(info: DropInfo) {
        MainActor.assumeIsolated {
            guard let dragged = draggedFolder, dragged != targetFolder else { return }
            withAnimation(.snappy(duration: 0.22)) {
                onReorder(dragged, targetFolder)
            }
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        MainActor.assumeIsolated {
            draggedFolder = nil
        }
        return true
    }
}

#if os(iOS)
enum HorizontalPanDirection {
    case any
    case leftward
    case rightward
}

/// Native UIPanGestureRecognizer wrapper that locks to horizontal pans only in `gestureRecognizerShouldBegin`
/// (using accumulated translation when available, velocity otherwise), ensuring vertical `ScrollView`
/// scrolling is never intercepted or stalled.
struct HorizontalPanGesture: UIGestureRecognizerRepresentable {
    var direction: HorizontalPanDirection = .any
    var horizontalBias: CGFloat = 1.5
    var allowSimultaneous: Bool = false
    var shouldBegin: (() -> Bool)? = nil
    var onWillBegin: (() -> Void)? = nil
    var onChanged: (CGFloat, CGFloat) -> Void
    var onEnded: (CGFloat, CGFloat, CGFloat) -> Void
    var onCancelled: () -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: HorizontalPanGesture

        init(parent: HorizontalPanGesture) {
            self.parent = parent
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if let shouldBegin = parent.shouldBegin, !shouldBegin() {
                return false
            }
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else {
                return false
            }
            let velocity = pan.velocity(in: pan.view)
            let translation = pan.translation(in: pan.view)
            // Instantaneous velocity at recognition time is noisy (thumb arcs often start with a vertical
            // component); prefer the accumulated translation once it is meaningful, else fall back to velocity.
            let useTranslation = hypot(translation.x, translation.y) >= 8
            let sample = useTranslation ? translation : velocity
            switch parent.direction {
            case .leftward:
                if sample.x >= 0 { return false }
            case .rightward:
                if sample.x <= 0 { return false }
            case .any:
                break
            }
            let minimumX: CGFloat = useTranslation ? 4 : 12
            let allowed = abs(sample.x) > abs(sample.y) * parent.horizontalBias && abs(sample.x) > minimumX
            if allowed {
                parent.onWillBegin?()
            }
            return allowed
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            parent.allowSimultaneous
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.parent = self
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let translation = recognizer.translation(in: recognizer.view)
        let velocity = recognizer.velocity(in: recognizer.view)
        switch recognizer.state {
        case .began, .changed:
            context.coordinator.parent.onChanged(translation.x, translation.y)
        case .ended:
            context.coordinator.parent.onEnded(translation.x, translation.y, velocity.x)
        case .cancelled, .failed:
            context.coordinator.parent.onCancelled()
        default:
            break
        }
    }
}
#endif
