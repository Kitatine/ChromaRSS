import Foundation

public enum ArticleAccessNotice: Equatable, Sendable {
    case subscriptionRequired(host: String, hasStoredSession: Bool)
    case excerptOnly(host: String)
}

public struct ArticleAccessEvaluation: Equatable, Sendable {
    public let notice: ArticleAccessNotice?
    public let shouldUseExtractedContent: Bool

    public init(notice: ArticleAccessNotice?, shouldUseExtractedContent: Bool) {
        self.notice = notice
        self.shouldUseExtractedContent = shouldUseExtractedContent
    }
}

/// Pure heuristics for detecting paywalled, login-gated, or excerpt-only articles
/// so the reader can inform users when content is incomplete and avoid caching stubs.
public enum ArticleAccessPolicy {
    private static let subscriptionDomains: [String] = [
        "wsj.com",
        "barrons.com",
        "ft.com",
        "bloomberg.com",
        "economist.com",
        "nytimes.com",
        "washingtonpost.com",
        "theathletic.com",
        "theinformation.com",
        "stratechery.com",
        "newyorker.com",
        "theatlantic.com",
        "wired.com",
        "caixin.com",
        "nikkei.com",
        "scmp.com",
        "thetimes.com",
        "telegraph.co.uk",
        "bostonglobe.com",
        "latimes.com",
        "businessinsider.com",
        "marketwatch.com",
        "seekingalpha.com",
        "hbr.org",
        "foreignaffairs.com",
        "foreignpolicy.com"
    ]

    private static let paywallPhrases: [String] = [
        "subscribe to continue reading",
        "already a subscriber",
        "sign in to continue reading",
        "log in to continue reading",
        "this post is for paid subscribers",
        "this article is for subscribers",
        "for subscribers only",
        "member-only story",
        "continue reading with a",
        "create a free account to continue",
        "you have reached your article limit",
        "unlock this article",
        "订阅以阅读全文",
        "登录以阅读全文",
        "付费订阅",
        "仅限订阅用户",
        "仅限会员"
    ]

    private static let htmlPaywallMarkers: [String] = [
        "wsj-snippet-login",
        "data-testid=\"paywall\"",
        "id=\"paywall\"",
        "class=\"paywall",
        "paywall-container",
        "subscriber-only",
        "meteredcontent"
    ]

    private static let authRedirectPathFragments: [String] = [
        "/login",
        "/signin",
        "/sign-in",
        "/subscribe",
        "/subscription",
        "/paywall",
        "/account/login"
    ]

    private static let truncationEndings: [String] = [
        "...",
        "…",
        "[…]",
        "[...]"
    ]

    private static let truncationPhrases: [String] = [
        "read more",
        "continue reading",
        "read the full",
        "阅读全文",
        "查看原文",
        "继续阅读"
    ]

    private static let jsonLDPaywallRegex = try? NSRegularExpression(
        pattern: #"(?i)"isAccessibleForFree"\s*:\s*(?:false|"false")"#
    )
    private static let contentTierLockedRegex = try? NSRegularExpression(
        pattern: #"(?i)"contentTier"\s*:\s*"locked""#
    )

    public static func normalizedHost(for url: URL) -> String {
        guard let rawHost = url.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !rawHost.isEmpty else {
            return "this site"
        }
        return rawHost.hasPrefix("www.") ? String(rawHost.dropFirst(4)) : rawHost
    }

    public static func isKnownSubscriptionDomain(_ url: URL) -> Bool {
        let host = normalizedHost(for: url)
        guard host != "this site" else { return false }
        return subscriptionDomains.contains { domain in
            host == domain || host.hasSuffix(".\(domain)")
        }
    }

    public static func looksTruncatedExcerpt(_ plainText: String) -> Bool {
        let trimmed = plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if truncationEndings.contains(where: { trimmed.hasSuffix($0) }) {
            return true
        }
        let lower = trimmed.lowercased()
        return truncationPhrases.contains(where: { lower.contains($0) })
    }

    public static func hasExplicitPaywallText(_ text: String) -> Bool {
        let lower = text.lowercased()
        return paywallPhrases.contains(where: { lower.contains($0) })
    }

    public static func hasHTMLPaywallMarkers(_ rawHTML: String) -> Bool {
        let ns = rawHTML as NSString
        let range = NSRange(location: 0, length: ns.length)
        if let jsonLDPaywallRegex, jsonLDPaywallRegex.firstMatch(in: rawHTML, range: range) != nil {
            return true
        }
        if let contentTierLockedRegex, contentTierLockedRegex.firstMatch(in: rawHTML, range: range) != nil {
            return true
        }
        let lower = rawHTML.lowercased()
        if htmlPaywallMarkers.contains(where: { lower.contains($0) }) {
            return true
        }
        return hasExplicitPaywallText(rawHTML)
    }

    public static func isAuthRedirect(originalURL: URL, finalURL: URL) -> Bool {
        let originalPath = originalURL.path.lowercased()
        let finalPath = finalURL.path.lowercased()
        return authRedirectPathFragments.contains { fragment in
            finalPath.contains(fragment) && !originalPath.contains(fragment)
        }
    }

    public static func shouldAttemptFullTextFetch(
        existingPlainText: String,
        url: URL?,
        isBookmark: Bool,
        hasStoredSession: Bool
    ) -> Bool {
        guard let url else { return false }
        let len = existingPlainText.trimmingCharacters(in: .whitespacesAndNewlines).count
        if isBookmark {
            return len < 1200
        }
        if len < 360 {
            return true
        }
        return len < 1200 && (
            isKnownSubscriptionDomain(url)
            || hasStoredSession
            || looksTruncatedExcerpt(existingPlainText)
            || hasExplicitPaywallText(existingPlainText)
        )
    }

    public static func evaluate(
        originalURL: URL,
        finalURL: URL?,
        httpStatusCode: Int?,
        rawHTML: String?,
        existingPlainText: String,
        extractedPlainText: String?,
        hasStoredSession: Bool
    ) -> ArticleAccessEvaluation {
        let host = normalizedHost(for: originalURL)
        let existingLen = existingPlainText.trimmingCharacters(in: .whitespacesAndNewlines).count
        let extractedTrimmed = extractedPlainText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let extractedLen = extractedTrimmed.count
        let extractedHasPaywallCopy = hasExplicitPaywallText(extractedTrimmed)

        // Avoid false positives when a signed-in subscriber loads the full article from a site
        // whose static JSON-LD still declares `isAccessibleForFree: false`.
        if extractedLen >= 1800 && !extractedHasPaywallCopy {
            return ArticleAccessEvaluation(notice: nil, shouldUseExtractedContent: true)
        }

        let isHTTPAuth = (httpStatusCode == 401 || httpStatusCode == 402)
        let isHTTPForbidden = (httpStatusCode == 403)
        let redirectedToAuth = finalURL.map { isAuthRedirect(originalURL: originalURL, finalURL: $0) } ?? false
        let htmlPaywall = rawHTML.map { hasHTMLPaywallMarkers($0) } ?? false
        let knownSub = isKnownSubscriptionDomain(originalURL)
        let existingHasPaywall = hasExplicitPaywallText(existingPlainText)

        if isHTTPAuth
            || redirectedToAuth
            || extractedHasPaywallCopy
            || existingHasPaywall
            || (htmlPaywall && extractedLen < 1600)
            || (knownSub && (isHTTPForbidden || extractedLen < 1200)) {
            let shouldUse = extractedLen > existingLen + 140 && !extractedHasPaywallCopy
            return ArticleAccessEvaluation(
                notice: .subscriptionRequired(host: host, hasStoredSession: hasStoredSession),
                shouldUseExtractedContent: shouldUse
            )
        }

        if httpStatusCode == 404 || httpStatusCode == 410 {
            return ArticleAccessEvaluation(
                notice: existingLen < 360 ? .excerptOnly(host: host) : nil,
                shouldUseExtractedContent: false
            )
        }

        if extractedLen > existingLen + 140 {
            return ArticleAccessEvaluation(notice: nil, shouldUseExtractedContent: true)
        }

        let isHTTPSuccess = httpStatusCode.map { (200..<300).contains($0) } ?? true
        if extractedLen >= 120 && isHTTPSuccess && !looksTruncatedExcerpt(existingPlainText) {
            return ArticleAccessEvaluation(notice: nil, shouldUseExtractedContent: false)
        }

        if existingLen < 600 || looksTruncatedExcerpt(existingPlainText) {
            return ArticleAccessEvaluation(
                notice: .excerptOnly(host: host),
                shouldUseExtractedContent: false
            )
        }

        return ArticleAccessEvaluation(notice: nil, shouldUseExtractedContent: false)
    }
}
