import XCTest
@testable import ChromaRSSCore

final class StorageBudgetTests: XCTestCase {
    func testLegacyBackupPruningGroupsSidecarsAndEnforcesAgeAndSize() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let day: TimeInterval = 86_400

        let entries: [LegacyStoreRetentionPolicy.FileEntry] = [
            // Recent small group (kept)
            .init(name: "recent.store", modifiedAt: now.addingTimeInterval(-2 * day), byteCount: 300),
            .init(name: "recent.store-wal", modifiedAt: now.addingTimeInterval(-1 * day), byteCount: 200),
            .init(name: "recent.store-shm", modifiedAt: now.addingTimeInterval(-1 * day), byteCount: 50),
            // Recent group that pushes total past 1_000 bytes (pruned as a group)
            .init(name: "mid.store", modifiedAt: now.addingTimeInterval(-5 * day), byteCount: 500),
            .init(name: "mid.store-wal", modifiedAt: now.addingTimeInterval(-5 * day), byteCount: 100),
            // Expired (> 30 days) group (pruned even though tiny)
            .init(name: "old.store", modifiedAt: now.addingTimeInterval(-31 * day), byteCount: 10),
            .init(name: "old.store-wal", modifiedAt: now.addingTimeInterval(-31 * day), byteCount: 5)
        ]

        let pruned = LegacyStoreRetentionPolicy.legacyBackupFilesToPrune(
            entries: entries,
            now: now,
            maxAgeDays: 30,
            maxTotalBytes: 1_000
        )
        XCTAssertEqual(
            pruned,
            Set(["mid.store", "mid.store-wal", "old.store", "old.store-wal"])
        )
    }

    func testOrphanedProfileStoreDetectionSparesActiveAndCoreStores() {
        let filenames = [
            "profiles.json",
            "default.store",
            "default.store-wal",
            "Unified.store",
            "active-uuid.store",
            "active-uuid.store-shm",
            "deleted-uuid.store",
            "deleted-uuid.store-wal",
            "deleted-uuid.store-shm"
        ]
        let orphaned = LegacyStoreRetentionPolicy.orphanedProfileStoreNames(
            filenames: filenames,
            activeProfileIDs: Set(["default", "active-uuid"])
        )
        XCTAssertEqual(
            orphaned,
            Set(["deleted-uuid.store", "deleted-uuid.store-wal", "deleted-uuid.store-shm"])
        )
    }

    func testBookmarkHTMLBudgetEnforcesSingleCountAndTotalLimits() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let idOversized = UUID()
        let idNewest = UUID()
        let idMiddle = UUID()
        let idOldest = UUID()
        let idZero = UUID()

        let candidates: [BookmarkHTMLBudgetPolicy.Candidate] = [
            .init(id: idOversized, createdAt: now, htmlByteCount: 300_000),
            .init(id: idNewest, createdAt: now.addingTimeInterval(-10), htmlByteCount: 100_000),
            .init(id: idMiddle, createdAt: now.addingTimeInterval(-20), htmlByteCount: 100_000),
            .init(id: idOldest, createdAt: now.addingTimeInterval(-30), htmlByteCount: 100_000),
            .init(id: idZero, createdAt: now.addingTimeInterval(-40), htmlByteCount: 0)
        ]

        // Count cap = 2, single = 256 KB, total = 150 KB -> only idNewest fits
        let trimmed = BookmarkHTMLBudgetPolicy.bookmarkIDsToTrimHTML(
            from: candidates,
            maxCount: 2,
            maxSingleHTMLBytes: 256 * 1024,
            maxTotalBytes: 150_000
        )
        XCTAssertEqual(trimmed, Set([idOversized, idMiddle, idOldest]))
    }

    func testArticleHTMLTrimSparesUnreadStarredAndBookmarked() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let day: TimeInterval = 86_400

        let candidates: [ArticleHTMLTrimPolicy.Candidate] = [
            .init(id: "unread-old", sortDate: now.addingTimeInterval(-20 * day), isRead: false, isStarred: false, isBookmarked: false, htmlByteCount: 500_000),
            .init(id: "starred-old", sortDate: now.addingTimeInterval(-20 * day), isRead: true, isStarred: true, isBookmarked: false, htmlByteCount: 500_000),
            .init(id: "bookmarked-old", sortDate: now.addingTimeInterval(-20 * day), isRead: true, isStarred: false, isBookmarked: true, htmlByteCount: 500_000),
            .init(id: "read-fresh-small", sortDate: now.addingTimeInterval(-2 * day), isRead: true, isStarred: false, isBookmarked: false, htmlByteCount: 10_000),
            .init(id: "read-fresh-huge", sortDate: now.addingTimeInterval(-2 * day), isRead: true, isStarred: false, isBookmarked: false, htmlByteCount: 300_000),
            .init(id: "read-old-small", sortDate: now.addingTimeInterval(-10 * day), isRead: true, isStarred: false, isBookmarked: false, htmlByteCount: 1_000)
        ]

        let stripped = ArticleHTMLTrimPolicy.articleIDsToStripHTML(from: candidates, now: now)
        XCTAssertEqual(stripped, Set(["read-fresh-huge", "read-old-small"]))
    }

    func testReadingActivityRetentionPrunesKeysOlderThan400Days() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let reference = calendar.date(from: DateComponents(year: 2026, month: 12, day: 20))!

        let keys = [
            "2024-12-01",
            "2025-11-14", // 401 days before 2026-12-20
            "2025-11-15", // 400 days before 2026-12-20
            "2026-12-20",
            "invalid"
        ]
        let pruned = ReadingActivityRetentionPolicy.dayKeysToPrune(
            dayKeys: keys,
            referenceDate: reference,
            maxDays: 400,
            calendar: calendar
        )
        XCTAssertEqual(pruned, Set(["2024-12-01", "2025-11-14"]))
    }

    func testCacheMaintenancePolicyThresholds() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let day: TimeInterval = 86_400

        // Over soft limit (150 MB): always trim
        XCTAssertTrue(CacheMaintenancePolicy.shouldTrimWebKitDiskCache(
            currentBytes: 150 * 1024 * 1024,
            lastTrimDate: now,
            now: now
        ))

        // Under soft limit, recently trimmed: skip
        XCTAssertFalse(CacheMaintenancePolicy.shouldTrimWebKitDiskCache(
            currentBytes: 40 * 1024 * 1024,
            lastTrimDate: now.addingTimeInterval(-2 * day),
            now: now
        ))

        // Under soft limit, >= 16 MB, >= 7 days old: trim
        XCTAssertTrue(CacheMaintenancePolicy.shouldTrimWebKitDiskCache(
            currentBytes: 20 * 1024 * 1024,
            lastTrimDate: now.addingTimeInterval(-7 * day),
            now: now
        ))

        // Tiny cache (< 16 MB), even if old: skip
        XCTAssertFalse(CacheMaintenancePolicy.shouldTrimWebKitDiskCache(
            currentBytes: 5 * 1024 * 1024,
            lastTrimDate: nil,
            now: now
        ))
    }
}
