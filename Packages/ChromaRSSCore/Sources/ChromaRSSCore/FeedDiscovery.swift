import Foundation

public struct DiscoveredFeed: Sendable, Equatable {
    public let title: String?
    public let url: URL
    public init(title: String?, url: URL) {
        self.title = title
        self.url = url
    }
}

public enum FeedDiscoveryError: Error, LocalizedError {
    case invalidURL
    case httpStatus(Int)
    case noFeedFound

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "That doesn't look like a valid URL."
        case .httpStatus(let c): return "The server responded with HTTP \(c)."
        case .noFeedFound: return "No RSS, Atom or JSON feed could be found at that address."
        }
    }
}

public enum FeedDiscovery {
    public static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 Safari/605.1.15"
    private static let botUserAgent = "ChromaRSS/1.0 (+https://github.com/Kitatine/ChromaRSS)"

    /// Dedicated ephemeral session so feed refreshes avoid stale persisted `Alt-Svc` HTTP/3 caches.
    public static let defaultSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 18
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }()

    private static let transientTransportErrorCodes: Set<URLError.Code> = [
        .networkConnectionLost,
        .timedOut,
        .cannotConnectToHost,
        .secureConnectionFailed,
        .notConnectedToInternet
    ]

    public static func normalizedURL(from input: String) -> URL? {
        let wrapperChars = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "<>\"'"))
        var s = input.trimmingCharacters(in: wrapperChars)
        guard !s.isEmpty else { return nil }
        let lower = s.lowercased()
        if lower.hasPrefix("feed://") {
            s = "https://" + s.dropFirst("feed://".count)
        } else if lower.hasPrefix("feed:") {
            s = String(s.dropFirst("feed:".count))
        }
        if !s.contains("://") { s = "https://" + s }
        guard let u = URL(string: s), let host = u.host, !host.isEmpty else { return nil }
        return u
    }

    public static func extractFeedLinks(fromHTML html: String, baseURL: URL) -> [DiscoveredFeed] {
        guard let tagRegex = try? NSRegularExpression(pattern: "<link\\b[^>]*>", options: [.caseInsensitive]),
              let attrRegex = try? NSRegularExpression(pattern: "([A-Za-z_:][-A-Za-z0-9_:.]*)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s\"'=<>`]+))") else { return [] }
        let types: Set<String> = [
            "application/rss+xml",
            "application/atom+xml",
            "application/rdf+xml",
            "application/feed+json",
            "application/json",
            "text/xml",
            "application/xml"
        ]
        let ns = html as NSString
        var found: [DiscoveredFeed] = []
        for m in tagRegex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let tag = ns.substring(with: m.range)
            let tns = tag as NSString
            var attrs: [String: String] = [:]
            for a in attrRegex.matches(in: tag, range: NSRange(location: 0, length: tns.length)) {
                let key = tns.substring(with: a.range(at: 1)).lowercased()
                let value: String
                if a.range(at: 2).location != NSNotFound {
                    value = tns.substring(with: a.range(at: 2))
                } else if a.range(at: 3).location != NSNotFound {
                    value = tns.substring(with: a.range(at: 3))
                } else if a.range(at: 4).location != NSNotFound {
                    value = tns.substring(with: a.range(at: 4))
                } else {
                    continue
                }
                attrs[key] = value
            }
            guard let rel = attrs["rel"]?.lowercased(), rel.contains("alternate"),
                  let rawType = attrs["type"],
                  let mimeType = rawType.lowercased().components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces),
                  types.contains(mimeType),
                  let href = attrs["href"], !href.isEmpty,
                  let url = URL(string: HTMLTextExtractor.decodeEntities(href), relativeTo: baseURL)?.absoluteURL else { continue }
            if !found.contains(where: { $0.url == url }) {
                found.append(DiscoveredFeed(title: attrs["title"].map(HTMLTextExtractor.decodeEntities), url: url))
            }
        }
        return found
    }

    public static func fetch(
        url: URL,
        extraHeaders: [String: String] = [:],
        session: URLSession = FeedDiscovery.defaultSession
    ) async throws -> (Data, URLResponse) {
        let botRetryCodes: Set<Int> = [403, 406, 429]
        let transientServerCodes: Set<Int> = [500, 502, 503, 504]

        let (data, response) = try await executeWithTransportRetry(
            url: url,
            userAgent: userAgent,
            extraHeaders: extraHeaders,
            session: session
        )
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            if botRetryCodes.contains(http.statusCode) {
                let (retryData, retryResponse) = try await executeWithTransportRetry(
                    url: url,
                    userAgent: botUserAgent,
                    extraHeaders: extraHeaders,
                    session: session
                )
                if let retryHTTP = retryResponse as? HTTPURLResponse, !(200..<300).contains(retryHTTP.statusCode) {
                    throw FeedDiscoveryError.httpStatus(retryHTTP.statusCode)
                }
                return (retryData, retryResponse)
            }
            if transientServerCodes.contains(http.statusCode) {
                try? await Task.sleep(for: .milliseconds(350))
                let (retryData, retryResponse) = try await executeWithTransportRetry(
                    url: url,
                    userAgent: userAgent,
                    extraHeaders: extraHeaders,
                    session: session
                )
                if let retryHTTP = retryResponse as? HTTPURLResponse, !(200..<300).contains(retryHTTP.statusCode) {
                    throw FeedDiscoveryError.httpStatus(retryHTTP.statusCode)
                }
                return (retryData, retryResponse)
            }
            throw FeedDiscoveryError.httpStatus(http.statusCode)
        }
        return (data, response)
    }

    private static func executeWithTransportRetry(
        url: URL,
        userAgent: String,
        extraHeaders: [String: String] = [:],
        session: URLSession
    ) async throws -> (Data, URLResponse) {
        do {
            return try await performFetch(url: url, userAgent: userAgent, extraHeaders: extraHeaders, session: session)
        } catch let error as URLError where transientTransportErrorCodes.contains(error.code) {
            if session === URLSession.shared || session === FeedDiscovery.defaultSession {
                let config = URLSessionConfiguration.ephemeral
                config.waitsForConnectivity = false
                config.timeoutIntervalForRequest = 18
                config.timeoutIntervalForResource = 30
                let fallbackSession = URLSession(configuration: config)
                defer { fallbackSession.finishTasksAndInvalidate() }
                return try await performFetch(url: url, userAgent: userAgent, extraHeaders: extraHeaders, session: fallbackSession)
            }
            return try await performFetch(url: url, userAgent: userAgent, extraHeaders: extraHeaders, session: session)
        }
    }

    private static func performFetch(
        url: URL,
        userAgent: String,
        extraHeaders: [String: String] = [:],
        session: URLSession
    ) async throws -> (Data, URLResponse) {
        var req = URLRequest(url: url)
        req.timeoutInterval = 18
        req.assumesHTTP3Capable = false
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/rss+xml, application/atom+xml, application/feed+json, application/xml, text/xml, text/html;q=0.8, */*;q=0.5", forHTTPHeaderField: "Accept")
        for (header, value) in extraHeaders {
            req.setValue(value, forHTTPHeaderField: header)
        }
        return try await session.data(for: req)
    }

    public static func fetchFeed(
        at url: URL,
        extraHeaders: [String: String] = [:],
        session: URLSession = FeedDiscovery.defaultSession
    ) async throws -> ParsedFeed {
        let (data, response) = try await fetch(url: url, extraHeaders: extraHeaders, session: session)
        return try FeedParser.parse(data: data, baseURL: response.url ?? url)
    }

    public static func fetchFeed(
        feedURLString: String,
        rssHubInstanceURL: String = RSSHubResolver.defaultInstanceURL,
        extraHeaders: [String: String] = [:],
        session: URLSession = FeedDiscovery.defaultSession
    ) async throws -> ParsedFeed {
        if RSSHubResolver.isRSSHubScheme(feedURLString) {
            return try await fetchRSSHubFeed(
                feedURLString: feedURLString,
                rssHubInstanceURL: rssHubInstanceURL,
                extraHeaders: extraHeaders,
                session: session
            )
        }
        guard let url = RSSHubResolver.resolveFetchURL(for: feedURLString, instanceBaseURL: rssHubInstanceURL) else {
            throw FeedDiscoveryError.invalidURL
        }
        return try await fetchFeed(at: url, extraHeaders: extraHeaders, session: session)
    }

    private static func fetchRSSHubFeed(
        feedURLString: String,
        rssHubInstanceURL: String,
        extraHeaders: [String: String] = [:],
        session: URLSession = FeedDiscovery.defaultSession
    ) async throws -> ParsedFeed {
        let candidates = RSSHubResolver.candidateFetchURLs(for: feedURLString, instanceBaseURL: rssHubInstanceURL)
        guard !candidates.isEmpty else {
            throw FeedDiscoveryError.invalidURL
        }
        var lastError: Error?
        for candidate in candidates {
            do {
                return try await fetchFeed(at: candidate, extraHeaders: extraHeaders, session: session)
            } catch {
                lastError = error
            }
        }
        throw lastError ?? FeedDiscoveryError.invalidURL
    }

    public static func resolveFeed(
        from userInput: String,
        rssHubInstanceURL: String = RSSHubResolver.defaultInstanceURL,
        session: URLSession = FeedDiscovery.defaultSession
    ) async throws -> (feedURL: URL, parsedFeed: ParsedFeed) {
        if RSSHubResolver.isRSSHubScheme(userInput) {
            guard let canonical = RSSHubResolver.canonicalRSSHubURL(from: userInput),
                  let canonicalURL = URL(string: canonical) else {
                throw FeedDiscoveryError.invalidURL
            }
            let parsed = try await fetchRSSHubFeed(
                feedURLString: canonical,
                rssHubInstanceURL: rssHubInstanceURL,
                session: session
            )
            return (canonicalURL, parsed)
        }

        guard let url = normalizedURL(from: userInput) else { throw FeedDiscoveryError.invalidURL }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await fetch(url: url, session: session)
        } catch {
            if let route = RSSHubResolver.suggestedRSSHubRoute(for: url),
               let routeURL = URL(string: route),
               let parsed = try? await fetchRSSHubFeed(feedURLString: route, rssHubInstanceURL: rssHubInstanceURL, session: session) {
                return (routeURL, parsed)
            }
            throw error
        }
        let finalURL = response.url ?? url
        if let feed = try? FeedParser.parse(data: data, baseURL: finalURL) {
            return (finalURL, feed)
        }

        var candidates: [URL] = []
        func appendCandidate(_ candidate: URL?) {
            guard let candidate, !candidates.contains(candidate) else { return }
            candidates.append(candidate)
        }

        if let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) {
            for link in extractFeedLinks(fromHTML: html, baseURL: finalURL) {
                appendCandidate(link.url)
            }
        }

        let host = finalURL.host?.lowercased() ?? ""
        if host.contains("reddit.com"), !finalURL.path.hasSuffix(".rss"),
           var comps = URLComponents(url: finalURL, resolvingAgainstBaseURL: true) {
            let trimmed = comps.path.hasSuffix("/") ? String(comps.path.dropLast()) : comps.path
            comps.path = trimmed + "/.rss"
            appendCandidate(comps.url)
        }

        if host == "github.com" {
            let parts = finalURL.path.split(separator: "/")
            if parts.count == 2, var comps = URLComponents(url: finalURL, resolvingAgainstBaseURL: true) {
                let repoBase = "/\(parts[0])/\(parts[1])"
                comps.query = nil
                comps.fragment = nil
                for suffix in ["/releases.atom", "/commits.atom"] {
                    comps.path = repoBase + suffix
                    appendCandidate(comps.url)
                }
            }
        }

        if var originComps = URLComponents(url: finalURL, resolvingAgainstBaseURL: true) {
            let rawPath = originComps.path
            originComps.query = nil
            originComps.fragment = nil
            if !rawPath.isEmpty && rawPath != "/", let origin = originComps.url {
                let trimmed = rawPath.hasSuffix("/") ? String(rawPath.dropLast()) : rawPath
                for suffix in ["/feed", "/rss.xml", "/atom.xml", "/index.xml"] {
                    var sub = originComps
                    sub.path = trimmed + suffix
                    appendCandidate(sub.url ?? URL(string: trimmed + suffix, relativeTo: origin)?.absoluteURL)
                }
            }

            originComps.path = ""
            if let origin = originComps.url {
                for p in ["/feed", "/feed/", "/rss", "/rss.xml", "/atom.xml", "/index.xml", "/feed.xml", "/feed.json", "/rss/index.xml", "/feeds/posts/default"] {
                    appendCandidate(URL(string: p, relativeTo: origin)?.absoluteURL)
                }
            }
        }

        for c in candidates {
            if let (d, r) = try? await fetch(url: c, session: session),
               let feed = try? FeedParser.parse(data: d, baseURL: r.url ?? c) {
                return (r.url ?? c, feed)
            }
        }

        if let route = RSSHubResolver.suggestedRSSHubRoute(for: finalURL),
           let routeURL = URL(string: route),
           let parsed = try? await fetchRSSHubFeed(feedURLString: route, rssHubInstanceURL: rssHubInstanceURL, session: session) {
            return (routeURL, parsed)
        }

        throw FeedDiscoveryError.noFeedFound
    }
}
