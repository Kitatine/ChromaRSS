import Foundation

public struct CrossSourceArticleCandidate: Equatable, Sendable {
    public let id: String
    public let canonicalURL: String
    public let feedURL: String
    public let feedTitle: String
    public let sortDate: Date
    public let isRead: Bool
    public let isStarred: Bool
    public let contentLength: Int
    public let commentsURL: String?

    public init(
        id: String,
        canonicalURL: String,
        feedURL: String,
        feedTitle: String,
        sortDate: Date,
        isRead: Bool,
        isStarred: Bool,
        contentLength: Int,
        commentsURL: String? = nil
    ) {
        self.id = id
        self.canonicalURL = canonicalURL
        self.feedURL = feedURL
        self.feedTitle = feedTitle
        self.sortDate = sortDate
        self.isRead = isRead
        self.isStarred = isStarred
        self.contentLength = contentLength
        self.commentsURL = commentsURL
    }
}

public struct DeduplicatedArticleEntry: Equatable, Sendable {
    public let primaryID: String
    public let duplicateIDs: [String]
    public let duplicateSourceTitles: [String]
    public let mergedCommentsURL: String?

    public init(
        primaryID: String,
        duplicateIDs: [String],
        duplicateSourceTitles: [String],
        mergedCommentsURL: String?
    ) {
        self.primaryID = primaryID
        self.duplicateIDs = duplicateIDs
        self.duplicateSourceTitles = duplicateSourceTitles
        self.mergedCommentsURL = mergedCommentsURL
    }
}

/// Folds articles from *distinct* feeds that share the same normalized URL into one primary entry,
/// preserving the richest article content and carrying over community discussion links.
public enum ArticleCrossSourceDeduplicator {
    private static let richContentThreshold = 240

    private enum Slot {
        case single(CrossSourceArticleCandidate)
        case cluster(members: [CrossSourceArticleCandidate], feedURLs: Set<String>)
    }

    public static func deduplicate(_ candidates: [CrossSourceArticleCandidate]) -> [DeduplicatedArticleEntry] {
        var slots: [Slot] = []
        var clusterIndicesByCanonicalURL: [String: [Int]] = [:]

        for candidate in candidates {
            let key = candidate.canonicalURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else {
                slots.append(.single(candidate))
                continue
            }

            if let matchingIndices = clusterIndicesByCanonicalURL[key],
               let targetIndex = matchingIndices.first(where: { slotFeedURLs(slots[$0]).contains(candidate.feedURL) == false }) {
                switch slots[targetIndex] {
                case .single(let first):
                    slots[targetIndex] = .cluster(members: [first, candidate], feedURLs: [first.feedURL, candidate.feedURL])
                case .cluster(var members, var feedURLs):
                    members.append(candidate)
                    feedURLs.insert(candidate.feedURL)
                    slots[targetIndex] = .cluster(members: members, feedURLs: feedURLs)
                }
            } else {
                let idx = slots.count
                slots.append(.single(candidate))
                clusterIndicesByCanonicalURL[key, default: []].append(idx)
            }
        }

        return slots.map { slot in
            switch slot {
            case .single(let item):
                let comments = normalizedNonEmpty(item.commentsURL)
                return DeduplicatedArticleEntry(
                    primaryID: item.id,
                    duplicateIDs: [],
                    duplicateSourceTitles: [],
                    mergedCommentsURL: comments
                )
            case .cluster(let members, _):
                let primary = members.min(by: isPreferredPrimary) ?? members[0]
                let others = members.filter { $0.id != primary.id }

                let primaryTitleLower = primary.feedTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                var seenTitles: Set<String> = primaryTitleLower.isEmpty ? [] : [primaryTitleLower]
                var duplicateSourceTitles: [String] = []
                for other in others {
                    let trimmed = other.feedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    let lower = trimmed.lowercased()
                    if seenTitles.insert(lower).inserted {
                        duplicateSourceTitles.append(trimmed)
                    }
                }

                let mergedComments = normalizedNonEmpty(primary.commentsURL)
                    ?? others.lazy.compactMap { normalizedNonEmpty($0.commentsURL) }.first

                return DeduplicatedArticleEntry(
                    primaryID: primary.id,
                    duplicateIDs: others.map(\.id),
                    duplicateSourceTitles: duplicateSourceTitles,
                    mergedCommentsURL: mergedComments
                )
            }
        }
    }

    private static func slotFeedURLs(_ slot: Slot) -> Set<String> {
        switch slot {
        case .single(let item): return [item.feedURL]
        case .cluster(_, let feedURLs): return feedURLs
        }
    }

    private static func isPreferredPrimary(_ lhs: CrossSourceArticleCandidate, _ rhs: CrossSourceArticleCandidate) -> Bool {
        let lhsRich = lhs.contentLength >= richContentThreshold
        let rhsRich = rhs.contentLength >= richContentThreshold
        if lhsRich != rhsRich { return lhsRich }
        if lhs.isRead != rhs.isRead { return !lhs.isRead }
        if lhs.isStarred != rhs.isStarred { return lhs.isStarred }
        if lhs.contentLength != rhs.contentLength { return lhs.contentLength > rhs.contentLength }
        if lhs.sortDate != rhs.sortDate { return lhs.sortDate > rhs.sortDate }
        return lhs.id < rhs.id
    }

    private static func normalizedNonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
