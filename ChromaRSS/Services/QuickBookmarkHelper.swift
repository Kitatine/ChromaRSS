import Foundation
import SwiftData
import ChromaRSSCore

@MainActor
enum QuickBookmarkHelper {
    static let starterTagSuggestions = ["Read Later", "Tech", "AI", "Design", "Swift"]

    static func normalizedURLString(for article: Article) -> String {
        let raw = article.resolvedURL?.absoluteString ?? article.link
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func canonicalKey(for urlString: String) -> String {
        BookmarkMergeLogic.canonicalURLKey(for: urlString)
    }

    static func findPageBookmarks(
        for urlString: String,
        profileID: String = FeedProfile.defaultID,
        in modelContext: ModelContext
    ) -> [BookmarkItem] {
        let targetKey = canonicalKey(for: urlString)
        guard !targetKey.isEmpty else { return [] }
        let pid = profileID
        let descriptor = FetchDescriptor<BookmarkItem>(
            predicate: #Predicate { $0.profileID == pid && $0.canonicalURL == targetKey },
            sortBy: [SortDescriptor(\BookmarkItem.createdAt, order: .reverse)]
        )
        guard let matched = try? modelContext.fetch(descriptor) else { return [] }
        return matched.filter { !$0.isSnippet }
    }

    static func findPageBookmark(
        for urlString: String,
        profileID: String = FeedProfile.defaultID,
        in modelContext: ModelContext
    ) -> BookmarkItem? {
        findPageBookmarks(for: urlString, profileID: profileID, in: modelContext).first
    }

    static func findSnippetBookmark(
        for urlString: String,
        snippetText: String,
        profileID: String = FeedProfile.defaultID,
        in modelContext: ModelContext
    ) -> BookmarkItem? {
        let targetKey = canonicalKey(for: urlString)
        let targetSnippet = snippetText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !targetSnippet.isEmpty else { return nil }
        let pid = profileID
        let descriptor = FetchDescriptor<BookmarkItem>(
            predicate: #Predicate { $0.profileID == pid && $0.canonicalURL == targetKey },
            sortBy: [SortDescriptor(\BookmarkItem.createdAt, order: .reverse)]
        )
        guard let candidates = try? modelContext.fetch(descriptor) else { return nil }
        return candidates.first { item in
            guard item.isSnippet else { return false }
            let itemSnippet = (item.snippetText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return itemSnippet == targetSnippet
        }
    }

    static func suggestedTags(
        profileID: String = FeedProfile.defaultID,
        in modelContext: ModelContext,
        limit: Int = 12
    ) -> [String] {
        let pid = profileID
        let descriptor = FetchDescriptor<BookmarkItem>(
            predicate: #Predicate { $0.profileID == pid },
            sortBy: [SortDescriptor(\BookmarkItem.createdAt, order: .reverse)]
        )
        let allBookmarks = (try? modelContext.fetch(descriptor)) ?? []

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
        for starter in starterTagSuggestions {
            if seenLower.insert(starter.lowercased()).inserted {
                ordered.append(starter)
            }
        }
        return Array(ordered.prefix(limit))
    }

    @discardableResult
    static func upsertPageBookmark(
        url: String,
        title: String,
        sourceName: String? = nil,
        note: String? = nil,
        tags: [String] = [],
        imageURL: String? = nil,
        cachedContentHTML: String? = nil,
        createdAt: Date = Date(),
        mergeExistingTags: Bool = true,
        profileID: String = FeedProfile.defaultID,
        in modelContext: ModelContext
    ) -> BookmarkItem {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = findPageBookmarks(for: trimmedURL, profileID: profileID, in: modelContext)

        if let primary = matches.first {
            var mergedTags = mergeExistingTags ? primary.tags : []
            var mergedNote = primary.note
            var mergedTitle = primary.title
            var mergedSource = primary.sourceName
            var mergedImage = primary.imageURL
            var mergedHTML = primary.cachedContentHTML
            var latestDate = primary.createdAt

            for duplicate in matches.dropFirst() {
                mergedTags = BookmarkMergeLogic.mergeTags(mergedTags, duplicate.tags)
                mergedNote = BookmarkMergeLogic.mergeNotes(mergedNote, duplicate.note)
                mergedTitle = BookmarkMergeLogic.pickBestTitle(existing: mergedTitle, incoming: duplicate.title, url: trimmedURL)
                if mergedSource?.nilIfEmpty == nil { mergedSource = duplicate.sourceName?.nilIfEmpty }
                if mergedImage?.nilIfEmpty == nil { mergedImage = duplicate.imageURL?.nilIfEmpty }
                mergedHTML = BookmarkMergeLogic.pickBestHTML(existing: mergedHTML, incoming: duplicate.cachedContentHTML)
                if duplicate.createdAt > latestDate { latestDate = duplicate.createdAt }
                modelContext.delete(duplicate)
            }

            let resolvedURL = primary.url.nilIfEmpty ?? trimmedURL
            primary.url = resolvedURL
            primary.canonicalURL = canonicalKey(for: resolvedURL)
            primary.title = BookmarkMergeLogic.pickBestTitle(existing: mergedTitle, incoming: title, url: trimmedURL)
            primary.sourceName = sourceName?.nilIfEmpty ?? mergedSource?.nilIfEmpty
            primary.note = BookmarkMergeLogic.mergeNotes(mergedNote, note)
            primary.tags = mergeExistingTags
                ? BookmarkMergeLogic.mergeTags(mergedTags, tags)
                : BookmarkMergeLogic.mergeTags([], tags)
            primary.imageURL = imageURL?.nilIfEmpty ?? mergedImage?.nilIfEmpty
            primary.cachedContentHTML = BookmarkMergeLogic.pickBestHTML(existing: mergedHTML, incoming: cachedContentHTML)
            primary.createdAt = max(latestDate, createdAt)

            try? modelContext.save()
            return primary
        }

        let item = BookmarkItem(
            url: trimmedURL,
            title: title,
            sourceName: sourceName,
            note: note,
            tags: BookmarkMergeLogic.mergeTags([], tags),
            imageURL: imageURL,
            cachedContentHTML: cachedContentHTML,
            createdAt: createdAt,
            profileID: profileID
        )
        modelContext.insert(item)
        try? modelContext.save()
        return item
    }

    @discardableResult
    static func mergeDuplicateBookmarks(
        profileID: String = FeedProfile.defaultID,
        in modelContext: ModelContext
    ) -> Int {
        let pid = profileID
        let descriptor = FetchDescriptor<BookmarkItem>(
            predicate: #Predicate { $0.profileID == pid },
            sortBy: [SortDescriptor(\BookmarkItem.createdAt, order: .reverse)]
        )
        guard let all = try? modelContext.fetch(descriptor), all.count > 1 else { return 0 }

        var pageGroups: [String: [BookmarkItem]] = [:]
        var snippetGroups: [String: [BookmarkItem]] = [:]

        for item in all {
            let key = item.canonicalURL.isEmpty ? canonicalKey(for: item.url) : item.canonicalURL
            if item.canonicalURL.isEmpty { item.canonicalURL = key }
            if item.isSnippet {
                let snippetKey = (item.snippetText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !key.isEmpty, !snippetKey.isEmpty else { continue }
                snippetGroups["\(key)||\(snippetKey)", default: []].append(item)
            } else {
                guard !key.isEmpty else { continue }
                pageGroups[key, default: []].append(item)
            }
        }

        var mergedCount = 0
        for group in Array(pageGroups.values) + Array(snippetGroups.values) {
            guard group.count > 1, let primary = group.first else { continue }
            var mergedTags = primary.tags
            var mergedNote = primary.note
            var mergedTitle = primary.title
            var mergedSource = primary.sourceName
            var mergedImage = primary.imageURL
            var mergedHTML = primary.cachedContentHTML
            var latestDate = primary.createdAt

            for duplicate in group.dropFirst() {
                mergedTags = BookmarkMergeLogic.mergeTags(mergedTags, duplicate.tags)
                mergedNote = BookmarkMergeLogic.mergeNotes(mergedNote, duplicate.note)
                mergedTitle = BookmarkMergeLogic.pickBestTitle(existing: mergedTitle, incoming: duplicate.title, url: primary.url)
                if mergedSource?.nilIfEmpty == nil { mergedSource = duplicate.sourceName?.nilIfEmpty }
                if mergedImage?.nilIfEmpty == nil { mergedImage = duplicate.imageURL?.nilIfEmpty }
                mergedHTML = BookmarkMergeLogic.pickBestHTML(existing: mergedHTML, incoming: duplicate.cachedContentHTML)
                if duplicate.createdAt > latestDate { latestDate = duplicate.createdAt }
                modelContext.delete(duplicate)
                mergedCount += 1
            }

            primary.tags = mergedTags
            primary.note = mergedNote
            primary.title = mergedTitle
            primary.sourceName = mergedSource
            primary.imageURL = mergedImage
            primary.cachedContentHTML = mergedHTML
            primary.createdAt = latestDate
        }

        if mergedCount > 0 {
            try? modelContext.save()
        }
        return mergedCount
    }

    static func deleteBookmark(_ bookmark: BookmarkItem, in modelContext: ModelContext) {
        if !bookmark.isSnippet {
            let key = canonicalKey(for: bookmark.url)
            let pid = bookmark.profileID
            let starred = (try? modelContext.fetch(
                FetchDescriptor<Article>(predicate: #Predicate { $0.profileID == pid && $0.isStarred })
            )) ?? []
            for article in starred where !key.isEmpty && canonicalKey(for: normalizedURLString(for: article)) == key {
                article.isStarred = false
            }
        }
        modelContext.delete(bookmark)
        try? modelContext.save()
    }

    static func removePageBookmarks(for article: Article, in modelContext: ModelContext) {
        let normalizedURL = normalizedURLString(for: article)
        let matches = findPageBookmarks(for: normalizedURL, profileID: article.profileID, in: modelContext)
        for item in matches {
            modelContext.delete(item)
        }
        article.isStarred = false
        try? modelContext.save()
    }

    static func toggleTag(_ tag: String, on bookmark: BookmarkItem, in modelContext: ModelContext) {
        let target = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !target.isEmpty else { return }
        var current = bookmark.tags
        if current.contains(where: { $0.lowercased() == target }) {
            current.removeAll { $0.lowercased() == target }
        } else {
            current = BookmarkMergeLogic.mergeTags(current, [tag])
        }
        bookmark.tags = current
        try? modelContext.save()
    }

    @discardableResult
    static func toggleQuickBookmark(
        for article: Article,
        cachedHTMLOverride: String? = nil,
        in modelContext: ModelContext
    ) -> (isBookmarked: Bool, bookmark: BookmarkItem?) {
        let normalizedURL = normalizedURLString(for: article)
        let pid = article.profileID
        let existingMatches = findPageBookmarks(for: normalizedURL, profileID: pid, in: modelContext)
        if !existingMatches.isEmpty {
            for item in existingMatches {
                modelContext.delete(item)
            }
            article.isStarred = false
            try? modelContext.save()
            return (false, nil)
        }

        if article.isStarred {
            article.isStarred = false
            try? modelContext.save()
            return (false, nil)
        }

        let item = upsertPageBookmark(
            url: normalizedURL,
            title: article.title,
            sourceName: article.feed?.title,
            imageURL: article.imageURL,
            cachedContentHTML: cachedHTMLOverride?.nilIfEmpty ?? article.contentHTML ?? article.summary,
            mergeExistingTags: true,
            profileID: pid,
            in: modelContext
        )
        article.isStarred = true
        try? modelContext.save()
        return (true, item)
    }
}
