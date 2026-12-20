import XCTest
@testable import ChromaRSSCore

final class WorkspaceBackupTests: XCTestCase {
    func testRoundTripPreservesAllMetadata() throws {
        let bookmarkID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let createdAt = Date(timeIntervalSince1970: 1_760_000_000)

        let original = WorkspaceBackupSnapshot(
            schemaVersion: WorkspaceBackupCodec.currentSchemaVersion,
            createdAt: createdAt,
            profiles: [
                BackupProfileRecord(
                    id: "default",
                    name: "Personal",
                    icon: "person.crop.circle.fill",
                    colorName: "indigo",
                    pinnedFeedURLs: ["https://example.com/rss"],
                    folderOrder: ["AI", "Tech"]
                ),
                BackupProfileRecord(
                    id: "work-1",
                    name: "Work",
                    icon: "briefcase.fill",
                    colorName: "ocean",
                    pinnedFeedURLs: nil,
                    folderOrder: nil
                )
            ],
            feeds: [
                BackupFeedRecord(
                    profileID: "default",
                    feedURL: "https://example.com/rss",
                    title: "Example Feed",
                    siteURL: "https://example.com",
                    feedDescription: "Daily articles",
                    iconURL: "https://example.com/favicon.ico",
                    folderName: "Tech",
                    preferExtensionBrowser: true,
                    createdAt: createdAt
                )
            ],
            bookmarks: [
                BackupBookmarkRecord(
                    id: bookmarkID,
                    profileID: "default",
                    url: "https://example.com/post",
                    title: "Great Post",
                    sourceName: "Example",
                    snippetText: "Highlighted quote",
                    note: "Worth revisiting",
                    tags: ["AI", "Swift"],
                    imageURL: "https://example.com/cover.png",
                    createdAt: createdAt
                )
            ]
        )

        let encoded = try WorkspaceBackupCodec.encode(original, prettyPrinted: true)
        let decoded = try WorkspaceBackupCodec.decode(encoded)
        XCTAssertEqual(decoded, original)
    }

    func testUnsupportedSchemaVersionThrows() {
        let json = """
        {
          "schemaVersion": 99,
          "createdAt": "2026-01-01T00:00:00Z",
          "profiles": [],
          "feeds": [],
          "bookmarks": []
        }
        """
        XCTAssertThrowsError(try WorkspaceBackupCodec.decode(Data(json.utf8))) { error in
            XCTAssertEqual(error as? WorkspaceBackupError, .unsupportedSchemaVersion(99))
        }

        let invalid = Data("not-json".utf8)
        XCTAssertThrowsError(try WorkspaceBackupCodec.decode(invalid)) { error in
            XCTAssertEqual(error as? WorkspaceBackupError, .invalidFormat)
        }
    }

    func testContentFingerprintIgnoresTimestampAndOrdering() {
        let idA = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
        let idB = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000002")!
        let t1 = Date(timeIntervalSince1970: 1_760_000_000)
        let t2 = Date(timeIntervalSince1970: 1_760_086_400)

        let p1 = BackupProfileRecord(id: "default", name: "Personal", icon: "star", colorName: "indigo")
        let p2 = BackupProfileRecord(id: "alt", name: "Alt", icon: "book", colorName: "ocean")
        let f1 = BackupFeedRecord(profileID: "default", feedURL: "https://a.com/rss", title: "A", createdAt: t1)
        let f2 = BackupFeedRecord(profileID: "default", feedURL: "https://b.com/rss", title: "B", createdAt: t1)
        let b1 = BackupBookmarkRecord(id: idA, profileID: "default", url: "https://a.com/1", title: "One", note: "note", tags: ["AI"], createdAt: t1)
        let b2 = BackupBookmarkRecord(id: idB, profileID: "default", url: "https://b.com/2", title: "Two", createdAt: t1)

        let s1 = WorkspaceBackupSnapshot(createdAt: t1, profiles: [p1, p2], feeds: [f1, f2], bookmarks: [b1, b2])
        let s2 = WorkspaceBackupSnapshot(createdAt: t2, profiles: [p2, p1], feeds: [f2, f1], bookmarks: [b2, b1])

        XCTAssertEqual(
            WorkspaceBackupCodec.contentFingerprint(s1),
            WorkspaceBackupCodec.contentFingerprint(s2)
        )

        var modifiedBookmark = b1
        modifiedBookmark.tags = ["AI", "Reading"]
        let s3 = WorkspaceBackupSnapshot(createdAt: t1, profiles: [p1, p2], feeds: [f1, f2], bookmarks: [modifiedBookmark, b2])
        XCTAssertNotEqual(
            WorkspaceBackupCodec.contentFingerprint(s1),
            WorkspaceBackupCodec.contentFingerprint(s3)
        )
    }

    func testRetentionPolicyEnforcesCountAndByteCapAndKeepsNewest() {
        let base = Date(timeIntervalSince1970: 1_760_000_000)
        let entries = (0..<7).map { idx in
            BackupFileEntry(
                filename: "auto-\(idx).json",
                createdAt: base.addingTimeInterval(TimeInterval(idx * 60)),
                byteCount: 100
            )
        }

        let prunedByCount = BackupRetentionPolicy.filenamesToPrune(
            entries: entries,
            maxCount: 5,
            maxTotalBytes: 10_000
        )
        XCTAssertEqual(prunedByCount, Set(["auto-0.json", "auto-1.json"]))

        // Byte cap allows only 2 files (200 bytes)
        let prunedByBytes = BackupRetentionPolicy.filenamesToPrune(
            entries: entries,
            maxCount: 5,
            maxTotalBytes: 250
        )
        XCTAssertEqual(
            prunedByBytes,
            Set(["auto-0.json", "auto-1.json", "auto-2.json", "auto-3.json", "auto-4.json"])
        )

        // Always retains the single newest snapshot even if it exceeds maxTotalBytes
        let oversized = [
            BackupFileEntry(filename: "new.json", createdAt: base.addingTimeInterval(120), byteCount: 10_000_000),
            BackupFileEntry(filename: "old.json", createdAt: base, byteCount: 100)
        ]
        let prunedOversized = BackupRetentionPolicy.filenamesToPrune(
            entries: oversized,
            maxCount: 5,
            maxTotalBytes: 1_000
        )
        XCTAssertEqual(prunedOversized, Set(["old.json"]))
    }

    func testManagedBackupFilenameFilterProtectsUnrelatedFiles() {
        XCTAssertTrue(BackupRetentionPolicy.isManagedBackupFilename("auto-20261220-214959.json"))
        XCTAssertTrue(BackupRetentionPolicy.isManagedBackupFilename("predelete-20261220-214959.json"))
        XCTAssertFalse(BackupRetentionPolicy.isManagedBackupFilename("notes.json"))
        XCTAssertFalse(BackupRetentionPolicy.isManagedBackupFilename("ChromaRSS-Backup-2026-12-20.json"))
        XCTAssertFalse(BackupRetentionPolicy.isManagedBackupFilename("readme.txt"))
        XCTAssertFalse(BackupRetentionPolicy.isManagedBackupFilename(".DS_Store"))
    }
}
