import XCTest
@testable import ChromaRSSCore

final class ArticleRetentionTests: XCTestCase {
    func testNeverPrunesUnreadStarredOrBookmarkedArticles() {
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        let veryOld = now.addingTimeInterval(-90 * 86_400)

        let candidates = [
            ArticleRetentionCandidate(id: "unread-old", feedURL: "https://a.com/rss", sortDate: veryOld, isRead: false, isStarred: false, isBookmarked: false),
            ArticleRetentionCandidate(id: "starred-old", feedURL: "https://a.com/rss", sortDate: veryOld, isRead: true, isStarred: true, isBookmarked: false),
            ArticleRetentionCandidate(id: "bookmarked-old", feedURL: "https://a.com/rss", sortDate: veryOld, isRead: true, isStarred: false, isBookmarked: true),
            ArticleRetentionCandidate(id: "read-old", feedURL: "https://a.com/rss", sortDate: veryOld, isRead: true, isStarred: false, isBookmarked: false)
        ]

        let pruned = ArticleRetentionPolicy.idsToPrune(from: candidates, now: now)
        XCTAssertEqual(pruned, Set(["read-old"]))
    }

    func testNeverPrunesReadArticlesTheFeedStillLists() {
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        let veryOld = now.addingTimeInterval(-90 * 86_400)
        let candidates = [
            ArticleRetentionCandidate(id: "listed", feedURL: "https://a.com/rss", sortDate: veryOld, isRead: true, isStarred: false, isBookmarked: false, isStillListed: true),
            ArticleRetentionCandidate(id: "dropped", feedURL: "https://a.com/rss", sortDate: veryOld, isRead: true, isStarred: false, isBookmarked: false, isStillListed: false)
        ]

        XCTAssertEqual(ArticleRetentionPolicy.idsToPrune(from: candidates, now: now), ["dropped"])
        XCTAssertEqual(ArticleRetentionPolicy.idsToPrune(from: candidates, now: now, maxReadArticlesPerFeed: 0), ["dropped"])
    }

    func testPrunesReadArticlesOlderThanMaxAgeDays() {
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        let fresh = now.addingTimeInterval(-5 * 86_400)
        let boundary = now.addingTimeInterval(-29 * 86_400)
        let expired = now.addingTimeInterval(-31 * 86_400)

        let candidates = [
            ArticleRetentionCandidate(id: "fresh", feedURL: "https://a.com/rss", sortDate: fresh, isRead: true, isStarred: false, isBookmarked: false),
            ArticleRetentionCandidate(id: "boundary", feedURL: "https://a.com/rss", sortDate: boundary, isRead: true, isStarred: false, isBookmarked: false),
            ArticleRetentionCandidate(id: "expired", feedURL: "https://a.com/rss", sortDate: expired, isRead: true, isStarred: false, isBookmarked: false)
        ]

        let pruned = ArticleRetentionPolicy.idsToPrune(from: candidates, now: now, maxAgeDays: 30)
        XCTAssertEqual(pruned, Set(["expired"]))
    }

    func testEnforcesPerFeedReadArticleCapKeepingNewest() {
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        var candidates: [ArticleRetentionCandidate] = []
        for idx in 0..<220 {
            candidates.append(
                ArticleRetentionCandidate(
                    id: String(format: "post-%03d", idx),
                    feedURL: "https://feed.example.com/rss",
                    sortDate: now.addingTimeInterval(-Double(idx) * 60),
                    isRead: true,
                    isStarred: false,
                    isBookmarked: false
                )
            )
        }

        let pruned = ArticleRetentionPolicy.idsToPrune(
            from: candidates,
            now: now,
            maxAgeDays: 30,
            maxReadArticlesPerFeed: 200
        )

        XCTAssertEqual(pruned.count, 20)
        XCTAssertFalse(pruned.contains("post-000"))
        XCTAssertFalse(pruned.contains("post-199"))
        XCTAssertTrue(pruned.contains("post-200"))
        XCTAssertTrue(pruned.contains("post-219"))
    }
}
