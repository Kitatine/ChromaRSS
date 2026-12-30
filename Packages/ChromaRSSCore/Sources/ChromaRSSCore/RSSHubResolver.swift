import Foundation

public struct RSSHubInstancePreset: Sendable, Identifiable, Equatable {
    public let name: String
    public let url: String
    public var id: String { url }

    public init(name: String, url: String) {
        self.name = name
        self.url = url
    }
}

/// Utilities for normalizing `rsshub://` routes, mapping them onto the configured RSSHub instance,
/// and deriving suggested RSSHub routes for popular websites that do not publish native RSS feeds.
public enum RSSHubResolver {
    public static let defaultInstanceURL = "https://rsshub.rssforever.com"

    public static let publicMirrorFallbackURLs: [String] = [
        "https://rsshub.rssforever.com",
        "https://rsshub.cups.moe"
    ]

    public static let legacyPublicInstanceHosts: Set<String> = [
        "rsshub.app",
        "rsshub.rssforever.com",
        "rsshub.cups.moe",
        "rsshub.pseudoyu.com"
    ]

    public static let publicInstancePresets: [RSSHubInstancePreset] = [
        RSSHubInstancePreset(name: "Mirror (rsshub.rssforever.com)", url: "https://rsshub.rssforever.com"),
        RSSHubInstancePreset(name: "Mirror (rsshub.cups.moe)", url: "https://rsshub.cups.moe"),
        RSSHubInstancePreset(name: "Official (rsshub.app)", url: "https://rsshub.app")
    ]

    private static let wrapperChars = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "<>\"'"))
    private static let reservedTwitterHandles: Set<String> = [
        "home", "explore", "search", "i", "settings", "notifications", "messages"
    ]

    public static func normalizedBaseURL(_ raw: String) -> URL? {
        var trimmed = raw.trimmingCharacters(in: wrapperChars)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.contains("://") {
            trimmed = "https://" + trimmed
        }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    public static func isRSSHubScheme(_ input: String) -> Bool {
        input.trimmingCharacters(in: wrapperChars)
            .lowercased()
            .hasPrefix("rsshub://")
    }

    public static func canonicalRSSHubURL(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: wrapperChars)
        guard trimmed.lowercased().hasPrefix("rsshub://") else { return nil }
        var route = String(trimmed.dropFirst("rsshub://".count))
        while route.hasPrefix("/") {
            route.removeFirst()
        }
        while route.hasSuffix("/") && route.count > 1 && !route.contains("?") {
            route.removeLast()
        }
        guard !route.isEmpty else { return nil }
        return "rsshub://\(route)"
    }

    public static func isKnownPublicInstance(_ instanceBaseURL: String) -> Bool {
        guard let host = normalizedBaseURL(instanceBaseURL)?.host?.lowercased() else {
            return true
        }
        return legacyPublicInstanceHosts.contains(host)
    }

    public static func candidateFetchURLs(
        for feedURLString: String,
        instanceBaseURL: String = defaultInstanceURL
    ) -> [URL] {
        let trimmed = feedURLString.trimmingCharacters(in: wrapperChars)
        guard isRSSHubScheme(trimmed) else {
            return URL(string: trimmed).map { [$0] } ?? []
        }

        var candidates: [URL] = []
        var seen: Set<String> = []
        func appendIfNew(_ url: URL?) {
            guard let url, seen.insert(url.absoluteString).inserted else { return }
            candidates.append(url)
        }

        appendIfNew(resolveFetchURL(for: trimmed, instanceBaseURL: instanceBaseURL))
        if isKnownPublicInstance(instanceBaseURL) {
            for mirror in publicMirrorFallbackURLs {
                appendIfNew(resolveFetchURL(for: trimmed, instanceBaseURL: mirror))
            }
        }
        return candidates
    }

    public static func resolveFetchURL(
        for feedURLString: String,
        instanceBaseURL: String = defaultInstanceURL
    ) -> URL? {
        let trimmed = feedURLString.trimmingCharacters(in: wrapperChars)
        guard isRSSHubScheme(trimmed) else {
            return URL(string: trimmed)
        }
        guard let canonical = canonicalRSSHubURL(from: trimmed) else { return nil }
        let route = String(canonical.dropFirst("rsshub://".count))
        let base = normalizedBaseURL(instanceBaseURL) ?? URL(string: defaultInstanceURL)!
        let baseString = base.absoluteString.hasSuffix("/")
            ? String(base.absoluteString.dropLast())
            : base.absoluteString
        return URL(string: "\(baseString)/\(route)")
    }

    public static func suggestedRSSHubRoute(for websiteURL: URL) -> String? {
        guard let rawHost = websiteURL.host?.lowercased() else { return nil }
        let host = rawHost.hasPrefix("www.") ? String(rawHost.dropFirst(4)) : rawHost
        let parts = websiteURL.path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)

        switch host {
        case "t.me", "telegram.me":
            if parts.count >= 2, parts[0].lowercased() == "s" {
                return "rsshub://telegram/channel/\(parts[1])"
            }
            if let channel = parts.first, !channel.isEmpty, !channel.hasPrefix("+") {
                return "rsshub://telegram/channel/\(channel)"
            }
            return nil

        case "github.com":
            if parts.first?.lowercased() == "trending" {
                let lang = parts.count >= 2 ? parts[1] : "any"
                return "rsshub://github/trending/daily/\(lang)"
            }
            return nil

        case "space.bilibili.com":
            if let uid = parts.first, uid.allSatisfy(\.isNumber), !uid.isEmpty {
                return "rsshub://bilibili/user/video/\(uid)"
            }
            return nil

        case "weibo.com", "m.weibo.cn":
            if parts.count >= 2, parts[0].lowercased() == "u", !parts[1].isEmpty {
                return "rsshub://weibo/user/\(parts[1])"
            }
            return nil

        case "x.com", "twitter.com":
            if parts.count == 1 {
                let handle = parts[0].hasPrefix("@") ? String(parts[0].dropFirst()) : parts[0]
                let lower = handle.lowercased()
                if !handle.isEmpty, !reservedTwitterHandles.contains(lower) {
                    return "rsshub://twitter/user/\(handle)"
                }
            }
            return nil

        case "zhihu.com":
            if parts.count >= 2, parts[0].lowercased() == "people", !parts[1].isEmpty {
                return "rsshub://zhihu/people/activities/\(parts[1])"
            }
            return nil

        case "xiaoyuzhoufm.com":
            if parts.count >= 2, parts[0].lowercased() == "podcast", !parts[1].isEmpty {
                return "rsshub://xiaoyuzhou/podcast/\(parts[1])"
            }
            return nil

        case "36kr.com":
            if parts.first?.lowercased() == "newsflashes" {
                return "rsshub://36kr/newsflashes"
            }
            return nil

        case "sspai.com":
            if parts.isEmpty {
                return "rsshub://sspai/index"
            }
            if parts.first?.lowercased() == "matrix" {
                return "rsshub://sspai/matrix"
            }
            return nil

        default:
            return nil
        }
    }
}
