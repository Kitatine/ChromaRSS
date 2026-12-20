import Foundation
import Observation
import ChromaRSSCore

/// Tracks per-day article & bookmark reading check-ins so users build a GitHub-style
/// contribution heatmap without inflating counts on bulk "Mark All Read" actions.
@MainActor
@Observable
final class ReadingActivityStore {
    static let shared = ReadingActivityStore()

    struct ReadingDayRecord: Codable, Equatable, Sendable {
        var dayKey: String
        var itemKeys: [String]
        var recentTitles: [String]
        var lastUpdatedAt: Date

        var count: Int { itemKeys.count }
    }

    private(set) var recordsByDayKey: [String: ReadingDayRecord] = [:]
    private(set) var revision: Int = 0

    @ObservationIgnored private var persistToDisk: Bool = true
    @ObservationIgnored private var pendingSaveTask: Task<Void, Never>?
    @ObservationIgnored private let storageURL: URL?

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        self.storageURL = appSupport?
            .appendingPathComponent("ChromaRSS", isDirectory: true)
            .appendingPathComponent("reading-activity.json")

        if CommandLine.arguments.contains("--sim-seed-heatmap") {
            self.persistToDisk = false
            seedDemoHistoryIfNeeded()
        } else {
            loadFromDisk()
        }
    }

    @discardableResult
    func recordRead(itemKey: String, title: String, on date: Date = Date()) -> Bool {
        let normalizedKey = itemKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedKey.isEmpty else { return false }

        let key = ReadingHeatmapBuilder.dayKey(for: date)
        let cleanedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var record = recordsByDayKey[key] ?? ReadingDayRecord(
            dayKey: key,
            itemKeys: [],
            recentTitles: [],
            lastUpdatedAt: date
        )

        guard !record.itemKeys.contains(normalizedKey) else {
            return false
        }

        record.itemKeys.append(normalizedKey)
        if !cleanedTitle.isEmpty {
            record.recentTitles.removeAll { $0 == cleanedTitle }
            record.recentTitles.insert(cleanedTitle, at: 0)
            if record.recentTitles.count > 12 {
                record.recentTitles = Array(record.recentTitles.prefix(12))
            }
        }
        record.lastUpdatedAt = date
        recordsByDayKey[key] = record
        revision &+= 1
        scheduleSaveToDisk()
        return true
    }

    func removeRead(itemKey: String, on date: Date = Date()) {
        let normalizedKey = itemKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedKey.isEmpty else { return }

        let key = ReadingHeatmapBuilder.dayKey(for: date)
        guard var record = recordsByDayKey[key],
              let idx = record.itemKeys.firstIndex(of: normalizedKey) else {
            return
        }

        record.itemKeys.remove(at: idx)
        if record.itemKeys.isEmpty {
            recordsByDayKey.removeValue(forKey: key)
        } else {
            record.lastUpdatedAt = Date()
            recordsByDayKey[key] = record
        }
        revision &+= 1
        scheduleSaveToDisk()
    }

    func summary(weeks: Int = 26, referenceDate: Date = Date()) -> ReadingHeatmapSummary {
        let _ = revision
        let counts = recordsByDayKey.mapValues(\.count)
        return ReadingHeatmapBuilder.build(countsByDayKey: counts, weeks: weeks, endingOn: referenceDate)
    }

    func record(for dayKey: String) -> ReadingDayRecord? {
        let _ = revision
        return recordsByDayKey[dayKey]
    }

    func seedDemoHistoryIfNeeded() {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        var seeded: [String: ReadingDayRecord] = [:]

        // Build 24 weeks (~168 days) of varied reading activity so all 5 GitHub green levels appear clearly.
        for daysAgo in 0..<168 {
            guard let date = calendar.date(byAdding: .day, value: -daysAgo, to: today) else { continue }
            let count: Int
            if daysAgo < 8 {
                // Active 8-day streak ending with 4 articles today.
                let streakCounts = [4, 6, 3, 2, 7, 1, 5, 2]
                count = streakCounts[daysAgo]
            } else if daysAgo == 8 {
                count = 0
            } else {
                // Deterministic pseudo-organic daily reading cadence.
                let pattern = (daysAgo * 7 + daysAgo % 5) % 13
                switch pattern {
                case 0, 1, 2, 3: count = 0
                case 4, 5, 6: count = 1
                case 7, 8, 9: count = 2 + (daysAgo % 2)
                case 10, 11: count = 4 + (daysAgo % 3)
                default: count = 7 + (daysAgo % 3)
                }
            }

            guard count > 0 else { continue }
            let dayKey = ReadingHeatmapBuilder.dayKey(for: date, calendar: calendar)
            let keys = (1...count).map { "demo-\(dayKey)-\($0)" }
            let sampleTitles: [String]
            if daysAgo == 0 {
                sampleTitles = [
                    "WKWebExtensionController Architecture Notes",
                    "Local-First Bilingual Reading Pipelines",
                    "Swift 6.2 Structured Concurrency Deep Dive",
                    "Building a Fast Local MCP Server in Swift"
                ]
            } else {
                sampleTitles = (1...min(count, 4)).map { "Saved Feed Article #\($0) · \(dayKey)" }
            }
            seeded[dayKey] = ReadingDayRecord(
                dayKey: dayKey,
                itemKeys: keys,
                recentTitles: sampleTitles,
                lastUpdatedAt: date
            )
        }

        recordsByDayKey = seeded
        revision &+= 1
    }

    func pruneExpiredDays(referenceDate: Date = Date(), persistIfChanged: Bool = true) {
        let doomed = ReadingActivityRetentionPolicy.dayKeysToPrune(
            dayKeys: Array(recordsByDayKey.keys),
            referenceDate: referenceDate
        )
        guard !doomed.isEmpty else { return }
        for key in doomed {
            recordsByDayKey.removeValue(forKey: key)
        }
        revision &+= 1
        if persistIfChanged {
            saveToDiskNow()
        }
    }

    private func loadFromDisk() {
        guard let storageURL,
              let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode([String: ReadingDayRecord].self, from: data) else {
            return
        }
        recordsByDayKey = decoded
        pruneExpiredDays(persistIfChanged: true)
    }

    func flushNow() {
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        saveToDiskNow()
    }

    private func scheduleSaveToDisk() {
        guard persistToDisk else { return }
        pendingSaveTask?.cancel()
        pendingSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.saveToDiskNow()
        }
    }

    private func saveToDiskNow() {
        guard persistToDisk, let storageURL else { return }
        let dirURL = storageURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(recordsByDayKey) {
            try? data.write(to: storageURL, options: .atomic)
        }
    }
}
