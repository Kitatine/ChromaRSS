import Foundation
import CryptoKit

public struct BackupProfileRecord: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var icon: String
    public var colorName: String
    public var pinnedFeedURLs: [String]?
    public var folderOrder: [String]?

    public init(
        id: String,
        name: String,
        icon: String,
        colorName: String,
        pinnedFeedURLs: [String]? = nil,
        folderOrder: [String]? = nil
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.colorName = colorName
        self.pinnedFeedURLs = pinnedFeedURLs
        self.folderOrder = folderOrder
    }
}

public struct BackupFeedRecord: Codable, Equatable, Sendable {
    public var profileID: String
    public var feedURL: String
    public var title: String
    public var siteURL: String?
    public var feedDescription: String?
    public var iconURL: String?
    public var folderName: String?
    public var preferExtensionBrowser: Bool
    public var createdAt: Date

    public init(
        profileID: String,
        feedURL: String,
        title: String,
        siteURL: String? = nil,
        feedDescription: String? = nil,
        iconURL: String? = nil,
        folderName: String? = nil,
        preferExtensionBrowser: Bool = true,
        createdAt: Date = Date()
    ) {
        self.profileID = profileID
        self.feedURL = feedURL
        self.title = title
        self.siteURL = siteURL
        self.feedDescription = feedDescription
        self.iconURL = iconURL
        self.folderName = folderName
        self.preferExtensionBrowser = preferExtensionBrowser
        self.createdAt = createdAt
    }
}

/// Lightweight bookmark backup record.
/// Intentionally excludes `cachedContentHTML` so rolling snapshots remain tiny.
public struct BackupBookmarkRecord: Codable, Equatable, Sendable {
    public var id: UUID
    public var profileID: String
    public var url: String
    public var title: String
    public var sourceName: String?
    public var snippetText: String?
    public var note: String?
    public var tags: [String]
    public var imageURL: String?
    public var createdAt: Date

    public init(
        id: UUID,
        profileID: String,
        url: String,
        title: String,
        sourceName: String? = nil,
        snippetText: String? = nil,
        note: String? = nil,
        tags: [String] = [],
        imageURL: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.profileID = profileID
        self.url = url
        self.title = title
        self.sourceName = sourceName
        self.snippetText = snippetText
        self.note = note
        self.tags = tags
        self.imageURL = imageURL
        self.createdAt = createdAt
    }
}

public struct WorkspaceBackupSnapshot: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var createdAt: Date
    public var profiles: [BackupProfileRecord]
    public var feeds: [BackupFeedRecord]
    public var bookmarks: [BackupBookmarkRecord]

    public init(
        schemaVersion: Int = WorkspaceBackupCodec.currentSchemaVersion,
        createdAt: Date = Date(),
        profiles: [BackupProfileRecord],
        feeds: [BackupFeedRecord],
        bookmarks: [BackupBookmarkRecord]
    ) {
        self.schemaVersion = schemaVersion
        self.createdAt = createdAt
        self.profiles = profiles
        self.feeds = feeds
        self.bookmarks = bookmarks
    }
}

public enum WorkspaceBackupError: Error, LocalizedError, Equatable, Sendable {
    case invalidFormat
    case unsupportedSchemaVersion(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidFormat:
            return "The backup file is not a valid ChromaRSS backup."
        case .unsupportedSchemaVersion(let version):
            return "Unsupported backup format version (\(version))."
        }
    }
}

public enum WorkspaceBackupCodec {
    public static let currentSchemaVersion = 1

    public static func encode(_ snapshot: WorkspaceBackupSnapshot, prettyPrinted: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = prettyPrinted ? [.sortedKeys, .prettyPrinted] : [.sortedKeys]
        return try encoder.encode(snapshot)
    }

    public static func decode(_ data: Data) throws -> WorkspaceBackupSnapshot {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let snapshot: WorkspaceBackupSnapshot
        do {
            snapshot = try decoder.decode(WorkspaceBackupSnapshot.self, from: data)
        } catch {
            throw WorkspaceBackupError.invalidFormat
        }
        guard snapshot.schemaVersion >= 1 && snapshot.schemaVersion <= currentSchemaVersion else {
            throw WorkspaceBackupError.unsupportedSchemaVersion(snapshot.schemaVersion)
        }
        return snapshot
    }

    /// Deterministic SHA-256 hex digest of backup contents (ignoring `createdAt` and input ordering)
    /// so automatic snapshots skip writing duplicates when nothing meaningful changed.
    public static func contentFingerprint(_ snapshot: WorkspaceBackupSnapshot) -> String {
        let sortedProfiles = snapshot.profiles.sorted { $0.id < $1.id }
        let sortedFeeds = snapshot.feeds.sorted { lhs, rhs in
            if lhs.profileID != rhs.profileID { return lhs.profileID < rhs.profileID }
            if lhs.feedURL != rhs.feedURL { return lhs.feedURL < rhs.feedURL }
            return lhs.title < rhs.title
        }
        let sortedBookmarks = snapshot.bookmarks.sorted { lhs, rhs in
            if lhs.profileID != rhs.profileID { return lhs.profileID < rhs.profileID }
            return lhs.id.uuidString < rhs.id.uuidString
        }

        let canonical = WorkspaceBackupSnapshot(
            schemaVersion: snapshot.schemaVersion,
            createdAt: Date(timeIntervalSince1970: 0),
            profiles: sortedProfiles,
            feeds: sortedFeeds,
            bookmarks: sortedBookmarks
        )
        let data = (try? encode(canonical, prettyPrinted: false)) ?? Data()
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

public struct BackupFileEntry: Equatable, Sendable {
    public let filename: String
    public let createdAt: Date
    public let byteCount: Int64

    public init(filename: String, createdAt: Date, byteCount: Int64) {
        self.filename = filename
        self.createdAt = createdAt
        self.byteCount = byteCount
    }
}

public enum BackupRetentionPolicy {
    public static let defaultMaxSnapshotCount = 5
    public static let defaultMaxTotalBytes: Int64 = 5 * 1024 * 1024 // 5 MB

    /// Returns true only for ChromaRSS-managed rolling snapshot filenames (`auto-*.json`, `predelete-*.json`),
    /// ensuring user files in a shared iCloud Drive folder are never touched or pruned.
    public static func isManagedBackupFilename(_ filename: String) -> Bool {
        filename.hasSuffix(".json") && (filename.hasPrefix("auto-") || filename.hasPrefix("predelete-"))
    }

    /// Returns filenames eligible for deletion to keep rolling backups bounded.
    /// Always retains at least the single newest snapshot even if it exceeds `maxTotalBytes`.
    public static func filenamesToPrune(
        entries: [BackupFileEntry],
        maxCount: Int = defaultMaxSnapshotCount,
        maxTotalBytes: Int64 = defaultMaxTotalBytes
    ) -> Set<String> {
        let sorted = entries.sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt > rhs.createdAt
            }
            return lhs.filename > rhs.filename
        }

        let keepLimit = max(1, maxCount)
        let byteLimit = max(0, maxTotalBytes)

        var keptBytes: Int64 = 0
        var doomed: Set<String> = []
        for (index, entry) in sorted.enumerated() {
            let size = max(0, entry.byteCount)
            if index == 0 {
                keptBytes += size
                continue
            }
            if index >= keepLimit || keptBytes + size > byteLimit {
                doomed.insert(entry.filename)
            } else {
                keptBytes += size
            }
        }
        return doomed
    }
}
