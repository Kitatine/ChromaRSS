import XCTest
@testable import ChromaRSSCore

final class ReadingProgressTests: XCTestCase {
    private let twelveHours = ReadingProgressRetention.twelveHours.timeInterval

    func testDefaultRetentionIsTwelveHours() {
        XCTAssertEqual(ReadingProgressRetention.defaultRetention, .twelveHours)
        XCTAssertEqual(ReadingProgressRetention.twelveHours.rawValue, 43_200)
    }

    func testSaveAndRestoreWithinRetentionWindow() {
        var snapshot = ReadingProgressSnapshot()
        let t0 = Date(timeIntervalSince1970: 1_765_000_000)

        snapshot.saveArticle(
            itemKey: "article-https://example.com/feed.xml|post-1",
            scrollY: 842.5,
            scrollRatio: 0.48,
            now: t0,
            retention: twelveHours
        )
        snapshot.saveFeed(
            scopeKey: "feed:https://example.com/feed.xml",
            articleKey: "https://example.com/feed.xml|post-1",
            articleTitle: "Swift 6 Concurrency Patterns",
            feedTitle: "Example Blog",
            now: t0,
            retention: twelveHours
        )

        let elevenHoursLater = t0.addingTimeInterval(11 * 3_600)
        let restoredArticle = snapshot.articleProgress(
            for: "article-https://example.com/feed.xml|post-1",
            now: elevenHoursLater,
            retention: twelveHours
        )
        XCTAssertNotNil(restoredArticle)
        XCTAssertEqual(restoredArticle?.scrollY ?? 0, 842.5, accuracy: 0.001)
        XCTAssertEqual(restoredArticle?.scrollRatio ?? 0, 0.48, accuracy: 0.001)

        let restoredFeed = snapshot.feedProgress(
            for: "feed:https://example.com/feed.xml",
            now: elevenHoursLater,
            retention: twelveHours
        )
        XCTAssertEqual(restoredFeed?.lastArticleKey, "https://example.com/feed.xml|post-1")
        XCTAssertEqual(restoredFeed?.lastArticleTitle, "Swift 6 Concurrency Patterns")
    }

    func testEntriesExpireAfterTwelveHours() {
        var snapshot = ReadingProgressSnapshot()
        let t0 = Date(timeIntervalSince1970: 1_765_000_000)

        snapshot.saveArticle(
            itemKey: "article-1",
            scrollY: 320,
            scrollRatio: 0.25,
            now: t0,
            retention: twelveHours
        )
        snapshot.saveFeed(
            scopeKey: "feed:1",
            articleKey: "1",
            articleTitle: "Title",
            feedTitle: "Feed",
            now: t0,
            retention: twelveHours
        )

        let justExpired = t0.addingTimeInterval(twelveHours + 1)
        XCTAssertNil(snapshot.articleProgress(for: "article-1", now: justExpired, retention: twelveHours))
        XCTAssertNil(snapshot.feedProgress(for: "feed:1", now: justExpired, retention: twelveHours))

        snapshot.prune(now: justExpired, retention: twelveHours)
        XCTAssertTrue(snapshot.articles.isEmpty)
        XCTAssertTrue(snapshot.feeds.isEmpty)
    }

    func testOffRetentionDisablesStorage() {
        var snapshot = ReadingProgressSnapshot()
        let now = Date(timeIntervalSince1970: 1_765_000_000)

        snapshot.saveArticle(itemKey: "a", scrollY: 100, scrollRatio: 0.1, now: now, retention: 0)
        snapshot.saveFeed(scopeKey: "f", articleKey: "a", articleTitle: "T", feedTitle: nil, now: now, retention: 0)

        XCTAssertTrue(snapshot.articles.isEmpty)
        XCTAssertTrue(snapshot.feeds.isEmpty)
        XCTAssertNil(snapshot.articleProgress(for: "a", now: now, retention: 0))
    }

    func testLRUCapsAndWorstCaseMemoryOverhead() {
        var snapshot = ReadingProgressSnapshot()
        let base = Date(timeIntervalSince1970: 1_765_000_000)

        for idx in 0..<250 {
            let key = String(format: "article-https://engineering.example.com/feeds/main.xml|guid-%04d-abcdef", idx)
            snapshot.saveArticle(
                itemKey: key,
                scrollY: Double(idx * 12),
                scrollRatio: Double(idx % 100) / 100.0,
                now: base.addingTimeInterval(TimeInterval(idx)),
                retention: twelveHours
            )
        }
        for idx in 0..<130 {
            let scope = String(format: "feed:https://engineering.example.com/feeds/topic-%03d/rss.xml", idx)
            let articleKey = String(format: "https://engineering.example.com/feeds/topic-%03d|post-latest", idx)
            let title = String(format: "Understanding Distributed Reading State & Caching #%03d", idx)
            snapshot.saveFeed(
                scopeKey: scope,
                articleKey: articleKey,
                articleTitle: title,
                feedTitle: "Engineering Blog",
                now: base.addingTimeInterval(TimeInterval(300 + idx)),
                retention: twelveHours
            )
        }

        XCTAssertEqual(snapshot.articles.count, ReadingProgressSnapshot.maxArticles)
        XCTAssertEqual(snapshot.feeds.count, ReadingProgressSnapshot.maxFeeds)

        // Oldest entries (idx 0..<49 and 0..<29) should have been evicted.
        XCTAssertNil(snapshot.articles["article-https://engineering.example.com/feeds/main.xml|guid-0000-abcdef"])
        XCTAssertNotNil(snapshot.articles["article-https://engineering.example.com/feeds/main.xml|guid-0249-abcdef"])
        XCTAssertNil(snapshot.feeds["feed:https://engineering.example.com/feeds/topic-000/rss.xml"])
        XCTAssertNotNil(snapshot.feeds["feed:https://engineering.example.com/feeds/topic-129/rss.xml"])

        let diskBytes = snapshot.encodedJSONByteCount()
        let memoryBytes = snapshot.estimatedMemoryBytes()
        print("ReadingProgress worst-case (200 articles + 100 feeds): JSON=\(diskBytes) bytes, RAM~=\(memoryBytes) bytes")

        XCTAssertGreaterThan(diskBytes, 0)
        XCTAssertLessThan(diskBytes, 100_000)
        XCTAssertLessThan(memoryBytes, 100_000)
    }
}
