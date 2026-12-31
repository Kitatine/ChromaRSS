import XCTest
import Compression
import os
@testable import ChromaRSSCore

final class FeedParserTests: XCTestCase {
    func testRSS2WithContentEncoded() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/" xmlns:dc="http://purl.org/dc/elements/1.1/">
          <channel>
            <title>Example &amp; Co</title>
            <link>https://example.com/</link>
            <description>Desc</description>
            <image><url>https://example.com/icon.png</url></image>
            <item>
              <title>Hello</title>
              <link>/posts/1</link>
              <guid>g-1</guid>
              <dc:creator>Alice</dc:creator>
              <pubDate>Tue, 10 Jun 2025 04:00:00 GMT</pubDate>
              <description><![CDATA[<p>Summary</p>]]></description>
              <content:encoded><![CDATA[<p>Full <img src="https://example.com/a.jpg"></p>]]></content:encoded>
            </item>
          </channel>
        </rss>
        """
        let feed = try FeedParser.parse(data: Data(xml.utf8), baseURL: URL(string: "https://example.com/feed")!)
        XCTAssertEqual(feed.format, .rss)
        XCTAssertEqual(feed.title, "Example & Co")
        XCTAssertEqual(feed.siteURL, "https://example.com/")
        XCTAssertEqual(feed.iconURL, "https://example.com/icon.png")
        XCTAssertEqual(feed.articles.count, 1)
        let a = feed.articles[0]
        XCTAssertEqual(a.guid, "g-1")
        XCTAssertEqual(a.link, "https://example.com/posts/1")
        XCTAssertEqual(a.author, "Alice")
        XCTAssertEqual(a.summary, "<p>Summary</p>")
        XCTAssertTrue(a.contentHTML?.contains("Full") == true)
        XCTAssertEqual(a.imageURL, "https://example.com/a.jpg")
        XCTAssertNotNil(a.publishedAt)
    }

    func testAtom() throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>Atom Blog</title>
          <subtitle>Sub</subtitle>
          <link rel="self" href="https://a.example/atom"/>
          <link rel="alternate" href="https://a.example/"/>
          <entry>
            <id>tag:a.example,2025:1</id>
            <title>Entry One</title>
            <link rel="alternate" href="https://a.example/1"/>
            <author><name>Bob</name></author>
            <published>2025-06-10T12:00:00Z</published>
            <updated>2025-06-11T12:00:00Z</updated>
            <summary>Short</summary>
            <content type="html">&lt;p&gt;Body&lt;/p&gt;</content>
          </entry>
        </feed>
        """
        let feed = try FeedParser.parse(data: Data(xml.utf8))
        XCTAssertEqual(feed.format, .atom)
        XCTAssertEqual(feed.title, "Atom Blog")
        XCTAssertEqual(feed.siteURL, "https://a.example/")
        XCTAssertEqual(feed.description, "Sub")
        XCTAssertEqual(feed.articles.count, 1)
        let a = feed.articles[0]
        XCTAssertEqual(a.guid, "tag:a.example,2025:1")
        XCTAssertEqual(a.link, "https://a.example/1")
        XCTAssertEqual(a.author, "Bob")
        XCTAssertEqual(a.contentHTML, "<p>Body</p>")
        XCTAssertEqual(a.publishedAt, ISO8601DateFormatter().date(from: "2025-06-10T12:00:00Z"))
    }

    func testJSONFeed() throws {
        let json = """
        {"version":"https://jsonfeed.org/version/1.1","title":"JF","home_page_url":"https://j.example/",
         "items":[{"id":"1","url":"https://j.example/1","title":"One","content_html":"<p>x</p>",
         "date_published":"2025-06-10T12:00:00Z","authors":[{"name":"Carol"}],"image":"https://j.example/i.png"}]}
        """
        let feed = try FeedParser.parse(data: Data(json.utf8))
        XCTAssertEqual(feed.format, .jsonFeed)
        XCTAssertEqual(feed.title, "JF")
        XCTAssertEqual(feed.articles.first?.author, "Carol")
        XCTAssertEqual(feed.articles.first?.imageURL, "https://j.example/i.png")
    }

    func testRSS1RDF() throws {
        let xml = """
        <?xml version="1.0"?>
        <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns="http://purl.org/rss/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/">
          <channel><title>RDF Feed</title><link>https://r.example/</link></channel>
          <item><title>R1</title><link>https://r.example/1</link><dc:date>2025-06-10T12:00:00Z</dc:date></item>
        </rdf:RDF>
        """
        let feed = try FeedParser.parse(data: Data(xml.utf8))
        XCTAssertEqual(feed.title, "RDF Feed")
        XCTAssertEqual(feed.articles.count, 1)
        XCTAssertEqual(feed.articles[0].guid, "https://r.example/1")
    }

    func testAtomSourceLinkDoesNotReplaceEntryLink() throws {
        let xml = """
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>Planet</title>
          <entry>
            <id>e1</id>
            <title>Post</title>
            <link rel="alternate" href="https://author.example/post"/>
            <source>
              <title>Author Blog</title>
              <link rel="alternate" href="https://author.example/"/>
            </source>
          </entry>
        </feed>
        """
        let article = try XCTUnwrap(FeedParser.parse(data: Data(xml.utf8)).articles.first)
        XCTAssertEqual(article.link, "https://author.example/post")
        XCTAssertEqual(article.title, "Post")
    }

    func testAtomXHTMLContentKeepsMarkup() throws {
        let xml = """
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>XHTML Blog</title>
          <entry>
            <id>x1</id>
            <title type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml">Hello <em>world</em></div></title>
            <link href="https://x.example/1"/>
            <summary type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml"><b>Short</b> version</div></summary>
            <content type="xhtml">
              <xh:div xmlns:xh="http://www.w3.org/1999/xhtml"><xh:p>One &lt; two<xh:br/>and <xh:a href="https://x.example/?a=1&amp;b=2">link</xh:a></xh:p><xh:img src="https://x.example/i.png"/></xh:div>
            </content>
            <updated>2025-06-11T12:00:00Z</updated>
          </entry>
        </feed>
        """
        let article = try XCTUnwrap(FeedParser.parse(data: Data(xml.utf8)).articles.first)
        XCTAssertEqual(article.title, "Hello world")
        XCTAssertEqual(article.summary, "<div><b>Short</b> version</div>")
        XCTAssertEqual(
            article.contentHTML,
            "<div><p>One &lt; two<br>and <a href=\"https://x.example/?a=1&amp;b=2\">link</a></p><img src=\"https://x.example/i.png\"></div>"
        )
        XCTAssertEqual(article.imageURL, "https://x.example/i.png")
        XCTAssertNotNil(article.publishedAt)
    }

    func testRSSPermalinkGuidIsUsedWhenLinkIsMissing() throws {
        let xml = """
        <rss version="2.0"><channel><title>T</title>
          <item><title>Default</title><guid>https://p.example/1</guid></item>
          <item><title>Explicit</title><guid isPermaLink="true">https://p.example/2</guid></item>
          <item><title>Opaque</title><guid isPermaLink="false">https://p.example/3</guid></item>
          <item><title>Not a URL</title><guid>post-4</guid></item>
          <item><title>Has link</title><link>https://p.example/5</link><guid>https://p.example/?p=5</guid></item>
        </channel></rss>
        """
        let feed = try FeedParser.parse(data: Data(xml.utf8), baseURL: URL(string: "https://p.example/feed")!)
        XCTAssertEqual(feed.articles.map(\.link), ["https://p.example/1", "https://p.example/2", "", "", "https://p.example/5"])
    }

    func testHTMLIsRejected() {
        XCTAssertThrowsError(try FeedParser.parse(data: Data("<html><body>hi</body></html>".utf8)))
        XCTAssertThrowsError(try FeedParser.parse(data: Data()))
    }

    func testPlainText() {
        XCTAssertEqual(HTMLTextExtractor.plainText(from: "<p>Tom &amp; Jerry&#39;s <b>show</b></p><script>x()</script>"), "Tom & Jerry's show")
        XCTAssertEqual(HTMLTextExtractor.plainText(from: "<p>a</p><p>b</p>", maxLength: 0, preserveParagraphs: true), "a\n\nb")
    }

    func testDateFormats() {
        XCTAssertNotNil(DateParser.parse("Tue, 10 Jun 2025 04:00:00 +0000"))
        XCTAssertNotNil(DateParser.parse("Tue, 10 Jun 2025 04:00:00 GMT"))
        XCTAssertNotNil(DateParser.parse("2025-06-10T04:00:00.123Z"))
        XCTAssertNotNil(DateParser.parse("2025-06-10"))
        XCTAssertNil(DateParser.parse("garbage"))
    }
}

final class DiscoveryAndOPMLTests: XCTestCase {
    func testExtractFeedLinks() {
        let html = """
        <html><head>
        <link rel="stylesheet" href="/a.css">
        <link rel="alternate" type="application/rss+xml" title="Blog &amp; News" href="/feed.xml">
        <link href='https://other.example/atom' type='application/atom+xml' rel='alternate'>
        <link rel=alternate type=application/rss+xml href=/rss.xml>
        <link rel="alternate" type="application/atom+xml; charset=utf-8" href="/utf8.atom">
        </head></html>
        """
        let links = FeedDiscovery.extractFeedLinks(fromHTML: html, baseURL: URL(string: "https://example.com/blog/")!)
        XCTAssertEqual(
            links.map(\.url.absoluteString),
            ["https://example.com/feed.xml", "https://other.example/atom", "https://example.com/rss.xml", "https://example.com/utf8.atom"]
        )
        XCTAssertEqual(links.first?.title, "Blog & News")
    }

    func testNormalizeURL() {
        XCTAssertEqual(FeedDiscovery.normalizedURL(from: "example.com/rss")?.absoluteString, "https://example.com/rss")
        XCTAssertEqual(FeedDiscovery.normalizedURL(from: "feed://example.com/rss")?.absoluteString, "https://example.com/rss")
        XCTAssertEqual(FeedDiscovery.normalizedURL(from: "feed:https://example.com/feed.xml")?.absoluteString, "https://example.com/feed.xml")
        XCTAssertEqual(FeedDiscovery.normalizedURL(from: "<https://example.com/rss>")?.absoluteString, "https://example.com/rss")
        XCTAssertNil(FeedDiscovery.normalizedURL(from: "   "))
    }

    func testParseLeadingWhitespaceBOMAndAtomPrefix() throws {
        let bom = Data([0xEF, 0xBB, 0xBF])
        let xml = """

          <?xml version="1.0" encoding="utf-8"?>
        <atom:feed xmlns:atom="http://www.w3.org/2005/Atom">
          <atom:title>Prefixed Atom</atom:title>
          <atom:link rel="alternate" href="https://atom.example/"/>
          <atom:entry>
            <atom:id>entry-1</atom:id>
            <atom:title>Hello Atom</atom:title>
            <atom:link rel="alternate" href="https://atom.example/1"/>
            <atom:updated>2025-06-11T12:00:00Z</atom:updated>
          </atom:entry>
        </atom:feed>
        """
        let feed = try FeedParser.parse(data: bom + Data(xml.utf8))
        XCTAssertEqual(feed.format, .atom)
        XCTAssertEqual(feed.title, "Prefixed Atom")
        XCTAssertEqual(feed.siteURL, "https://atom.example/")
        XCTAssertEqual(feed.articles.count, 1)
        XCTAssertEqual(feed.articles.first?.guid, "entry-1")
        XCTAssertEqual(feed.articles.first?.title, "Hello Atom")
        XCTAssertEqual(feed.articles.first?.link, "https://atom.example/1")
    }

    func testOPMLRoundTrip() throws {
        let items = [
            OPMLOutlineItem(title: "Solo", feedURL: "https://s.example/feed", siteURL: "https://s.example"),
            OPMLOutlineItem(title: "A & B", feedURL: "https://a.example/feed?x=1&y=2", folder: "Tech"),
            OPMLOutlineItem(title: "C", feedURL: "https://c.example/feed", siteURL: "https://c.example", folder: "Tech"),
            OPMLOutlineItem(title: "D", feedURL: "https://d.example/feed", folder: "News")
        ]
        let xml = OPMLCodec.export(items: items)
        let parsed = try OPMLCodec.parse(data: Data(xml.utf8))
        XCTAssertEqual(parsed.count, 4)
        XCTAssertEqual(parsed.first(where: { $0.title == "Solo" })?.folder, nil)
        XCTAssertEqual(parsed.first(where: { $0.title == "A & B" })?.feedURL, "https://a.example/feed?x=1&y=2")
        XCTAssertEqual(parsed.first(where: { $0.title == "A & B" })?.folder, "Tech")
        XCTAssertEqual(parsed.first(where: { $0.title == "D" })?.folder, "News")
        XCTAssertEqual(parsed.first(where: { $0.title == "C" })?.siteURL, "https://c.example")
    }
}

// MARK: - Package tests

func le16Data(_ v: Int) -> Data { Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]) }
func le32Data(_ v: Int) -> Data { Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]) }

func rawDeflate(_ d: Data) -> Data {
    let cap = d.count + 1024
    var dst = [UInt8](repeating: 0, count: cap)
    let src = [UInt8](d)
    let n = src.withUnsafeBufferPointer { sp in
        compression_encode_buffer(&dst, cap, sp.baseAddress!, sp.count, nil, COMPRESSION_ZLIB)
    }
    return Data(dst[0..<n])
}

func makeZIP(_ entries: [(name: String, data: Data, deflate: Bool)]) -> Data {
    var out = Data()
    var central = Data()
    for e in entries {
        let name = Data(e.name.utf8)
        var payload = e.data
        var method = 0
        if e.deflate && !e.data.isEmpty { payload = rawDeflate(e.data); method = 8 }
        let offset = out.count
        out += le32Data(0x04034b50) + le16Data(20) + le16Data(0) + le16Data(method) + le16Data(0) + le16Data(0)
        out += le32Data(0) + le32Data(payload.count) + le32Data(e.data.count) + le16Data(name.count) + le16Data(0)
        out += name + payload
        central += le32Data(0x02014b50) + le16Data(20) + le16Data(20) + le16Data(0) + le16Data(method) + le16Data(0) + le16Data(0)
        central += le32Data(0) + le32Data(payload.count) + le32Data(e.data.count) + le16Data(name.count)
        central += le16Data(0) + le16Data(0) + le16Data(0) + le16Data(0) + le32Data(0) + le32Data(offset) + name
    }
    let cdOffset = out.count
    out += central
    out += le32Data(0x06054b50) + le16Data(0) + le16Data(0) + le16Data(entries.count) + le16Data(entries.count)
    out += le32Data(central.count) + le32Data(cdOffset) + le16Data(0)
    return out
}

func tempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("chroma-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

final class PackageTests: XCTestCase {
    func testCRX3Unwrap() throws {
        let zip = makeZIP([("a.txt", Data("hi".utf8), false)])
        let header = Data("Cr24".utf8) + le32Data(3) + le32Data(5) + Data(repeating: 7, count: 5)
        let out = try CRXUnpacker.extractZIPData(fromCRXOrZIP: header + zip)
        XCTAssertEqual(out, zip)
    }

    func testCRX2Unwrap() throws {
        let zip = makeZIP([("a.txt", Data("hi".utf8), false)])
        let header = Data("Cr24".utf8) + le32Data(2) + le32Data(3) + le32Data(4) + Data(repeating: 1, count: 7)
        XCTAssertEqual(try CRXUnpacker.extractZIPData(fromCRXOrZIP: header + zip), zip)
    }

    func testPlainZIPPassthroughAndGarbage() throws {
        let zip = makeZIP([("a.txt", Data("hi".utf8), false)])
        XCTAssertEqual(try CRXUnpacker.extractZIPData(fromCRXOrZIP: zip), zip)
        XCTAssertThrowsError(try CRXUnpacker.extractZIPData(fromCRXOrZIP: Data("<html>".utf8)))
        let bad = Data("Cr24".utf8) + le32Data(3) + le32Data(500)
        XCTAssertThrowsError(try CRXUnpacker.extractZIPData(fromCRXOrZIP: bad))
    }

    func testUnzipDeflateStoredNested() throws {
        let big = Data(String(repeating: "chroma rss extension payload ", count: 200).utf8)
        let zip = makeZIP([
            ("wrapper/", Data(), false),
            ("wrapper/manifest.json", Data("{\"a\":1}".utf8), false),
            ("wrapper/js/app.js", big, true),
            ("wrapper/empty.txt", Data(), true),
            ("__MACOSX/wrapper/._x", Data("junk".utf8), false)
        ])
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try ZIPExtractor.unzip(data: zip, to: dir)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("wrapper/js/app.js")), big)
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("wrapper/manifest.json"), encoding: .utf8), "{\"a\":1}")
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("wrapper/empty.txt")).count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("__MACOSX").path))
    }

    func testZipSlipRejected() throws {
        let zip = makeZIP([("../evil.txt", Data("x".utf8), false)])
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertThrowsError(try ZIPExtractor.unzip(data: zip, to: dir)) { error in
            XCTAssertEqual(error as? ExtensionPackageError, .unsafePath("../evil.txt"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.deletingLastPathComponent().appendingPathComponent("evil.txt").path))
    }

    func testManifestNormalization() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let wrapper = dir.appendingPathComponent("wrapper")
        try FileManager.default.createDirectory(at: wrapper.appendingPathComponent("_locales/en"), withIntermediateDirectories: true)
        let manifest = """
        {"name":"__MSG_extName__","description":"__MSG_extDesc__","version":"1.2.3","manifest_version":2,
         "default_locale":"en","background":{"scripts":["bg.js"],"persistent":true}}
        """
        try manifest.write(to: wrapper.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        let messages = """
        {"extName":{"message":"Hello Ext"},"extDesc":{"message":"Does things"}}
        """
        try messages.write(to: wrapper.appendingPathComponent("_locales/en/messages.json"), atomically: true, encoding: .utf8)

        let info = try ManifestNormalizer.prepareExtensionDirectory(at: dir)
        XCTAssertEqual(info.name, "Hello Ext")
        XCTAssertEqual(info.description, "Does things")
        XCTAssertEqual(info.version, "1.2.3")
        XCTAssertEqual(info.manifestVersion, 2)
        XCTAssertTrue(info.wasPatchedForiOS)
        XCTAssertEqual(info.manifestDirectoryURL.lastPathComponent, "wrapper")
        let data = try Data(contentsOf: wrapper.appendingPathComponent("manifest.json"))
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual((obj["background"] as? [String: Any])?["persistent"] as? Bool, false)
    }

    func testManifestMissing() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertThrowsError(try ManifestNormalizer.prepareExtensionDirectory(at: dir))
    }

    func testMV3WebAccessibleResourcesAndPermissionsNormalization() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let manifest = """
        {
          "name": "Immersive Test",
          "version": "1.0.0",
          "manifest_version": 3,
          "background": {"service_worker": "background.js"},
          "permissions": ["storage", "activeTab", "webRequest", "offscreen", "sidePanel"],
          "web_accessible_resources": [
            {"resources": ["content_main.js"], "matches": ["<all_urls>", "file:///*", "*://*/*"]}
          ],
          "content_scripts": [
            {"matches": ["<all_urls>", "file:///*"], "js": ["content_guard.js"]}
          ]
        }
        """
        let manifestURL = dir.appendingPathComponent("manifest.json")
        try manifest.write(to: manifestURL, atomically: true, encoding: .utf8)

        let info = try ManifestNormalizer.prepareExtensionDirectory(at: dir)
        XCTAssertTrue(info.wasPatchedForiOS)
        let data = try Data(contentsOf: manifestURL)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let bg = try XCTUnwrap(obj["background"] as? [String: Any])
        XCTAssertNil(bg["service_worker"])
        XCTAssertEqual(bg["scripts"] as? [String], ["background.js"])
        XCTAssertEqual(bg["persistent"] as? Bool, false)
        XCTAssertEqual(obj["permissions"] as? [String], ["storage", "activeTab"])
        let war = try XCTUnwrap((obj["web_accessible_resources"] as? [[String: Any]])?.first)
        XCTAssertEqual(war["matches"] as? [String], ["<all_urls>", "*://*/*"])
        let cs = try XCTUnwrap((obj["content_scripts"] as? [[String: Any]])?.first)
        XCTAssertEqual(cs["matches"] as? [String], ["<all_urls>"])
    }

    func testChromeWebStoreURL() {
        let id = "bpoadfkcbjbfhfodiogcnhhhpibjhbnh"
        for input in [id,
                      "https://chromewebstore.google.com/detail/immersive-translate-ai-we/\(id)",
                      "https://chrome.google.com/webstore/detail/immersive-translate/\(id)?hl=en"] {
            let r = ChromeWebStoreURL.crxDownloadURL(from: input)
            XCTAssertEqual(r?.extensionID, id, input)
            XCTAssertTrue(r?.url.absoluteString.contains("x=id%3D\(id)") == true)
        }
        XCTAssertNil(ChromeWebStoreURL.crxDownloadURL(from: "https://example.com/foo.zip"))
    }
}

final class RSSHubResolverTests: XCTestCase {
    func testCanonicalRSSHubURL() {
        XCTAssertEqual(RSSHubResolver.canonicalRSSHubURL(from: "rsshub:///github/trending/daily/swift/"), "rsshub://github/trending/daily/swift")
        XCTAssertEqual(RSSHubResolver.canonicalRSSHubURL(from: "  RSSHub://sspai/matrix?limit=10 "), "rsshub://sspai/matrix?limit=10")
        XCTAssertNil(RSSHubResolver.canonicalRSSHubURL(from: "rsshub:///"))
        XCTAssertNil(RSSHubResolver.canonicalRSSHubURL(from: "https://example.com/feed.xml"))
    }

    func testResolveFetchURL() {
        XCTAssertEqual(
            RSSHubResolver.resolveFetchURL(for: "rsshub://github/trending/daily/swift")?.absoluteString,
            "https://rsshub.rssforever.com/github/trending/daily/swift"
        )
        XCTAssertEqual(
            RSSHubResolver.resolveFetchURL(
                for: "rsshub://36kr/newsflashes?limit=20",
                instanceBaseURL: "http://127.0.0.1:1200/"
            )?.absoluteString,
            "http://127.0.0.1:1200/36kr/newsflashes?limit=20"
        )
        XCTAssertEqual(
            RSSHubResolver.resolveFetchURL(
                for: "rsshub://sspai/matrix",
                instanceBaseURL: "rsshub.cups.moe/"
            )?.absoluteString,
            "https://rsshub.cups.moe/sspai/matrix"
        )
        XCTAssertEqual(
            RSSHubResolver.resolveFetchURL(for: "https://zenn.dev/feed", instanceBaseURL: "https://rsshub.app")?.absoluteString,
            "https://zenn.dev/feed"
        )
    }

    func testCandidateFetchURLsPublicVsCustom() {
        let publicCandidates = RSSHubResolver.candidateFetchURLs(
            for: "rsshub://github/trending/daily/swift",
            instanceBaseURL: "https://rsshub.app"
        ).map(\.absoluteString)
        XCTAssertEqual(publicCandidates, [
            "https://rsshub.app/github/trending/daily/swift",
            "https://rsshub.rssforever.com/github/trending/daily/swift",
            "https://rsshub.cups.moe/github/trending/daily/swift"
        ])

        let customCandidates = RSSHubResolver.candidateFetchURLs(
            for: "rsshub://36kr/newsflashes",
            instanceBaseURL: "http://127.0.0.1:1200"
        ).map(\.absoluteString)
        XCTAssertEqual(customCandidates, [
            "http://127.0.0.1:1200/36kr/newsflashes"
        ])
    }

    func testRSSHubMirrorFailoverOn403() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockRSSHubURLProtocol.self]
        let session = URLSession(configuration: config)

        let (canonicalURL, parsed) = try await FeedDiscovery.resolveFeed(
            from: "rsshub://github/trending/daily/swift",
            rssHubInstanceURL: "https://rsshub.app",
            session: session
        )
        XCTAssertEqual(canonicalURL.absoluteString, "rsshub://github/trending/daily/swift")
        XCTAssertEqual(parsed.title, "GitHub Trending Swift")
        XCTAssertEqual(parsed.articles.first?.title, "swift-example")
    }

    func testFetchRetriesOnNetworkConnectionLost() async throws {
        MockRetryURLProtocol.reset(mode: .networkConnectionLostOnce)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockRetryURLProtocol.self]
        let session = URLSession(configuration: config)

        let parsed = try await FeedDiscovery.fetchFeed(
            at: try XCTUnwrap(URL(string: "https://retry-lost.example/atom")),
            session: session
        )
        XCTAssertEqual(parsed.title, "Recovered Feed")
        XCTAssertEqual(parsed.articles.first?.title, "Recovered Entry")
        XCTAssertEqual(MockRetryURLProtocol.attemptCount, 2)
    }

    func testFetchRetriesOnTransient503() async throws {
        MockRetryURLProtocol.reset(mode: .server503Once)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockRetryURLProtocol.self]
        let session = URLSession(configuration: config)

        let parsed = try await FeedDiscovery.fetchFeed(
            at: try XCTUnwrap(URL(string: "https://retry-503.example/rss")),
            session: session
        )
        XCTAssertEqual(parsed.title, "Recovered Feed")
        XCTAssertEqual(parsed.articles.first?.title, "Recovered Entry")
        XCTAssertEqual(MockRetryURLProtocol.attemptCount, 2)
    }

    func testSuggestedRSSHubRoute() throws {
        XCTAssertEqual(
            RSSHubResolver.suggestedRSSHubRoute(for: try XCTUnwrap(URL(string: "https://t.me/s/ruanyf_weekly"))),
            "rsshub://telegram/channel/ruanyf_weekly"
        )
        XCTAssertEqual(
            RSSHubResolver.suggestedRSSHubRoute(for: try XCTUnwrap(URL(string: "https://t.me/openai"))),
            "rsshub://telegram/channel/openai"
        )
        XCTAssertEqual(
            RSSHubResolver.suggestedRSSHubRoute(for: try XCTUnwrap(URL(string: "https://github.com/trending/swift"))),
            "rsshub://github/trending/daily/swift"
        )
        XCTAssertEqual(
            RSSHubResolver.suggestedRSSHubRoute(for: try XCTUnwrap(URL(string: "https://github.com/trending"))),
            "rsshub://github/trending/daily/any"
        )
        XCTAssertEqual(
            RSSHubResolver.suggestedRSSHubRoute(for: try XCTUnwrap(URL(string: "https://space.bilibili.com/123456"))),
            "rsshub://bilibili/user/video/123456"
        )
        XCTAssertEqual(
            RSSHubResolver.suggestedRSSHubRoute(for: try XCTUnwrap(URL(string: "https://weibo.com/u/7890"))),
            "rsshub://weibo/user/7890"
        )
        XCTAssertEqual(
            RSSHubResolver.suggestedRSSHubRoute(for: try XCTUnwrap(URL(string: "https://x.com/elonmusk"))),
            "rsshub://twitter/user/elonmusk"
        )
        XCTAssertNil(
            RSSHubResolver.suggestedRSSHubRoute(for: try XCTUnwrap(URL(string: "https://x.com/explore")))
        )
        XCTAssertEqual(
            RSSHubResolver.suggestedRSSHubRoute(for: try XCTUnwrap(URL(string: "https://www.zhihu.com/people/kaifulee"))),
            "rsshub://zhihu/people/activities/kaifulee"
        )
        XCTAssertEqual(
            RSSHubResolver.suggestedRSSHubRoute(for: try XCTUnwrap(URL(string: "https://www.xiaoyuzhoufm.com/podcast/6022a183"))),
            "rsshub://xiaoyuzhou/podcast/6022a183"
        )
        XCTAssertEqual(
            RSSHubResolver.suggestedRSSHubRoute(for: try XCTUnwrap(URL(string: "https://36kr.com/newsflashes"))),
            "rsshub://36kr/newsflashes"
        )
        XCTAssertEqual(
            RSSHubResolver.suggestedRSSHubRoute(for: try XCTUnwrap(URL(string: "https://sspai.com/matrix"))),
            "rsshub://sspai/matrix"
        )
        XCTAssertEqual(
            RSSHubResolver.suggestedRSSHubRoute(for: try XCTUnwrap(URL(string: "https://sspai.com"))),
            "rsshub://sspai/index"
        )
        XCTAssertNil(
            RSSHubResolver.suggestedRSSHubRoute(for: try XCTUnwrap(URL(string: "https://example.com/blog")))
        )
    }
}

private final class MockRSSHubURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        if url.host == "rsshub.app" {
            let response = HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("Forbidden".utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0">
          <channel>
            <title>GitHub Trending Swift</title>
            <link>https://github.com/trending/swift</link>
            <item>
              <title>swift-example</title>
              <link>https://github.com/example/swift-example</link>
              <guid>swift-example</guid>
            </item>
          </channel>
        </rss>
        """
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/rss+xml; charset=utf-8"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(xml.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class MockRetryURLProtocol: URLProtocol {
    enum Mode: Sendable {
        case networkConnectionLostOnce
        case server503Once
    }

    private struct State: Sendable {
        var mode: Mode = .networkConnectionLostOnce
        var attempts: Int = 0
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    static var attemptCount: Int {
        state.withLock { $0.attempts }
    }

    static func reset(mode: Mode) {
        state.withLock {
            $0.mode = mode
            $0.attempts = 0
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let snapshot = Self.state.withLock { s -> (Mode, Int) in
            s.attempts += 1
            return (s.mode, s.attempts)
        }

        if snapshot.1 == 1 {
            switch snapshot.0 {
            case .networkConnectionLostOnce:
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
                return
            case .server503Once:
                let response = HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: nil)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data("Service Unavailable".utf8))
                client?.urlProtocolDidFinishLoading(self)
                return
            }
        }

        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0">
          <channel>
            <title>Recovered Feed</title>
            <link>https://recovered.example/</link>
            <item>
              <title>Recovered Entry</title>
              <link>https://recovered.example/1</link>
              <guid>recovered-1</guid>
            </item>
          </channel>
        </rss>
        """
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/rss+xml; charset=utf-8"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(xml.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
