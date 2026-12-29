import Foundation

public enum FeedFormat: String, Sendable, Equatable {
    case rss, atom, jsonFeed
}

public struct ParsedArticle: Sendable, Equatable {
    public var guid: String
    public var title: String
    public var link: String
    public var author: String?
    public var summary: String?
    public var contentHTML: String?
    public var imageURL: String?
    public var publishedAt: Date?
    public var commentsURL: String?

    public init(guid: String, title: String, link: String, author: String? = nil, summary: String? = nil,
                contentHTML: String? = nil, imageURL: String? = nil, publishedAt: Date? = nil,
                commentsURL: String? = nil) {
        self.guid = guid
        self.title = title
        self.link = link
        self.author = author
        self.summary = summary
        self.contentHTML = contentHTML
        self.imageURL = imageURL
        self.publishedAt = publishedAt
        self.commentsURL = commentsURL
    }
}

public struct ParsedFeed: Sendable, Equatable {
    public var title: String
    public var siteURL: String?
    public var description: String?
    public var iconURL: String?
    public var format: FeedFormat
    public var articles: [ParsedArticle]

    public init(title: String, siteURL: String? = nil, description: String? = nil, iconURL: String? = nil,
                format: FeedFormat, articles: [ParsedArticle]) {
        self.title = title
        self.siteURL = siteURL
        self.description = description
        self.iconURL = iconURL
        self.format = format
        self.articles = articles
    }
}

public struct OPMLOutlineItem: Sendable, Equatable {
    public var title: String
    public var feedURL: String
    public var siteURL: String?
    public var folder: String?

    public init(title: String, feedURL: String, siteURL: String? = nil, folder: String? = nil) {
        self.title = title
        self.feedURL = feedURL
        self.siteURL = siteURL
        self.folder = folder
    }
}

public enum HTMLTextExtractor {
    private static let scriptStyleRegex = try? NSRegularExpression(pattern: "(?is)<(script|style)[^>]*>.*?</\\1>")
    private static let blockBreakRegex = try? NSRegularExpression(pattern: "(?i)(</p>|<br\\s*/?>|</div>|</h[1-6]>|</li>|</blockquote>)")
    private static let tagRegex = try? NSRegularExpression(pattern: "<[^>]+>")
    private static let horizontalSpaceRegex = try? NSRegularExpression(pattern: "[ \\t\\u{00A0}]+")
    private static let newlineSpaceRegex = try? NSRegularExpression(pattern: " ?\\n ?")
    private static let multiNewlineRegex = try? NSRegularExpression(pattern: "\\n{3,}")
    private static let whitespaceRegex = try? NSRegularExpression(pattern: "\\s+")
    private static let numericEntityRegex = try? NSRegularExpression(pattern: "&#(x?)([0-9A-Fa-f]+);", options: [.caseInsensitive])

    /// Strips tags/scripts/styles, decodes entities and collapses whitespace.
    public static func plainText(from html: String, maxLength: Int = 280, preserveParagraphs: Bool = false) -> String {
        if !preserveParagraphs && maxLength > 0 {
            return fastPlainExcerpt(from: html, maxLength: maxLength)
        }

        let boundedInput = html

        if !boundedInput.contains("<") && !boundedInput.contains("&") {
            let collapsed = preserveParagraphs ? boundedInput : replace(boundedInput, regex: whitespaceRegex, with: " ")
            let trimmed = collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
            if maxLength > 0, trimmed.count > maxLength {
                return String(trimmed.prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
            }
            return trimmed
        }

        var s = boundedInput
        s = replace(s, regex: scriptStyleRegex, with: " ")
        if preserveParagraphs {
            s = replace(s, regex: blockBreakRegex, with: "\n\n")
        }
        s = replace(s, regex: tagRegex, with: " ")
        s = decodeEntities(s)
        if preserveParagraphs {
            s = replace(s, regex: horizontalSpaceRegex, with: " ")
            s = replace(s, regex: newlineSpaceRegex, with: "\n")
            s = replace(s, regex: multiNewlineRegex, with: "\n\n")
        } else {
            s = replace(s, regex: whitespaceRegex, with: " ")
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if maxLength > 0, s.count > maxLength {
            s = String(s.prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
        }
        return s
    }

    /// Single-pass scanner that avoids regex allocations and stops as soon as `maxLength + 1` characters are emitted.
    private static func fastPlainExcerpt(from html: String, maxLength: Int) -> String {
        let bytes = Array(html.utf8)
        let count = bytes.count
        guard count > 0 else { return "" }

        var output = String()
        output.reserveCapacity(min(maxLength + 4, count))
        var emittedCount = 0
        var pendingSpace = false
        var truncated = false
        var i = 0

        func appendChar(_ ch: Character) {
            if ch.isWhitespace {
                if emittedCount > 0 { pendingSpace = true }
                return
            }
            if pendingSpace {
                if emittedCount >= maxLength {
                    truncated = true
                    return
                }
                output.append(" ")
                emittedCount += 1
                pendingSpace = false
            }
            if emittedCount >= maxLength {
                truncated = true
                return
            }
            output.append(ch)
            emittedCount += 1
        }

        func appendDecodedEntity(_ text: String) {
            for ch in text {
                appendChar(ch)
                if truncated { return }
            }
        }

        while i < count && !truncated {
            let b = bytes[i]
            if b == 0x3C /* '<' */ {
                // Check for <script or <style (case-insensitive)
                if let closingTag = skipBlockTagName(bytes: bytes, from: i + 1) {
                    if let endIdx = findClosingTag(bytes: bytes, tag: closingTag, from: i + 1) {
                        i = endIdx
                    } else {
                        i = count
                    }
                    if emittedCount > 0 { pendingSpace = true }
                    continue
                }
                // Check for HTML comment <!-- ... -->
                if i + 3 < count && bytes[i + 1] == 0x21 && bytes[i + 2] == 0x2D && bytes[i + 3] == 0x2D {
                    var j = i + 4
                    var found = false
                    while j + 2 < count {
                        if bytes[j] == 0x2D && bytes[j + 1] == 0x2D && bytes[j + 2] == 0x3E {
                            i = j + 3
                            found = true
                            break
                        }
                        j += 1
                    }
                    if !found { i = count }
                    if emittedCount > 0 { pendingSpace = true }
                    continue
                }
                // Skip generic tag until '>'
                var j = i + 1
                while j < count && bytes[j] != 0x3E /* '>' */ {
                    j += 1
                }
                i = (j < count) ? (j + 1) : count
                if emittedCount > 0 { pendingSpace = true }
                continue
            }

            if b == 0x26 /* '&' */ {
                var j = i + 1
                let limit = min(count, i + 12)
                var foundSemi = false
                while j < limit {
                    let c = bytes[j]
                    if c == 0x3B /* ';' */ {
                        foundSemi = true
                        break
                    }
                    if c == 0x20 || c == 0x3C || c == 0x26 {
                        break
                    }
                    j += 1
                }
                if foundSemi, let decoded = decodeSingleEntity(bytes: bytes, start: i + 1, end: j) {
                    appendDecodedEntity(decoded)
                    i = j + 1
                    continue
                }
            }

            // Fast ASCII path
            if b < 0x80 {
                if b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09 || b == 0x0C || b == 0x0B {
                    if emittedCount > 0 { pendingSpace = true }
                } else {
                    appendChar(Character(UnicodeScalar(b)))
                }
                i += 1
            } else {
                // Multi-byte UTF-8 sequence
                let seqLen: Int
                if b & 0xE0 == 0xC0 { seqLen = 2 }
                else if b & 0xF0 == 0xE0 { seqLen = 3 }
                else if b & 0xF8 == 0xF0 { seqLen = 4 }
                else { seqLen = 1 }
                let end = min(count, i + seqLen)
                if let str = String(bytes: bytes[i..<end], encoding: .utf8) {
                    appendDecodedEntity(str)
                }
                i = end
            }
        }

        if truncated {
            while let last = output.last, last.isWhitespace {
                output.removeLast()
            }
            output.append("…")
        }
        return output
    }

    private static func skipBlockTagName(bytes: [UInt8], from start: Int) -> [UInt8]? {
        // Matches "script" or "style" followed by whitespace, '>', or '/'
        let script: [UInt8] = [0x73, 0x63, 0x72, 0x69, 0x70, 0x74] // script
        let style: [UInt8] = [0x73, 0x74, 0x79, 0x6C, 0x65]        // style
        for candidate in [script, style] {
            let end = start + candidate.count
            guard end < bytes.count else { continue }
            var matched = true
            for k in 0..<candidate.count {
                let c = bytes[start + k]
                let lower = (c >= 0x41 && c <= 0x5A) ? (c + 32) : c
                if lower != candidate[k] {
                    matched = false
                    break
                }
            }
            if matched {
                let next = bytes[end]
                if next == 0x3E || next == 0x2F || next == 0x20 || next == 0x0A || next == 0x0D || next == 0x09 {
                    return candidate
                }
            }
        }
        return nil
    }

    private static func findClosingTag(bytes: [UInt8], tag: [UInt8], from start: Int) -> Int? {
        let count = bytes.count
        var i = start
        while i + tag.count + 2 < count {
            if bytes[i] == 0x3C /* '<' */ && bytes[i + 1] == 0x2F /* '/' */ {
                var matched = true
                for k in 0..<tag.count {
                    let c = bytes[i + 2 + k]
                    let lower = (c >= 0x41 && c <= 0x5A) ? (c + 32) : c
                    if lower != tag[k] {
                        matched = false
                        break
                    }
                }
                if matched {
                    var j = i + 2 + tag.count
                    while j < count && bytes[j] != 0x3E /* '>' */ {
                        j += 1
                    }
                    return (j < count) ? (j + 1) : count
                }
            }
            i += 1
        }
        return nil
    }

    private static func decodeSingleEntity(bytes: [UInt8], start: Int, end: Int) -> String? {
        guard end > start else { return nil }
        if bytes[start] == 0x23 /* '#' */ {
            let isHex = (start + 1 < end) && (bytes[start + 1] == 0x78 || bytes[start + 1] == 0x58)
            let digitsStart = isHex ? (start + 2) : (start + 1)
            guard digitsStart < end,
                  let digits = String(bytes: bytes[digitsStart..<end], encoding: .ascii),
                  let val = UInt32(digits, radix: isHex ? 16 : 10),
                  let scalar = Unicode.Scalar(val) else {
                return nil
            }
            return String(Character(scalar))
        }
        guard let name = String(bytes: bytes[start..<end], encoding: .ascii) else { return nil }
        switch name {
        case "nbsp": return " "
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        case "rsquo": return "’"
        case "lsquo": return "‘"
        case "ldquo": return "“"
        case "rdquo": return "”"
        case "hellip": return "…"
        case "mdash": return "—"
        case "ndash": return "–"
        default: return nil
        }
    }

    public static func decodeEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        let ns = input as NSString
        var result = ""
        var last = 0
        if let regex = numericEntityRegex {
            for m in regex.matches(in: input, range: NSRange(location: 0, length: ns.length)) {
                result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                let isHex = ns.substring(with: m.range(at: 1)).lowercased() == "x"
                let num = ns.substring(with: m.range(at: 2))
                if let v = UInt32(num, radix: isHex ? 16 : 10), let u = Unicode.Scalar(v) {
                    result += String(Character(u))
                } else {
                    result += ns.substring(with: m.range)
                }
                last = m.range.location + m.range.length
            }
        }
        result += ns.substring(from: last)
        let named: [(String, String)] = [
            ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"),
            ("&rsquo;", "’"), ("&lsquo;", "‘"), ("&ldquo;", "“"), ("&rdquo;", "”"),
            ("&hellip;", "…"), ("&mdash;", "—"), ("&ndash;", "–"), ("&amp;", "&")
        ]
        for (k, v) in named { result = result.replacingOccurrences(of: k, with: v) }
        return result
    }

    static func replace(_ s: String, regex: NSRegularExpression?, with template: String) -> String {
        guard let regex else { return s }
        let range = NSRange(location: 0, length: (s as NSString).length)
        return regex.stringByReplacingMatches(in: s, range: range, withTemplate: template)
    }
}
