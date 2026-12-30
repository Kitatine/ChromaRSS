import XCTest
@testable import ChromaRSSCore

final class ProfilePresetsTests: XCTestCase {
    func testIncludesCoreRequiredPresets() {
        let ids = Set(ProfilePreset.all.map(\.id))
        XCTAssertEqual(ProfilePreset.all.first?.id, "editors-pick")
        XCTAssertTrue(ids.contains("editors-pick"))
        XCTAssertTrue(ids.contains("eng"))
        XCTAssertTrue(ids.contains("financial"))
        XCTAssertTrue(ids.contains("designer"))
        XCTAssertEqual(ids.count, ProfilePreset.all.count, "Preset IDs must be unique")

        let editorsPick = ProfilePreset.all.first { $0.id == "editors-pick" }
        XCTAssertEqual(editorsPick?.badge, "Recommended")
        XCTAssertEqual(editorsPick?.feeds.count, 20)
        XCTAssertEqual(editorsPick?.folderNames, ["AI R&D", "News", "Tech"])
    }

    func testPresetMetadataAndFeedsAreValid() {
        for preset in ProfilePreset.all {
            XCTAssertFalse(preset.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertFalse(preset.tagline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertFalse(preset.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertFalse(preset.icon.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertFalse(preset.feeds.isEmpty, "Preset \(preset.id) must include feeds")
            XCTAssertFalse(preset.folderNames.isEmpty, "Preset \(preset.id) must define folders")

            var seenURLs: Set<String> = []
            for feed in preset.feeds {
                XCTAssertFalse(feed.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                XCTAssertFalse(feed.folder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                XCTAssertTrue(feed.url.hasPrefix("https://"), "Feed URL should use https: \(feed.url)")
                XCTAssertNotNil(URL(string: feed.url)?.host, "Feed URL must have a valid host: \(feed.url)")
                XCTAssertTrue(seenURLs.insert(feed.url.lowercased()).inserted, "Duplicate feed URL in preset \(preset.id): \(feed.url)")
            }
        }
    }
}
