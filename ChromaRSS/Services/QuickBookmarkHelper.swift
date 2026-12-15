import Foundation
import SwiftData

@MainActor
enum QuickBookmarkHelper {
    static func normalizedURLString(for article: Article) -> String {
        let raw = article.resolvedURL?.absoluteString ?? article.link
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func findPageBookmark(for urlString: String, in modelContext: ModelContext) -> BookmarkItem? {
        let target = urlString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !target.isEmpty else { return nil }
        let descriptor = FetchDescriptor<BookmarkItem>(
            sortBy: [SortDescriptor(\BookmarkItem.createdAt, order: .reverse)]
        )
        guard let all = try? modelContext.fetch(descriptor) else { return nil }
        return all.first { !$0.isSnippet && $0.url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == target }
    }

    @discardableResult
    static func toggleQuickBookmark(
        for article: Article,
        cachedHTMLOverride: String? = nil,
        in modelContext: ModelContext
    ) -> (isBookmarked: Bool, bookmark: BookmarkItem?) {
        let normalizedURL = normalizedURLString(for: article)
        if let existing = findPageBookmark(for: normalizedURL, in: modelContext) {
            modelContext.delete(existing)
            article.isStarred = false
            try? modelContext.save()
            return (false, nil)
        }

        if article.isStarred && normalizedURL.isEmpty {
            article.isStarred = false
            try? modelContext.save()
            return (false, nil)
        }

        let item = BookmarkItem(
            url: normalizedURL,
            title: article.title,
            sourceName: article.feed?.title,
            imageURL: article.imageURL,
            cachedContentHTML: cachedHTMLOverride?.nilIfEmpty ?? article.contentHTML ?? article.summary
        )
        modelContext.insert(item)
        article.isStarred = true
        try? modelContext.save()
        return (true, item)
    }
}
