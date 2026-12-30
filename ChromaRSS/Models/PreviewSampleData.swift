import SwiftUI
import SwiftData

@MainActor
enum PreviewSampleData {
    static func makeContainer() -> ModelContainer {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container: ModelContainer
        do {
            container = try ModelContainer(for: Feed.self, Article.self, BookmarkItem.self, configurations: config)
        } catch {
            fatalError("Preview ModelContainer failed: \(error)")
        }

        let context = container.mainContext
        let zenn = Feed(feedURL: "https://zenn.dev/feed", title: "Zenn (日本語)", folderName: "Foreign Language")
        let willison = Feed(feedURL: "https://simonwillison.net/atom/everything/", title: "Simon Willison's Weblog", folderName: "Tech")
        let hn = Feed(feedURL: "https://hnrss.org/frontpage", title: "Hacker News", folderName: "Tech")
        [zenn, willison, hn].forEach { context.insert($0) }

        let now = Date()
        let items: [(Feed, String, String, String, String, TimeInterval, Bool, Bool)] = [
            (zenn, "iOS 18.4 の WKWebExtension で Chrome 拡張機能を動かす",
             "WKWebExtensionController を使ってアプリ内ブラウザで翻訳拡張機能をそのまま実行する設計解説。",
             "<p>これまで iOS で RSS 記事を翻訳拡張機能（Immersive Translate など）と一緒に読むには、一度外部ブラウザへ切り替える必要がありました。</p><p>iOS 18.4 の WKWebExtensionController により、アプリ内の WKWebView 上で Chrome 拡張機能のコンテンツスクリプトやポップアップをそのまま実行できます。</p>",
             "https://zenn.dev", -900, false, true),
            (willison, "Running WebExtensions Inside WKWebView",
             "Using WKWebExtensionController for persistent extension storage and content scripts.",
             "<p>Apple's WKWebExtension APIs allow native apps to load unpacked Manifest V3 extensions with persistent chrome.storage.</p><p>ChromaRSS embeds each feed article directly inside an extension-ready browser pane.</p>",
             "https://simonwillison.net", -3600, false, false),
            (hn, "ChromaRSS: iOS RSS Reader with In-App Chrome Extensions",
             "Open feed articles straight into an extension-enabled WKWebView.",
             "<p>Open feed items straight into an in-app WKWebView powered by WKWebExtensionController so Immersive Translate and other Chrome plugins run inline.</p>",
             "https://news.ycombinator.com/item?id=1", -7200, false, false)
        ]

        for (i, item) in items.enumerated() {
            let article = Article(
                feedURL: item.0.feedURL,
                guid: "preview-\(i)",
                title: item.1,
                link: item.4,
                author: item.0.title,
                summary: item.2,
                contentHTML: item.3,
                publishedAt: now.addingTimeInterval(item.5)
            )
            article.isRead = item.6
            article.isStarred = item.7
            article.feed = item.0
            context.insert(article)
        }

        let sampleBookmarks = [
            BookmarkItem(
                url: "https://simonwillison.net",
                title: "Running WebExtensions Inside WKWebView",
                sourceName: "Simon Willison's Weblog",
                tags: ["Swift", "WebKit"],
                cachedContentHTML: "<p>Apple's WKWebExtension APIs allow native apps to load unpacked Manifest V3 extensions.</p>",
                createdAt: now.addingTimeInterval(-1200)
            ),
            BookmarkItem(
                url: "https://zenn.dev",
                title: "iOS 18.4 の WKWebExtension で Chrome 拡張機能を動かす",
                sourceName: "Zenn (日本語)",
                snippetText: "iOS 18.4 の WKWebExtensionController により、アプリ内の WKWebView 上で Chrome 拡張機能のコンテンツスクリプトをそのまま実行できます。",
                tags: ["AI", "Swift"],
                cachedContentHTML: "<p>iOS 18.4 の WKWebExtensionController 解説。</p>",
                createdAt: now.addingTimeInterval(-2400)
            ),
            BookmarkItem(
                url: "https://developer.apple.com/design/",
                title: "Human Interface Guidelines — Materials & Liquid Glass",
                sourceName: "Apple Developer",
                note: "Reference for subtle vibrancy and hierarchy.",
                tags: ["Design", "Read Later"],
                createdAt: now.addingTimeInterval(-5400)
            )
        ]
        for bookmark in sampleBookmarks {
            context.insert(bookmark)
        }
        return container
    }

    static func sampleArticle(in container: ModelContainer) -> Article {
        if let first = try? container.mainContext.fetch(FetchDescriptor<Article>()).first {
            return first
        }
        return Article(
            feedURL: "https://zenn.dev/feed",
            guid: "fallback",
            title: "Sample Article",
            link: "https://example.com",
            summary: "Sample article summary."
        )
    }
}

private struct PreviewEnvironmentModifier: ViewModifier {
    @State private var container: ModelContainer
    @State private var settings: AppSettings
    @State private var manager: ExtensionManager
    @State private var sync = FeedSyncService()
    @State private var profileManager = ProfileManager(inMemoryOnly: true)

    @MainActor
    init(initialContainer: ModelContainer? = nil) {
        let s = AppSettings()
        _container = State(initialValue: initialContainer ?? PreviewSampleData.makeContainer())
        _settings = State(initialValue: s)
        _manager = State(initialValue: ExtensionManager(settings: s))
    }

    func body(content: Content) -> some View {
        content
            .environment(settings)
            .environment(manager)
            .environment(sync)
            .environment(profileManager)
            .modelContainer(container)
    }
}

extension View {
    @MainActor
    func chromaPreviewEnvironment(container: ModelContainer? = nil) -> some View {
        modifier(PreviewEnvironmentModifier(initialContainer: container))
    }
}
