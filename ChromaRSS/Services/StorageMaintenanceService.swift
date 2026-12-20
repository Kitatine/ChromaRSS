import Foundation
import Observation
import SwiftData
import WebKit
import os
import ChromaRSSCore

/// Bounds long-term disk growth across caches, legacy store backups, offline HTML blobs, and reading history
/// without ever removing user logins, extensions, feeds, bookmarks, or metadata backups.
@MainActor
@Observable
final class StorageMaintenanceService {
    static let shared = StorageMaintenanceService()

    struct StorageBreakdown: Equatable, Sendable {
        let databaseBytes: Int64
        let autoBackupsBytes: Int64
        let legacyBackupsBytes: Int64
        let cachesBytes: Int64

        var totalBytes: Int64 {
            databaseBytes + autoBackupsBytes + legacyBackupsBytes + cachesBytes
        }
    }

    nonisolated private static let logger = Logger(subsystem: "com.kitawu.ChromaRSS", category: "StorageMaintenance")
    private static let lastWebKitTrimDefaultsKey = "storageMaintenance.lastWebKitCacheTrimTimestamp"

    private(set) var breakdown: StorageBreakdown?
    private(set) var isCleaning: Bool = false

    private init() {}

    static func configureGlobalURLCache() {
        URLCache.shared = URLCache(
            memoryCapacity: 16 * 1024 * 1024,
            diskCapacity: 50 * 1024 * 1024
        )
    }

    func runStartupMaintenanceIfNeeded(profileManager: ProfileManager, in context: ModelContext) async {
        guard !profileManager.inMemoryOnly else { return }

        let activeProfileIDs = Set(profileManager.profiles.map(\.id))
        let appSupport = Self.appSupportDirectory()
        let cachesDir = Self.cachesDirectory()

        // 1 & 2. Prune expired legacy archives & orphaned profile stores off-main-thread
        await Task.detached(priority: .utility) {
            Self.pruneLegacyBackups(appSupport: appSupport)
            Self.removeOrphanedProfileStores(appSupport: appSupport, activeProfileIDs: activeProfileIDs)
        }.value

        // 3. Bound BookmarkItem.cachedContentHTML
        let trimmedBookmarks = trimBookmarkHTML(in: context)
        // 4. Bound read Article.contentHTML
        let trimmedArticles = trimReadArticleHTML(in: context)
        if trimmedBookmarks > 0 || trimmedArticles > 0 {
            try? context.save()
            Self.logger.info("Trimmed cached HTML on \(trimmedBookmarks) bookmark(s) and \(trimmedArticles) read article(s).")
        }

        // 5. Bound ReadingActivityStore history to rolling 400 days
        ReadingActivityStore.shared.pruneExpiredDays()

        // 6. Auto-trim WebKit disk cache when oversized or weekly
        let webKitCacheBytes = await Task.detached(priority: .utility) {
            Self.directorySize(at: cachesDir.appendingPathComponent("WebKit", isDirectory: true))
        }.value
        let lastTrimTimestamp = UserDefaults.standard.double(forKey: Self.lastWebKitTrimDefaultsKey)
        let lastTrimDate = lastTrimTimestamp > 0 ? Date(timeIntervalSince1970: lastTrimTimestamp) : nil

        if CacheMaintenancePolicy.shouldTrimWebKitDiskCache(
            currentBytes: webKitCacheBytes,
            lastTrimDate: lastTrimDate
        ) {
            await clearWebKitDiskCache()
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastWebKitTrimDefaultsKey)
            Self.logger.info("Auto-trimmed WebKit disk cache (was \(webKitCacheBytes) bytes).")
        }

        // 7. Write bounded rolling backup snapshot if content changed
        WorkspaceBackupService.shared.createAutoBackupIfNeeded(
            profileManager: profileManager,
            in: context,
            reason: .scheduled
        )

        // 8. Refresh breakdown
        breakdown = await measureStorageUsage()
    }

    func measureStorageUsage() async -> StorageBreakdown {
        let appSupport = Self.appSupportDirectory()
        let cachesDir = Self.cachesDirectory()
        let backupsDir = WorkspaceBackupService.shared.backupsDirectory

        let result = await Task.detached(priority: .utility) {
            let dbBytes = Self.storeFilesSize(in: appSupport, baseNames: ["default.store"])
                + Self.storeFilesSize(in: appSupport.appendingPathComponent("ChromaRSS", isDirectory: true), baseNames: ["Unified.store"])
            let autoBackupsBytes = Self.directorySize(at: backupsDir)
            let legacyBackupsBytes = Self.directorySize(at: appSupport.appendingPathComponent("ChromaRSS/Profiles/MigratedBackups", isDirectory: true))
                + Self.directorySize(at: appSupport.appendingPathComponent("ChromaRSS/MigratedBackups", isDirectory: true))
            let cachesBytes = Self.directorySize(at: cachesDir)
            return StorageBreakdown(
                databaseBytes: dbBytes,
                autoBackupsBytes: autoBackupsBytes,
                legacyBackupsBytes: legacyBackupsBytes,
                cachesBytes: cachesBytes
            )
        }.value

        breakdown = result
        return result
    }

    func cleanCachesNow(profileManager: ProfileManager, in context: ModelContext) async -> Int64 {
        isCleaning = true
        defer { isCleaning = false }

        let before = await measureStorageUsage()

        await clearWebKitDiskCache()
        URLCache.shared.removeAllCachedResponses()
        ChromaImageCache.shared.clearCache()

        if !profileManager.inMemoryOnly {
            let appSupport = Self.appSupportDirectory()
            await Task.detached(priority: .utility) {
                Self.pruneLegacyBackups(appSupport: appSupport)
            }.value

            let trimmedBookmarks = trimBookmarkHTML(in: context)
            let trimmedArticles = trimReadArticleHTML(in: context)
            if trimmedBookmarks > 0 || trimmedArticles > 0 {
                try? context.save()
            }
        }

        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastWebKitTrimDefaultsKey)
        let after = await measureStorageUsage()
        return max(0, before.totalBytes - after.totalBytes)
    }

    private func clearWebKitDiskCache() async {
        let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache]
        await WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast)
    }

    private func trimBookmarkHTML(in context: ModelContext) -> Int {
        guard let bookmarks = try? context.fetch(FetchDescriptor<BookmarkItem>()) else { return 0 }
        let candidates = bookmarks.compactMap { item -> BookmarkHTMLBudgetPolicy.Candidate? in
            guard let html = item.cachedContentHTML, !html.isEmpty else { return nil }
            return BookmarkHTMLBudgetPolicy.Candidate(
                id: item.id,
                createdAt: item.createdAt,
                htmlByteCount: html.utf8.count
            )
        }
        let doomedIDs = BookmarkHTMLBudgetPolicy.bookmarkIDsToTrimHTML(from: candidates)
        guard !doomedIDs.isEmpty else { return 0 }

        var count = 0
        for item in bookmarks where doomedIDs.contains(item.id) {
            item.cachedContentHTML = nil
            count += 1
        }
        return count
    }

    private func trimReadArticleHTML(in context: ModelContext) -> Int {
        let bookmarks = (try? context.fetch(FetchDescriptor<BookmarkItem>())) ?? []
        let bookmarkedKeys: Set<String> = Set(bookmarks.map { item in
            let canonical = item.canonicalURL.isEmpty
                ? BookmarkMergeLogic.canonicalURLKey(for: item.url)
                : item.canonicalURL
            return "\(item.profileID)|\(canonical)"
        })

        guard let readArticles = try? context.fetch(FetchDescriptor<Article>(predicate: #Predicate { $0.isRead && !$0.isStarred })) else {
            return 0
        }

        let candidates = readArticles.compactMap { article -> ArticleHTMLTrimPolicy.Candidate? in
            guard let html = article.contentHTML, !html.isEmpty else { return nil }
            let canonical = BookmarkMergeLogic.canonicalURLKey(for: article.link)
            let isBookmarked = bookmarkedKeys.contains("\(article.profileID)|\(canonical)")
            return ArticleHTMLTrimPolicy.Candidate(
                id: article.uniqueKey,
                sortDate: article.sortDate,
                isRead: article.isRead,
                isStarred: article.isStarred,
                isBookmarked: isBookmarked,
                htmlByteCount: html.utf8.count
            )
        }
        let doomedIDs = ArticleHTMLTrimPolicy.articleIDsToStripHTML(from: candidates)
        guard !doomedIDs.isEmpty else { return 0 }

        var count = 0
        for article in readArticles where doomedIDs.contains(article.uniqueKey) {
            article.contentHTML = nil
            count += 1
        }
        return count
    }

    nonisolated private static func appSupportDirectory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    nonisolated private static func cachesDirectory() -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    nonisolated private static func pruneLegacyBackups(appSupport: URL) {
        let dirs = [
            appSupport.appendingPathComponent("ChromaRSS/Profiles/MigratedBackups", isDirectory: true),
            appSupport.appendingPathComponent("ChromaRSS/MigratedBackups", isDirectory: true)
        ]
        let fm = FileManager.default
        for dir in dirs {
            guard let urls = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            let entries = urls.map { url -> LegacyStoreRetentionPolicy.FileEntry in
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                return LegacyStoreRetentionPolicy.FileEntry(
                    name: url.lastPathComponent,
                    modifiedAt: values?.contentModificationDate ?? .distantPast,
                    byteCount: Int64(values?.fileSize ?? 0)
                )
            }
            let doomed = LegacyStoreRetentionPolicy.legacyBackupFilesToPrune(entries: entries)
            for name in doomed {
                try? fm.removeItem(at: dir.appendingPathComponent(name))
            }
        }
    }

    nonisolated private static func removeOrphanedProfileStores(appSupport: URL, activeProfileIDs: Set<String>) {
        let profilesDir = appSupport.appendingPathComponent("ChromaRSS/Profiles", isDirectory: true)
        let fm = FileManager.default
        guard let filenames = try? fm.contentsOfDirectory(atPath: profilesDir.path) else { return }
        let orphaned = LegacyStoreRetentionPolicy.orphanedProfileStoreNames(
            filenames: filenames,
            activeProfileIDs: activeProfileIDs
        )
        for name in orphaned {
            try? fm.removeItem(at: profilesDir.appendingPathComponent(name))
            Self.logger.info("Removed orphaned legacy store file \(name, privacy: .public).")
        }
    }

    nonisolated private static func storeFilesSize(in directory: URL, baseNames: [String]) -> Int64 {
        let fm = FileManager.default
        var total: Int64 = 0
        for base in baseNames {
            for suffix in ["", "-wal", "-shm"] {
                let url = directory.appendingPathComponent(base + suffix)
                if let attrs = try? fm.attributesOfItem(atPath: url.path),
                   let size = attrs[.size] as? NSNumber {
                    total += size.int64Value
                }
            }
        }
        return total
    }

    nonisolated private static func directorySize(at directory: URL) -> Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return 0 }
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: []
        ) else { return 0 }

        var total: Int64 = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }
}
