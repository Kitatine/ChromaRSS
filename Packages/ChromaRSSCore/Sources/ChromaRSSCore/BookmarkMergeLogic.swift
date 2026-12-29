import Foundation

public enum BookmarkMergeLogic {
    private static let trackingQueryParameters: Set<String> = [
        "_ga", "_gl", "dclid", "fbclid", "gbraid", "gclid", "igshid",
        "li_fat_id", "mc_cid", "mc_eid", "msclkid", "oly_anon_id",
        "oly_enc_id", "ref_src", "ref_url", "si", "spm", "ttclid",
        "twclid", "vero_id", "wbraid", "yclid"
    ]

    /// Produces a normalized key for deduplicating and merging bookmarks pointing at the same webpage.
    public static func canonicalURLKey(for rawURL: String) -> String {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let parsedComponents: URLComponents?
        if let direct = URLComponents(string: trimmed), direct.host != nil {
            parsedComponents = direct
        } else if let normalized = FeedDiscovery.normalizedURL(from: trimmed) {
            parsedComponents = URLComponents(url: normalized, resolvingAgainstBaseURL: false)
        } else {
            parsedComponents = nil
        }

        guard var components = parsedComponents, let host = components.host, !host.isEmpty else {
            return trimmed.lowercased()
        }

        let scheme = (components.scheme ?? "https").lowercased()
        let canonicalScheme = (scheme == "http") ? "https" : scheme
        components.scheme = canonicalScheme
        components.host = host.lowercased()

        if let port = components.port {
            if (scheme == "http" && port == 80) || (scheme == "https" && port == 443) {
                components.port = nil
            }
        }

        var path = components.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        if path == "/" {
            path = ""
        }
        components.path = path
        components.fragment = nil

        if let items = components.queryItems {
            let filtered = items.filter { item in
                let name = item.name.lowercased()
                return !name.hasPrefix("utm_") && !trackingQueryParameters.contains(name)
            }
            components.queryItems = filtered.isEmpty ? nil : filtered
        }

        return components.string ?? trimmed.lowercased()
    }

    /// Unions existing and incoming tags, stripping leading `#`, trimming whitespace, and deduplicating case-insensitively.
    public static func mergeTags(_ existing: [String], _ incoming: [String]) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for raw in existing + incoming {
            var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while cleaned.hasPrefix("#") {
                cleaned.removeFirst()
                cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !cleaned.isEmpty else { continue }
            let key = cleaned.lowercased()
            if seen.insert(key).inserted {
                result.append(cleaned)
            }
        }
        return result
    }

    /// Combines optional bookmark notes without duplicating identical or substring notes.
    public static func mergeNotes(_ existing: String?, _ incoming: String?) -> String? {
        let left = existing?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let right = incoming?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if left.isEmpty && right.isEmpty { return nil }
        if left.isEmpty { return right }
        if right.isEmpty { return left }

        let leftLower = left.lowercased()
        let rightLower = right.lowercased()
        if leftLower == rightLower { return left.count >= right.count ? left : right }
        if leftLower.contains(rightLower) { return left }
        if rightLower.contains(leftLower) { return right }
        return "\(left)\n\n\(right)"
    }

    /// Prefers a descriptive title over an empty string, raw URL, or bare host.
    public static func pickBestTitle(existing: String, incoming: String, url: String) -> String {
        let trimmedExisting = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedIncoming = incoming.trimmingCharacters(in: .whitespacesAndNewlines)
        let existingIsGeneric = isGenericTitle(trimmedExisting, url: url)
        let incomingIsGeneric = isGenericTitle(trimmedIncoming, url: url)

        if !incomingIsGeneric {
            return trimmedIncoming
        }
        if !existingIsGeneric {
            return trimmedExisting
        }
        if !trimmedIncoming.isEmpty {
            return trimmedIncoming
        }
        return trimmedExisting
    }

    /// Prefers the richer (longer) non-empty cached HTML payload.
    public static func pickBestHTML(existing: String?, incoming: String?) -> String? {
        let left = existing?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let right = incoming?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if left.isEmpty && right.isEmpty { return nil }
        if left.isEmpty { return right }
        if right.isEmpty { return left }
        return right.count >= left.count ? right : left
    }

    private static func isGenericTitle(_ title: String, url: String) -> Bool {
        if title.isEmpty { return true }
        let titleLower = title.lowercased()
        let urlTrimmed = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if titleLower == urlTrimmed { return true }
        if let host = URL(string: url)?.host?.lowercased(), titleLower == host {
            return true
        }
        if let normalized = FeedDiscovery.normalizedURL(from: url),
           let host = normalized.host?.lowercased(),
           titleLower == host {
            return true
        }
        return false
    }
}
