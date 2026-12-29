import XCTest
@testable import ChromaRSSCore

final class ArticleCrossSourceDeduplicatorTests: XCTestCase {
    func testFoldsCrossSourceDuplicatesPrefersRichContentAndMergesComments() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let hn = CrossSourceArticleCandidate(
            id: "hn-1",
            canonicalURL: "https://simonwillison.net/2026/post",
            feedURL: "https://hnrss.org/frontpage",
            feedTitle: "Hacker News",
            sortDate: now,
            isRead: false,
            isStarred: false,
            contentLength: 80,
            commentsURL: "https://news.ycombinator.com/item?id=12345"
        )
        let blog = CrossSourceArticleCandidate(
            id: "blog-1",
            canonicalURL: "https://simonwillison.net/2026/post",
            feedURL: "https://simonwillison.net/atom/everything/",
            feedTitle: "Simon Willison",
            sortDate: now.addingTimeInterval(-600),
            isRead: false,
            isStarred: false,
            contentLength: 1_500,
            commentsURL: nil
        )
        let other = CrossSourceArticleCandidate(
            id: "other-1",
            canonicalURL: "https://example.com/other",
            feedURL: "https://example.com/feed",
            feedTitle: "Example",
            sortDate: now.addingTimeInterval(-300),
            isRead: false,
            isStarred: false,
            contentLength: 400,
            commentsURL: nil
        )

        let result = ArticleCrossSourceDeduplicator.deduplicate([hn, other, blog])
        XCTAssertEqual(result.count, 2)
        // First slot stays at position 0 (newest occurrence) with richer blog article as primary
        XCTAssertEqual(result[0].primaryID, "blog-1")
        XCTAssertEqual(result[0].duplicateIDs, ["hn-1"])
        XCTAssertEqual(result[0].duplicateSourceTitles, ["Hacker News"])
        XCTAssertEqual(result[0].mergedCommentsURL, "https://news.ycombinator.com/item?id=12345")
        XCTAssertEqual(result[1].primaryID, "other-1")
    }

    func testNeverMergesSameFeedOrEmptyCanonicalURL() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let a = CrossSourceArticleCandidate(
            id: "a",
            canonicalURL: "https://example.com/dup",
            feedURL: "https://feed.com/rss",
            feedTitle: "Feed",
            sortDate: now,
            isRead: false,
            isStarred: false,
            contentLength: 300
        )
        let b = CrossSourceArticleCandidate(
            id: "b",
            canonicalURL: "https://example.com/dup",
            feedURL: "https://feed.com/rss",
            feedTitle: "Feed",
            sortDate: now.addingTimeInterval(-60),
            isRead: false,
            isStarred: false,
            contentLength: 300
        )
        let c = CrossSourceArticleCandidate(
            id: "c",
            canonicalURL: "",
            feedURL: "https://feed1.com/rss",
            feedTitle: "Feed 1",
            sortDate: now,
            isRead: false,
            isStarred: false,
            contentLength: 300
        )
        let d = CrossSourceArticleCandidate(
            id: "d",
            canonicalURL: "",
            feedURL: "https://feed2.com/rss",
            feedTitle: "Feed 2",
            sortDate: now,
            isRead: false,
            isStarred: false,
            contentLength: 300
        )

        let result = ArticleCrossSourceDeduplicator.deduplicate([a, b, c, d])
        XCTAssertEqual(result.map(\.primaryID), ["a", "b", "c", "d"])
    }
}
