import SwiftUI
import SwiftData
import ChromaRSSCore

struct BookmarkDraft: Identifiable {
    let id = UUID()
    var url: String = ""
    var title: String = ""
    var sourceName: String? = nil
    var snippetText: String? = nil
    var note: String? = nil
    var tags: [String] = []
    var imageURL: String? = nil
    var cachedContentHTML: String? = nil
    var isSnippetMode: Bool = false
    var linkedArticle: Article? = nil
}

struct AddBookmarkSheet: View {
    var draft: BookmarkDraft = BookmarkDraft()
    var existingBookmark: BookmarkItem? = nil
    var onSaved: ((BookmarkItem) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaAccent) private var accent
    @Environment(ProfileManager.self) private var profileManager

    @Query(sort: \BookmarkItem.createdAt, order: .reverse) private var rawAllBookmarks: [BookmarkItem]

    private var activeProfileID: String {
        existingBookmark?.profileID ?? draft.linkedArticle?.profileID ?? profileManager.activeProfileID
    }

    private var allBookmarks: [BookmarkItem] {
        let pid = activeProfileID
        return rawAllBookmarks.filter { $0.profileID == pid }
    }

    @State private var urlText = ""
    @State private var titleText = ""
    @State private var sourceText = ""
    @State private var snippetText = ""
    @State private var includeSnippet = false
    @State private var noteText = ""
    @State private var tags: [String] = []
    @State private var newTagInput = ""
    @State private var isFetchingMetadata = false
    @State private var fetchStatusMessage: String?
    @State private var errorMessage: String?
    @State private var fetchedContentHTML: String?
    @State private var hasLoadedInitialState = false
    @FocusState private var focusedField: PracticeField?

    private enum PracticeField { case snippet, tagInput, note }

    @Environment(\.isGuidePractice) private var practicing

    private var practiceCue: GuideCue? {
        guard practicing else { return nil }
        if !canSave {
            return GuideCue(message: "Enter the quote you want to keep", symbol: "text.cursor", shade: 0.18)
        }
        if focusedField == .tagInput || focusedField == .note {
            return nil
        }
        if tags.isEmpty {
            return GuideCue(
                message: "Pick a tag, or type your own",
                symbol: "tag",
                shade: 0.35,
                prefersAbove: false,
                alternative: existingBookmark == nil ? "Save without a tag" : "Update now",
                perform: saveBookmark
            )
        }
        return GuideCue(
            message: existingBookmark != nil ? "Tap Update to save changes" : "Tap Save to keep this snippet",
            shade: 0.18,
            prefersAbove: false
        )
    }

    private var sheetTitle: String {
        if existingBookmark != nil {
            return "Edit Bookmark"
        }
        if includeSnippet {
            return "Save Text Snippet"
        }
        if !draft.url.isEmpty {
            return "Bookmark Page"
        }
        return "Add URL Bookmark"
    }

    private var suggestedTags: [String] {
        var counts: [String: Int] = [:]
        var canonicalByLower: [String: String] = [:]
        for item in allBookmarks {
            for tag in item.tags {
                let lower = tag.lowercased()
                if canonicalByLower[lower] == nil {
                    canonicalByLower[lower] = tag
                }
                counts[lower, default: 0] += 1
            }
        }
        var ordered = counts
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key < rhs.key
            }
            .compactMap { canonicalByLower[$0.key] }

        var seenLower = Set(ordered.map { $0.lowercased() })
        for starter in QuickBookmarkHelper.starterTagSuggestions {
            if seenLower.insert(starter.lowercased()).inserted {
                ordered.append(starter)
            }
        }
        return ordered
    }

    var body: some View {
        Group {
            if practicing {
                // Keep Cancel / Save in the same SwiftUI hierarchy as guideSpotlight
                // so UIKit navigation-bar toolbars cannot drop anchor preferences.
                VStack(spacing: 0) {
                    HStack {
                        Button("Cancel") { dismiss() }
                            .frame(minHeight: 44)
                        Spacer()
                        Text(sheetTitle)
                            .font(.headline)
                            .lineLimit(1)
                        Spacer()
                        Button(existingBookmark != nil ? "Update" : "Save") {
                            saveBookmark()
                        }
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                        .padding(.horizontal, 6)
                        .frame(minHeight: 44)
                        .guideFocus(practicing && canSave && !tags.isEmpty)
                    }
                    .padding(.horizontal, ChromaSpacing.m)
                    .padding(.vertical, 6)
                    .background(.regularMaterial)
                    .overlay(alignment: .bottom) { Divider() }

                    sheetScrollContent
                }
                .chromaCanvasBackground()
                .guideSpotlight(practiceCue)
            } else {
                NavigationStack {
                    sheetScrollContent
                        .chromaCanvasBackground()
                        .navigationTitle(sheetTitle)
                        .chromaInlineTitle()
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Cancel") { dismiss() }
                            }
                            ToolbarItem(placement: .confirmationAction) {
                                Button(existingBookmark != nil ? "Update" : "Save") {
                                    saveBookmark()
                                }
                                .fontWeight(.semibold)
                                .disabled(!canSave)
                            }
                        }
                }
            }
        }
        .onAppear {
            populateInitialState()
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 520, minHeight: 540)
        #else
        .presentationDetents([.large])
        #endif
    }

    private var sheetScrollContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ChromaSpacing.m) {
                if practicing {
                    Text(titleText).font(.headline)
                } else {
                    urlAndTitleCard
                }
                if !practicing || draft.isSnippetMode { snippetCard }
                tagsCard
                noteCard

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(ChromaPalette.coral)
                        .padding(ChromaSpacing.s)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(ChromaPalette.coral.opacity(0.12), in: RoundedRectangle(cornerRadius: ChromaRadius.m))
                }
            }
            .padding(ChromaSpacing.m)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
    }

    private var canSave: Bool {
        let trimmedURL = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTitle = titleText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSnippet = snippetText.trimmingCharacters(in: .whitespacesAndNewlines)
        if practicing && draft.isSnippetMode && trimmedSnippet.isEmpty { return false }
        return !trimmedURL.isEmpty || !trimmedTitle.isEmpty || (includeSnippet && !trimmedSnippet.isEmpty)
    }

    private var urlAndTitleCard: some View {
        VStack(alignment: .leading, spacing: ChromaSpacing.s) {
            HStack {
                Label(includeSnippet ? "Source Page" : "Webpage", systemImage: includeSnippet ? "quote.opening" : "bookmark.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(accent.color)
                Spacer()
                if let existing = existingBookmark, existing.isSnippet {
                    Text("Snippet Bookmark")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(accent.color.opacity(0.14), in: Capsule())
                        .foregroundStyle(accent.color)
                }
            }

            HStack(spacing: ChromaSpacing.xs) {
                Image(systemName: "link")
                    .foregroundStyle(.secondary)
                TextField("URL", text: $urlText, prompt: Text("https://example.com/article"))
                    .textFieldStyle(.plain)
                    .chromaURLField()
                    .onSubmit {
                        Task { await fetchPageMetadata() }
                    }

                if !urlText.isEmpty {
                    Button {
                        urlText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear URL")
                }

                Button {
                    if let pasted = PlatformSupport.clipboardString()?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !pasted.isEmpty {
                        urlText = pasted
                        if titleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Task { await fetchPageMetadata() }
                        }
                    }
                } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, ChromaSpacing.s)
            .padding(.vertical, 10)
            .background(theme.elevatedColor, in: RoundedRectangle(cornerRadius: ChromaRadius.m))
            .overlay(
                RoundedRectangle(cornerRadius: ChromaRadius.m)
                    .strokeBorder(theme.borderColor, lineWidth: 1)
            )

            HStack(spacing: ChromaSpacing.xs) {
                Button {
                    Task { await fetchPageMetadata() }
                } label: {
                    HStack(spacing: 6) {
                        if isFetchingMetadata {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "sparkles")
                        }
                        Text(isFetchingMetadata ? "Fetching Info…" : "Fetch Page Title & Content")
                            .font(.caption.weight(.semibold))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isFetchingMetadata)

                if let fetchStatusMessage {
                    Text(fetchStatusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Title")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("Title", text: $titleText, prompt: Text("Article or page title (auto-filled if fetched)"))
                    .textFieldStyle(.plain)
                    .padding(.horizontal, ChromaSpacing.s)
                    .padding(.vertical, 10)
                    .background(theme.elevatedColor, in: RoundedRectangle(cornerRadius: ChromaRadius.m))
                    .overlay(
                        RoundedRectangle(cornerRadius: ChromaRadius.m)
                            .strokeBorder(theme.borderColor, lineWidth: 1)
                    )
            }
        }
        .padding(ChromaSpacing.m)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l)
    }

    private var snippetCard: some View {
        VStack(alignment: .leading, spacing: ChromaSpacing.s) {
            Toggle(isOn: $includeSnippet.animation(.snappy(duration: 0.2))) {
                Label("Include Highlighted Snippet", systemImage: "text.quote")
                    .font(.subheadline.weight(.semibold))
            }
            .disabled(practicing)

            if includeSnippet {
                HStack(alignment: .top, spacing: ChromaSpacing.s) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(accent.color)
                        .frame(width: 4)
                    TextEditor(text: $snippetText)
                        .frame(minHeight: 88, maxHeight: 160)
                        .scrollContentBackground(.hidden)
                        .font(.subheadline)
                        .focused($focusedField, equals: .snippet)
                }
                .padding(ChromaSpacing.s)
                .background(theme.elevatedColor, in: RoundedRectangle(cornerRadius: ChromaRadius.m))
                .overlay(
                    RoundedRectangle(cornerRadius: ChromaRadius.m)
                        .strokeBorder(accent.color.opacity(0.35), lineWidth: 1)
                )
                .guideFocus(practicing && !canSave)

                HStack {
                    Text("Highlighted excerpt saved alongside the page link.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        if let clip = PlatformSupport.clipboardString()?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !clip.isEmpty {
                            snippetText = clip
                        }
                    } label: {
                        Label("Paste Quote", systemImage: "doc.on.clipboard")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(ChromaSpacing.m)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l)
    }

    private var tagsCard: some View {
        VStack(alignment: .leading, spacing: ChromaSpacing.s) {
            HStack {
                Label("Tags", systemImage: "tag.fill")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(tags.count) selected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: ChromaSpacing.xs) {
                        ForEach(tags, id: \.self) { tag in
                            Button {
                                removeTag(tag)
                            } label: {
                                HStack(spacing: 4) {
                                    Text("#\(tag)")
                                        .font(.caption.weight(.semibold))
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption2)
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(accent.color, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            HStack(spacing: ChromaSpacing.xs) {
                TextField("New tag", text: $newTagInput, prompt: Text("Add tags (comma-separated, e.g. AI, Swift)"))
                    .textFieldStyle(.plain)
                    .focused($focusedField, equals: .tagInput)
                    .onSubmit { commitTagInput() }
                Button("Add") {
                    commitTagInput()
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(newTagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, ChromaSpacing.s)
            .padding(.vertical, 9)
            .background(theme.elevatedColor, in: RoundedRectangle(cornerRadius: ChromaRadius.m))
            .overlay(
                RoundedRectangle(cornerRadius: ChromaRadius.m)
                    .strokeBorder(theme.borderColor, lineWidth: 1)
            )

            if !suggestedTags.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Tap to toggle existing & suggested tags")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: ChromaSpacing.xs) {
                            ForEach(Array(suggestedTags.enumerated()), id: \.element) { index, suggestion in
                                let isSelected = containsTag(suggestion)
                                Button {
                                    toggleTag(suggestion)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: isSelected ? "checkmark" : "plus")
                                            .font(.caption2.bold())
                                        Text(suggestion)
                                            .font(.caption.weight(.medium))
                                    }
                                    .foregroundStyle(isSelected ? accent.color : .primary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(
                                        isSelected ? accent.color.opacity(0.14) : theme.elevatedColor,
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(isSelected ? accent.color.opacity(0.55) : theme.borderColor, lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                                .guideFocus(practicing && canSave && tags.isEmpty && index == 0)
                            }
                        }
                        .padding(.vertical, practicing ? 4 : 0)
                        .padding(.horizontal, practicing ? 2 : 0)
                    }
                }
            }
        }
        .padding(ChromaSpacing.m)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l)
    }

    private var noteCard: some View {
        VStack(alignment: .leading, spacing: ChromaSpacing.xs) {
            Label("Personal Note (Optional)", systemImage: "note.text")
                .font(.subheadline.weight(.semibold))
            TextField("Note", text: $noteText, prompt: Text("Why you saved this or quick takeaway…"), axis: .vertical)
                .lineLimit(2...5)
                .textFieldStyle(.plain)
                .focused($focusedField, equals: .note)
                .padding(ChromaSpacing.s)
                .background(theme.elevatedColor, in: RoundedRectangle(cornerRadius: ChromaRadius.m))
                .overlay(
                    RoundedRectangle(cornerRadius: ChromaRadius.m)
                        .strokeBorder(theme.borderColor, lineWidth: 1)
                )
        }
        .padding(ChromaSpacing.m)
        .chromaCardSurface(theme: theme, cornerRadius: ChromaRadius.l)
    }

    private func populateInitialState() {
        guard !hasLoadedInitialState else { return }
        hasLoadedInitialState = true
        if let existing = existingBookmark {
            urlText = existing.url
            titleText = existing.title
            sourceText = existing.sourceName ?? ""
            snippetText = existing.snippetText ?? ""
            includeSnippet = existing.isSnippet
            noteText = existing.note ?? ""
            tags = existing.tags
            fetchedContentHTML = existing.cachedContentHTML
        } else {
            urlText = draft.url
            titleText = draft.title
            sourceText = draft.sourceName ?? ""
            snippetText = draft.snippetText ?? ""
            includeSnippet = draft.isSnippetMode || !(draft.snippetText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            noteText = draft.note ?? ""
            tags = BookmarkTagCodec.normalize(draft.tags)
            fetchedContentHTML = draft.cachedContentHTML
        }
    }

    private func containsTag(_ candidate: String) -> Bool {
        let target = candidate.lowercased()
        return tags.contains { $0.lowercased() == target }
    }

    private func toggleTag(_ candidate: String) {
        if containsTag(candidate) {
            removeTag(candidate)
        } else {
            tags = BookmarkTagCodec.normalize(tags + [candidate])
        }
    }

    private func removeTag(_ candidate: String) {
        let target = candidate.lowercased()
        tags.removeAll { $0.lowercased() == target }
    }

    private func commitTagInput() {
        let parsed = BookmarkTagCodec.parseInput(newTagInput)
        guard !parsed.isEmpty else { return }
        tags = BookmarkTagCodec.normalize(tags + parsed)
        newTagInput = ""
    }

    private func fetchPageMetadata() async {
        let raw = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !isFetchingMetadata, let resolved = FeedDiscovery.normalizedURL(from: raw) else {
            fetchStatusMessage = "Enter a valid http/https URL first."
            return
        }
        urlText = resolved.absoluteString
        isFetchingMetadata = true
        fetchStatusMessage = nil
        errorMessage = nil
        defer { isFetchingMetadata = false }

        if let extracted = await ArticleContentFetcher.fetchExtractedArticle(from: resolved) {
            if let extractedTitle = extracted.title?.nilIfEmpty {
                titleText = extractedTitle
            }
            if sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sourceText = extracted.domain ?? resolved.host ?? ""
            }
            fetchedContentHTML = extracted.contentHTML
            fetchStatusMessage = "Fetched title & readable article"
            return
        }

        // Lightweight <title> fallback if full extraction returned nil.
        var req = URLRequest(url: resolved)
        req.timeoutInterval = 10
        req.setValue(FeedDiscovery.userAgent, forHTTPHeaderField: "User-Agent")
        if let (data, resp) = try? await URLSession.shared.data(for: req),
           let status = (resp as? HTTPURLResponse)?.statusCode,
           (200..<300).contains(status),
           let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
           let extractedTitle = Self.extractHTMLTitle(from: html) {
            titleText = extractedTitle
            if sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sourceText = resolved.host ?? ""
            }
            fetchStatusMessage = "Fetched page title"
        } else {
            fetchStatusMessage = "Could not reach page; you can still save manually."
        }
    }

    private static func extractHTMLTitle(from html: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "(?is)<title[^>]*>(.*?)</title>") else { return nil }
        let ns = html as NSString
        guard let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return nil }
        let raw = ns.substring(with: match.range(at: 1))
        let cleaned = HTMLTextExtractor.plainText(from: raw, maxLength: 180)
        return cleaned.isEmpty ? nil : cleaned
    }

    private func saveBookmark() {
        commitTagInput()
        let rawURL = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedURLString: String
        if let normalized = FeedDiscovery.normalizedURL(from: rawURL) {
            normalizedURLString = normalized.absoluteString
        } else {
            normalizedURLString = rawURL
        }

        let trimmedSnippet = includeSnippet ? snippetText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty : nil
        var resolvedTitle = titleText.trimmingCharacters(in: .whitespacesAndNewlines)
        if resolvedTitle.isEmpty {
            if let host = URL(string: normalizedURLString)?.host, !host.isEmpty {
                resolvedTitle = host
            } else if let trimmedSnippet {
                resolvedTitle = String(trimmedSnippet.prefix(64))
            } else {
                resolvedTitle = "Saved Bookmark"
            }
        }

        let resolvedSource = sourceText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? URL(string: normalizedURLString)?.host
        let resolvedNote = noteText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let finalTags = BookmarkTagCodec.normalize(tags)

        let savedItem: BookmarkItem
        let targetProfileID = activeProfileID
        if let existing = existingBookmark {
            existing.url = normalizedURLString
            existing.canonicalURL = BookmarkMergeLogic.canonicalURLKey(for: normalizedURLString)
            existing.title = resolvedTitle
            existing.sourceName = resolvedSource
            existing.snippetText = trimmedSnippet
            existing.note = resolvedNote
            existing.tags = finalTags
            if let fetchedContentHTML {
                existing.cachedContentHTML = BookmarkMergeLogic.pickBestHTML(
                    existing: existing.cachedContentHTML,
                    incoming: fetchedContentHTML
                )
            }

            if trimmedSnippet == nil {
                let others = QuickBookmarkHelper.findPageBookmarks(
                    for: normalizedURLString,
                    profileID: targetProfileID,
                    in: modelContext
                )
                .filter { $0.id != existing.id }
                for other in others {
                    existing.tags = BookmarkMergeLogic.mergeTags(existing.tags, other.tags)
                    existing.note = BookmarkMergeLogic.mergeNotes(existing.note, other.note)
                    existing.title = BookmarkMergeLogic.pickBestTitle(existing: existing.title, incoming: other.title, url: normalizedURLString)
                    if existing.sourceName?.nilIfEmpty == nil { existing.sourceName = other.sourceName?.nilIfEmpty }
                    if existing.imageURL?.nilIfEmpty == nil { existing.imageURL = other.imageURL?.nilIfEmpty }
                    existing.cachedContentHTML = BookmarkMergeLogic.pickBestHTML(
                        existing: existing.cachedContentHTML,
                        incoming: other.cachedContentHTML
                    )
                    if other.createdAt > existing.createdAt {
                        existing.createdAt = other.createdAt
                    }
                    modelContext.delete(other)
                }
            }
            savedItem = existing
        } else if let trimmedSnippet {
            if let existingSnippet = QuickBookmarkHelper.findSnippetBookmark(
                for: normalizedURLString,
                snippetText: trimmedSnippet,
                profileID: targetProfileID,
                in: modelContext
            ) {
                existingSnippet.title = BookmarkMergeLogic.pickBestTitle(
                    existing: existingSnippet.title,
                    incoming: resolvedTitle,
                    url: normalizedURLString
                )
                existingSnippet.sourceName = resolvedSource ?? existingSnippet.sourceName
                existingSnippet.note = BookmarkMergeLogic.mergeNotes(existingSnippet.note, resolvedNote)
                existingSnippet.tags = BookmarkMergeLogic.mergeTags(existingSnippet.tags, finalTags)
                if existingSnippet.imageURL?.nilIfEmpty == nil { existingSnippet.imageURL = draft.imageURL }
                existingSnippet.cachedContentHTML = BookmarkMergeLogic.pickBestHTML(
                    existing: existingSnippet.cachedContentHTML,
                    incoming: fetchedContentHTML ?? draft.cachedContentHTML
                )
                existingSnippet.createdAt = Date()
                savedItem = existingSnippet
            } else {
                let item = BookmarkItem(
                    url: normalizedURLString,
                    title: resolvedTitle,
                    sourceName: resolvedSource,
                    snippetText: trimmedSnippet,
                    note: resolvedNote,
                    tags: finalTags,
                    imageURL: draft.imageURL,
                    cachedContentHTML: fetchedContentHTML ?? draft.cachedContentHTML,
                    profileID: targetProfileID
                )
                modelContext.insert(item)
                savedItem = item
            }
        } else {
            savedItem = QuickBookmarkHelper.upsertPageBookmark(
                url: normalizedURLString,
                title: resolvedTitle,
                sourceName: resolvedSource,
                note: resolvedNote,
                tags: finalTags,
                imageURL: draft.imageURL,
                cachedContentHTML: fetchedContentHTML ?? draft.cachedContentHTML,
                mergeExistingTags: true,
                profileID: targetProfileID,
                in: modelContext
            )
        }

        // Only an entire-page bookmark should light up the article's bookmark button.
        // Saving an excerpt must also leave an existing page bookmark alone.
        if let linkedArticle = draft.linkedArticle, !savedItem.isSnippet {
            linkedArticle.isStarred = true
        }

        do {
            try modelContext.save()
            onSaved?(savedItem)
            dismiss()
        } catch {
            errorMessage = "Could not save bookmark: \(error.localizedDescription)"
        }
    }
}

#Preview {
    AddBookmarkSheet()
        .chromaPreviewEnvironment()
}
