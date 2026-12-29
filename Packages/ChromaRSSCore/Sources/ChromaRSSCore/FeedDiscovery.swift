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

    /// Maps well-known platform web URLs directly to their official native RSS/Atom feeds
    /// so users avoid scraping delays or unreliable third-party mirrors.
    public static func nativeFeedCandidates(for url: URL) -> [DiscoveredFeed] {
        guard let rawHost = url.host?.lowercased(), !rawHost.isEmpty else { return [] }
        let host = stripCommonSubdomain(rawHost)
        let pathLower = url.path.lowercased()
        let parts = url.path.split(separator: "/").map(String.init)
        var candidates: [DiscoveredFeed] = []

        func append(_ title: String, _ urlString: String) {
            guard let candidateURL = URL(string: urlString),
                  !candidates.contains(where: { $0.url == candidateURL }) else { return }
            candidates.append(DiscoveredFeed(title: title, url: candidateURL))
        }

        // GitHub repos -> releases.atom / commits.atom / tags.atom
        if host == "github.com" {
            let reserved: Set<String> = [
                "explore", "trending", "topics", "settings", "notifications", "orgs",
                "search", "login", "signup", "marketplace", "sponsors", "features",
                "pricing", "enterprise", "about", "collections", "events"
            ]
            if parts.count >= 2,
               !reserved.contains(parts[0].lowercased()),
               !pathLower.hasSuffix(".atom"),
               !pathLower.hasSuffix(".xml"),
               !pathLower.hasSuffix(".rss") {
                let owner = parts[0]
                let repo = parts[1]
                let base = "https://github.com/\(owner)/\(repo)"
                if parts.count >= 3 && parts[2].lowercased() == "commits" {
                    append("\(repo) Commits", "\(base)/commits.atom")
                    append("\(repo) Releases", "\(base)/releases.atom")
                } else if parts.count == 2 || (parts.count >= 3 && ["releases", "tags"].contains(parts[2].lowercased())) {
                    append("\(repo) Releases", "\(base)/releases.atom")
                    append("\(repo) Commits", "\(base)/commits.atom")
                    append("\(repo) Tags", "\(base)/tags.atom")
                }
            }
            return candidates
        }

        // Reddit subreddits & users -> .rss
        if host == "reddit.com" {
            guard !pathLower.hasSuffix(".rss"), !pathLower.hasSuffix(".json") else { return [] }
            let sortSegments: Set<String> = ["hot", "new", "top", "rising", "best"]
            if parts.count >= 2, parts[0].lowercased() == "r" {
                let sub = parts[1]
                if parts.count == 2 || (parts.count == 3 && sortSegments.contains(parts[2].lowercased())) {
                    append("r/\(sub)", "https://www.reddit.com/r/\(sub)/.rss")
                }
            } else if parts.count >= 2, ["user", "u"].contains(parts[0].lowercased()) {
                let user = parts[1]
                append("u/\(user)", "https://www.reddit.com/user/\(user)/.rss")
            }
            return candidates
        }

        // YouTube channels & playlists -> official videos.xml Atom feed
        if host == "youtube.com" {
            if parts.count >= 2, parts[0].lowercased() == "channel" {
                let channelID = parts[1]
                append("YouTube Channel", "https://www.youtube.com/feeds/videos.xml?channel_id=\(channelID)")
            } else if parts.first?.lowercased() == "playlist",
                      let listID = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                          .queryItems?.first(where: { $0.name.lowercased() == "list" })?.value,
                      !listID.isEmpty {
                append("YouTube Playlist", "https://www.youtube.com/feeds/videos.xml?playlist_id=\(listID)")
            }
            return candidates
        }

        // Substack newsletters -> https://<pub>.substack.com/feed
        if host.hasSuffix(".substack.com"), host != "substack.com" {
            if pathLower != "/feed", !pathLower.hasSuffix(".xml"), !pathLower.hasSuffix(".rss") {
                append("Substack Feed", "https://\(rawHost)/feed")
            }
            return candidates
        }

        // Medium users & publications -> https://medium.com/feed/<handle-or-pub>
        if host == "medium.com" {
            let reserved: Set<String> = [
                "feed", "tag", "search", "me", "plans", "about", "p", "m", "membership", "jobs"
            ]
            if let first = parts.first {
                if first.hasPrefix("@") {
                    append("Medium \(first)", "https://medium.com/feed/\(first)")
                } else if !reserved.contains(first.lowercased()) {
                    append("Medium \(first)", "https://medium.com/feed/\(first)")
                }
            }
            return candidates
        }

        // Lobsters -> /rss or /t/<tag>.rss
        if host == "lobste.rs" {
            guard !pathLower.hasSuffix(".rss") else { return [] }
            if parts.count >= 2, parts[0].lowercased() == "t" {
                let tag = parts[1]
                append("Lobsters #\(tag)", "https://lobste.rs/t/\(tag).rss")
            } else if parts.isEmpty || ["newest", "active", "recent"].contains(parts[0].lowercased()) {
                append("Lobsters", "https://lobste.rs/rss")
            }
            return candidates
        }

        // Hacker News -> hnrss.org frontpage / official rss
        if host == "news.ycombinator.com" {
            guard !pathLower.hasSuffix("rss") else { return [] }
            if parts.isEmpty || ["news", "newest", "front", "best", "show", "ask"].contains(parts[0].lowercased()) {
                append("Hacker News Frontpage", "https://hnrss.org/frontpage")
                append("Hacker News", "https://news.ycombinator.com/rss")
            }
            return candidates
        }

        return candidates
    }

    /// Extracts embedded official YouTube channel Atom feeds from `@handle` HTML pages.
    public static func extractEmbeddedChannelFeeds(fromHTML html: String, baseURL: URL) -> [DiscoveredFeed] {
        guard let host = baseURL.host?.lowercased(), host.contains("youtube.com") else { return [] }
        let patterns = [
            "\"externalId\"\\s*:\\s*\"(UC[A-Za-z0-9_-]{20,})\"",
            "\"channelId\"\\s*:\\s*\"(UC[A-Za-z0-9_-]{20,})\""
        ]
        let ns = html as NSString
        let range = NSRange(location: 0, length: ns.length)
        var found: [DiscoveredFeed] = []
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            if let match = regex.firstMatch(in: html, range: range), match.numberOfRanges >= 2 {
                let channelID = ns.substring(with: match.range(at: 1))
                if let feedURL = URL(string: "https://www.youtube.com/feeds/videos.xml?channel_id=\(channelID)"),
                   !found.contains(where: { $0.url == feedURL }) {
                    found.append(DiscoveredFeed(title: "YouTube Channel", url: feedURL))
                }
                break
            }
        }
        return found
    }

    private static func stripCommonSubdomain(_ host: String) -> String {
        for prefix in ["www.", "m.", "old."] where host.hasPrefix(prefix) {
            return String(host.dropFirst(prefix.count))
        }
        return host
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

        // Try direct official native RSS/Atom conversions before scraping HTML pages.
        let directNative = nativeFeedCandidates(for: url)
        for candidate in directNative {
            if let (d, r) = try? await fetch(url: candidate.url, session: session),
               let feed = try? FeedParser.parse(data: d, baseURL: r.url ?? candidate.url) {
                return (r.url ?? candidate.url, feed)
            }
        }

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
            for embedded in extractEmbeddedChannelFeeds(fromHTML: html, baseURL: finalURL) {
                appendCandidate(embedded.url)
            }
        }

        for native in nativeFeedCandidates(for: finalURL) {
            appendCandidate(native.url)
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
