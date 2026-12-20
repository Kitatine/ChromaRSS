import XCTest
import SQLite3
@testable import ChromaRSSCore

final class LegacyStoreReaderTests: XCTestCase {
    private func makeTempStoreURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("chromarss-legacy-\(UUID().uuidString).store")
    }

    private func cleanupStore(_ url: URL) {
        let fm = FileManager.default
        for path in [url.path, url.path + "-wal", url.path + "-shm"] {
            try? fm.removeItem(atPath: path)
        }
    }

    private func exec(_ db: OpaquePointer, _ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "SQLite error \(rc)"
            if let errMsg { sqlite3_free(errMsg) }
            XCTFail("SQL failed: \(msg) | \(sql)")
            throw LegacyStoreReaderError.queryFailed(msg)
        }
    }

    func testReadsLegacyV1SchemaLosslesslyIncludingWALFrames() throws {
        let url = makeTempStoreURL()
        defer { cleanupStore(url) }

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        let conn = try XCTUnwrap(db)

        // Exact v1 schema (no ZPROFILEID, no ZCANONICALURL) + WAL mode left uncheckpointed.
        try exec(conn, "PRAGMA journal_mode=WAL;")
        try exec(conn, """
            CREATE TABLE ZFEED (
                Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER,
                ZPREFEREXTENSIONBROWSER INTEGER, ZCREATEDAT TIMESTAMP, ZLASTUPDATED TIMESTAMP,
                ZFEEDDESCRIPTION VARCHAR, ZFEEDURL VARCHAR, ZFOLDERNAME VARCHAR,
                ZICONURL VARCHAR, ZSITEURL VARCHAR, ZTITLE VARCHAR
            );
            CREATE TABLE ZARTICLE (
                Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER,
                ZISREAD INTEGER, ZISSTARRED INTEGER, ZFEED INTEGER,
                ZPUBLISHEDAT TIMESTAMP, ZSORTDATE TIMESTAMP,
                ZAUTHOR VARCHAR, ZCONTENTHTML VARCHAR, ZFEEDURL VARCHAR, ZGUID VARCHAR,
                ZIMAGEURL VARCHAR, ZLINK VARCHAR, ZSUMMARY VARCHAR, ZTITLE VARCHAR, ZUNIQUEKEY VARCHAR
            );
            CREATE TABLE ZBOOKMARKITEM (
                Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER,
                ZCREATEDAT TIMESTAMP, ZCACHEDCONTENTHTML VARCHAR, ZIMAGEURL VARCHAR,
                ZNOTE VARCHAR, ZSNIPPETTEXT VARCHAR, ZSOURCENAME VARCHAR,
                ZTAGSSTORAGE VARCHAR, ZTITLE VARCHAR, ZURL VARCHAR, ZID BLOB
            );
        """)

        let t1 = Date(timeIntervalSinceReferenceDate: 750_000_000)
        let t2 = Date(timeIntervalSinceReferenceDate: 750_001_234)
        try exec(conn, """
            INSERT INTO ZFEED (Z_PK, ZPREFEREXTENSIONBROWSER, ZCREATEDAT, ZLASTUPDATED, ZFEEDDESCRIPTION, ZFEEDURL, ZFOLDERNAME, ZICONURL, ZSITEURL, ZTITLE) VALUES
            (1, 1, \(t1.timeIntervalSinceReferenceDate), \(t2.timeIntervalSinceReferenceDate), 'AI blog', 'https://openai.com/news/rss.xml', 'AI', 'https://openai.com/icon.png', 'https://openai.com', 'OpenAI News'),
            (2, 0, \(t1.timeIntervalSinceReferenceDate), NULL, NULL, 'https://hnrss.org/frontpage', 'Tech', NULL, 'https://news.ycombinator.com', 'Hacker News');
        """)
        try exec(conn, """
            INSERT INTO ZARTICLE (Z_PK, ZISREAD, ZISSTARRED, ZFEED, ZPUBLISHEDAT, ZSORTDATE, ZAUTHOR, ZCONTENTHTML, ZFEEDURL, ZGUID, ZIMAGEURL, ZLINK, ZSUMMARY, ZTITLE, ZUNIQUEKEY) VALUES
            (1, 1, 1, 1, \(t2.timeIntervalSinceReferenceDate), \(t2.timeIntervalSinceReferenceDate), 'Alice', '<p>Hello</p>', 'https://openai.com/news/rss.xml', 'guid-1', 'https://img/1.png', 'https://openai.com/post-1', 'Summary 1', 'Post 1', 'https://openai.com/news/rss.xml|guid-1'),
            (2, 0, 0, 2, NULL, \(t1.timeIntervalSinceReferenceDate), NULL, NULL, 'https://hnrss.org/frontpage', 'guid-2', NULL, 'https://example.com/2', 'Summary 2', 'Post 2', 'https://hnrss.org/frontpage|guid-2');
        """)

        let bm1ID = UUID(uuidString: "11223344-5566-7788-99AA-BBCCDDEEFF00")!
        let bm2ID = UUID(uuidString: "AABBCCDD-1122-3344-5566-778899AABBCC")!
        let bmSQL = """
            INSERT INTO ZBOOKMARKITEM (Z_PK, ZCREATEDAT, ZCACHEDCONTENTHTML, ZIMAGEURL, ZNOTE, ZSNIPPETTEXT, ZSOURCENAME, ZTAGSSTORAGE, ZTITLE, ZURL, ZID)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(conn, bmSQL, -1, &stmt, nil), SQLITE_OK)
        let insertBM = { (pk: Int32, id: UUID, url: String, title: String, note: String?, snippet: String?, tags: String) in
            sqlite3_reset(stmt)
            sqlite3_bind_int(stmt, 1, pk)
            sqlite3_bind_double(stmt, 2, t2.timeIntervalSinceReferenceDate)
            sqlite3_bind_text(stmt, 3, "<p>Saved</p>", -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            sqlite3_bind_text(stmt, 4, "https://img/bm.png", -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            if let note { sqlite3_bind_text(stmt, 5, note, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) } else { sqlite3_bind_null(stmt, 5) }
            if let snippet { sqlite3_bind_text(stmt, 6, snippet, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) } else { sqlite3_bind_null(stmt, 6) }
            sqlite3_bind_text(stmt, 7, "OpenAI", -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            sqlite3_bind_text(stmt, 8, tags, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            sqlite3_bind_text(stmt, 9, title, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            sqlite3_bind_text(stmt, 10, url, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            var raw = id.uuid
            withUnsafeBytes(of: &raw) { buf in
                _ = sqlite3_bind_blob(stmt, 11, buf.baseAddress, Int32(buf.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }
        insertBM(1, bm1ID, "https://openai.com/post-1", "Post 1", "My note", "Quote", "[\"AI\",\"Swift\"]")
        insertBM(2, bm2ID, "https://example.com/2", "Example 2", nil, nil, "[]")
        sqlite3_finalize(stmt)

        // Intentionally leave writer connection open so WAL frames are not checkpointed yet.
        let snapshot = try LegacyStoreReader.read(storeURL: url)
        sqlite3_close(conn)

        XCTAssertEqual(snapshot.feeds.count, 2)
        XCTAssertEqual(snapshot.feeds[0].feedURL, "https://openai.com/news/rss.xml")
        XCTAssertEqual(snapshot.feeds[0].title, "OpenAI News")
        XCTAssertEqual(snapshot.feeds[0].folderName, "AI")
        XCTAssertTrue(snapshot.feeds[0].preferExtensionBrowser)
        XCTAssertEqual(snapshot.feeds[1].preferExtensionBrowser, false)
        XCTAssertNil(snapshot.feeds[1].lastUpdated)

        XCTAssertEqual(snapshot.articles.count, 2)
        XCTAssertEqual(snapshot.articles[0].guid, "guid-1")
        XCTAssertTrue(snapshot.articles[0].isRead)
        XCTAssertTrue(snapshot.articles[0].isStarred)
        XCTAssertEqual(snapshot.articles[0].contentHTML, "<p>Hello</p>")
        XCTAssertFalse(snapshot.articles[1].isRead)
        XCTAssertFalse(snapshot.articles[1].isStarred)

        XCTAssertEqual(snapshot.bookmarks.count, 2)
        XCTAssertEqual(snapshot.bookmarks[0].id, bm1ID)
        XCTAssertEqual(snapshot.bookmarks[0].note, "My note")
        XCTAssertEqual(snapshot.bookmarks[0].snippetText, "Quote")
        XCTAssertEqual(snapshot.bookmarks[0].tagsStorage, "[\"AI\",\"Swift\"]")
        XCTAssertEqual(snapshot.bookmarks[1].id, bm2ID)
        XCTAssertNil(snapshot.bookmarks[1].snippetText)
    }

    func testHandlesStoreMissingBookmarkTable() throws {
        let url = makeTempStoreURL()
        defer { cleanupStore(url) }

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        let conn = try XCTUnwrap(db)
        try exec(conn, "CREATE TABLE ZFEED (Z_PK INTEGER PRIMARY KEY, ZFEEDURL VARCHAR, ZTITLE VARCHAR);")
        try exec(conn, "INSERT INTO ZFEED (Z_PK, ZFEEDURL, ZTITLE) VALUES (1, 'https://example.com/feed.xml', 'Example');")
        sqlite3_close(conn)

        let snapshot = try LegacyStoreReader.read(storeURL: url)
        XCTAssertEqual(snapshot.feeds.count, 1)
        XCTAssertEqual(snapshot.feeds[0].title, "Example")
        XCTAssertTrue(snapshot.articles.isEmpty)
        XCTAssertTrue(snapshot.bookmarks.isEmpty)
    }
}
