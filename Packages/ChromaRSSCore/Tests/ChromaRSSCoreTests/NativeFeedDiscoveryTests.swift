import XCTest
@testable import ChromaRSSCore

final class NativeFeedDiscoveryTests: XCTestCase {
    func testParsesRSSCommentsAndAtomReplies() throws {
        let rssXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0"><channel><title>HN</title>
          <item>
            <title>Swift 6.2</title>
            <link>https://swift.org/blog/6-2</link>
            <comments>https://news.ycombinator.com/item?id=99999</comments>
          </item>
        </channel></rss>
        """
        let rssFeed = try FeedParser.parse(data: Data(rssXML.utf8))
        XCTAssertEqual(rssFeed.articles.first?.commentsURL, "https://news.ycombinator.com/item?id=99999")

        let atomXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom"><title>Lobsters</title>
          <entry>
            <id>1</id>
            <title>SQLite Tips</title>
            <link rel="alternate" href="https://example.com/sqlite" />
            <link rel="replies" href="https://lobste.rs/s/abcdef/sqlite_tips" />
          </entry>
        </feed>
        """
        let atomFeed = try FeedParser.parse(data: Data(atomXML.utf8))
        XCTAssertEqual(atomFeed.articles.first?.link, "https://example.com/sqlite")
        XCTAssertEqual(atomFeed.articles.first?.commentsURL, "https://lobste.rs/s/abcdef/sqlite_tips")
    }

    func testNativeFeedCandidatesForMajorPlatforms() {
        let ghRepo = FeedDiscovery.nativeFeedCandidates(for: URL(string: "https://github.com/apple/swift")!)
        XCTAssertEqual(ghRepo.first?.url.absoluteString, "https://github.com/apple/swift/releases.atom")
        XCTAssertTrue(ghRepo.contains(where: { $0.url.absoluteString == "https://github.com/apple/swift/commits.atom" }))

        let ghCommits = FeedDiscovery.nativeFeedCandidates(for: URL(string: "https://github.com/apple/swift/commits/main")!)
        XCTAssertEqual(ghCommits.first?.url.absoluteString, "https://github.com/apple/swift/commits.atom")

        XCTAssertTrue(FeedDiscovery.nativeFeedCandidates(for: URL(string: "https://github.com/trending/swift")!).isEmpty)

        let redditSub = FeedDiscovery.nativeFeedCandidates(for: URL(string: "https://www.reddit.com/r/swift/top")!)
        XCTAssertEqual(redditSub.first?.url.absoluteString, "https://www.reddit.com/r/swift/.rss")

        let redditUser = FeedDiscovery.nativeFeedCandidates(for: URL(string: "https://old.reddit.com/u/spez")!)
        XCTAssertEqual(redditUser.first?.url.absoluteString, "https://www.reddit.com/user/spez/.rss")

        let ytChannel = FeedDiscovery.nativeFeedCandidates(for: URL(string: "https://www.youtube.com/channel/UC_x5XG1OV2P6uZZ5FSM9Ttw")!)
        XCTAssertEqual(ytChannel.first?.url.absoluteString, "https://www.youtube.com/feeds/videos.xml?channel_id=UC_x5XG1OV2P6uZZ5FSM9Ttw")

        let ytPlaylist = FeedDiscovery.nativeFeedCandidates(for: URL(string: "https://www.youtube.com/playlist?list=PL1234567890")!)
        XCTAssertEqual(ytPlaylist.first?.url.absoluteString, "https://www.youtube.com/feeds/videos.xml?playlist_id=PL1234567890")

        let substack = FeedDiscovery.nativeFeedCandidates(for: URL(string: "https://stratechery.substack.com/p/some-post")!)
        XCTAssertEqual(substack.first?.url.absoluteString, "https://stratechery.substack.com/feed")

        let mediumUser = FeedDiscovery.nativeFeedCandidates(for: URL(string: "https://medium.com/@swyx")!)
        XCTAssertEqual(mediumUser.first?.url.absoluteString, "https://medium.com/feed/@swyx")

        let lobstersTag = FeedDiscovery.nativeFeedCandidates(for: URL(string: "https://lobste.rs/t/swift")!)
        XCTAssertEqual(lobstersTag.first?.url.absoluteString, "https://lobste.rs/t/swift.rss")

        let hn = FeedDiscovery.nativeFeedCandidates(for: URL(string: "https://news.ycombinator.com/")!)
        XCTAssertEqual(hn.first?.url.absoluteString, "https://hnrss.org/frontpage")
    }

    func testExtractsYouTubeChannelFeedFromHTML() {
        let html = #"{"externalId":"UC_x5XG1OV2P6uZZ5FSM9Ttw","title":"Google for Developers"}"#
        let found = FeedDiscovery.extractEmbeddedChannelFeeds(
            fromHTML: html,
            baseURL: URL(string: "https://www.youtube.com/@GoogleDevelopers")!
        )
        XCTAssertEqual(found.first?.url.absoluteString, "https://www.youtube.com/feeds/videos.xml?channel_id=UC_x5XG1OV2P6uZZ5FSM9Ttw")
    }
}
