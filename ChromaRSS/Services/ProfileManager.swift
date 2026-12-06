import Foundation
import Observation
import SwiftData
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Isolated reading workspace owning its own SwiftData store of feeds, folders, and articles.
/// Chrome extensions (such as Immersive Translate) live in `ExtensionManager` and stay shared across profiles.
struct FeedProfile: Codable, Identifiable, Hashable, Sendable {
    static let defaultID = "default"

    var id: String
    var name: String
    var icon: String
    var colorName: String
    var avatarFilename: String? = nil
    var pinnedFeedURLs: [String]? = nil
    var folderOrder: [String]? = nil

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

enum ProfileAvatarUpdate {
    case keep
    case set(Data)
    case remove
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
    private var avatarCache: [String: Image] = [:]
    private var inMemoryAvatarData: [String: Data] = [:]
    private let inMemoryOnly: Bool
    private let profilesDirectory: URL
    private let avatarsDirectory: URL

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
        self.avatarsDirectory = directory.appendingPathComponent("Avatars", isDirectory: true)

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
        avatarData: Data? = nil,
        switchImmediately: Bool = true
    ) -> FeedProfile {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmed.isEmpty ? "Profile \(profiles.count + 1)" : trimmed
        let profileID = UUID().uuidString.lowercased()
        let filename = avatarData.flatMap { saveAvatarData($0, for: profileID) }
        let profile = FeedProfile(
            id: profileID,
            name: resolvedName,
            icon: icon,
            colorName: colorName,
            avatarFilename: filename
        )
        profiles.append(profile)
        saveProfilesMetadata()
        if switchImmediately {
            select(profile)
        }
        return profile
    }

    func updateProfile(
        id: String,
        name: String,
        icon: String,
        colorName: String,
        avatarUpdate: ProfileAvatarUpdate = .keep
    ) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].name = trimmed
        profiles[index].icon = icon
        profiles[index].colorName = colorName

        let previousFilename = profiles[index].avatarFilename
        switch avatarUpdate {
        case .keep:
            break
        case .set(let rawData):
            if let newFilename = saveAvatarData(rawData, for: id) {
                profiles[index].avatarFilename = newFilename
                removeAvatarFile(named: previousFilename)
            }
        case .remove:
            profiles[index].avatarFilename = nil
            removeAvatarFile(named: previousFilename)
        }

        saveProfilesMetadata()
    }

    func deleteProfile(id: String) {
        guard profiles.count > 1,
              let index = profiles.firstIndex(where: { $0.id == id }) else { return }

        let removed = profiles[index]
        let fallback = profiles.first(where: { $0.id != id }) ?? .defaultProfile
        if activeProfileID == id {
            select(fallback)
        }

        profiles.remove(at: index)
        containerCache.removeValue(forKey: id)
        removeAvatarFile(named: removed.avatarFilename)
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

    var activePinnedFeedURLs: [String] {
        activeProfile.pinnedFeedURLs ?? []
    }

    func isFeedPinned(_ feedURL: String) -> Bool {
        activePinnedFeedURLs.contains(feedURL)
    }

    func togglePin(feedURL: String) {
        guard let index = profiles.firstIndex(where: { $0.id == activeProfileID }) else { return }
        var pinned = profiles[index].pinnedFeedURLs ?? []
        if let existingIdx = pinned.firstIndex(of: feedURL) {
            pinned.remove(at: existingIdx)
        } else {
            pinned.insert(feedURL, at: 0)
        }
        profiles[index].pinnedFeedURLs = pinned.isEmpty ? nil : pinned
        saveProfilesMetadata()
    }

    func removePin(feedURL: String) {
        guard let index = profiles.firstIndex(where: { $0.id == activeProfileID }),
              var pinned = profiles[index].pinnedFeedURLs,
              let existingIdx = pinned.firstIndex(of: feedURL) else { return }
        pinned.remove(at: existingIdx)
        profiles[index].pinnedFeedURLs = pinned.isEmpty ? nil : pinned
        saveProfilesMetadata()
    }

    // MARK: Folder Ordering

    var activeFolderOrder: [String] {
        activeProfile.folderOrder ?? []
    }

    func orderedFolders(from folderNames: some Collection<String>) -> [String] {
        FeedGrouping.sortedFolderNames(from: folderNames, preferredOrder: activeFolderOrder)
    }

    func setFolderOrder(_ order: [String]) {
        guard let index = profiles.firstIndex(where: { $0.id == activeProfileID }) else { return }
        var seen: Set<String> = []
        let deduped = order.filter { seen.insert($0).inserted }
        profiles[index].folderOrder = deduped.isEmpty ? nil : deduped
        saveProfilesMetadata()
    }

    func moveFolder(_ dragged: String, to target: String, within currentFolders: [String]) {
        guard let fromIdx = currentFolders.firstIndex(of: dragged),
              let toIdx = currentFolders.firstIndex(of: target),
              fromIdx != toIdx else { return }
        var updated = currentFolders
        updated.move(fromOffsets: IndexSet(integer: fromIdx), toOffset: toIdx > fromIdx ? toIdx + 1 : toIdx)
        setFolderOrder(updated)
    }

    func moveFolder(_ folder: String, offset delta: Int, within currentFolders: [String]) {
        guard let fromIdx = currentFolders.firstIndex(of: folder) else { return }
        let targetIdx = fromIdx + delta
        guard targetIdx >= 0, targetIdx < currentFolders.count, targetIdx != fromIdx else { return }
        var updated = currentFolders
        updated.move(fromOffsets: IndexSet(integer: fromIdx), toOffset: delta > 0 ? targetIdx + 1 : targetIdx)
        setFolderOrder(updated)
    }

    func renameFolderInOrder(from oldName: String, to newName: String) {
        guard let index = profiles.firstIndex(where: { $0.id == activeProfileID }),
              var order = profiles[index].folderOrder else { return }
        var updated: [String] = []
        var seen: Set<String> = []
        for item in order {
            let mapped = (item == oldName) ? newName : item
            if seen.insert(mapped).inserted {
                updated.append(mapped)
            }
        }
        order = updated
        profiles[index].folderOrder = order.isEmpty ? nil : order
        saveProfilesMetadata()
    }

    func avatarImage(for profile: FeedProfile) -> Image? {
        guard let filename = profile.avatarFilename else { return nil }
        if let cached = avatarCache[filename] {
            return cached
        }
        let data: Data?
        if inMemoryOnly {
            data = inMemoryAvatarData[filename]
        } else {
            let fileURL = avatarsDirectory.appendingPathComponent(filename)
            data = try? Data(contentsOf: fileURL)
        }
        guard let data, let image = Self.swiftUIImage(from: data) else { return nil }
        avatarCache[filename] = image
        return image
    }

    static func swiftUIImage(from data: Data) -> Image? {
        #if canImport(UIKit)
        guard let uiImage = UIImage(data: data) else { return nil }
        return Image(uiImage: uiImage)
        #elseif canImport(AppKit)
        guard let nsImage = NSImage(data: data) else { return nil }
        return Image(nsImage: nsImage)
        #else
        return nil
        #endif
    }

    /// Center-crops any image into a compact 256x256 JPEG suitable for crisp avatar badges.
    static func normalizeAvatarData(_ rawData: Data, maxDimension: CGFloat = 256) -> Data? {
        #if canImport(UIKit)
        guard let uiImage = UIImage(data: rawData) else { return nil }
        let width = uiImage.size.width
        let height = uiImage.size.height
        guard width > 0, height > 0 else { return nil }

        let targetSide = min(maxDimension, max(width, height))
        let scale = max(targetSide / width, targetSide / height)
        let scaledSize = CGSize(width: width * scale, height: height * scale)
        let origin = CGPoint(
            x: (targetSide - scaledSize.width) * 0.5,
            y: (targetSide - scaledSize.height) * 0.5
        )
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: targetSide, height: targetSide), format: format)
        let rendered = renderer.image { _ in
            uiImage.draw(in: CGRect(origin: origin, size: scaledSize))
        }
        return rendered.jpegData(compressionQuality: 0.86)
        #elseif canImport(AppKit)
        guard let nsImage = NSImage(data: rawData) else { return nil }
        let sourceSize = nsImage.size
        guard sourceSize.width > 0, sourceSize.height > 0 else { return nil }

        let targetSide = Int(min(maxDimension, max(sourceSize.width, sourceSize.height)))
        guard targetSide > 0,
              let rep = NSBitmapImageRep(
                  bitmapDataPlanes: nil,
                  pixelsWide: targetSide,
                  pixelsHigh: targetSide,
                  bitsPerSample: 8,
                  samplesPerPixel: 4,
                  hasAlpha: true,
                  isPlanar: false,
                  colorSpaceName: .deviceRGB,
                  bytesPerRow: 0,
                  bitsPerPixel: 0
              ) else { return nil }
        rep.size = NSSize(width: targetSide, height: targetSide)

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

        let side = CGFloat(targetSide)
        let scale = max(side / sourceSize.width, side / sourceSize.height)
        let scaledSize = NSSize(width: sourceSize.width * scale, height: sourceSize.height * scale)
        let destRect = NSRect(
            x: (side - scaledSize.width) * 0.5,
            y: (side - scaledSize.height) * 0.5,
            width: scaledSize.width,
            height: scaledSize.height
        )
        nsImage.draw(in: destRect, from: NSRect(origin: .zero, size: sourceSize), operation: .copy, fraction: 1.0)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.86])
        #else
        return rawData
        #endif
    }

    private func saveAvatarData(_ rawData: Data, for profileID: String) -> String? {
        guard let normalized = Self.normalizeAvatarData(rawData) else { return nil }
        let shortID = String(UUID().uuidString.lowercased().prefix(8))
        let filename = "\(profileID)-\(shortID).jpg"
        if inMemoryOnly {
            inMemoryAvatarData[filename] = normalized
        } else {
            try? FileManager.default.createDirectory(at: avatarsDirectory, withIntermediateDirectories: true)
            let destination = avatarsDirectory.appendingPathComponent(filename)
            do {
                try normalized.write(to: destination, options: .atomic)
            } catch {
                return nil
            }
        }
        if let image = Self.swiftUIImage(from: normalized) {
            avatarCache[filename] = image
        }
        return filename
    }

    private func removeAvatarFile(named filename: String?) {
        guard let filename else { return }
        avatarCache.removeValue(forKey: filename)
        inMemoryAvatarData.removeValue(forKey: filename)
        if !inMemoryOnly {
            let fileURL = avatarsDirectory.appendingPathComponent(filename)
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    func feedCount(for profile: FeedProfile) -> Int {
        let targetContainer = container(for: profile)
        return (try? targetContainer.mainContext.fetchCount(FetchDescriptor<Feed>())) ?? 0
    }

    func profile(matching idOrName: String?) -> FeedProfile {
        let trimmed = idOrName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return activeProfile }
        if let byID = profiles.first(where: { $0.id.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return byID
        }
        if let byName = profiles.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return byName
        }
        return activeProfile
    }

    func container(for profile: FeedProfile) -> ModelContainer {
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
            return try ModelContainer(for: Feed.self, Article.self, BookmarkItem.self, configurations: config)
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

        if let nameForAvatar = AppSettings.launchValue("--sim-set-profile-avatar", in: args),
           let target = profiles.first(where: { $0.name.compare(nameForAvatar, options: .caseInsensitive) == .orderedSame }),
           let artwork = Self.sampleArtworkAvatarData(for: target) {
            updateProfile(
                id: target.id,
                name: target.name,
                icon: target.icon,
                colorName: target.colorName,
                avatarUpdate: .set(artwork)
            )
        }

        if let nameToClearAvatar = AppSettings.launchValue("--sim-clear-profile-avatar", in: args),
           let target = profiles.first(where: { $0.name.compare(nameToClearAvatar, options: .caseInsensitive) == .orderedSame }) {
            updateProfile(
                id: target.id,
                name: target.name,
                icon: target.icon,
                colorName: target.colorName,
                avatarUpdate: .remove
            )
        }

        if let seedSpec = AppSettings.launchValue("--sim-seed-profile-feed", in: args) {
            seedSimulatorFeed(spec: seedSpec)
        }

        if let pinQuery = AppSettings.launchValue("--sim-pin-feed", in: args) {
            let feeds = (try? activeContainer.mainContext.fetch(FetchDescriptor<Feed>(sortBy: [SortDescriptor(\.title)]))) ?? []
            if let match = feeds.first(where: {
                $0.title.localizedCaseInsensitiveContains(pinQuery) || $0.feedURL.localizedCaseInsensitiveContains(pinQuery)
            }), !isFeedPinned(match.feedURL) {
                togglePin(feedURL: match.feedURL)
            }
        }

        if let folderOrderSpec = AppSettings.launchValue("--sim-folder-order", in: args) {
            let parsed = folderOrderSpec
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !parsed.isEmpty {
                setFolderOrder(parsed)
            }
        }

        if args.contains("--sim-open-profiles") {
            presentedSheetMode = .manage
        }
    }

    private static func sampleArtworkAvatarData(for profile: FeedProfile) -> Data? {
        let initial = String(profile.name.prefix(1)).uppercased()
        #if canImport(UIKit)
        let size = CGSize(width: 256, height: 256)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let image = renderer.image { ctx in
            let cg = ctx.cgContext
            let colors = [
                UIColor(red: 0.06, green: 0.49, blue: 0.65, alpha: 1).cgColor,
                UIColor(red: 0.25, green: 0.31, blue: 0.86, alpha: 1).cgColor
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 256, y: 256), options: [])
            }
            UIColor.white.withAlphaComponent(0.20).setFill()
            UIBezierPath(ovalIn: CGRect(x: 132, y: -28, width: 156, height: 156)).fill()
            UIColor(red: 0.99, green: 0.72, blue: 0.30, alpha: 0.32).setFill()
            UIBezierPath(ovalIn: CGRect(x: -36, y: 146, width: 144, height: 144)).fill()

            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 120, weight: .bold),
                .foregroundColor: UIColor.white
            ]
            let label = NSAttributedString(string: initial.isEmpty ? "C" : initial, attributes: attrs)
            let labelSize = label.size()
            label.draw(at: CGPoint(x: (size.width - labelSize.width) * 0.5, y: (size.height - labelSize.height) * 0.5))
        }
        return image.jpegData(compressionQuality: 0.88)
        #elseif canImport(AppKit)
        let size = NSSize(width: 256, height: 256)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 256, pixelsHigh: 256,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let grad = NSGradient(
            starting: NSColor(calibratedRed: 0.06, green: 0.49, blue: 0.65, alpha: 1),
            ending: NSColor(calibratedRed: 0.25, green: 0.31, blue: 0.86, alpha: 1)
        )
        grad?.draw(in: NSRect(origin: .zero, size: size), angle: 45)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 120, weight: .bold),
            .foregroundColor: NSColor.white
        ]
        let label = NSAttributedString(string: initial.isEmpty ? "C" : initial, attributes: attrs)
        let labelSize = label.size()
        label.draw(at: NSPoint(x: (size.width - labelSize.width) * 0.5, y: (size.height - labelSize.height) * 0.5))
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.88])
        #else
        return nil
        #endif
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
