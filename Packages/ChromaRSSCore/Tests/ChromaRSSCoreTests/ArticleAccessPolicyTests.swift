import XCTest
@testable import ChromaRSSCore

final class ArticleAccessPolicyTests: XCTestCase {
    private let wsjURL = URL(string: "https://www.wsj.com/articles/example-story-123")!

    func testWSJForbiddenTriggersSubscriptionRequired() {
        let excerpt = String(repeating: "Markets opened higher on Tuesday. ", count: 5)
        let result = ArticleAccessPolicy.evaluate(
            originalURL: wsjURL,
            finalURL: wsjURL,
            httpStatusCode: 403,
            rawHTML: nil,
            existingPlainText: excerpt,
            extractedPlainText: nil,
            hasStoredSession: false
        )
        XCTAssertEqual(result.notice, .subscriptionRequired(host: "wsj.com", hasStoredSession: false))
        XCTAssertFalse(result.shouldUseExtractedContent)
    }

    func testWSJPaywallHTMLTriggersSubscriptionRequiredAndProtectsCleanExcerpt() {
        let excerpt = "Analysts expect stronger earnings this quarter across chipmakers."
        let rawHTML = """
        <html><head><script type="application/ld+json">{"isAccessibleForFree": false}</script></head>
        <body><p>Subscribe to continue reading this article.</p></body></html>
        """
        let extracted = "Analysts expect stronger earnings this quarter across chipmakers. " +
            "Subscribe to continue reading this exclusive report. Already a subscriber? Sign in to continue reading " +
            String(repeating: "more details ", count: 20)
        let result = ArticleAccessPolicy.evaluate(
            originalURL: wsjURL,
            finalURL: wsjURL,
            httpStatusCode: 200,
            rawHTML: rawHTML,
            existingPlainText: excerpt,
            extractedPlainText: extracted,
            hasStoredSession: false
        )
        XCTAssertEqual(result.notice, .subscriptionRequired(host: "wsj.com", hasStoredSession: false))
        XCTAssertFalse(result.shouldUseExtractedContent)
    }

    func testSignedInFullArticleClearsNoticeDespiteStaticJSONLD() {
        let rawHTML = """
        <html><head><script type="application/ld+json">{"isAccessibleForFree": false}</script></head></html>
        """
        let fullText = String(repeating: "This is a full subscriber paragraph with real reporting. ", count: 50)
        let result = ArticleAccessPolicy.evaluate(
            originalURL: wsjURL,
            finalURL: wsjURL,
            httpStatusCode: 200,
            rawHTML: rawHTML,
            existingPlainText: "Short teaser.",
            extractedPlainText: fullText,
            hasStoredSession: true
        )
        XCTAssertNil(result.notice)
        XCTAssertTrue(result.shouldUseExtractedContent)
    }

    func testExpiredSessionReportsHasStoredSessionTrue() {
        let result = ArticleAccessPolicy.evaluate(
            originalURL: wsjURL,
            finalURL: wsjURL,
            httpStatusCode: 403,
            rawHTML: nil,
            existingPlainText: "Preview snippet only.",
            extractedPlainText: nil,
            hasStoredSession: true
        )
        XCTAssertEqual(result.notice, .subscriptionRequired(host: "wsj.com", hasStoredSession: true))
        XCTAssertFalse(result.shouldUseExtractedContent)
    }

    func testCustomDomainSubstackPaywallDetected() {
        let url = URL(string: "https://newsletter.example.com/p/deep-dive")!
        let result = ArticleAccessPolicy.evaluate(
            originalURL: url,
            finalURL: url,
            httpStatusCode: 200,
            rawHTML: "<p>This post is for paid subscribers only.</p>",
            existingPlainText: "Short intro paragraph.",
            extractedPlainText: "Short intro paragraph. This post is for paid subscribers.",
            hasStoredSession: false
        )
        XCTAssertEqual(result.notice, .subscriptionRequired(host: "newsletter.example.com", hasStoredSession: false))
        XCTAssertFalse(result.shouldUseExtractedContent)
    }

    func testChinesePaywallDetected() {
        let url = URL(string: "https://example.cn/story/42")!
        let result = ArticleAccessPolicy.evaluate(
            originalURL: url,
            finalURL: url,
            httpStatusCode: 200,
            rawHTML: "<div>本文仅限订阅用户阅读，请订阅以阅读全文。</div>",
            existingPlainText: "导语内容。",
            extractedPlainText: "导语内容。本文仅限订阅用户阅读，请订阅以阅读全文。",
            hasStoredSession: false
        )
        XCTAssertEqual(result.notice, .subscriptionRequired(host: "example.cn", hasStoredSession: false))
        XCTAssertFalse(result.shouldUseExtractedContent)
    }

    func testLoginRedirectDetected() {
        let url = URL(string: "https://example.com/articles/report")!
        let loginURL = URL(string: "https://example.com/signin?next=/articles/report")!
        let result = ArticleAccessPolicy.evaluate(
            originalURL: url,
            finalURL: loginURL,
            httpStatusCode: 200,
            rawHTML: "<html><body>Sign in</body></html>",
            existingPlainText: "Teaser text.",
            extractedPlainText: nil,
            hasStoredSession: false
        )
        XCTAssertEqual(result.notice, .subscriptionRequired(host: "example.com", hasStoredSession: false))
        XCTAssertFalse(result.shouldUseExtractedContent)
    }

    func testShortCompleteLinkblogHasNoFalsePositive() {
        let url = URL(string: "https://daringfireball.net/linked/2026/12/30/example")!
        let excerpt = String(repeating: "A concise and complete linkblog commentary. ", count: 5)
        let extracted = excerpt + "One extra line."
        let result = ArticleAccessPolicy.evaluate(
            originalURL: url,
            finalURL: url,
            httpStatusCode: 200,
            rawHTML: "<article><p>\(extracted)</p></article>",
            existingPlainText: excerpt,
            extractedPlainText: extracted,
            hasStoredSession: false
        )
        XCTAssertNil(result.notice)
        XCTAssertFalse(result.shouldUseExtractedContent)
    }

    func testTruncatedNonPaywallExcerptShowsExcerptOnly() {
        let url = URL(string: "https://blog.example.org/post")!
        let excerpt = String(repeating: "Opening thoughts about software design. ", count: 4) + "…"
        let result = ArticleAccessPolicy.evaluate(
            originalURL: url,
            finalURL: url,
            httpStatusCode: 500,
            rawHTML: nil,
            existingPlainText: excerpt,
            extractedPlainText: nil,
            hasStoredSession: false
        )
        XCTAssertEqual(result.notice, .excerptOnly(host: "blog.example.org"))
        XCTAssertFalse(result.shouldUseExtractedContent)
    }

    func testShouldAttemptFullTextFetchTriggersForLongerWSJPreviewAndStoredSession() {
        let wsjPreview = String(repeating: "A", count: 450)
        XCTAssertTrue(
            ArticleAccessPolicy.shouldAttemptFullTextFetch(
                existingPlainText: wsjPreview,
                url: wsjURL,
                isBookmark: false,
                hasStoredSession: false
            )
        )

        let normalURL = URL(string: "https://blog.example.org/post")!
        XCTAssertFalse(
            ArticleAccessPolicy.shouldAttemptFullTextFetch(
                existingPlainText: wsjPreview,
                url: normalURL,
                isBookmark: false,
                hasStoredSession: false
            )
        )
        XCTAssertTrue(
            ArticleAccessPolicy.shouldAttemptFullTextFetch(
                existingPlainText: wsjPreview + "…",
                url: normalURL,
                isBookmark: false,
                hasStoredSession: false
            )
        )
        XCTAssertTrue(
            ArticleAccessPolicy.shouldAttemptFullTextFetch(
                existingPlainText: wsjPreview,
                url: normalURL,
                isBookmark: false,
                hasStoredSession: true
            )
        )
    }
}
