import Foundation
import WebKit

/// Shares `WKWebsiteDataStore.default()` login state (cookies, `localStorage`, and `IndexedDB`)
/// across in-app site logins, feed refreshes, and background full-text article fetching.
@MainActor
final class SiteAuthSessionManager: NSObject, WKNavigationDelegate {
    static let shared = SiteAuthSessionManager()

    private enum Key {
        static let webSessionDomains = "authenticatedWebSessionDomains"
    }

    private var webSessionDomains: Set<String>
    private var activeWebView: WKWebView?
    private var activeContinuation: CheckedContinuation<(html: String, finalURL: URL)?, Never>?
    private var activeTimeoutTask: Task<Void, Never>?
    private var hydrationTask: Task<Void, Never>?
    private var isFetchingRenderedHTML = false

    private override init() {
        let saved = UserDefaults.standard.stringArray(forKey: Key.webSessionDomains) ?? []
        self.webSessionDomains = Set(saved.map { $0.lowercased() })
        super.init()
    }

    func normalizedDomain(for url: URL) -> String? {
        guard let rawHost = url.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !rawHost.isEmpty else {
            return nil
        }
        return rawHost.hasPrefix("www.") ? String(rawHost.dropFirst(4)) : rawHost
    }

    func usesWebSession(for url: URL) -> Bool {
        guard let domain = normalizedDomain(for: url) else { return false }
        return webSessionDomains.contains { Self.sharesSession(domain, $0) }
    }

    private static func sharesSession(_ lhs: String, _ rhs: String) -> Bool {
        lhs == rhs || lhs.hasSuffix("." + rhs) || rhs.hasSuffix("." + lhs)
    }

    func setUsesWebSession(_ enabled: Bool, for url: URL) {
        guard let domain = normalizedDomain(for: url) else { return }
        if enabled {
            webSessionDomains.insert(domain)
        } else {
            webSessionDomains = webSessionDomains.filter { !Self.sharesSession(domain, $0) }
        }
        UserDefaults.standard.set(Array(webSessionDomains).sorted(), forKey: Key.webSessionDomains)
    }

    func cookieHeader(for url: URL) async -> String? {
        let matched = await matchingCookies(for: url)
        guard !matched.isEmpty else { return nil }
        return HTTPCookie.requestHeaderFields(with: matched)["Cookie"]
    }

    func hasStoredCookies(for url: URL) async -> Bool {
        !(await matchingCookies(for: url)).isEmpty
    }

    func clearSession(for url: URL) async {
        let store = WKWebsiteDataStore.default()
        let cookies = await store.httpCookieStore.allCookies()
        let targetDomain = normalizedDomain(for: url)

        for cookie in cookies {
            let cookieDomain = Self.stripLeadingDot(cookie.domain.lowercased())
            let matchesTarget = Self.cookie(cookie, matches: url) || (targetDomain.map {
                cookieDomain == $0 || cookieDomain.hasSuffix("." + $0) || $0.hasSuffix("." + cookieDomain)
            } ?? false)
            if matchesTarget {
                await store.httpCookieStore.deleteCookie(cookie)
            }
        }

        if let targetDomain {
            let types: Set<String> = [
                WKWebsiteDataTypeCookies,
                WKWebsiteDataTypeLocalStorage,
                WKWebsiteDataTypeIndexedDBDatabases
            ]
            let records = await store.dataRecords(ofTypes: types)
            let matchingRecords = records.filter { record in
                let name = Self.stripLeadingDot(record.displayName.lowercased())
                return name == targetDomain || name.hasSuffix("." + targetDomain) || targetDomain.hasSuffix("." + name)
            }
            if !matchingRecords.isEmpty {
                await store.removeData(ofTypes: types, for: matchingRecords)
            }
        }

        setUsesWebSession(false, for: url)
    }

    /// Loads the target URL inside an offscreen `WKWebView` attached to `WKWebsiteDataStore.default()`
    /// so sites gated by `localStorage`, JWT tokens, or client-side auth render full article HTML.
    func fetchRenderedHTMLWithWebSession(from url: URL) async -> (html: String, finalURL: URL)? {
        guard !isFetchingRenderedHTML else { return nil }
        isFetchingRenderedHTML = true
        defer { isFetchingRenderedHTML = false }

        return await withCheckedContinuation { continuation in
            self.activeContinuation = continuation

            let config = WKWebViewConfiguration()
            config.websiteDataStore = .default()
            let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
            view.navigationDelegate = self
            view.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_4 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 Mobile/15E148 Safari/604.1"
            self.activeWebView = view

            self.activeTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(15))
                self?.finishRenderedFetch(with: nil)
            }

            view.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15))
        }
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === activeWebView else { return }
        hydrationTask?.cancel()
        hydrationTask = Task { @MainActor [weak self] in
            // Allow post-load SPA hydration / authenticated API calls to populate article nodes.
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, let self, self.activeWebView === webView, self.activeContinuation != nil else { return }
            let rawHTML = try? await webView.evaluateJavaScript("document.documentElement.outerHTML") as? String
            if let rawHTML, !rawHTML.isEmpty {
                self.finishRenderedFetch(with: (html: rawHTML, finalURL: webView.url ?? URL(string: "about:blank")!))
            } else {
                self.finishRenderedFetch(with: nil)
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard webView === activeWebView else { return }
        finishRenderedFetch(with: nil)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard webView === activeWebView else { return }
        finishRenderedFetch(with: nil)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === activeWebView else { return }
        finishRenderedFetch(with: nil)
    }

    private func finishRenderedFetch(with result: (html: String, finalURL: URL)?) {
        hydrationTask?.cancel()
        hydrationTask = nil
        activeTimeoutTask?.cancel()
        activeTimeoutTask = nil
        activeWebView?.navigationDelegate = nil
        activeWebView?.stopLoading()
        activeWebView = nil

        guard let continuation = activeContinuation else { return }
        activeContinuation = nil
        continuation.resume(returning: result)
    }

    private func matchingCookies(for url: URL) async -> [HTTPCookie] {
        let all = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        return all.filter { Self.cookie($0, matches: url) }
    }

    private static func cookie(_ cookie: HTTPCookie, matches url: URL) -> Bool {
        if let expires = cookie.expiresDate, expires < Date() {
            return false
        }
        if cookie.isSecure, url.scheme?.lowercased() != "https" {
            return false
        }
        guard let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }

        let rawDomain = cookie.domain.lowercased()
        let bareDomain = stripLeadingDot(rawDomain)
        let hostMatches: Bool
        if rawDomain.hasPrefix(".") {
            hostMatches = host == bareDomain || host.hasSuffix(".\(bareDomain)")
        } else {
            hostMatches = host == bareDomain
        }
        guard hostMatches else { return false }

        let urlPath = url.path.isEmpty ? "/" : url.path
        let cookiePath = cookie.path.isEmpty ? "/" : cookie.path
        return cookiePath == "/" || urlPath.hasPrefix(cookiePath)
    }

    private static func stripLeadingDot(_ domain: String) -> String {
        domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
    }
}
