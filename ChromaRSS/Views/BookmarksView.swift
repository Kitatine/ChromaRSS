import SwiftUI
import SwiftData
import ChromaRSSCore

struct BookmarksView: View {
    enum KindFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case pages = "Pages"
        case snippets = "Snippets"

        var id: String { rawValue }
    }

    let profileID: String
    var selectedBookmark: Binding<BookmarkItem?>? = nil
    var pushedBookmark: Binding<BookmarkItem?>? = nil
    var onOpenDrawer: (() -> Void)? = nil

    @Environment(\.modelContext) private var modelContext
    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaAccent) private var accent
    @Environment(\.chromaHeadlineDesign) private var headlineDesign
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(SidebarLesson.self) private var lesson: SidebarLesson?
    @Environment(ProfileManager.self) private var profileManager

    @Query private var bookmarks: [BookmarkItem]
    @Query private var starredArticles: [Article]

    init(
        profileID: String = FeedProfile.defaultID,
        selectedBookmark: Binding<BookmarkItem?>? = nil,
        pushedBookmark: Binding<BookmarkItem?>? = nil,
        onOpenDrawer: (() -> Void)? = nil
    ) {
        self.profileID = profileID
        self.selectedBookmark = selectedBookmark
        self.pushedBookmark = pushedBookmark
        self.onOpenDrawer = onOpenDrawer
        let pid = profileID
        _bookmarks = Query(
            filter: #Predicate<BookmarkItem> { $0.profileID == pid },
            sort: \BookmarkItem.createdAt,
            order: .reverse
        )
        _starredArticles = Query(
            filter: #Predicate<Article> { $0.profileID == pid && $0.isStarred },
            sort: \Article.sortDate,
            order: .reverse
        )
    }

    @State private var kindFilter: KindFilter = .all
    @State private var selectedTags: Set<String> = []
    @State private var searchText = ""
    @State private var showAddSheet = false
    @State private var editingBookmark: BookmarkItem?
    @State private var pushedBookmarkState: BookmarkItem?
    @State private var copiedBookmarkID: UUID?
    @State private var hasAppliedLaunchArgs = false

    private struct TagCount: Identifiable {
        let tag: String
        let lowercased: String
        let count: Int
        var id: String { lowercased }
    }

    private var unimportedStarredArticles: [Article] {
        let existingKeys = Set(bookmarks.filter { !$0.isSnippet }.map { QuickBookmarkHelper.canonicalKey(for: $0.url) })
        return starredArticles.filter {
            let key = QuickBookmarkHelper.canonicalKey(for: QuickBookmarkHelper.normalizedURLString(for: $0))
            return !key.isEmpty && !existingKeys.contains(key)
        }
    }

    private var availableTagCounts: [TagCount] {
        var counts: [String: Int] = [:]
        var canonical: [String: String] = [:]
        for item in bookmarks {
            for tag in item.tags {
                let lower = tag.lowercased()
                if canonical[lower] == nil {
                    canonical[lower] = tag
                }
                counts[lower, default: 0] += 1
            }
        }
        return counts
            .map { TagCount(tag: canonical[$0.key] ?? $0.key, lowercased: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                if let target = lesson?.snippetTag?.lowercased(),
                   lhs.lowercased == target || rhs.lowercased == target {
                    return lhs.lowercased == target && rhs.lowercased != target
                }
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.tag.localizedCaseInsensitiveCompare(rhs.tag) == .orderedAscending
            }
    }

    private var filteredBookmarks: [BookmarkItem] {
        bookmarks.filter { item in
            switch kindFilter {
            case .all: break
            case .pages: if item.isSnippet { return false }
            case .snippets: if !item.isSnippet { return false }
            }

            if !selectedTags.isEmpty {
                let itemTagLowers = Set(item.tags.map { $0.lowercased() })
                if !selectedTags.isSubset(of: itemTagLowers) {
                    return false
                }
            }

            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else { return true }
            return item.title.localizedStandardContains(q)
                || item.url.localizedStandardContains(q)
                || (item.sourceName ?? "").localizedStandardContains(q)
                || (item.snippetText ?? "").localizedStandardContains(q)
                || (item.note ?? "").localizedStandardContains(q)
                || item.tags.contains { $0.localizedStandardContains(q) }
        }
    }

    var body: some View {
        let pageCount = bookmarks.filter { !$0.isSnippet }.count
        let snippetCount = bookmarks.filter(\.isSnippet).count
        let tagCounts = availableTagCounts
        let visible = filteredBookmarks

        VStack(spacing: 0) {
            filterHeader(total: bookmarks.count, pages: pageCount, snippets: snippetCount, tagCounts: tagCounts)

            ScrollView {
                LazyVStack(spacing: ChromaSpacing.s) {
                    if !unimportedStarredArticles.isEmpty {
                        importStarredBanner(count: unimportedStarredArticles.count)
                    }

                    if visible.isEmpty {
                        emptyStateView
                            .padding(.top, 42)
                    } else if selectedBookmark == nil && horizontalSizeClass == .regular && visible.count > 1 {
                        LazyVGrid(
                            columns: [
                                GridItem(.flexible(), spacing: ChromaSpacing.s, alignment: .top),
                                GridItem(.flexible(), spacing: ChromaSpacing.s, alignment: .top)
                            ],
                            spacing: ChromaSpacing.s
                        ) {
                            ForEach(visible) { item in
                                bookmarkCard(item)
                                    .contextMenu { if lesson == nil { bookmarkContextMenu(item) } }
                            }
                        }
                    } else {
                        ForEach(visible) { item in
                            bookmarkCard(item)
                                .contextMenu { if lesson == nil { bookmarkContextMenu(item) } }
                        }
                    }
                }
                .padding(.horizontal, ChromaSpacing.m)
                .padding(.vertical, ChromaSpacing.xs)
            }
        }
        .chromaCanvasBackground()
        .navigationTitle("Bookmarks")
        .chromaInlineTitle()
        .searchable(text: $searchText, prompt: "Search bookmarks, snippets, or tags")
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
            }
            ToolbarItem(placement: .chromaTrailing) {
                Button {
                    showAddSheet = true
                } label: {
                    Label("Add URL Bookmark", systemImage: "plus.circle.fill")
                        .labelStyle(.iconOnly)
                        .font(.title3)
                        .foregroundStyle(accent.color)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add URL Bookmark")
                .disabled(lesson != nil)
            }
        }
        .sheet(isPresented: $showAddSheet) {
            AddBookmarkSheet()
        }
        .sheet(item: $editingBookmark) { item in
            AddBookmarkSheet(existingBookmark: item)
        }
        .navigationDestination(item: pushedBookmark ?? $pushedBookmarkState) { item in
            NativeArticleReaderView(bookmark: item)
        }
        .onAppear {
            if lesson == nil { applyLaunchHooksIfNeeded() }
        }
        .onChange(of: kindFilter) { _, _ in updateLesson() }
        .onChange(of: selectedTags) { _, _ in updateLesson() }
        .onChange(of: searchText) { _, _ in updateLesson() }
    }

    private func updateLesson() {
        guard let lesson else { return }
        if kindFilter != .snippets {
            lesson.step = .filter
        } else if !filteredBookmarks.contains(where: { $0.id == lesson.snippetID }) {
            lesson.step = .noMatch
        } else if let tag = lesson.snippetTag, !selectedTags.contains(tag.lowercased()) {
            lesson.step = .tag
        } else {
            lesson.step = .finished
        }
    }

    private func filterHeader(total: Int, pages: Int, snippets: Int, tagCounts: [TagCount]) -> some View {
        VStack(spacing: ChromaSpacing.xs) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: ChromaSpacing.xs) {
                    ForEach(KindFilter.allCases) { kind in
                        let isSelected = kindFilter == kind
                        let count: Int = switch kind {
                        case .all: total
                        case .pages: pages
                        case .snippets: snippets
                        }
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                kindFilter = kind
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text(kind.rawValue)
                                    .font(.caption.weight(.semibold))
                                Text("\(count)")
                                    .font(.caption2.bold())
                                    .foregroundStyle(isSelected ? .white.opacity(0.9) : .secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .chromaPillSurface(theme: theme, isSelected: isSelected)
                        }
                        .buttonStyle(.plain)
                        .guideFocus(lesson?.step == .filter && kind == .snippets)
                    }

                    if !selectedTags.isEmpty || kindFilter != .all || !searchText.isEmpty {
                        Button("Reset Filters") {
                            withAnimation(.snappy(duration: 0.2)) {
                                kindFilter = .all
                                selectedTags.removeAll()
                                searchText = ""
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent.color)
                        .padding(.horizontal, 8)
                        .buttonStyle(.plain)
                        .guideFocus(lesson?.step == .noMatch)
                    }
                }
                .padding(.horizontal, ChromaSpacing.m)
                .padding(.vertical, lesson == nil ? 0 : 6)
            }
            .clipped()
            .padding(.top, ChromaSpacing.xs)

            if !tagCounts.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: ChromaSpacing.xs) {
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                selectedTags.removeAll()
                            }
                        } label: {
                            Label("All Tags", systemImage: "tag")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5)
                                .chromaPillSurface(theme: theme, isSelected: selectedTags.isEmpty)
                        }
                        .buttonStyle(.plain)

                        ForEach(tagCounts) { entry in
                            let isSelected = selectedTags.contains(entry.lowercased)
                            Button {
                                withAnimation(.snappy(duration: 0.2)) {
                                    if isSelected {
                                        selectedTags.remove(entry.lowercased)
                                    } else {
                                        selectedTags.insert(entry.lowercased)
                                    }
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Text("#\(entry.tag)")
                                        .font(.caption.weight(.semibold))
                                    Text("\(entry.count)")
                                        .font(.caption2.bold())
                                        .foregroundStyle(isSelected ? .white.opacity(0.88) : .secondary)
                                }
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5)
                                .chromaPillSurface(theme: theme, isSelected: isSelected)
                            }
                            .buttonStyle(.plain)
                            .disabled(lesson != nil && lesson?.snippetTag?.lowercased() != entry.lowercased)
                            .guideFocus(lesson?.step == .tag && lesson?.snippetTag?.lowercased() == entry.lowercased)
                        }
                    }
                    .padding(.horizontal, ChromaSpacing.m)
                    .padding(.vertical, lesson == nil ? 0 : 6)
                }
                .clipped()
            }
        }
        .padding(.bottom, ChromaSpacing.xs)
    }

    private func importStarredBanner(count: Int) -> some View {
        HStack(spacing: ChromaSpacing.s) {
            Image(systemName: "arrow.down.doc.fill")
                .foregroundStyle(accent.color)
            Text("\(count) starred article\(count == 1 ? "" : "s") from feeds can be imported into Bookmarks.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button("Import") {
                importStarredArticles()
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(ChromaSpacing.s)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.m)
    }

    private func bookmarkCard(_ item: BookmarkItem) -> some View {
        let isSelected = selectedBookmark?.wrappedValue?.id == item.id
        return VStack(alignment: .leading, spacing: ChromaSpacing.s) {
            HStack(spacing: ChromaSpacing.xs) {
                FeedAvatarView(
                    title: item.sourceName ?? item.displayHost,
                    siteURL: item.url,
                    feedURL: item.url,
                    iconURL: nil,
                    size: 24
                )

                VStack(alignment: .leading, spacing: 1) {
                    Text(item.sourceName?.nilIfEmpty ?? item.displayHost)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(item.displayHost)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if item.isSnippet {
                    Label("Snippet", systemImage: "quote.opening")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accent.color)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(accent.color.opacity(0.14), in: Capsule())
                }

                Text(CompactDateFormatter.relativeString(from: item.createdAt))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Button {
                openBookmark(item)
            } label: {
                VStack(alignment: .leading, spacing: ChromaSpacing.xs) {
                    Text(item.title)
                        .font(.headline.weight(.bold))
                        .fontDesign(headlineDesign.fontDesign)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(3)

                    if let snippet = item.snippetText?.nilIfEmpty {
                        HStack(alignment: .top, spacing: ChromaSpacing.xs) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(accent.color)
                                .frame(width: 3.5)
                            Text("“\(snippet)”")
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .lineLimit(5)
                                .multilineTextAlignment(.leading)
                        }
                        .padding(ChromaSpacing.s)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme.elevatedColor, in: RoundedRectangle(cornerRadius: ChromaRadius.m))
                    }

                    if let note = item.note?.nilIfEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "note.text")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(note)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: ChromaSpacing.xs) {
                if !item.tags.isEmpty {
                    let visibleTags = Array(item.tags.prefix(4))
                    let overflowCount = item.tags.count - visibleTags.count
                    HStack(spacing: 6) {
                        ForEach(visibleTags, id: \.self) { tag in
                            let lower = tag.lowercased()
                            let tagActive = selectedTags.contains(lower)
                            Button {
                                withAnimation(.snappy(duration: 0.2)) {
                                    if tagActive {
                                        selectedTags.remove(lower)
                                    } else {
                                        selectedTags.insert(lower)
                                    }
                                }
                            } label: {
                                Text("#\(tag)")
                                    .font(.caption2.weight(.semibold))
                                    .lineLimit(1)
                                    .foregroundStyle(tagActive ? .white : accent.color)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(
                                        tagActive ? accent.color : accent.color.opacity(0.12),
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                        if overflowCount > 0 {
                            Text("+\(overflowCount)")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Color.secondary.opacity(0.12), in: Capsule())
                        }
                    }
                } else {
                    Text("Untagged")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                Spacer(minLength: 4)

                if let snippet = item.snippetText?.nilIfEmpty {
                    Button {
                        ChromaClipboard.copy(snippet)
                        copiedBookmarkID = item.id
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(1.4))
                            if copiedBookmarkID == item.id {
                                copiedBookmarkID = nil
                            }
                        }
                    } label: {
                        Image(systemName: copiedBookmarkID == item.id ? "checkmark" : "doc.on.doc")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(copiedBookmarkID == item.id ? ChromaPalette.emerald : .secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Copy Snippet")
                }

                Button {
                    editingBookmark = item
                } label: {
                    Image(systemName: "tag")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Edit Tags and Note")
                .disabled(lesson != nil)
            }
        }
        .padding(ChromaSpacing.m)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l)
        .overlay(
            RoundedRectangle(cornerRadius: ChromaRadius.l)
                .strokeBorder(isSelected ? accent.color : Color.clear, lineWidth: 1.5)
        )
    }

    @ViewBuilder
    private func bookmarkContextMenu(_ item: BookmarkItem) -> some View {
        Button {
            openBookmark(item)
        } label: {
            Label("Open in Reader", systemImage: "doc.text.fill")
        }
        Button {
            editingBookmark = item
        } label: {
            Label("Edit Tags & Note…", systemImage: "tag")
        }
        if let snippet = item.snippetText?.nilIfEmpty {
            Button {
                ChromaClipboard.copy(snippet)
            } label: {
                Label("Copy Snippet", systemImage: "quote.opening")
            }
        }
        Button {
            ChromaClipboard.copy(item.url)
        } label: {
            Label("Copy URL", systemImage: "link")
        }
        if let url = item.resolvedURL {
            Button {
                PlatformSupport.openExternalURL(url)
            } label: {
                Label("Open in Safari", systemImage: "safari")
            }
            ShareLink(item: url, subject: Text(item.title)) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
        }
        Divider()
        Button(role: .destructive) {
            deleteBookmark(item)
        } label: {
            Label("Delete Bookmark", systemImage: "trash")
        }
    }

    @ViewBuilder
    private var emptyStateView: some View {
        if !searchText.isEmpty || !selectedTags.isEmpty || kindFilter != .all {
            ContentUnavailableView {
                Label("No Matching Bookmarks", systemImage: "tag.slash")
            } description: {
                Text("Try clearing a tag filter or searching for a different keyword.")
            } actions: {
                Button("Show All Bookmarks") {
                    kindFilter = .all
                    selectedTags.removeAll()
                    searchText = ""
                }
                .buttonStyle(.borderedProminent)
            }
        } else {
            ContentUnavailableView {
                Label("No Bookmarks Yet", systemImage: "bookmark")
            } description: {
                Text("Tap + above to save any URL with tags, or highlight text inside any article to capture snippets.")
            } actions: {
                Button {
                    showAddSheet = true
                } label: {
                    Label("Add URL Bookmark", systemImage: "plus.circle.fill")
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func openBookmark(_ item: BookmarkItem) {
        if let selectedBookmark {
            selectedBookmark.wrappedValue = item
            return
        }
        if let pushedBookmark {
            pushedBookmark.wrappedValue = item
            return
        }
        pushedBookmarkState = item
    }

    private func deleteBookmark(_ item: BookmarkItem) {
        if selectedBookmark?.wrappedValue?.id == item.id {
            selectedBookmark?.wrappedValue = nil
        }
        QuickBookmarkHelper.deleteBookmark(item, in: modelContext)
    }

    private func importStarredArticles() {
        for article in unimportedStarredArticles {
            let normalizedURL = QuickBookmarkHelper.normalizedURLString(for: article)
            QuickBookmarkHelper.upsertPageBookmark(
                url: normalizedURL,
                title: article.title,
                sourceName: article.feed?.title,
                tags: ["Read Later"],
                imageURL: article.imageURL,
                cachedContentHTML: article.contentHTML ?? article.summary,
                createdAt: article.sortDate,
                mergeExistingTags: true,
                profileID: profileID,
                in: modelContext
            )
        }
    }

    private func applyLaunchHooksIfNeeded() {
        guard !hasAppliedLaunchArgs else { return }
        hasAppliedLaunchArgs = true
        QuickBookmarkHelper.mergeDuplicateBookmarks(profileID: profileID, in: modelContext)

        var candidateBookmarks = bookmarks
        if CommandLine.arguments.contains("--sim-seed-bookmarks"), bookmarks.isEmpty {
            let now = Date()
            let demoItems = [
                BookmarkItem(
                    url: "https://developer.apple.com/documentation/webkit/wkwebextensioncontroller",
                    title: "WKWebExtensionController Architecture Notes",
                    sourceName: "Apple Developer",
                    tags: ["Swift", "WebKit"],
                    cachedContentHTML: "<p>WKWebExtensionController manages persistent Manifest V3 contexts, popup sheets, and content scripts inside native iOS and macOS apps.</p>",
                    createdAt: now.addingTimeInterval(-300),
                    profileID: profileID
                ),
                BookmarkItem(
                    url: "https://simonwillison.net/2025/Apr/ai-reader-workflows/",
                    title: "Local-First Bilingual Reading Pipelines",
                    sourceName: "Simon Willison's Weblog",
                    snippetText: "Keeping full-text extraction and translation inside a local loopback reader preserves clean typography without sacrificing browser extensions.",
                    note: "Great pattern for Defuddle + translation plugin pipeline.",
                    tags: ["AI", "Reading", "Swift"],
                    cachedContentHTML: "<p>Keeping full-text extraction and translation inside a local loopback reader preserves clean typography.</p>",
                    createdAt: now.addingTimeInterval(-1400),
                    profileID: profileID
                ),
                BookmarkItem(
                    url: "https://zenn.dev/articles/liquid-glass-rss",
                    title: "iOS 18.4 時代のリーダーUI設計：Liquid Glass とタイポグラフィ",
                    sourceName: "Zenn (日本語)",
                    snippetText: "引用スニペットをタグ付きで保存できると、RSSフィードが単なるタイムラインから個人の知識ベースへ進化します。",
                    tags: ["Design", "AI"],
                    cachedContentHTML: "<p>引用スニペットとタグ管理についての考察。</p>",
                    createdAt: now.addingTimeInterval(-3600),
                    profileID: profileID
                ),
                BookmarkItem(
                    url: "https://daringfireball.net",
                    title: "Daring Fireball — Clean Typography & Indieweb Feeds",
                    sourceName: "Daring Fireball",
                    note: "Minimal linkblog aesthetic reference",
                    tags: ["Design", "Reading"],
                    createdAt: now.addingTimeInterval(-7200),
                    profileID: profileID
                )
            ]
            for demo in demoItems {
                modelContext.insert(demo)
            }
            try? modelContext.save()
            candidateBookmarks = demoItems
        }

        if let tag = AppSettings.launchValue("--sim-bookmark-tag") {
            selectedTags.insert(tag.lowercased())
        }

        if CommandLine.arguments.contains("--sim-open-add-bookmark") {
            showAddSheet = true
        }

        if let query = AppSettings.launchValue("--sim-open-bookmark"),
           let match = candidateBookmarks.first(where: {
               $0.title.localizedCaseInsensitiveContains(query) || $0.url.localizedCaseInsensitiveContains(query)
           }) {
            openBookmark(match)
        }
    }
}

#Preview {
    NavigationStack {
        BookmarksView()
    }
    .chromaPreviewEnvironment()
}
