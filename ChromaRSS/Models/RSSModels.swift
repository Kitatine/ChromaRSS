import Foundation
import SwiftData
import ChromaRSSCore

@Model
final class Feed {
    #Index<Feed>([\.profileID, \.feedURL], [\.profileID, \.title])

    var profileID: String = FeedProfile.defaultID
    var feedURL: String
    var title: String
    var siteURL: String?
    var feedDescription: String?
    var iconURL: String?
    var folderName: String?
    var preferExtensionBrowser: Bool
    var lastUpdated: Date?
    var createdAt: Date
    @Relationship(deleteRule: .cascade, inverse: \Article.feed) var articles: [Article] = []

    init(
        feedURL: String,
        title: String,
        siteURL: String? = nil,
        feedDescription: String? = nil,
        iconURL: String? = nil,
        folderName: String? = nil,
        preferExtensionBrowser: Bool = true,
        profileID: String = FeedProfile.defaultID
    ) {
        self.profileID = profileID
        self.feedURL = feedURL
        self.title = title
        self.siteURL = siteURL
        self.feedDescription = feedDescription
        self.iconURL = iconURL
        self.folderName = folderName
        self.preferExtensionBrowser = preferExtensionBrowser
        self.createdAt = Date()
    }

    var unreadCount: Int { articles.filter { !$0.isRead }.count }
}

@Model
final class Article {
    #Index<Article>([\.profileID, \.sortDate], [\.profileID, \.feedURL, \.sortDate], [\.profileID, \.isRead], [\.profileID, \.isStarred])

    @Attribute(.unique) var uniqueKey: String
    var profileID: String = FeedProfile.defaultID
    var feedURL: String
    var guid: String
    var title: String
    var link: String
    var author: String?
    var summary: String?
    var contentHTML: String?
    var imageURL: String?
    var publishedAt: Date?
    var commentsURL: String?
    var sortDate: Date
    var isRead: Bool
    var isStarred: Bool
    var feed: Feed?

    init(
        feedURL: String,
        guid: String,
        title: String,
        link: String,
        author: String? = nil,
        summary: String? = nil,
        contentHTML: String? = nil,
        imageURL: String? = nil,
        publishedAt: Date? = nil,
        commentsURL: String? = nil,
        profileID: String = FeedProfile.defaultID
    ) {
        self.profileID = profileID
        self.uniqueKey = Self.makeUniqueKey(profileID: profileID, feedURL: feedURL, guid: guid)
        self.feedURL = feedURL
        self.guid = guid
        self.title = title
        self.link = link
        self.author = author
        self.summary = summary
        self.contentHTML = contentHTML
        self.imageURL = imageURL
        self.publishedAt = publishedAt
        self.commentsURL = commentsURL
        self.sortDate = publishedAt ?? Date()
        self.isRead = false
        self.isStarred = false
    }

    static func makeUniqueKey(profileID: String, feedURL: String, guid: String) -> String {
        profileID == FeedProfile.defaultID ? "\(feedURL)|\(guid)" : "\(profileID)|\(feedURL)|\(guid)"
    }

    var resolvedURL: URL? {
        Self.resolveHTTPURL(link)
    }

    var resolvedCommentsURL: URL? {
        guard let commentsURL else { return nil }
        return Self.resolveHTTPURL(commentsURL)
    }

    private static func resolveHTTPURL(_ rawString: String) -> URL? {
        let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let direct = URL(string: trimmed) { return direct }
        if let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) {
            return URL(string: encoded)
        }
        return nil
    }
}

enum BookmarkTagCodec {
    static func normalize(_ rawTags: [String]) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for raw in rawTags {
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

    static func parseInput(_ input: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",，;\n")
        return normalize(input.components(separatedBy: separators))
    }

    static func encode(_ tags: [String]) -> String {
        let normalized = normalize(tags)
        guard let data = try? JSONEncoder().encode(normalized),
              let string = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return string
    }

    static func decode(_ storage: String) -> [String] {
        guard let data = storage.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return normalize(decoded)
    }
}

@Model
final class BookmarkItem {
    #Index<BookmarkItem>([\.profileID, \.createdAt], [\.profileID, \.canonicalURL])

    @Attribute(.unique) var id: UUID
    var profileID: String = FeedProfile.defaultID
    var canonicalURL: String = ""
    var url: String
    var title: String
    var sourceName: String?
    var snippetText: String?
    var note: String?
    var tagsStorage: String
    var imageURL: String?
    var cachedContentHTML: String?
    var createdAt: Date

    init(
        id: UUID = UUID(),
        url: String,
        title: String,
        sourceName: String? = nil,
        snippetText: String? = nil,
        note: String? = nil,
        tags: [String] = [],
        imageURL: String? = nil,
        cachedContentHTML: String? = nil,
        createdAt: Date = Date(),
        profileID: String = FeedProfile.defaultID
    ) {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = id
        self.profileID = profileID
        self.url = trimmedURL
        self.canonicalURL = BookmarkMergeLogic.canonicalURLKey(for: trimmedURL)
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sourceName = sourceName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.snippetText = snippetText?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.note = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.tagsStorage = BookmarkTagCodec.encode(tags)
        self.imageURL = imageURL
        self.cachedContentHTML = cachedContentHTML
        self.createdAt = createdAt
    }

    var tags: [String] {
        get { BookmarkTagCodec.decode(tagsStorage) }
        set { tagsStorage = BookmarkTagCodec.encode(newValue) }
    }

    var isSnippet: Bool {
        !(snippetText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    var resolvedURL: URL? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let direct = URL(string: trimmed) { return direct }
        if let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) {
            return URL(string: encoded)
        }
        return nil
    }

    var displayHost: String {
        resolvedURL?.host ?? sourceName ?? url
    }
}
