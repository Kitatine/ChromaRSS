import Foundation

public struct ArticleRetentionCandidate: Equatable, Sendable {
    public let id: String
    public let feedURL: String
    public let sortDate: Date
    public let isRead: Bool
    public let isStarred: Bool
    public let isBookmarked: Bool
    public let isStillListed: Bool

    public init(
        id: String,
        feedURL: String,
        sortDate: Date,
        isRead: Bool,
        isStarred: Bool,
        isBookmarked: Bool,
        isStillListed: Bool = false
    ) {
        self.id = id
        self.feedURL = feedURL
        self.sortDate = sortDate
        self.isRead = isRead
        self.isStarred = isStarred
        self.isBookmarked = isBookmarked
        self.isStillListed = isStillListed
    }
}

public enum ArticleRetentionPolicy {
    public static let defaultMaxAgeDays = 30
    public static let defaultMaxReadArticlesPerFeed = 200

    /// Returns IDs of old or excess read articles eligible for pruning.
    /// Never prunes unread, starred, or bookmarked articles, or articles their feed still lists:
    /// the next refresh would insert those again as unread.
    public static func idsToPrune(
        from candidates: [ArticleRetentionCandidate],
        now: Date = Date(),
        maxAgeDays: Int = defaultMaxAgeDays,
        maxReadArticlesPerFeed: Int = defaultMaxReadArticlesPerFeed
    ) -> Set<String> {
        let cutoff = now.addingTimeInterval(-Double(max(1, maxAgeDays)) * 86_400)
        let perFeedLimit = max(0, maxReadArticlesPerFeed)

        var readByFeed: [String: [ArticleRetentionCandidate]] = [:]
        for item in candidates {
            guard item.isRead, !item.isStarred, !item.isBookmarked else { continue }
            readByFeed[item.feedURL, default: []].append(item)
        }

        var doomed: Set<String> = []
        for (_, items) in readByFeed {
            let sorted = items.sorted { lhs, rhs in
                if lhs.sortDate != rhs.sortDate {
                    return lhs.sortDate > rhs.sortDate
                }
                return lhs.id < rhs.id
            }
            for (index, item) in sorted.enumerated() {
                if !item.isStillListed, index >= perFeedLimit || item.sortDate < cutoff {
                    doomed.insert(item.id)
                }
            }
        }
        return doomed
    }
}
