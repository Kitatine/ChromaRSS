import SwiftUI
import SwiftData

enum ManageGroupTarget: Identifiable, Hashable {
    case createNew
    case createNewForFeed(String)
    case editGroup(String)

    var id: String {
        switch self {
        case .createNew: "createNew"
        case .createNewForFeed(let url): "createNew:\(url)"
        case .editGroup(let name): "edit:\(name)"
        }
    }
}

struct ManageGroupSheet: View {
    let target: ManageGroupTarget

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaAccent) private var accent
    @Environment(ProfileManager.self) private var profileManager
    @Query(sort: \Feed.title) private var allFeeds: [Feed]

    private var feeds: [Feed] {
        let pid = profileManager.activeProfileID
        return allFeeds.filter { $0.profileID == pid }
    }

    @State private var groupName = ""
    @State private var selectedFeedURLs: Set<String> = []
    @State private var hasLoadedInitialState = false
    @FocusState private var isNameFocused: Bool

    private var suggestions: [String] {
        var seen: Set<String> = []
        var items: [String] = []
        for candidate in ["Tech", "Foreign Language", "News", "AI", "Design"] + FeedGrouping.existingFolderNames(from: feeds) {
            if seen.insert(candidate).inserted {
                items.append(candidate)
            }
        }
        return items
    }

    private var trimmedGroupName: String {
        groupName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isEditingExistingGroup: String? {
        if case .editGroup(let existing) = target, existing != FeedGrouping.ungroupedName {
            return existing
        }
        return nil
    }

    private var canSave: Bool {
        !trimmedGroupName.isEmpty && (isEditingExistingGroup != nil || !selectedFeedURLs.isEmpty)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: ChromaSpacing.l) {
                    nameCard
                    feedsSelectionCard
                    if let existing = isEditingExistingGroup {
                        dangerCard(existingName: existing)
                    }
                }
                .padding(ChromaSpacing.m)
            }
            .chromaCanvasBackground()
            .navigationTitle(isEditingExistingGroup == nil ? "New Feed Group" : "Edit Feed Group")
            .chromaInlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { saveGroup() }
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                }
            }
            .onAppear {
                guard !hasLoadedInitialState else { return }
                hasLoadedInitialState = true
                switch target {
                case .createNew:
                    groupName = ""
                    selectedFeedURLs = []
                    isNameFocused = true
                case .createNewForFeed(let feedURL):
                    groupName = ""
                    selectedFeedURLs = [feedURL]
                    isNameFocused = true
                case .editGroup(let existing):
                    groupName = existing == FeedGrouping.ungroupedName ? "" : existing
                    selectedFeedURLs = Set(
                        feeds
                            .filter { FeedGrouping.folderName(for: $0) == existing }
                            .map(\.feedURL)
                    )
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 540)
        #else
        .presentationDetents([.large])
        #endif
    }

    private var nameCard: some View {
        VStack(alignment: .leading, spacing: ChromaSpacing.s) {
            Text("Group Name")
                .font(.headline)
            Text("Feeds inside this group can be viewed cleanly on their own without mixing in other groups.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            HStack(spacing: ChromaSpacing.xs) {
                Image(systemName: "folder.fill")
                    .foregroundStyle(accent.color)
                TextField("Group name", text: $groupName, prompt: Text("e.g. Group 1, Tech, AI News"))
                    .textFieldStyle(.plain)
                    .focused($isNameFocused)
                    .onSubmit {
                        if canSave {
                            saveGroup()
                        }
                    }
            }
            .padding(.horizontal, ChromaSpacing.s)
            .padding(.vertical, 10)
            .background(theme.elevatedColor.opacity(0.75), in: RoundedRectangle(cornerRadius: ChromaRadius.m))
            .overlay(
                RoundedRectangle(cornerRadius: ChromaRadius.m)
                    .strokeBorder(theme.borderColor, lineWidth: 1)
            )

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: ChromaSpacing.xs) {
                    ForEach(suggestions, id: \.self) { name in
                        let isSelected = groupName == name
                        Button {
                            groupName = name
                        } label: {
                            Text(name)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .chromaPillSurface(theme: theme, isSelected: isSelected)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(ChromaSpacing.m)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l)
    }

    private var feedsSelectionCard: some View {
        VStack(alignment: .leading, spacing: ChromaSpacing.s) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Feeds in Group")
                        .font(.headline)
                    Text("\(selectedFeedURLs.count) selected")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if isEditingExistingGroup == nil && selectedFeedURLs.isEmpty {
                        Text("Select at least one feed to create a new group.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Select All") {
                    selectedFeedURLs = Set(feeds.map(\.feedURL))
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Clear") {
                    selectedFeedURLs.removeAll()
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if feeds.isEmpty {
                Text("Subscribe to some feeds first, then organize them into groups here.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, ChromaSpacing.s)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(feeds.enumerated()), id: \.element.id) { index, feed in
                        let isSelected = selectedFeedURLs.contains(feed.feedURL)
                        Button {
                            if isSelected {
                                selectedFeedURLs.remove(feed.feedURL)
                            } else {
                                selectedFeedURLs.insert(feed.feedURL)
                            }
                        } label: {
                            HStack(spacing: ChromaSpacing.s) {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(isSelected ? accent.color : .secondary)

                                FeedAvatarView(title: feed.title, siteURL: feed.siteURL, feedURL: feed.feedURL, iconURL: feed.iconURL, size: 28)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(feed.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if let folder = feed.folderName?.nilIfEmpty {
                                        Text("Currently in \(folder)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, ChromaSpacing.xs)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if index < feeds.count - 1 {
                            Divider().padding(.leading, 40)
                        }
                    }
                }
            }
        }
        .padding(ChromaSpacing.m)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l)
    }

    private func dangerCard(existingName: String) -> some View {
        VStack(alignment: .leading, spacing: ChromaSpacing.s) {
            Text("Group Actions")
                .font(.headline)

            Button {
                for feed in feeds where FeedGrouping.folderName(for: feed) == existingName {
                    feed.folderName = nil
                }
                try? modelContext.save()
                dismiss()
            } label: {
                Label("Ungroup Feeds (Keep Subscriptions)", systemImage: "folder.badge.minus")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            Button(role: .destructive) {
                for feed in feeds where FeedGrouping.folderName(for: feed) == existingName {
                    modelContext.delete(feed)
                }
                try? modelContext.save()
                dismiss()
            } label: {
                Label("Delete Group & Unsubscribe All Feeds", systemImage: "trash")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
        .padding(ChromaSpacing.m)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l)
    }

    private func saveGroup() {
        let name = trimmedGroupName
        guard !name.isEmpty else { return }
        for feed in feeds {
            if selectedFeedURLs.contains(feed.feedURL) {
                feed.folderName = name
            } else if case .editGroup(let existing) = target,
                      FeedGrouping.folderName(for: feed) == existing {
                feed.folderName = nil
            }
        }
        if case .editGroup(let existing) = target, existing != name {
            profileManager.renameFolderInOrder(from: existing, to: name)
        }
        try? modelContext.save()
        dismiss()
    }
}
