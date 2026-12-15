import Foundation

/// Retention window for saving article scroll offsets and feed resume state.
/// Defaults to 12 hours ("half a day") so returning from other feeds resumes where you left off
/// without retaining stale state indefinitely.
public enum ReadingProgressRetention: Int, CaseIterable, Identifiable, Codable, Sendable {
    case off = 0
    case sixHours = 21_600
    case twelveHours = 43_200
    case twentyFourHours = 86_400

    public static let defaultRetention: ReadingProgressRetention = .twelveHours

    public var id: Int { rawValue }

    public var timeInterval: TimeInterval { TimeInterval(rawValue) }

    public var title: String {
        switch self {
        case .off: "Off"
        case .sixHours: "6 Hours"
        case .twelveHours: "12 Hours (Default)"
        case .twentyFourHours: "24 Hours"
        }
    }

    public var shortTitle: String {
        switch self {
        case .off: "Off"
        case .sixHours: "6h"
        case .twelveHours: "12h"
        case .twentyFourHours: "24h"
        }
    }
}

public struct ArticleReadingProgress: Codable, Equatable, Sendable {
    public var itemKey: String
    public var scrollY: Double
    public var scrollRatio: Double
    public var updatedAt: Date

    public init(itemKey: String, scrollY: Double, scrollRatio: Double, updatedAt: Date = Date()) {
        self.itemKey = itemKey
        self.scrollY = max(0, scrollY)
        self.scrollRatio = min(1, max(0, scrollRatio))
        self.updatedAt = updatedAt
    }

    fileprivate var estimatedMemoryBytes: Int {
        MemoryLayout<Self>.size + itemKey.utf8.count
    }
}

public struct FeedReadingProgress: Codable, Equatable, Sendable {
    public var scopeKey: String
    public var lastArticleKey: String
    public var lastArticleTitle: String
    public var feedTitle: String?
    public var updatedAt: Date

    public init(
        scopeKey: String,
        lastArticleKey: String,
        lastArticleTitle: String,
        feedTitle: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.scopeKey = scopeKey
        self.lastArticleKey = lastArticleKey
        self.lastArticleTitle = lastArticleTitle
        self.feedTitle = feedTitle
        self.updatedAt = updatedAt
    }

    fileprivate var estimatedMemoryBytes: Int {
        MemoryLayout<Self>.size
            + scopeKey.utf8.count
            + lastArticleKey.utf8.count
            + lastArticleTitle.utf8.count
            + (feedTitle?.utf8.count ?? 0)
    }
}

/// Pure-value store of article scroll offsets and feed resume targets with TTL expiry and LRU eviction.
public struct ReadingProgressSnapshot: Codable, Equatable, Sendable {
    public static let maxArticles = 200
    public static let maxFeeds = 100

    public var articles: [String: ArticleReadingProgress] = [:]
    public var feeds: [String: FeedReadingProgress] = [:]

    public init(
        articles: [String: ArticleReadingProgress] = [:],
        feeds: [String: FeedReadingProgress] = [:]
    ) {
        self.articles = articles
        self.feeds = feeds
    }

    public mutating func saveArticle(
        itemKey: String,
        scrollY: Double,
        scrollRatio: Double,
        now: Date = Date(),
        retention: TimeInterval
    ) {
        guard retention > 0, !itemKey.isEmpty else { return }
        articles[itemKey] = ArticleReadingProgress(
            itemKey: itemKey,
            scrollY: scrollY,
            scrollRatio: scrollRatio,
            updatedAt: now
        )
        prune(now: now, retention: retention)
    }

    public func articleProgress(
        for itemKey: String,
        now: Date = Date(),
        retention: TimeInterval
    ) -> ArticleReadingProgress? {
        guard retention > 0, let entry = articles[itemKey] else { return nil }
        let age = now.timeIntervalSince(entry.updatedAt)
        guard age >= -60, age <= retention else { return nil }
        return entry
    }

    public mutating func saveFeed(
        scopeKey: String,
        articleKey: String,
        articleTitle: String,
        feedTitle: String?,
        now: Date = Date(),
        retention: TimeInterval
    ) {
        guard retention > 0, !scopeKey.isEmpty, !articleKey.isEmpty else { return }
        feeds[scopeKey] = FeedReadingProgress(
            scopeKey: scopeKey,
            lastArticleKey: articleKey,
            lastArticleTitle: articleTitle,
            feedTitle: feedTitle,
            updatedAt: now
        )
        prune(now: now, retention: retention)
    }

    public func feedProgress(
        for scopeKey: String,
        now: Date = Date(),
        retention: TimeInterval
    ) -> FeedReadingProgress? {
        guard retention > 0, let entry = feeds[scopeKey] else { return nil }
        let age = now.timeIntervalSince(entry.updatedAt)
        guard age >= -60, age <= retention else { return nil }
        return entry
    }

    public mutating func clearFeed(scopeKey: String) {
        feeds.removeValue(forKey: scopeKey)
    }

    public mutating func clearAll() {
        articles.removeAll()
        feeds.removeAll()
    }

    public mutating func prune(now: Date = Date(), retention: TimeInterval) {
        guard retention > 0 else {
            clearAll()
            return
        }

        articles = articles.filter { _, entry in
            let age = now.timeIntervalSince(entry.updatedAt)
            return age >= -60 && age <= retention
        }
        if articles.count > Self.maxArticles {
            let keepKeys = Set(
                articles.values
                    .sorted { $0.updatedAt > $1.updatedAt }
                    .prefix(Self.maxArticles)
                    .map(\.itemKey)
            )
            articles = articles.filter { keepKeys.contains($0.key) }
        }

        feeds = feeds.filter { _, entry in
            let age = now.timeIntervalSince(entry.updatedAt)
            return age >= -60 && age <= retention
        }
        if feeds.count > Self.maxFeeds {
            let keepKeys = Set(
                feeds.values
                    .sorted { $0.updatedAt > $1.updatedAt }
                    .prefix(Self.maxFeeds)
                    .map(\.scopeKey)
            )
            feeds = feeds.filter { keepKeys.contains($0.key) }
        }
    }

    public func encodedJSONByteCount() -> Int {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return (try? encoder.encode(self).count) ?? 0
    }

    /// Conservative estimate of resident heap footprint (structs + UTF-8 string buffers + ~64B hash bucket overhead per entry).
    public func estimatedMemoryBytes() -> Int {
        let perDictionarySlotOverhead = 64
        let articleBytes = articles.reduce(0) { sum, pair in
            sum + pair.key.utf8.count + pair.value.estimatedMemoryBytes + perDictionarySlotOverhead
        }
        let feedBytes = feeds.reduce(0) { sum, pair in
            sum + pair.key.utf8.count + pair.value.estimatedMemoryBytes + perDictionarySlotOverhead
        }
        return MemoryLayout<Self>.size + articleBytes + feedBytes
    }
}
