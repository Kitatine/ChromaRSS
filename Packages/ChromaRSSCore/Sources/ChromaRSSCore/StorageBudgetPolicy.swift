import Foundation

public enum LegacyStoreRetentionPolicy {
    public static let defaultBackupMaxAgeDays = 30
    public static let defaultBackupMaxTotalBytes: Int64 = 20 * 1024 * 1024 // 20 MB

    public struct FileEntry: Equatable, Sendable {
        public let name: String
        public let modifiedAt: Date
        public let byteCount: Int64

        public init(name: String, modifiedAt: Date, byteCount: Int64) {
            self.name = name
            self.modifiedAt = modifiedAt
            self.byteCount = byteCount
        }
    }

    private struct StoreGroup {
        let baseName: String
        var members: [FileEntry]
        var latestModifiedAt: Date
        var totalBytes: Int64
    }

    /// Groups SQLite sidecars (`foo.store`, `foo.store-wal`, `foo.store-shm`) together so they
    /// are always kept or pruned atomically.
    public static func legacyBackupFilesToPrune(
        entries: [FileEntry],
        now: Date = Date(),
        maxAgeDays: Int = defaultBackupMaxAgeDays,
        maxTotalBytes: Int64 = defaultBackupMaxTotalBytes
    ) -> Set<String> {
        var groupsByBase: [String: StoreGroup] = [:]
        for entry in entries {
            let base = storeGroupBaseName(for: entry.name)
            let size = max(0, entry.byteCount)
            if var existing = groupsByBase[base] {
                existing.members.append(entry)
                if entry.modifiedAt > existing.latestModifiedAt {
                    existing.latestModifiedAt = entry.modifiedAt
                }
                existing.totalBytes += size
                groupsByBase[base] = existing
            } else {
                groupsByBase[base] = StoreGroup(
                    baseName: base,
                    members: [entry],
                    latestModifiedAt: entry.modifiedAt,
                    totalBytes: size
                )
            }
        }

        let sortedGroups = groupsByBase.values.sorted { lhs, rhs in
            if lhs.latestModifiedAt != rhs.latestModifiedAt {
                return lhs.latestModifiedAt > rhs.latestModifiedAt
            }
            return lhs.baseName > rhs.baseName
        }

        let cutoff = now.addingTimeInterval(-Double(max(1, maxAgeDays)) * 86_400)
        let byteLimit = max(0, maxTotalBytes)

        var keptBytes: Int64 = 0
        var doomed: Set<String> = []
        for group in sortedGroups {
            if group.latestModifiedAt < cutoff || keptBytes + group.totalBytes > byteLimit {
                for member in group.members {
                    doomed.insert(member.name)
                }
            } else {
                keptBytes += group.totalBytes
            }
        }
        return doomed
    }

    /// Flags `.store`, `.store-wal`, and `.store-shm` files in `Profiles/` whose profile ID
    /// is no longer active (always sparing `default` and `Unified`).
    public static func orphanedProfileStoreNames(
        filenames: [String],
        activeProfileIDs: Set<String>
    ) -> Set<String> {
        var orphaned: Set<String> = []
        for name in filenames {
            guard let stem = profileStoreStem(for: name) else { continue }
            if stem == "default" || stem == "Unified" { continue }
            if !activeProfileIDs.contains(stem) {
                orphaned.insert(name)
            }
        }
        return orphaned
    }

    private static func storeGroupBaseName(for filename: String) -> String {
        if filename.hasSuffix("-wal") {
            return String(filename.dropLast(4))
        }
        if filename.hasSuffix("-shm") {
            return String(filename.dropLast(4))
        }
        return filename
    }

    private static func profileStoreStem(for filename: String) -> String? {
        let base = storeGroupBaseName(for: filename)
        guard base.hasSuffix(".store") else { return nil }
        let stem = String(base.dropLast(6))
        return stem.isEmpty ? nil : stem
    }
}

public enum BookmarkHTMLBudgetPolicy {
    public static let defaultMaxCachedBookmarks = 100
    public static let defaultMaxSingleHTMLBytes = 256 * 1024 // 256 KB
    public static let defaultMaxTotalHTMLBytes = 12 * 1024 * 1024 // 12 MB

    public struct Candidate: Equatable, Sendable {
        public let id: UUID
        public let createdAt: Date
        public let htmlByteCount: Int

        public init(id: UUID, createdAt: Date, htmlByteCount: Int) {
            self.id = id
            self.createdAt = createdAt
            self.htmlByteCount = htmlByteCount
        }
    }

    /// Returns bookmark IDs whose `cachedContentHTML` should be cleared to stay within budget.
    /// Metadata (URL, title, note, snippet, tags) is never touched.
    public static func bookmarkIDsToTrimHTML(
        from candidates: [Candidate],
        maxCount: Int = defaultMaxCachedBookmarks,
        maxSingleHTMLBytes: Int = defaultMaxSingleHTMLBytes,
        maxTotalBytes: Int = defaultMaxTotalHTMLBytes
    ) -> Set<UUID> {
        let sorted = candidates
            .filter { $0.htmlByteCount > 0 }
            .sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt > rhs.createdAt
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }

        let countLimit = max(0, maxCount)
        let singleLimit = max(0, maxSingleHTMLBytes)
        let totalLimit = max(0, maxTotalBytes)

        var keptCount = 0
        var keptBytes = 0
        var trimmed: Set<UUID> = []
        for item in sorted {
            if item.htmlByteCount > singleLimit
                || keptCount >= countLimit
                || keptBytes + item.htmlByteCount > totalLimit {
                trimmed.insert(item.id)
            } else {
                keptCount += 1
                keptBytes += item.htmlByteCount
            }
        }
        return trimmed
    }
}

public enum ArticleHTMLTrimPolicy {
    public static let defaultReadHTMLMaxAgeDays = 7
    public static let defaultMaxSingleArticleHTMLBytes = 256 * 1024 // 256 KB

    public struct Candidate: Equatable, Sendable {
        public let id: String
        public let sortDate: Date
        public let isRead: Bool
        public let isStarred: Bool
        public let isBookmarked: Bool
        public let htmlByteCount: Int

        public init(
            id: String,
            sortDate: Date,
            isRead: Bool,
            isStarred: Bool,
            isBookmarked: Bool,
            htmlByteCount: Int
        ) {
            self.id = id
            self.sortDate = sortDate
            self.isRead = isRead
            self.isStarred = isStarred
            self.isBookmarked = isBookmarked
            self.htmlByteCount = htmlByteCount
        }
    }

    /// Returns IDs of read, unstarred, unbookmarked articles whose cached `contentHTML` should be stripped.
    public static func articleIDsToStripHTML(
        from candidates: [Candidate],
        now: Date = Date(),
        readMaxAgeDays: Int = defaultReadHTMLMaxAgeDays,
        maxSingleHTMLBytes: Int = defaultMaxSingleArticleHTMLBytes
    ) -> Set<String> {
        let cutoff = now.addingTimeInterval(-Double(max(1, readMaxAgeDays)) * 86_400)
        let singleLimit = max(0, maxSingleHTMLBytes)

        var stripped: Set<String> = []
        for item in candidates {
            guard item.isRead, !item.isStarred, !item.isBookmarked, item.htmlByteCount > 0 else {
                continue
            }
            if item.sortDate < cutoff || item.htmlByteCount > singleLimit {
                stripped.insert(item.id)
            }
        }
        return stripped
    }
}

public enum ReadingActivityRetentionPolicy {
    public static let defaultMaxRetentionDays = 400

    /// Prunes `YYYY-MM-DD` day keys older than `maxDays` before `referenceDate`.
    public static func dayKeysToPrune(
        dayKeys: [String],
        referenceDate: Date = Date(),
        maxDays: Int = defaultMaxRetentionDays,
        calendar: Calendar = .current
    ) -> Set<String> {
        let cutoffDate = calendar.date(byAdding: .day, value: -max(1, maxDays), to: referenceDate) ?? referenceDate
        let cutoffKey = ReadingHeatmapBuilder.dayKey(for: cutoffDate, calendar: calendar)

        var doomed: Set<String> = []
        for key in dayKeys {
            guard key.count == 10, key.contains("-"), key < cutoffKey else { continue }
            doomed.insert(key)
        }
        return doomed
    }
}

public enum CacheMaintenancePolicy {
    public static let defaultWebKitCacheSoftLimitBytes: Int64 = 150 * 1024 * 1024 // 150 MB
    public static let defaultPeriodicTrimIntervalSeconds: TimeInterval = 7 * 86_400 // 7 days
    public static let defaultPeriodicMinBytes: Int64 = 16 * 1024 * 1024 // 16 MB

    public static func shouldTrimWebKitDiskCache(
        currentBytes: Int64,
        lastTrimDate: Date?,
        now: Date = Date(),
        softLimitBytes: Int64 = defaultWebKitCacheSoftLimitBytes,
        periodicInterval: TimeInterval = defaultPeriodicTrimIntervalSeconds
    ) -> Bool {
        if currentBytes >= softLimitBytes {
            return true
        }
        if currentBytes >= defaultPeriodicMinBytes {
            guard let lastTrimDate else { return true }
            return now.timeIntervalSince(lastTrimDate) >= periodicInterval
        }
        return false
    }
}
