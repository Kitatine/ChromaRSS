import Foundation

public struct ProfilePresetFeed: Codable, Identifiable, Hashable, Sendable {
    public let title: String
    public let url: String
    public let folder: String

    public var id: String { url }

    public init(title: String, url: String, folder: String) {
        self.title = title
        self.url = url
        self.folder = folder
    }
}

public struct ProfilePreset: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let tagline: String
    public let description: String
    public let icon: String
    public let accentStyleName: String
    public let badge: String?
    public let feeds: [ProfilePresetFeed]

    public var folderNames: [String] {
        var seen: Set<String> = []
        var ordered: [String] = []
        for feed in feeds {
            if seen.insert(feed.folder).inserted {
                ordered.append(feed.folder)
            }
        }
        return ordered
    }

    public init(
        id: String,
        name: String,
        tagline: String,
        description: String,
        icon: String,
        accentStyleName: String,
        badge: String? = nil,
        feeds: [ProfilePresetFeed]
    ) {
        self.id = id
        self.name = name
        self.tagline = tagline
        self.description = description
        self.icon = icon
        self.accentStyleName = accentStyleName
        self.badge = badge
        self.feeds = feeds
    }

    public static let all: [ProfilePreset] = [
        ProfilePreset(
            id: "editors-pick",
            name: "Editor's Pick",
            tagline: "AI labs, big-tech engineering & global markets",
            description: "Author-curated daily reading list spanning Anthropic, OpenAI, Google Research, WSJ, top engineering blogs, and bilingual Chinese/English picks.",
            icon: "star.fill",
            accentStyleName: "indigo",
            badge: "Recommended",
            feeds: [
                // AI R&D
                ProfilePresetFeed(title: "Anthropic Engineering Blog", url: "https://raw.githubusercontent.com/Olshansk/rss-feeds/main/feeds/feed_anthropic_engineering.xml", folder: "AI R&D"),
                ProfilePresetFeed(title: "Anthropic News", url: "https://raw.githubusercontent.com/Olshansk/rss-feeds/main/feeds/feed_anthropic_news.xml", folder: "AI R&D"),
                ProfilePresetFeed(title: "Anthropic Research", url: "https://raw.githubusercontent.com/Olshansk/rss-feeds/main/feeds/feed_anthropic_research.xml", folder: "AI R&D"),
                ProfilePresetFeed(title: "OpenAI News", url: "https://openai.com/news/rss.xml", folder: "AI R&D"),
                ProfilePresetFeed(title: "The latest research from Google", url: "https://research.google/blog/rss/", folder: "AI R&D"),
                // News
                ProfilePresetFeed(title: "How They Make Money", url: "https://www.appeconomyinsights.com/feed", folder: "News"),
                ProfilePresetFeed(title: "Technology - WSJ.com", url: "https://feeds.content.dowjones.io/public/rss/RSSWSJD", folder: "News"),
                ProfilePresetFeed(title: "WSJ.com: Markets", url: "https://feeds.content.dowjones.io/public/rss/RSSMarketsMain", folder: "News"),
                ProfilePresetFeed(title: "WSJ.com: World News", url: "https://feeds.content.dowjones.io/public/rss/RSSWorldNews", folder: "News"),
                // Tech
                ProfilePresetFeed(title: "ByteByteGo Newsletter", url: "https://blog.bytebytego.com/feed", folder: "Tech"),
                ProfilePresetFeed(title: "Duolingo Blog", url: "https://blog.duolingo.com/rss/", folder: "Tech"),
                ProfilePresetFeed(title: "Engineering at Meta", url: "https://engineering.fb.com/feed/", folder: "Tech"),
                ProfilePresetFeed(title: "Google Cloud Blog", url: "https://cloudblog.withgoogle.com/rss/", folder: "Tech"),
                ProfilePresetFeed(title: "Google Developers Blog", url: "https://developers.googleblog.com/feeds/posts/default/", folder: "Tech"),
                ProfilePresetFeed(title: "Hacker News: Front Page", url: "https://hnrss.org/frontpage", folder: "Tech"),
                ProfilePresetFeed(title: "HackerNews每日摘要 on SuperTechFans", url: "https://supertechfans.com/cn/index.xml", folder: "Tech"),
                ProfilePresetFeed(title: "Netflix TechBlog - Medium", url: "https://netflixtechblog.com/feed", folder: "Tech"),
                ProfilePresetFeed(title: "Spotify Engineering", url: "https://engineering.atspotify.com/feed", folder: "Tech"),
                ProfilePresetFeed(title: "Stripe Blog", url: "https://stripe.com/blog/feed.rss", folder: "Tech"),
                ProfilePresetFeed(title: "阮一峰的网络日志", url: "https://feeds.feedburner.com/ruanyifeng", folder: "Tech")
            ]
        ),
        ProfilePreset(
            id: "eng",
            name: "Engineering",
            tagline: "Systems, architecture & software craft",
            description: "High-signal engineering blogs covering distributed systems, Apple platforms, and tech leadership.",
            icon: "cpu.fill",
            accentStyleName: "indigo",
            feeds: [
                ProfilePresetFeed(title: "Hacker News", url: "https://hnrss.org/frontpage", folder: "Tech & Systems"),
                ProfilePresetFeed(title: "Simon Willison's Weblog", url: "https://simonwillison.net/atom/everything/", folder: "Tech & Systems"),
                ProfilePresetFeed(title: "Martin Fowler", url: "https://martinfowler.com/feed.atom", folder: "Tech & Systems"),
                ProfilePresetFeed(title: "Cloudflare Blog", url: "https://blog.cloudflare.com/rss/", folder: "Tech & Systems"),
                ProfilePresetFeed(title: "Daring Fireball", url: "https://daringfireball.net/feeds/main", folder: "Apple & Dev"),
                ProfilePresetFeed(title: "Swift.org Blog", url: "https://www.swift.org/atom.xml", folder: "Apple & Dev"),
                ProfilePresetFeed(title: "The Pragmatic Engineer", url: "https://newsletter.pragmaticengineer.com/feed", folder: "Engineering Culture")
            ]
        ),
        ProfilePreset(
            id: "financial",
            name: "Financial",
            tagline: "Markets, macro & long-term investing",
            description: "Daily market coverage, global macroeconomic commentary, and thoughtful investing essays.",
            icon: "chart.line.uptrend.xyaxis",
            accentStyleName: "emerald",
            feeds: [
                ProfilePresetFeed(title: "Financial Times", url: "https://www.ft.com/rss/home", folder: "Markets & Macro"),
                ProfilePresetFeed(title: "CNBC Top News", url: "https://search.cnbc.com/rs/search/combinedcms/view.xml?partnerId=wrss01&id=100003114", folder: "Markets & Macro"),
                ProfilePresetFeed(title: "MarketWatch", url: "https://feeds.content.dowjones.io/public/rss/mw_topstories", folder: "Markets & Macro"),
                ProfilePresetFeed(title: "WSJ Markets", url: "https://feeds.content.dowjones.io/public/rss/RSSMarketsMain", folder: "Markets & Macro"),
                ProfilePresetFeed(title: "The Economist (Finance)", url: "https://www.economist.com/finance-and-economics/rss.xml", folder: "Markets & Macro"),
                ProfilePresetFeed(title: "A Wealth of Common Sense", url: "https://awealthofcommonsense.com/feed/", folder: "Investing & Analysis"),
                ProfilePresetFeed(title: "Farnam Street", url: "https://fs.blog/feed/", folder: "Investing & Analysis")
            ]
        ),
        ProfilePreset(
            id: "designer",
            name: "Designer",
            tagline: "UI/UX, frontend craft & visual inspiration",
            description: "Research-backed usability guides, modern interface patterns, and creative direction.",
            icon: "paintbrush.pointed.fill",
            accentStyleName: "plum",
            feeds: [
                ProfilePresetFeed(title: "Smashing Magazine", url: "https://www.smashingmagazine.com/feed/", folder: "UI & Product Design"),
                ProfilePresetFeed(title: "CSS-Tricks", url: "https://css-tricks.com/feed/", folder: "UI & Product Design"),
                ProfilePresetFeed(title: "Nielsen Norman Group", url: "https://www.nngroup.com/feed/rss/", folder: "UI & Product Design"),
                ProfilePresetFeed(title: "Codrops", url: "https://tympanus.net/codrops/feed/", folder: "UI & Product Design"),
                ProfilePresetFeed(title: "Design Milk", url: "https://design-milk.com/feed/", folder: "Visual & Creative"),
                ProfilePresetFeed(title: "Colossal", url: "https://www.thisiscolossal.com/feed/", folder: "Visual & Creative")
            ]
        ),
        ProfilePreset(
            id: "ai",
            name: "AI & Research",
            tagline: "Frontier labs, papers & applied LLMs",
            description: "Direct updates from AI research labs paired with practical notes on building with models.",
            icon: "sparkles",
            accentStyleName: "ocean",
            feeds: [
                ProfilePresetFeed(title: "OpenAI News", url: "https://openai.com/news/rss.xml", folder: "AI Labs"),
                ProfilePresetFeed(title: "Google DeepMind Blog", url: "https://deepmind.google/blog/rss.xml", folder: "AI Labs"),
                ProfilePresetFeed(title: "Hugging Face Blog", url: "https://huggingface.co/blog/feed.xml", folder: "AI Labs"),
                ProfilePresetFeed(title: "Simon Willison's Weblog", url: "https://simonwillison.net/atom/everything/", folder: "Applied AI"),
                ProfilePresetFeed(title: "Lil'Log", url: "https://lilianweng.github.io/index.xml", folder: "Applied AI"),
                ProfilePresetFeed(title: "MIT Technology Review (AI)", url: "https://www.technologyreview.com/topic/artificial-intelligence/feed", folder: "Applied AI")
            ]
        ),
        ProfilePreset(
            id: "global",
            name: "Global & Bilingual",
            tagline: "World news & foreign-language reading",
            description: "International journalism and multilingual feeds ideal for inline translation extensions.",
            icon: "globe",
            accentStyleName: "coral",
            feeds: [
                ProfilePresetFeed(title: "BBC World", url: "https://feeds.bbci.co.uk/news/world/rss.xml", folder: "World News"),
                ProfilePresetFeed(title: "DW News", url: "https://rss.dw.com/rdf/rss-en-all", folder: "World News"),
                ProfilePresetFeed(title: "Zenn (日本語)", url: "https://zenn.dev/feed", folder: "Foreign Language"),
                ProfilePresetFeed(title: "Le Monde (Français)", url: "https://www.lemonde.fr/rss/une.xml", folder: "Foreign Language"),
                ProfilePresetFeed(title: "Ars Technica", url: "https://feeds.arstechnica.com/arstechnica/index", folder: "Foreign Language")
            ]
        )
    ]
}
