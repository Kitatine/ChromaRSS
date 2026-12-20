import XCTest
@testable import ChromaRSSCore

final class HTMLTextExtractorTests: XCTestCase {
    func testPlainTextPassthroughAndWhitespaceCollapse() {
        let input = "   Hello   world\n\tfrom   ChromaRSS   "
        XCTAssertEqual(HTMLTextExtractor.plainText(from: input, maxLength: 100), "Hello world from ChromaRSS")
    }

    func testSkipsScriptStyleAndCommentsAndDecodesEntities() {
        let html = """
        <style>.x { color: red; }</style>
        <!-- hidden comment -->
        <p>Hello&nbsp;<b>world</b> &amp; &ldquo;Swift&rdquo; &#8212; &#x2764;</p>
        <SCRIPT type="text/javascript">alert('boom');</SCRIPT>
        <div>日本語テスト</div>
        """
        let result = HTMLTextExtractor.plainText(from: html, maxLength: 200)
        XCTAssertEqual(result, "Hello world & “Swift” — ❤ 日本語テスト")
    }

    func testTruncatesWithEllipsisAtMaxLength() {
        let html = "<p>One two three four five six seven eight</p>"
        let result = HTMLTextExtractor.plainText(from: html, maxLength: 13)
        XCTAssertEqual(result, "One two three…")
    }

    func testLargeHTMLPerformance() {
        let chunk = "<p>Sample <b>article</b> paragraph with &amp; entities and <a href='https://example.com'>links</a>.</p>"
        let largeHTML = "<script>var x = 1;</script>" + String(repeating: chunk, count: 250)
        let start = Date()
        for _ in 0..<500 {
            let excerpt = HTMLTextExtractor.plainText(from: largeHTML, maxLength: 180)
            XCTAssertTrue(excerpt.hasPrefix("Sample article paragraph"))
        }
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 0.5, "Expected 500 large HTML excerpts in < 0.5s, took \(elapsed)s")
    }
}
