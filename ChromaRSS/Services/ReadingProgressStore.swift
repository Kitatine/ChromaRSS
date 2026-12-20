import Foundation
import Observation
import ChromaRSSCore

/// Lightweight persistence for time-bounded article scroll positions and feed resume cards.
/// Stores metadata-only entries (no WKWebViews or HTML blobs), keeping worst-case footprint under ~100 KB.
@MainActor
@Observable
final class ReadingProgressStore {
    static let shared = ReadingProgressStore()

    private(set) var revision: Int = 0
    @ObservationIgnored private var snapshot = ReadingProgressSnapshot()
    @ObservationIgnored private var persistToDisk: Bool = true
    @ObservationIgnored private var pendingSaveTask: Task<Void, Never>?
    @ObservationIgnored private let storageURL: URL?

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        self.storageURL = appSupport?
            .appendingPathComponent("ChromaRSS", isDirectory: true)
            .appendingPathComponent("reading-progress.json")

        if CommandLine.arguments.contains("--sim-seed-progress") {
            self.persistToDisk = false
        } else {
            loadFromDisk()
        }
    }

    var hasSavedProgress: Bool {
        !snapshot.articles.isEmpty || !snapshot.feeds.isEmpty
    }

    var currentDiskBytes: Int {
        snapshot.encodedJSONByteCount()
    }

    var currentEstimatedMemoryBytes: Int {
        snapshot.estimatedMemoryBytes()
    }

    var entryCountSummary: String {
        let articleCount = snapshot.articles.count
        let kb = max(1, (max(currentDiskBytes, currentEstimatedMemoryBytes) + 512) / 1024)
        return "\(articleCount) article\(articleCount == 1 ? "" : "s") · ~\(kb) KB"
    }

    func saveArticle(
        itemKey: String,
        scrollY: Double,
        scrollRatio: Double,
        now: Date = Date(),
        retention: TimeInterval
    ) {
        snapshot.saveArticle(
            itemKey: itemKey,
            scrollY: scrollY,
            scrollRatio: scrollRatio,
            now: now,
            retention: retention
        )
        scheduleSaveToDisk()
    }

    func articleProgress(
        for itemKey: String,
        now: Date = Date(),
        retention: TimeInterval
    ) -> ArticleReadingProgress? {
        snapshot.articleProgress(for: itemKey, now: now, retention: retention)
    }

    func saveFeed(
        scopeKey: String,
        articleKey: String,
        articleTitle: String,
        feedTitle: String?,
        now: Date = Date(),
        retention: TimeInterval
    ) {
        snapshot.saveFeed(
            scopeKey: scopeKey,
            articleKey: articleKey,
            articleTitle: articleTitle,
            feedTitle: feedTitle,
            now: now,
            retention: retention
        )
        revision &+= 1
        scheduleSaveToDisk()
    }

    func feedProgress(
        for scopeKey: String,
        now: Date = Date(),
        retention: TimeInterval
    ) -> FeedReadingProgress? {
        snapshot.feedProgress(for: scopeKey, now: now, retention: retention)
    }

    func clearFeed(scopeKey: String) {
        snapshot.clearFeed(scopeKey: scopeKey)
        revision &+= 1
        scheduleSaveToDisk()
    }

    func clearAll() {
        snapshot.clearAll()
        revision &+= 1
        flushNow()
    }

    func seedDemoProgress(articleKey: String, articleTitle: String, feedTitle: String?, scopeKey: String) {
        let now = Date()
        let retention = ReadingProgressRetention.defaultRetention.timeInterval
        snapshot.saveArticle(
            itemKey: "article-\(articleKey)",
            scrollY: 640,
            scrollRatio: 0.42,
            now: now.addingTimeInterval(-320),
            retention: retention
        )
        snapshot.saveFeed(
            scopeKey: scopeKey,
            articleKey: articleKey,
            articleTitle: articleTitle,
            feedTitle: feedTitle,
            now: now.addingTimeInterval(-320),
            retention: retention
        )
        revision &+= 1
    }

    func flushNow() {
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        writeToDiskNow()
    }

    private func scheduleSaveToDisk() {
        guard persistToDisk, let storageURL else { return }
        pendingSaveTask?.cancel()
        pendingSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled, let self else { return }
            let snapshotCopy = self.snapshot
            await Task.detached(priority: .utility) {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                guard let data = try? encoder.encode(snapshotCopy) else { return }
                let dir = storageURL.deletingLastPathComponent()
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? data.write(to: storageURL, options: .atomic)
            }.value
        }
    }

    private func loadFromDisk() {
        guard let storageURL, let data = try? Data(contentsOf: storageURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if var decoded = try? decoder.decode(ReadingProgressSnapshot.self, from: data) {
            decoded.prune(now: Date(), retention: ReadingProgressRetention.twentyFourHours.timeInterval)
            snapshot = decoded
            revision &+= 1
        }
    }

    private func writeToDiskNow() {
        guard persistToDisk, let storageURL else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snapshot) else { return }
        let dir = storageURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: storageURL, options: .atomic)
    }
}
