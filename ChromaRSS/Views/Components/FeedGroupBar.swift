import SwiftUI

enum FeedGrouping {
    static let ungroupedName = "Ungrouped"

    static func folderName(for feed: Feed?) -> String {
        feed?.folderName?.nilIfEmpty ?? ungroupedName
    }

    static func sortedFolderNames(from names: some Collection<String>, preferredOrder: [String] = []) -> [String] {
        var seen: Set<String> = []
        let unique = names.filter { seen.insert($0).inserted }
        var rankByName: [String: Int] = [:]
        for (idx, name) in preferredOrder.enumerated() where rankByName[name] == nil {
            rankByName[name] = idx
        }
        return unique.sorted { lhs, rhs in
            let lRank = rankByName[lhs]
            let rRank = rankByName[rhs]
            if let lRank, let rRank {
                return lRank < rRank
            }
            if lRank != nil { return true }
            if rRank != nil { return false }
            if lhs == ungroupedName && rhs != ungroupedName { return false }
            if rhs == ungroupedName && lhs != ungroupedName { return true }
            return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }
    }

    static func groupedFeeds(from feeds: [Feed], preferredOrder: [String] = []) -> [(name: String, feeds: [Feed])] {
        let grouped = Dictionary(grouping: feeds) { folderName(for: $0) }
        return sortedFolderNames(from: grouped.keys, preferredOrder: preferredOrder)
            .map { ($0, grouped[$0] ?? []) }
    }

    static func existingFolderNames(from feeds: [Feed]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for feed in feeds {
            if let folder = feed.folderName?.nilIfEmpty, seen.insert(folder).inserted {
                result.append(folder)
            }
        }
        return result.sorted()
    }
}

struct FeedGroupBar: View {
    let feeds: [Feed]
    @Binding var selectedGroup: String?
    @Binding var selectedFeedURL: String?
    var onManageGroup: (ManageGroupTarget) -> Void
    var onMoveFeed: (Feed, String?) -> Void
    var onDeleteFeed: (Feed) -> Void

    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaAccent) private var accent
    @Environment(ProfileManager.self) private var profileManager

    var body: some View {
        let groups = FeedGrouping.groupedFeeds(from: feeds, preferredOrder: profileManager.activeFolderOrder)

        VStack(spacing: ChromaSpacing.xxs) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: ChromaSpacing.xs) {
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                selectedGroup = nil
                                selectedFeedURL = nil
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "tray.full.fill")
                                    .font(.caption)
                                Text("All")
                                countBadge(feeds.count, isSelected: selectedGroup == nil)
                            }
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .chromaPillSurface(theme: theme, isSelected: selectedGroup == nil)
                        }
                        .buttonStyle(.plain)
                        .id("all")

                        ForEach(groups, id: \.name) { group in
                            let isSelected = selectedGroup == group.name
                            Button {
                                withAnimation(.snappy(duration: 0.2)) {
                                    selectedGroup = group.name
                                    selectedFeedURL = nil
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "folder.fill")
                                        .font(.caption)
                                        .foregroundStyle(isSelected ? Color.white : accent.color)
                                    Text(group.name)
                                    countBadge(group.feeds.count, isSelected: isSelected)
                                }
                                .font(.subheadline.weight(.medium))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .chromaPillSurface(theme: theme, isSelected: isSelected)
                            }
                            .buttonStyle(.plain)
                            .id("group:\(group.name)")
                            .contextMenu {
                                Button {
                                    onManageGroup(.editGroup(group.name))
                                } label: {
                                    Label("Edit Feeds in \"\(group.name)\"", systemImage: "slider.horizontal.3")
                                }
                            }
                        }

                        Button {
                            onManageGroup(.createNew)
                        } label: {
                            Label("Group", systemImage: "folder.badge.plus")
                                .font(.subheadline.weight(.medium))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .chromaPillSurface(theme: theme, isSelected: false)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Create Feed Group")
                    }
                    .padding(.horizontal, ChromaSpacing.m)
                    .padding(.vertical, ChromaSpacing.xs)
                }
                .clipped()
                .onAppear {
                    if let selectedGroup {
                        proxy.scrollTo("group:\(selectedGroup)", anchor: .center)
                    }
                }
                .onChange(of: selectedGroup) { _, newValue in
                    withAnimation(.snappy(duration: 0.2)) {
                        proxy.scrollTo(newValue.map { "group:\($0)" } ?? "all", anchor: .center)
                    }
                }
            }

            if let groupName = selectedGroup {
                let groupFeeds = feeds.filter { FeedGrouping.folderName(for: $0) == groupName }
                GroupFeedsChipStrip(
                    groupName: groupName,
                    groupFeeds: groupFeeds,
                    allFolderNames: FeedGrouping.existingFolderNames(from: feeds),
                    selectedFeedURL: $selectedFeedURL,
                    onEditGroup: { onManageGroup(.editGroup(groupName)) },
                    onMoveFeed: onMoveFeed,
                    onDeleteFeed: onDeleteFeed
                )
            }
        }
    }

    private func countBadge(_ count: Int, isSelected: Bool) -> some View {
        Text("\(count)")
            .font(.caption.bold())
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(isSelected ? Color.white.opacity(0.24) : accent.color.opacity(0.14),
                        in: Capsule())
    }
}

struct GroupFeedsChipStrip: View {
    let groupName: String
    let groupFeeds: [Feed]
    let allFolderNames: [String]
    @Binding var selectedFeedURL: String?
    var onEditGroup: () -> Void
    var onMoveFeed: (Feed, String?) -> Void
    var onDeleteFeed: (Feed) -> Void

    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaAccent) private var accent

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: ChromaSpacing.xs) {
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        selectedFeedURL = nil
                    }
                } label: {
                    Text("All in \(groupName) (\(groupFeeds.count))")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .chromaPillSurface(theme: theme, isSelected: selectedFeedURL == nil)
                }
                .buttonStyle(.plain)

                ForEach(groupFeeds) { feed in
                    let isSelected = selectedFeedURL == feed.feedURL
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            selectedFeedURL = isSelected ? nil : feed.feedURL
                        }
                    } label: {
                        HStack(spacing: 6) {
                            FeedAvatarView(title: feed.title, siteURL: feed.siteURL, feedURL: feed.feedURL, iconURL: feed.iconURL, size: 18)
                            Text(feed.title)
                                .lineLimit(1)
                            if feed.unreadCount > 0 {
                                Text("\(feed.unreadCount)")
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(isSelected ? Color.white.opacity(0.24) : accent.color.opacity(0.14),
                                                in: Capsule())
                            }
                        }
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .chromaPillSurface(theme: theme, isSelected: isSelected)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Menu("Move to Group") {
                            ForEach(allFolderNames, id: \.self) { folder in
                                Button {
                                    onMoveFeed(feed, folder)
                                } label: {
                                    if feed.folderName?.nilIfEmpty == folder {
                                        Label(folder, systemImage: "checkmark")
                                    } else {
                                        Text(folder)
                                    }
                                }
                            }
                            Divider()
                            Button("Remove from Group") {
                                onMoveFeed(feed, nil)
                            }
                        }
                        Divider()
                        Button(role: .destructive) {
                            onDeleteFeed(feed)
                        } label: {
                            Label("Delete Feed", systemImage: "trash")
                        }
                    }
                }

                Button {
                    onEditGroup()
                } label: {
                    Label("Edit Group", systemImage: "slider.horizontal.3")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .chromaPillSurface(theme: theme, isSelected: false)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, ChromaSpacing.m)
            .padding(.bottom, ChromaSpacing.xs)
        }
    }
}
