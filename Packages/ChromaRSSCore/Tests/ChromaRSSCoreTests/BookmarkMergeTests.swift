import XCTest
@testable import ChromaRSSCore

final class BookmarkMergeTests: XCTestCase {
    func testCanonicalURLKeyNormalization() {
        let base = BookmarkMergeLogic.canonicalURLKey(for: "https://example.com/posts/swift-6")
        XCTAssertEqual(base, "https://example.com/posts/swift-6")

        XCTAssertEqual(BookmarkMergeLogic.canonicalURLKey(for: "  https://EXAMPLE.com/posts/swift-6/  "), base)
        XCTAssertEqual(BookmarkMergeLogic.canonicalURLKey(for: "http://example.com/posts/swift-6#section-2"), base)
        XCTAssertEqual(BookmarkMergeLogic.canonicalURLKey(for: "https://example.com:443/posts/swift-6///"), base)
        XCTAssertEqual(BookmarkMergeLogic.canonicalURLKey(for: "http://example.com:80/posts/swift-6"), base)
        XCTAssertEqual(BookmarkMergeLogic.canonicalURLKey(for: "https://example.com/"), "https://example.com")
        XCTAssertEqual(BookmarkMergeLogic.canonicalURLKey(for: "   "), "")
    }

    func testCanonicalURLKeyStripsTrackingParametersAndPreservesMeaningfulQuery() {
        let tracked = "https://example.com/post?utm_source=hn&utm_medium=rss&fbclid=abc&gclid=def&si=xyz&mc_cid=123&id=42#comments"
        XCTAssertEqual(BookmarkMergeLogic.canonicalURLKey(for: tracked), "https://example.com/post?id=42")

        let onlyTracking = "https://example.com/news/?utm_campaign=launch&twclid=999&_ga=1.2.3&ref_src=tw"
        XCTAssertEqual(BookmarkMergeLogic.canonicalURLKey(for: onlyTracking), "https://example.com/news")

        let youtube = "https://www.youtube.com/watch?v=dQw4w9WgXcQ&si=share123&list=PL123"
        XCTAssertEqual(BookmarkMergeLogic.canonicalURLKey(for: youtube), "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PL123")
    }

    func testMergeTagsUntaggedAndTaggedDeduplicatesCaseInsensitively() {
        XCTAssertEqual(BookmarkMergeLogic.mergeTags([], ["AI", "Swift"]), ["AI", "Swift"])
        XCTAssertEqual(BookmarkMergeLogic.mergeTags(["AI", "Swift"], []), ["AI", "Swift"])
        XCTAssertEqual(
            BookmarkMergeLogic.mergeTags(["ai", "Swift"], ["#AI", "  swift ", "Design", "#"]),
            ["ai", "Swift", "Design"]
        )
    }

    func testMergeNotes() {
        XCTAssertNil(BookmarkMergeLogic.mergeNotes(nil, nil))
        XCTAssertNil(BookmarkMergeLogic.mergeNotes("   ", ""))
        XCTAssertEqual(BookmarkMergeLogic.mergeNotes(nil, "Keep this"), "Keep this")
        XCTAssertEqual(BookmarkMergeLogic.mergeNotes("Keep this", nil), "Keep this")
        XCTAssertEqual(BookmarkMergeLogic.mergeNotes("Great post", "great post"), "Great post")
        XCTAssertEqual(BookmarkMergeLogic.mergeNotes("Great post on concurrency", "concurrency"), "Great post on concurrency")
        XCTAssertEqual(BookmarkMergeLogic.mergeNotes("First note", "Second note"), "First note\n\nSecond note")
    }

    func testPickBestTitle() {
        let url = "https://example.com/article"
        XCTAssertEqual(
            BookmarkMergeLogic.pickBestTitle(existing: "example.com", incoming: "Deep Dive into Swift 6", url: url),
            "Deep Dive into Swift 6"
        )
        XCTAssertEqual(
            BookmarkMergeLogic.pickBestTitle(existing: "Deep Dive into Swift 6", incoming: url, url: url),
            "Deep Dive into Swift 6"
        )
        XCTAssertEqual(
            BookmarkMergeLogic.pickBestTitle(existing: "", incoming: "example.com", url: url),
            "example.com"
        )
    }

    func testPickBestHTML() {
        XCTAssertNil(BookmarkMergeLogic.pickBestHTML(existing: nil, incoming: "   "))
        XCTAssertEqual(
            BookmarkMergeLogic.pickBestHTML(existing: "<p>short</p>", incoming: "<p>much longer article body</p>"),
            "<p>much longer article body</p>"
        )
        XCTAssertEqual(
            BookmarkMergeLogic.pickBestHTML(existing: "<p>much longer article body</p>", incoming: "<p>short</p>"),
            "<p>much longer article body</p>"
        )
    }
}
