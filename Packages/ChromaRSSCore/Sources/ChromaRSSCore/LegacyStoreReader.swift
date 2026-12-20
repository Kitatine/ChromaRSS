import Foundation
import SQLite3

public struct LegacyFeedRecord: Sendable, Equatable {
    public let feedURL: String
    public let title: String
    public let siteURL: String?
    public let feedDescription: String?
    public let iconURL: String?
    public let folderName: String?
    public let preferExtensionBrowser: Bool
    public let lastUpdated: Date?
    public let createdAt: Date?

    public init(
        feedURL: String,
        title: String,
        siteURL: String? = nil,
        feedDescription: String? = nil,
        iconURL: String? = nil,
        folderName: String? = nil,
        preferExtensionBrowser: Bool = true,
        lastUpdated: Date? = nil,
        createdAt: Date? = nil
    ) {
        self.feedURL = feedURL
        self.title = title
        self.siteURL = siteURL
        self.feedDescription = feedDescription
        self.iconURL = iconURL
        self.folderName = folderName
        self.preferExtensionBrowser = preferExtensionBrowser
        self.lastUpdated = lastUpdated
        self.createdAt = createdAt
    }
}

public struct LegacyArticleRecord: Sendable, Equatable {
    public let feedURL: String
    public let guid: String
    public let title: String
    public let link: String
    public let author: String?
    public let summary: String?
    public let contentHTML: String?
    public let imageURL: String?
    public let publishedAt: Date?
    public let sortDate: Date
    public let isRead: Bool
    public let isStarred: Bool

    public init(
        feedURL: String,
        guid: String,
        title: String,
        link: String,
        author: String? = nil,
        summary: String? = nil,
        contentHTML: String? = nil,
        imageURL: String? = nil,
        publishedAt: Date? = nil,
        sortDate: Date,
        isRead: Bool = false,
        isStarred: Bool = false
    ) {
        self.feedURL = feedURL
        self.guid = guid
        self.title = title
        self.link = link
        self.author = author
        self.summary = summary
        self.contentHTML = contentHTML
        self.imageURL = imageURL
        self.publishedAt = publishedAt
        self.sortDate = sortDate
        self.isRead = isRead
        self.isStarred = isStarred
    }
}

public struct LegacyBookmarkRecord: Sendable, Equatable {
    public let id: UUID
    public let url: String
    public let title: String
    public let sourceName: String?
    public let snippetText: String?
    public let note: String?
    public let tagsStorage: String
    public let imageURL: String?
    public let cachedContentHTML: String?
    public let createdAt: Date

    public init(
        id: UUID,
        url: String,
        title: String,
        sourceName: String? = nil,
        snippetText: String? = nil,
        note: String? = nil,
        tagsStorage: String = "[]",
        imageURL: String? = nil,
        cachedContentHTML: String? = nil,
        createdAt: Date
    ) {
        self.id = id
        self.url = url
        self.title = title
        self.sourceName = sourceName
        self.snippetText = snippetText
        self.note = note
        self.tagsStorage = tagsStorage
        self.imageURL = imageURL
        self.cachedContentHTML = cachedContentHTML
        self.createdAt = createdAt
    }
}

public struct LegacyStoreSnapshot: Sendable, Equatable {
    public let feeds: [LegacyFeedRecord]
    public let articles: [LegacyArticleRecord]
    public let bookmarks: [LegacyBookmarkRecord]

    public var isEmpty: Bool {
        feeds.isEmpty && articles.isEmpty && bookmarks.isEmpty
    }

    public init(
        feeds: [LegacyFeedRecord],
        articles: [LegacyArticleRecord],
        bookmarks: [LegacyBookmarkRecord]
    ) {
        self.feeds = feeds
        self.articles = articles
        self.bookmarks = bookmarks
    }
}

public enum LegacyStoreReaderError: Error, LocalizedError, Sendable {
    case openFailed(String)
    case queryFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let message): "Failed to open legacy SQLite store: \(message)"
        case .queryFailed(let message): "Failed to query legacy SQLite store: \(message)"
        }
    }
}

/// Pure SQLite3 reader for legacy ChromaRSS SwiftData/CoreData `.store` files.
/// Avoids SwiftData lightweight migration failures when reading older schemas that lack `ZPROFILEID` or `ZCANONICALURL`.
public enum LegacyStoreReader {
    public static func read(storeURL: URL) throws -> LegacyStoreSnapshot {
        var db: OpaquePointer?
        // Open read-write first so SQLite can cleanly replay uncommitted WAL frames without altering schema.
        var rc = sqlite3_open_v2(storeURL.path, &db, SQLITE_OPEN_READWRITE, nil)
        if rc != SQLITE_OK {
            if let db { sqlite3_close(db) }
            db = nil
            rc = sqlite3_open_v2(storeURL.path, &db, SQLITE_OPEN_READONLY, nil)
        }
        guard rc == SQLITE_OK, let db else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "SQLite error \(rc)"
            if let db { sqlite3_close(db) }
            throw LegacyStoreReaderError.openFailed(msg)
        }
        defer { sqlite3_close(db) }

        let feeds = try readFeeds(from: db)
        let articles = try readArticles(from: db)
        let bookmarks = try readBookmarks(from: db)
        return LegacyStoreSnapshot(feeds: feeds, articles: articles, bookmarks: bookmarks)
    }

    private static func tableColumns(for table: String, in db: OpaquePointer) -> Set<String> {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table));", -1, &stmt, nil) == SQLITE_OK,
              let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }
        var cols: Set<String> = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let ptr = sqlite3_column_text(stmt, 1) {
                cols.insert(String(cString: ptr).uppercased())
            }
        }
        return cols
    }

    private static func buildSelect(table: String, desired: [String], available: Set<String>) -> (sql: String, indexMap: [String: Int32]) {
        var exprs: [String] = []
        var indexMap: [String: Int32] = [:]
        for (i, col) in desired.enumerated() {
            let upper = col.uppercased()
            indexMap[upper] = Int32(i)
            exprs.append(available.contains(upper) ? upper : "NULL AS \(upper)")
        }
        return ("SELECT \(exprs.joined(separator: ", ")) FROM \(table);", indexMap)
    }

    private static func string(from stmt: OpaquePointer, at index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: ptr)
    }

    private static func date(from stmt: OpaquePointer, at index: Int32) -> Date? {
        let colType = sqlite3_column_type(stmt, index)
        guard colType != SQLITE_NULL else { return nil }
        return Date(timeIntervalSinceReferenceDate: sqlite3_column_double(stmt, index))
    }

    private static func bool(from stmt: OpaquePointer, at index: Int32, default defaultValue: Bool) -> Bool {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return defaultValue }
        return sqlite3_column_int(stmt, index) != 0
    }

    private static func uuid(from stmt: OpaquePointer, at index: Int32) -> UUID? {
        guard sqlite3_column_type(stmt, index) == SQLITE_BLOB else { return nil }
        let length = sqlite3_column_bytes(stmt, index)
        guard length == 16, let bytes = sqlite3_column_blob(stmt, index) else { return nil }
        let raw = bytes.assumingMemoryBound(to: UInt8.self)
        let tuple: uuid_t = (
            raw[0], raw[1], raw[2], raw[3],
            raw[4], raw[5], raw[6], raw[7],
            raw[8], raw[9], raw[10], raw[11],
            raw[12], raw[13], raw[14], raw[15]
        )
        return UUID(uuid: tuple)
    }

    private static func readFeeds(from db: OpaquePointer) throws -> [LegacyFeedRecord] {
        let available = tableColumns(for: "ZFEED", in: db)
        guard !available.isEmpty else { return [] }
        let desired = [
            "ZFEEDURL", "ZTITLE", "ZSITEURL", "ZFEEDDESCRIPTION",
            "ZICONURL", "ZFOLDERNAME", "ZPREFEREXTENSIONBROWSER",
            "ZLASTUPDATED", "ZCREATEDAT"
        ]
        let (sql, idx) = buildSelect(table: "ZFEED", desired: desired, available: available)
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw LegacyStoreReaderError.queryFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        var records: [LegacyFeedRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let feedURL = string(from: stmt, at: idx["ZFEEDURL"]!), !feedURL.isEmpty else { continue }
            records.append(LegacyFeedRecord(
                feedURL: feedURL,
                title: string(from: stmt, at: idx["ZTITLE"]!) ?? feedURL,
                siteURL: string(from: stmt, at: idx["ZSITEURL"]!),
                feedDescription: string(from: stmt, at: idx["ZFEEDDESCRIPTION"]!),
                iconURL: string(from: stmt, at: idx["ZICONURL"]!),
                folderName: string(from: stmt, at: idx["ZFOLDERNAME"]!),
                preferExtensionBrowser: bool(from: stmt, at: idx["ZPREFEREXTENSIONBROWSER"]!, default: true),
                lastUpdated: date(from: stmt, at: idx["ZLASTUPDATED"]!),
                createdAt: date(from: stmt, at: idx["ZCREATEDAT"]!)
            ))
        }
        return records
    }

    private static func readArticles(from db: OpaquePointer) throws -> [LegacyArticleRecord] {
        let available = tableColumns(for: "ZARTICLE", in: db)
        guard !available.isEmpty else { return [] }
        let desired = [
            "ZFEEDURL", "ZGUID", "ZTITLE", "ZLINK", "ZAUTHOR",
            "ZSUMMARY", "ZCONTENTHTML", "ZIMAGEURL",
            "ZPUBLISHEDAT", "ZSORTDATE", "ZISREAD", "ZISSTARRED"
        ]
        let (sql, idx) = buildSelect(table: "ZARTICLE", desired: desired, available: available)
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw LegacyStoreReaderError.queryFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        var records: [LegacyArticleRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let feedURL = string(from: stmt, at: idx["ZFEEDURL"]!), !feedURL.isEmpty,
                  let guid = string(from: stmt, at: idx["ZGUID"]!) else { continue }
            let publishedAt = date(from: stmt, at: idx["ZPUBLISHEDAT"]!)
            let sortDate = date(from: stmt, at: idx["ZSORTDATE"]!) ?? publishedAt ?? Date()
            records.append(LegacyArticleRecord(
                feedURL: feedURL,
                guid: guid,
                title: string(from: stmt, at: idx["ZTITLE"]!) ?? "",
                link: string(from: stmt, at: idx["ZLINK"]!) ?? "",
                author: string(from: stmt, at: idx["ZAUTHOR"]!),
                summary: string(from: stmt, at: idx["ZSUMMARY"]!),
                contentHTML: string(from: stmt, at: idx["ZCONTENTHTML"]!),
                imageURL: string(from: stmt, at: idx["ZIMAGEURL"]!),
                publishedAt: publishedAt,
                sortDate: sortDate,
                isRead: bool(from: stmt, at: idx["ZISREAD"]!, default: false),
                isStarred: bool(from: stmt, at: idx["ZISSTARRED"]!, default: false)
            ))
        }
        return records
    }

    private static func readBookmarks(from db: OpaquePointer) throws -> [LegacyBookmarkRecord] {
        let available = tableColumns(for: "ZBOOKMARKITEM", in: db)
        guard !available.isEmpty else { return [] }
        let desired = [
            "ZID", "ZURL", "ZTITLE", "ZSOURCENAME", "ZSNIPPETTEXT",
            "ZNOTE", "ZTAGSSTORAGE", "ZIMAGEURL", "ZCACHEDCONTENTHTML", "ZCREATEDAT"
        ]
        let (sql, idx) = buildSelect(table: "ZBOOKMARKITEM", desired: desired, available: available)
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw LegacyStoreReaderError.queryFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        var records: [LegacyBookmarkRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let url = string(from: stmt, at: idx["ZURL"]!), !url.isEmpty else { continue }
            records.append(LegacyBookmarkRecord(
                id: uuid(from: stmt, at: idx["ZID"]!) ?? UUID(),
                url: url,
                title: string(from: stmt, at: idx["ZTITLE"]!) ?? url,
                sourceName: string(from: stmt, at: idx["ZSOURCENAME"]!),
                snippetText: string(from: stmt, at: idx["ZSNIPPETTEXT"]!),
                note: string(from: stmt, at: idx["ZNOTE"]!),
                tagsStorage: string(from: stmt, at: idx["ZTAGSSTORAGE"]!) ?? "[]",
                imageURL: string(from: stmt, at: idx["ZIMAGEURL"]!),
                cachedContentHTML: string(from: stmt, at: idx["ZCACHEDCONTENTHTML"]!),
                createdAt: date(from: stmt, at: idx["ZCREATEDAT"]!) ?? Date()
            ))
        }
        return records
    }
}
