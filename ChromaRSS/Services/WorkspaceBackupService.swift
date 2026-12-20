import Foundation
import Observation
import SwiftData
import os
import ChromaRSSCore

/// Lightweight, bounded rolling backup & non-destructive restore for profiles, feeds, and bookmarks.
/// Intentionally omits `cachedContentHTML` and replaceable RSS articles so snapshots stay tiny.
@MainActor
@Observable
final class WorkspaceBackupService {
    static let shared = WorkspaceBackupService()

    enum AutoBackupReason {
        case scheduled
        case preDelete
        case manual
    }

    struct WorkspaceRestoreSummary: Equatable {
        let profilesRestored: Int
        let feedsRestored: Int
        let bookmarksRestored: Int
    }

    enum RestoreError: LocalizedError {
        case noAutoBackupAvailable
        case noCloudBackupAvailable
        case cloudFolderUnavailable

        var errorDescription: String? {
            switch self {
            case .noAutoBackupAvailable:
                return "No automatic backup snapshot is available yet."
            case .noCloudBackupAvailable:
                return "No ChromaRSS backup snapshot was found in the connected cloud folder."
            case .cloudFolderUnavailable:
                return "Unable to access the connected cloud backup folder. Please re-select it."
            }
        }
    }

    nonisolated private static let logger = Logger(subsystem: "com.kitawu.ChromaRSS", category: "WorkspaceBackup")
    private static let fingerprintDefaultsKey = "workspaceBackup.lastFingerprint"
    private static let lastWriteTimestampDefaultsKey = "workspaceBackup.lastAutoWriteTimestamp"
    private static let cloudFolderBookmarkDefaultsKey = "workspaceBackup.cloudFolderBookmarkData"
    private static let cloudFolderDisplayNameDefaultsKey = "workspaceBackup.cloudFolderDisplayName"
    private static let scheduledThrottleSeconds: TimeInterval = 10 * 60

    private(set) var lastAutoBackupDate: Date?
    private(set) var autoBackupCount: Int = 0
    private(set) var autoBackupTotalBytes: Int64 = 0

    private(set) var cloudFolderName: String?
    private(set) var cloudBackupCount: Int = 0
    private(set) var cloudLastBackupDate: Date?
    private(set) var cloudBackupTotalBytes: Int64 = 0
    private(set) var isUsingNativeICloudContainer: Bool = false
    private(set) var lastCloudSyncError: String?

    var isCloudSyncConfigured: Bool {
        cloudFolderName != nil || isUsingNativeICloudContainer
    }

    var cloudFolderDisplayLabel: String {
        if let cloudFolderName, !cloudFolderName.isEmpty {
            return cloudFolderName
        }
        return isUsingNativeICloudContainer ? "iCloud Drive" : "Not Connected"
    }

    @ObservationIgnored let backupsDirectory: URL

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.backupsDirectory = appSupport.appendingPathComponent("ChromaRSS/Backups", isDirectory: true)
        self.cloudFolderName = UserDefaults.standard.string(forKey: Self.cloudFolderDisplayNameDefaultsKey)
        refreshMetadata()
        Task { [weak self] in
            await self?.detectNativeICloudAndRefresh()
        }
    }

    func buildSnapshot(profileManager: ProfileManager, in context: ModelContext) -> WorkspaceBackupSnapshot {
        let profileRecords = profileManager.profiles.map { profile in
            BackupProfileRecord(
                id: profile.id,
                name: profile.name,
                icon: profile.icon,
                colorName: profile.colorName,
                pinnedFeedURLs: profile.pinnedFeedURLs,
                folderOrder: profile.folderOrder
            )
        }

        let feeds = (try? context.fetch(FetchDescriptor<Feed>())) ?? []
        let feedRecords = feeds.map { feed in
            BackupFeedRecord(
                profileID: feed.profileID,
                feedURL: feed.feedURL,
                title: feed.title,
                siteURL: feed.siteURL,
                feedDescription: feed.feedDescription,
                iconURL: feed.iconURL,
                folderName: feed.folderName,
                preferExtensionBrowser: feed.preferExtensionBrowser,
                createdAt: feed.createdAt
            )
        }

        let bookmarks = (try? context.fetch(FetchDescriptor<BookmarkItem>())) ?? []
        let bookmarkRecords = bookmarks.map { item in
            BackupBookmarkRecord(
                id: item.id,
                profileID: item.profileID,
                url: item.url,
                title: item.title,
                sourceName: item.sourceName,
                snippetText: item.snippetText,
                note: item.note,
                tags: item.tags,
                imageURL: item.imageURL,
                createdAt: item.createdAt
            )
        }

        return WorkspaceBackupSnapshot(
            schemaVersion: WorkspaceBackupCodec.currentSchemaVersion,
            createdAt: Date(),
            profiles: profileRecords,
            feeds: feedRecords,
            bookmarks: bookmarkRecords
        )
    }

    func exportJSONData(profileManager: ProfileManager, in context: ModelContext) throws -> Data {
        let snapshot = buildSnapshot(profileManager: profileManager, in: context)
        return try WorkspaceBackupCodec.encode(snapshot, prettyPrinted: true)
    }

    @discardableResult
    func createAutoBackupIfNeeded(
        profileManager: ProfileManager,
        in context: ModelContext,
        reason: AutoBackupReason = .scheduled
    ) -> Bool {
        guard !profileManager.inMemoryOnly else { return false }

        refreshMetadata()
        let snapshot = buildSnapshot(profileManager: profileManager, in: context)
        if reason == .scheduled && snapshot.feeds.isEmpty && snapshot.bookmarks.isEmpty {
            return false
        }

        let fingerprint = WorkspaceBackupCodec.contentFingerprint(snapshot)
        let lastFingerprint = UserDefaults.standard.string(forKey: Self.fingerprintDefaultsKey)
        let lastWriteTimestamp = UserDefaults.standard.double(forKey: Self.lastWriteTimestampDefaultsKey)
        let now = Date()

        switch reason {
        case .scheduled:
            if autoBackupCount > 0 && fingerprint == lastFingerprint {
                return false
            }
            if autoBackupCount > 0 && lastWriteTimestamp > 0
                && now.timeIntervalSince1970 - lastWriteTimestamp < Self.scheduledThrottleSeconds {
                return false
            }
        case .preDelete:
            if autoBackupCount > 0 && fingerprint == lastFingerprint {
                return false
            }
        case .manual:
            break
        }

        let data: Data
        do {
            data = try WorkspaceBackupCodec.encode(snapshot, prettyPrinted: false)
        } catch {
            Self.logger.error("Failed encoding backup snapshot: \(error.localizedDescription, privacy: .public)")
            return false
        }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
            let prefix = (reason == .preDelete) ? "predelete" : "auto"
            let stamp = Self.filenameTimestamp(for: now)
            var fileURL = backupsDirectory.appendingPathComponent("\(prefix)-\(stamp).json")
            if fm.fileExists(atPath: fileURL.path) {
                let uniqueSuffix = String(Int(now.timeIntervalSince1970 * 1000) % 1000)
                fileURL = backupsDirectory.appendingPathComponent("\(prefix)-\(stamp)-\(uniqueSuffix).json")
            }
            try data.write(to: fileURL, options: .atomic)
            UserDefaults.standard.set(fingerprint, forKey: Self.fingerprintDefaultsKey)
            UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Self.lastWriteTimestampDefaultsKey)
            pruneAutoBackups()
            refreshMetadata()
            Self.logger.info("Saved \(prefix, privacy: .public) backup (\(data.count) bytes) with \(snapshot.profiles.count) profiles, \(snapshot.feeds.count) feeds, \(snapshot.bookmarks.count) bookmarks.")
            if isCloudSyncConfigured {
                let targetFilename = fileURL.lastPathComponent
                Task { [weak self] in
                    await self?.syncSnapshotToCloudIfConfigured(filename: targetFilename, data: data)
                }
            }
            return true
        } catch {
            Self.logger.error("Failed writing backup snapshot: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    func restore(
        from data: Data,
        into profileManager: ProfileManager,
        in context: ModelContext
    ) throws -> WorkspaceRestoreSummary {
        let snapshot = try WorkspaceBackupCodec.decode(data)

        // 1. Merge profiles
        let profilesRestored = profileManager.mergeRestoredProfiles(snapshot.profiles)

        // 2. Merge feeds by (profileID, feedURL)
        let existingFeeds = (try? context.fetch(FetchDescriptor<Feed>())) ?? []
        var existingFeedKeys: Set<String> = Set(existingFeeds.map { "\($0.profileID)|\($0.feedURL)" })
        var feedsRestored = 0
        for record in snapshot.feeds {
            let key = "\(record.profileID)|\(record.feedURL)"
            guard existingFeedKeys.insert(key).inserted else { continue }
            let feed = Feed(
                feedURL: record.feedURL,
                title: record.title,
                siteURL: record.siteURL,
                feedDescription: record.feedDescription,
                iconURL: record.iconURL,
                folderName: record.folderName,
                preferExtensionBrowser: record.preferExtensionBrowser,
                profileID: record.profileID
            )
            feed.createdAt = record.createdAt
            context.insert(feed)
            feedsRestored += 1
        }

        // 3. Merge bookmarks non-destructively per profile
        let existingBookmarks = (try? context.fetch(FetchDescriptor<BookmarkItem>())) ?? []
        var byID: [UUID: BookmarkItem] = [:]
        var pageByProfileAndCanonical: [String: BookmarkItem] = [:]
        var snippetsByProfileAndCanonical: [String: [BookmarkItem]] = [:]

        for item in existingBookmarks {
            byID[item.id] = item
            let canonical = item.canonicalURL.isEmpty
                ? BookmarkMergeLogic.canonicalURLKey(for: item.url)
                : item.canonicalURL
            let bucketKey = "\(item.profileID)|\(canonical)"
            if item.isSnippet {
                snippetsByProfileAndCanonical[bucketKey, default: []].append(item)
            } else if pageByProfileAndCanonical[bucketKey] == nil {
                pageByProfileAndCanonical[bucketKey] = item
            }
        }

        var bookmarksRestored = 0
        for record in snapshot.bookmarks {
            let canonical = BookmarkMergeLogic.canonicalURLKey(for: record.url)
            let bucketKey = "\(record.profileID)|\(canonical)"
            let incomingSnippet = record.snippetText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isIncomingSnippet = !incomingSnippet.isEmpty

            let matchedExisting: BookmarkItem?
            if let exact = byID[record.id] {
                matchedExisting = exact
            } else if isIncomingSnippet {
                let targetLower = incomingSnippet.lowercased()
                matchedExisting = snippetsByProfileAndCanonical[bucketKey]?.first { item in
                    (item.snippetText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == targetLower
                }
            } else {
                matchedExisting = pageByProfileAndCanonical[bucketKey]
            }

            if let existing = matchedExisting {
                existing.tags = BookmarkMergeLogic.mergeTags(existing.tags, record.tags)
                existing.note = BookmarkMergeLogic.mergeNotes(existing.note, record.note)
                existing.title = BookmarkMergeLogic.pickBestTitle(
                    existing: existing.title,
                    incoming: record.title,
                    url: existing.url
                )
                if (existing.sourceName ?? "").isEmpty, let src = record.sourceName, !src.isEmpty {
                    existing.sourceName = src
                }
                if (existing.imageURL ?? "").isEmpty, let img = record.imageURL, !img.isEmpty {
                    existing.imageURL = img
                }
            } else {
                let inserted = BookmarkItem(
                    id: record.id,
                    url: record.url,
                    title: record.title,
                    sourceName: record.sourceName,
                    snippetText: record.snippetText,
                    note: record.note,
                    tags: record.tags,
                    imageURL: record.imageURL,
                    cachedContentHTML: nil,
                    createdAt: record.createdAt,
                    profileID: record.profileID
                )
                context.insert(inserted)
                byID[inserted.id] = inserted
                if inserted.isSnippet {
                    snippetsByProfileAndCanonical[bucketKey, default: []].append(inserted)
                } else {
                    pageByProfileAndCanonical[bucketKey] = inserted
                }
                bookmarksRestored += 1
            }
        }

        try context.save()
        refreshMetadata()
        return WorkspaceRestoreSummary(
            profilesRestored: profilesRestored,
            feedsRestored: feedsRestored,
            bookmarksRestored: bookmarksRestored
        )
    }

    func restoreLatestAutoBackup(
        into profileManager: ProfileManager,
        in context: ModelContext
    ) throws -> WorkspaceRestoreSummary {
        guard let newest = backupFileEntries().sorted(by: Self.isNewerEntry).first else {
            throw RestoreError.noAutoBackupAvailable
        }
        let fileURL = backupsDirectory.appendingPathComponent(newest.filename)
        let data = try Data(contentsOf: fileURL)
        return try restore(from: data, into: profileManager, in: context)
    }

    func refreshMetadata() {
        let entries = backupFileEntries().sorted(by: Self.isNewerEntry)
        autoBackupCount = entries.count
        autoBackupTotalBytes = entries.reduce(0) { $0 + $1.byteCount }
        lastAutoBackupDate = entries.first?.createdAt
    }

    // MARK: Cloud Auto-Backup (Security-Scoped iCloud Drive Folder / Native Ubiquity Container)

    func setCloudSyncFolder(_ url: URL, profileManager: ProfileManager, in context: ModelContext) async throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let bookmarkData: Data
        #if os(macOS)
        bookmarkData = try url.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        #else
        bookmarkData = try url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        #endif

        let displayName = url.lastPathComponent.isEmpty ? "iCloud Drive" : url.lastPathComponent
        UserDefaults.standard.set(bookmarkData, forKey: Self.cloudFolderBookmarkDefaultsKey)
        UserDefaults.standard.set(displayName, forKey: Self.cloudFolderDisplayNameDefaultsKey)
        cloudFolderName = displayName
        lastCloudSyncError = nil

        await refreshCloudMetadata()

        if !profileManager.inMemoryOnly {
            let snapshot = buildSnapshot(profileManager: profileManager, in: context)
            if !snapshot.feeds.isEmpty || !snapshot.bookmarks.isEmpty,
               let data = try? WorkspaceBackupCodec.encode(snapshot, prettyPrinted: false) {
                let filename = "auto-\(Self.filenameTimestamp(for: Date())).json"
                await syncSnapshotToCloudIfConfigured(filename: filename, data: data)
            }
        }
    }

    func clearCloudSyncFolder() {
        UserDefaults.standard.removeObject(forKey: Self.cloudFolderBookmarkDefaultsKey)
        UserDefaults.standard.removeObject(forKey: Self.cloudFolderDisplayNameDefaultsKey)
        cloudFolderName = nil
        lastCloudSyncError = nil
        Task { [weak self] in
            await self?.refreshCloudMetadata()
        }
    }

    func syncSnapshotToCloudIfConfigured(filename: String, data: Data) async {
        guard isCloudSyncConfigured else { return }
        let bookmarkData = UserDefaults.standard.data(forKey: Self.cloudFolderBookmarkDefaultsKey)
        let useNative = isUsingNativeICloudContainer

        let outcome = await Task.detached(priority: .utility) { () -> CloudSyncOutcome in
            Self.performCloudWrite(
                filename: filename,
                data: data,
                bookmarkData: bookmarkData,
                allowNativeFallback: useNative
            )
        }.value

        if let updatedBookmark = outcome.updatedBookmarkData {
            UserDefaults.standard.set(updatedBookmark, forKey: Self.cloudFolderBookmarkDefaultsKey)
        }
        if let errorMessage = outcome.errorMessage {
            lastCloudSyncError = errorMessage
        } else {
            lastCloudSyncError = nil
            applyCloudEntries(outcome.entries)
        }
    }

    func refreshCloudMetadata() async {
        let bookmarkData = UserDefaults.standard.data(forKey: Self.cloudFolderBookmarkDefaultsKey)
        let useNative = isUsingNativeICloudContainer
        guard bookmarkData != nil || useNative else {
            cloudBackupCount = 0
            cloudLastBackupDate = nil
            cloudBackupTotalBytes = 0
            return
        }

        let outcome = await Task.detached(priority: .utility) { () -> CloudSyncOutcome in
            Self.performCloudScan(bookmarkData: bookmarkData, allowNativeFallback: useNative)
        }.value

        if let updatedBookmark = outcome.updatedBookmarkData {
            UserDefaults.standard.set(updatedBookmark, forKey: Self.cloudFolderBookmarkDefaultsKey)
        }
        if let errorMessage = outcome.errorMessage {
            lastCloudSyncError = errorMessage
        } else {
            lastCloudSyncError = nil
            applyCloudEntries(outcome.entries)
        }
    }

    func restoreLatestCloudBackup(
        into profileManager: ProfileManager,
        in context: ModelContext
    ) async throws -> WorkspaceRestoreSummary {
        let bookmarkData = UserDefaults.standard.data(forKey: Self.cloudFolderBookmarkDefaultsKey)
        let useNative = isUsingNativeICloudContainer
        guard bookmarkData != nil || useNative else {
            throw RestoreError.cloudFolderUnavailable
        }

        let result = await Task.detached(priority: .utility) { () -> Result<Data, RestoreError> in
            Self.performCloudReadLatest(bookmarkData: bookmarkData, allowNativeFallback: useNative)
        }.value

        let data = try result.get()
        return try restore(from: data, into: profileManager, in: context)
    }

    private func detectNativeICloudAndRefresh() async {
        let hasNative = await Task.detached(priority: .utility) {
            FileManager.default.url(forUbiquityContainerIdentifier: nil) != nil
        }.value
        if hasNative {
            isUsingNativeICloudContainer = true
        }
        await refreshCloudMetadata()
    }

    private func applyCloudEntries(_ entries: [BackupFileEntry]) {
        let sorted = entries.sorted(by: Self.isNewerEntry)
        cloudBackupCount = sorted.count
        cloudBackupTotalBytes = sorted.reduce(0) { $0 + $1.byteCount }
        cloudLastBackupDate = sorted.first?.createdAt
    }

    private struct CloudSyncOutcome: Sendable {
        let entries: [BackupFileEntry]
        let updatedBookmarkData: Data?
        let errorMessage: String?
    }

    nonisolated private static func resolveCloudFolder(
        bookmarkData: Data?,
        allowNativeFallback: Bool
    ) -> (url: URL, needsSecurityScope: Bool, updatedBookmark: Data?)? {
        if let bookmarkData {
            var isStale = false
            #if os(macOS)
            let resolved = try? URL(
                resolvingBookmarkData: bookmarkData,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            #else
            let resolved = try? URL(
                resolvingBookmarkData: bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            #endif
            if let resolved {
                var refreshedBookmark: Data?
                if isStale {
                    let scoped = resolved.startAccessingSecurityScopedResource()
                    defer { if scoped { resolved.stopAccessingSecurityScopedResource() } }
                    #if os(macOS)
                    refreshedBookmark = try? resolved.bookmarkData(
                        options: .withSecurityScope,
                        includingResourceValuesForKeys: nil,
                        relativeTo: nil
                    )
                    #else
                    refreshedBookmark = try? resolved.bookmarkData(
                        options: [],
                        includingResourceValuesForKeys: nil,
                        relativeTo: nil
                    )
                    #endif
                }
                return (resolved, true, refreshedBookmark)
            }
        }
        if allowNativeFallback, let container = FileManager.default.url(forUbiquityContainerIdentifier: nil) {
            let folder = container
                .appendingPathComponent("Documents", isDirectory: true)
                .appendingPathComponent("Backups", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return (folder, false, nil)
        }
        return nil
    }

    nonisolated private static func scanManagedCloudEntries(in folderURL: URL) -> [BackupFileEntry] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: folderURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey, .fileSizeKey],
            options: []
        ) else {
            return []
        }

        var entries: [BackupFileEntry] = []
        for url in urls {
            let name = url.lastPathComponent
            // Trigger download for evicted iCloud Drive placeholders belonging to ChromaRSS.
            if name.hasPrefix("."), name.hasSuffix(".icloud") {
                let stripped = String(name.dropFirst().dropLast(7))
                if BackupRetentionPolicy.isManagedBackupFilename(stripped) {
                    try? fm.startDownloadingUbiquitousItem(at: url)
                }
                continue
            }
            guard BackupRetentionPolicy.isManagedBackupFilename(name) else { continue }
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey, .fileSizeKey])
            let date = values?.contentModificationDate ?? values?.creationDate ?? .distantPast
            let size = Int64(values?.fileSize ?? 0)
            entries.append(BackupFileEntry(filename: name, createdAt: date, byteCount: size))
        }
        return entries
    }

    nonisolated private static func performCloudScan(
        bookmarkData: Data?,
        allowNativeFallback: Bool
    ) -> CloudSyncOutcome {
        guard let resolved = resolveCloudFolder(bookmarkData: bookmarkData, allowNativeFallback: allowNativeFallback) else {
            return CloudSyncOutcome(
                entries: [],
                updatedBookmarkData: nil,
                errorMessage: "Unable to access the selected cloud folder. Please re-select it."
            )
        }
        let scoped = resolved.needsSecurityScope ? resolved.url.startAccessingSecurityScopedResource() : false
        defer { if scoped { resolved.url.stopAccessingSecurityScopedResource() } }

        let entries = scanManagedCloudEntries(in: resolved.url)
        return CloudSyncOutcome(entries: entries, updatedBookmarkData: resolved.updatedBookmark, errorMessage: nil)
    }

    nonisolated private static func performCloudWrite(
        filename: String,
        data: Data,
        bookmarkData: Data?,
        allowNativeFallback: Bool
    ) -> CloudSyncOutcome {
        guard BackupRetentionPolicy.isManagedBackupFilename(filename) else {
            return CloudSyncOutcome(entries: [], updatedBookmarkData: nil, errorMessage: nil)
        }
        guard let resolved = resolveCloudFolder(bookmarkData: bookmarkData, allowNativeFallback: allowNativeFallback) else {
            return CloudSyncOutcome(
                entries: [],
                updatedBookmarkData: nil,
                errorMessage: "Unable to access the selected cloud folder. Please re-select it."
            )
        }
        let scoped = resolved.needsSecurityScope ? resolved.url.startAccessingSecurityScopedResource() : false
        defer { if scoped { resolved.url.stopAccessingSecurityScopedResource() } }

        let destinationURL = resolved.url.appendingPathComponent(filename)
        var coordinationError: NSError?
        var writeError: Error?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: destinationURL, options: [.forReplacing], error: &coordinationError) { targetURL in
            do {
                try data.write(to: targetURL, options: .atomic)
            } catch {
                writeError = error
            }
        }

        if let error = coordinationError ?? writeError {
            Self.logger.error("Cloud backup write failed: \(error.localizedDescription, privacy: .public)")
            return CloudSyncOutcome(
                entries: scanManagedCloudEntries(in: resolved.url),
                updatedBookmarkData: resolved.updatedBookmark,
                errorMessage: error.localizedDescription
            )
        }

        // Enforce the exact same rolling cap (max 5 snapshots, <= 5 MB) strictly on managed files.
        let currentEntries = scanManagedCloudEntries(in: resolved.url)
        let doomed = BackupRetentionPolicy.filenamesToPrune(entries: currentEntries)
        for name in doomed where BackupRetentionPolicy.isManagedBackupFilename(name) {
            let pruneURL = resolved.url.appendingPathComponent(name)
            var pruneError: NSError?
            coordinator.coordinate(writingItemAt: pruneURL, options: [.forDeleting], error: &pruneError) { targetURL in
                try? FileManager.default.removeItem(at: targetURL)
            }
        }

        let updatedEntries = scanManagedCloudEntries(in: resolved.url)
        Self.logger.info("Synced cloud backup \(filename, privacy: .public) (\(data.count) bytes); \(updatedEntries.count) snapshot(s) in cloud folder.")
        return CloudSyncOutcome(
            entries: updatedEntries,
            updatedBookmarkData: resolved.updatedBookmark,
            errorMessage: nil
        )
    }

    nonisolated private static func performCloudReadLatest(
        bookmarkData: Data?,
        allowNativeFallback: Bool
    ) -> Result<Data, RestoreError> {
        guard let resolved = resolveCloudFolder(bookmarkData: bookmarkData, allowNativeFallback: allowNativeFallback) else {
            return .failure(.cloudFolderUnavailable)
        }
        let scoped = resolved.needsSecurityScope ? resolved.url.startAccessingSecurityScopedResource() : false
        defer { if scoped { resolved.url.stopAccessingSecurityScopedResource() } }

        guard let newest = scanManagedCloudEntries(in: resolved.url).sorted(by: isNewerEntry).first else {
            return .failure(.noCloudBackupAvailable)
        }

        let sourceURL = resolved.url.appendingPathComponent(newest.filename)
        var coordinationError: NSError?
        var loadedData: Data?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: sourceURL, options: [.withoutChanges], error: &coordinationError) { targetURL in
            loadedData = try? Data(contentsOf: targetURL)
        }

        guard coordinationError == nil, let loadedData else {
            return .failure(.noCloudBackupAvailable)
        }
        return .success(loadedData)
    }

    private func pruneAutoBackups() {
        let entries = backupFileEntries()
        let doomed = BackupRetentionPolicy.filenamesToPrune(entries: entries)
        let fm = FileManager.default
        for name in doomed {
            let url = backupsDirectory.appendingPathComponent(name)
            try? fm.removeItem(at: url)
        }
    }

    private func backupFileEntries() -> [BackupFileEntry] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: backupsDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var entries: [BackupFileEntry] = []
        for url in urls where url.pathExtension.lowercased() == "json" {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey, .fileSizeKey])
            let date = values?.contentModificationDate ?? values?.creationDate ?? .distantPast
            let size = Int64(values?.fileSize ?? 0)
            entries.append(BackupFileEntry(filename: url.lastPathComponent, createdAt: date, byteCount: size))
        }
        return entries
    }

    nonisolated private static func isNewerEntry(_ lhs: BackupFileEntry, _ rhs: BackupFileEntry) -> Bool {
        if lhs.createdAt != rhs.createdAt {
            return lhs.createdAt > rhs.createdAt
        }
        return lhs.filename > rhs.filename
    }

    private static func filenameTimestamp(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }
}
