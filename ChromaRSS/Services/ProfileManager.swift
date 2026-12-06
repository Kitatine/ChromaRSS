import Foundation
import Observation
import SwiftData

/// Isolated reading workspace owning its own SwiftData store of feeds, folders, and articles.
/// Chrome extensions (such as Immersive Translate) live in `ExtensionManager` and stay shared across profiles.
struct FeedProfile: Codable, Identifiable, Hashable, Sendable {
    static let defaultID = "default"

    var id: String
    var name: String
    var icon: String
    var colorName: String

    var isDefault: Bool { id == Self.defaultID }

    var accentStyle: AccentStyle {
        AccentStyle(rawValue: colorName) ?? .indigo
    }

    static let iconOptions: [String] = [
        "person.crop.circle.fill",
        "briefcase.fill",
        "book.fill",
        "cpu.fill",
        "globe",
        "sparkles",
        "newspaper.fill",
        "star.fill",
        "flame.fill",
        "graduationcap.fill"
    ]

    static let defaultProfile = FeedProfile(
        id: defaultID,
        name: "Personal",
        icon: "person.crop.circle.fill",
        colorName: AccentStyle.indigo.rawValue
    )
}

enum ManageProfilesMode: Identifiable, Hashable {
    case createBlank
    case manage

    var id: String {
        switch self {
        case .createBlank: "createBlank"
        case .manage: "manage"
        }
    }
}

@MainActor
@Observable
final class ProfileManager {
    private static let activeProfileDefaultsKey = "activeFeedProfileID"

    private(set) var profiles: [FeedProfile]
    private(set) var activeProfileID: String
    private(set) var activeContainer: ModelContainer
    var activeTab: String
    var presentedSheetMode: ManageProfilesMode?

    private var containerCache: [String: ModelContainer] = [:]
    private let inMemoryOnly: Bool
    private let profilesDirectory: URL

    var activeProfile: FeedProfile {
        profiles.first(where: { $0.id == activeProfileID }) ?? profiles.first ?? .defaultProfile
    }

    init(inMemoryOnly: Bool = false) {
        self.inMemoryOnly = inMemoryOnly
        self.activeTab = AppSettings.launchValue("--sim-tab") ?? "stream"

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let directory = appSupport.appendingPathComponent("ChromaRSS/Profiles", isDirectory: true)
        self.profilesDirectory = directory

        var loadedProfiles: [FeedProfile] = [.defaultProfile]
        if !inMemoryOnly {
            let metadataURL = directory.appendingPathComponent("profiles.json")
            if let data = try? Data(contentsOf: metadataURL),
               let decoded = try? JSONDecoder().decode([FeedProfile].self, from: data),
               !decoded.isEmpty {
                loadedProfiles = decoded
            } else {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                if let encoded = try? JSONEncoder().encode(loadedProfiles) {
                    try? encoded.write(to: metadataURL, options: .atomic)
                }
            }
        }

        let storedActiveID = inMemoryOnly
            ? FeedProfile.defaultID
            : (UserDefaults.standard.string(forKey: Self.activeProfileDefaultsKey) ?? FeedProfile.defaultID)
        let resolvedActive = loadedProfiles.first(where: { $0.id == storedActiveID })
            ?? loadedProfiles.first
            ?? .defaultProfile

        let initialContainer = Self.buildContainer(
            for: resolvedActive,
            inMemoryOnly: inMemoryOnly,
            profilesDirectory: directory
        )

        self.profiles = loadedProfiles
        self.activeProfileID = resolvedActive.id
        self.activeContainer = initialContainer
        self.containerCache[resolvedActive.id] = initialContainer

        if !inMemoryOnly {
            applySimulatorHooksIfNeeded()
        }
    }

    func select(_ profile: FeedProfile) {
        guard profiles.contains(where: { $0.id == profile.id }) else { return }
        activeProfileID = profile.id
        if !inMemoryOnly {
            UserDefaults.standard.set(profile.id, forKey: Self.activeProfileDefaultsKey)
        }
        activeContainer = container(for: profile)
    }

    @discardableResult
    func createBlankProfile(
        name: String,
        icon: String = "briefcase.fill",
        colorName: String = AccentStyle.ocean.rawValue,
        switchImmediately: Bool = true
    ) -> FeedProfile {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmed.isEmpty ? "Profile \(profiles.count + 1)" : trimmed
        let profile = FeedProfile(
            id: UUID().uuidString.lowercased(),
            name: resolvedName,
            icon: icon,
            colorName: colorName
        )
        profiles.append(profile)
        saveProfilesMetadata()
        if switchImmediately {
            select(profile)
        }
        return profile
    }

    func updateProfile(id: String, name: String, icon: String, colorName: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].name = trimmed
        profiles[index].icon = icon
        profiles[index].colorName = colorName
        saveProfilesMetadata()
    }

    func deleteProfile(id: String) {
        guard profiles.count > 1,
              let index = profiles.firstIndex(where: { $0.id == id }) else { return }

        let fallback = profiles.first(where: { $0.id != id }) ?? .defaultProfile
        if activeProfileID == id {
            select(fallback)
        }

        profiles.remove(at: index)
        containerCache.removeValue(forKey: id)
        saveProfilesMetadata()

        if !inMemoryOnly && id != FeedProfile.defaultID {
            let baseURL = Self.storeURL(for: id, in: profilesDirectory)
            let sidecars = [
                baseURL,
                URL(fileURLWithPath: baseURL.path + "-wal"),
                URL(fileURLWithPath: baseURL.path + "-shm")
            ]
            for fileURL in sidecars {
                try? FileManager.default.removeItem(at: fileURL)
            }
        }
    }

    func feedCount(for profile: FeedProfile) -> Int {
        let targetContainer = container(for: profile)
        return (try? targetContainer.mainContext.fetchCount(FetchDescriptor<Feed>())) ?? 0
    }

    private func container(for profile: FeedProfile) -> ModelContainer {
        if let cached = containerCache[profile.id] {
            return cached
        }
        let created = Self.buildContainer(
            for: profile,
            inMemoryOnly: inMemoryOnly,
            profilesDirectory: profilesDirectory
        )
        containerCache[profile.id] = created
        return created
    }

    private func saveProfilesMetadata() {
        guard !inMemoryOnly else { return }
        try? FileManager.default.createDirectory(at: profilesDirectory, withIntermediateDirectories: true)
        let metadataURL = profilesDirectory.appendingPathComponent("profiles.json")
        if let data = try? JSONEncoder().encode(profiles) {
            try? data.write(to: metadataURL, options: .atomic)
        }
    }

    private static func storeURL(for profileID: String, in directory: URL) -> URL {
        directory.appendingPathComponent("\(profileID).store")
    }

    private static func buildContainer(
        for profile: FeedProfile,
        inMemoryOnly: Bool,
        profilesDirectory: URL
    ) -> ModelContainer {
        do {
            let config: ModelConfiguration
            if inMemoryOnly {
                config = ModelConfiguration(isStoredInMemoryOnly: true)
            } else if profile.isDefault {
                // Keep the original default SQLite store so existing subscriptions upgrade intact.
                config = ModelConfiguration(isStoredInMemoryOnly: false)
            } else {
                try? FileManager.default.createDirectory(at: profilesDirectory, withIntermediateDirectories: true)
                let url = storeURL(for: profile.id, in: profilesDirectory)
                config = ModelConfiguration(url: url)
            }
            return try ModelContainer(for: Feed.self, Article.self, configurations: config)
        } catch {
            fatalError("Failed to create SwiftData container for profile \(profile.id): \(error)")
        }
    }

    private func applySimulatorHooksIfNeeded() {
        let args = CommandLine.arguments

        if let nameToDelete = AppSettings.launchValue("--sim-delete-profile", in: args) {
            let matchingIDs = profiles
                .filter { !$0.isDefault && $0.name.compare(nameToDelete, options: .caseInsensitive) == .orderedSame }
                .map(\.id)
            for id in matchingIDs {
                deleteProfile(id: id)
            }
        }

        if let nameToCreate = AppSettings.launchValue("--sim-create-profile", in: args) {
            if let existing = profiles.first(where: { $0.name.compare(nameToCreate, options: .caseInsensitive) == .orderedSame }) {
                select(existing)
            } else {
                let isAI = nameToCreate.localizedCaseInsensitiveContains("ai")
                createBlankProfile(
                    name: nameToCreate,
                    icon: isAI ? "cpu.fill" : "briefcase.fill",
                    colorName: (isAI ? AccentStyle.emerald : AccentStyle.ocean).rawValue,
                    switchImmediately: true
                )
            }
        }

        if let nameToSelect = AppSettings.launchValue("--sim-profile", in: args),
           let target = profiles.first(where: { $0.name.compare(nameToSelect, options: .caseInsensitive) == .orderedSame }) {
            select(target)
        }

        if let seedSpec = AppSettings.launchValue("--sim-seed-profile-feed", in: args) {
            seedSimulatorFeed(spec: seedSpec)
        }

        if args.contains("--sim-open-profiles") {
            presentedSheetMode = .manage
        }
    }

    private func seedSimulatorFeed(spec: String) {
        let parts = spec.components(separatedBy: "|")
        guard let rawURL = parts.first?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawURL.isEmpty else { return }
        let title = parts.count > 1 && !parts[1].isEmpty ? parts[1] : rawURL
        let folder = parts.count > 2 && !parts[2].isEmpty ? parts[2] : nil

        let context = activeContainer.mainContext
        var descriptor = FetchDescriptor<Feed>(predicate: #Predicate { $0.feedURL == rawURL })
        descriptor.fetchLimit = 1
        if let existing = try? context.fetch(descriptor), !existing.isEmpty {
            return
        }

        let feed = Feed(
            feedURL: rawURL,
            title: title,
            siteURL: URL(string: rawURL).flatMap { url in
                guard let scheme = url.scheme, let host = url.host else { return nil }
                return "\(scheme)://\(host)"
            },
            folderName: folder,
            preferExtensionBrowser: true
        )
        feed.lastUpdated = Date()
        context.insert(feed)

        let now = Date()
        let articleLink = feed.siteURL ?? rawURL
        let samples: [(String, String, String, TimeInterval)] = [
            (
                "\(title): Deep-Dive Briefing for \(activeProfile.name)",
                "Isolated inside the \(activeProfile.name) profile with its own feeds and groups, while Chrome extensions stay shared.",
                articleLink,
                -300
            ),
            (
                "\(title): Weekly Research Highlights",
                "Fresh stories curated independently from your other reading profiles.",
                articleLink,
                -3600
            )
        ]

        for (index, item) in samples.enumerated() {
            let article = Article(
                feedURL: rawURL,
                guid: "sim-\(activeProfile.id)-\(index)",
                title: item.0,
                link: item.2,
                author: title,
                summary: item.1,
                contentHTML: "<p>\(item.1)</p>",
                publishedAt: now.addingTimeInterval(item.3)
            )
            article.feed = feed
            context.insert(article)
        }
        try? context.save()
    }
}
