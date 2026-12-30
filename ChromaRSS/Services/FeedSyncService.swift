import Foundation
import SwiftData
import Observation
import os
import ChromaRSSCore

struct StarterFeedPreset: Identifiable, Sendable {
    let title: String
    let url: String
    let folder: String
    var id: String { url }

    static let all: [StarterFeedPreset] = [
        .init(title: "Hacker News", url: "https://hnrss.org/frontpage", folder: "Tech"),
        .init(title: "Simon Willison's Weblog", url: "https://simonwillison.net/atom/everything/", folder: "Tech"),
        .init(title: "Ars Technica", url: "https://feeds.arstechnica.com/arstechnica/index", folder: "Tech"),
        .init(title: "Daring Fireball", url: "https://daringfireball.net/feeds/main", folder: "Tech"),
        .init(title: "Zenn (日本語)", url: "https://zenn.dev/feed", folder: "Foreign Language"),
        .init(title: "DW News", url: "https://rss.dw.com/rdf/rss-en-all", folder: "Foreign Language"),
        .init(title: "Le Monde (Français)", url: "https://www.lemonde.fr/rss/une.xml", folder: "Foreign Language")
    ]
}

struct RSSHubRoutePreset: Identifiable, Sendable {
    let title: String
    let subtitle: String
    let route: String
    let folder: String
    var id: String { route }

    static let all: [RSSHubRoutePreset] = [
        .init(title: "GitHub Trending (Swift)", subtitle: "Daily Swift repositories", route: "rsshub://github/trending/daily/swift", folder: "Tech"),
        .init(title: "Hacker News Best", subtitle: "Top voted stories", route: "rsshub://hackernews/best", folder: "Tech"),
        .init(title: "少数派 Matrix", subtitle: "精选社区文章", route: "rsshub://sspai/matrix", folder: "Tech"),
        .init(title: "36Kr 快讯", subtitle: "科技创投实时快讯", route: "rsshub://36kr/newsflashes", folder: "News"),
        .init(title: "V2EX 热门主题", subtitle: "今日热门技术讨论", route: "rsshub://v2ex/topics/hot", folder: "Tech")
    ]
}

@MainActor
@Observable
final class FeedSyncService {
    private static let logger = Logger(subsystem: "com.kitawu.ChromaRSS", category: "FeedSync")

    var isRefreshing = false
    var lastError: String?

    // MARK: Subscribe

    @discardableResult
    func subscribe(urlInput: String, folderName: String?, preferExtensionBrowser: Bool, in context: ModelContext) async throws -> Feed {
        let instanceURL = AppSettings.currentRSSHubInstanceURL()
        let (url, parsed) = try await FeedDiscovery.resolveFeed(from: urlInput, rssHubInstanceURL: instanceURL)
        let key = url.absoluteString
        let feed: Feed
        if let existing = try fetchFeed(url: key, in: context) {
            feed = existing
            if let newFolder = folderName?.nilIfEmpty {
                existing.folderName = newFolder
            }
        } else {
            feed = Feed(feedURL: key, title: parsed.title, siteURL: parsed.siteURL, feedDescription: parsed.description,
                        iconURL: parsed.iconURL, folderName: folderName?.nilIfEmpty, preferExtensionBrowser: preferExtensionBrowser)
            context.insert(feed)
        }
        apply(parsed, to: feed, in: context)
        try context.save()
        lastError = nil
        return feed
    }

    func addStarterFeeds(preferExtensionBrowser: Bool, in context: ModelContext) async {
        isRefreshing = true
        defer { isRefreshing = false }
        for preset in StarterFeedPreset.all {
            if (try? fetchFeed(url: preset.url, in: context)) ?? nil != nil { continue }
            // Insert immediately so the list isn't empty, then fill from the network.
            let feed = Feed(feedURL: preset.url, title: preset.title, folderName: preset.folder, preferExtensionBrowser: preferExtensionBrowser)
            context.insert(feed)
        }
        try? context.save()
        let feeds = (try? context.fetch(FetchDescriptor<Feed>())) ?? []
        await refreshAll(feeds: feeds, in: context)
    }

    // MARK: Refresh

    nonisolated static func fetch(_ urlString: String) async throws -> ParsedFeed {
        let instanceURL = AppSettings.currentRSSHubInstanceURL()
        let resolvedURL = RSSHubResolver.resolveFetchURL(for: urlString, instanceBaseURL: instanceURL)
        var extraHeaders: [String: String] = [:]
        if let resolvedURL,
           let cookieHeader = await SiteAuthSessionManager.shared.cookieHeader(for: resolvedURL) {
            extraHeaders["Cookie"] = cookieHeader
        }
        return try await FeedDiscovery.fetchFeed(
            feedURLString: urlString,
            rssHubInstanceURL: instanceURL,
            extraHeaders: extraHeaders
        )
    }

    func refresh(feed: Feed, in context: ModelContext) async throws {
        let parsed = try await Self.fetch(feed.feedURL)
        apply(parsed, to: feed, in: context)
        try context.save()
    }

    func refreshAll(feeds: [Feed], in context: ModelContext) async {
        guard !feeds.isEmpty else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let feedByURL = Dictionary(uniqueKeysWithValues: feeds.map { ($0.feedURL, $0) })
        let urls = feeds.map(\.feedURL)

        let results: [(String, Result<ParsedFeed, Error>)] = await withTaskGroup(of: (String, Result<ParsedFeed, Error>).self) { group in
            for u in urls {
                group.addTask {
                    do {
                        return (u, .success(try await Self.fetch(u)))
                    } catch {
                        return (u, .failure(error))
                    }
                }
            }
            var collected: [(String, Result<ParsedFeed, Error>)] = []
            collected.reserveCapacity(urls.count)
            for await item in group {
                collected.append(item)
            }
            return collected
        }

        var failedFeeds: [(title: String, reason: String)] = []
        var dirty = false
        for (url, result) in results {
            let feed = feedByURL[url]
            let feedLabel = feed?.title.nilIfEmpty ?? URL(string: url)?.host ?? url
            switch result {
            case .success(let parsed):
                if let feed {
                    apply(parsed, to: feed, in: context)
                    dirty = true
                }
            case .failure(let error):
                let reason = error.localizedDescription
                Self.logger.error("Refresh failed for \(feedLabel, privacy: .public) (\(url, privacy: .public)): \(reason, privacy: .public)")
                failedFeeds.append((title: feedLabel, reason: reason))
            }
        }
        if dirty {
            try? context.save()
        }
        if failedFeeds.isEmpty {
            lastError = nil
        } else if failedFeeds.count == 1, let first = failedFeeds.first {
            lastError = "Failed to refresh \(first.title): \(first.reason)"
        } else {
            let names = failedFeeds.prefix(2).map(\.title).joined(separator: ", ")
            let suffix = failedFeeds.count > 2 ? ", …" : ""
            lastError = "\(failedFeeds.count) feeds failed to refresh: \(names)\(suffix)"
        }
    }

    func bootstrapFeedsIfNeeded(settings: AppSettings, allowStarterSeed: Bool = true, in context: ModelContext) async {
        if allowStarterSeed {
            let deadURL = "http://www.aaronsw.com/2002/feeds/pgessays.rss"
            if let deadFeed = try? fetchFeed(url: deadURL, in: context), deadFeed.articles.isEmpty {
                context.delete(deadFeed)
                let replacementURL = "https://daringfireball.net/feeds/main"
                if (try? fetchFeed(url: replacementURL, in: context)) ?? nil == nil {
                    context.insert(Feed(
                        feedURL: replacementURL,
                        title: "Daring Fireball",
                        folderName: "Tech",
                        preferExtensionBrowser: settings.defaultOpenInExtensionBrowser
                    ))
                }
                try? context.save()
            }
        }

        let feeds = (try? context.fetch(FetchDescriptor<Feed>())) ?? []
        if allowStarterSeed && feeds.isEmpty && !settings.hasSeededStarterFeeds {
            settings.hasSeededStarterFeeds = true
            await addStarterFeeds(preferExtensionBrowser: settings.defaultOpenInExtensionBrowser, in: context)
        } else if !feeds.isEmpty {
            await refreshAll(feeds: feeds, in: context)
        }
    }

    private func apply(_ parsed: ParsedFeed, to feed: Feed, in context: ModelContext) {
        if feed.title.isEmpty || feed.articles.isEmpty { feed.title = parsed.title.isEmpty ? feed.title : parsed.title }
        feed.siteURL = parsed.siteURL ?? feed.siteURL
        feed.feedDescription = parsed.description ?? feed.feedDescription
        feed.iconURL = parsed.iconURL ?? feed.iconURL
        feed.lastUpdated = Date()
        let existing = Set(feed.articles.map(\.uniqueKey))
        for a in parsed.articles.prefix(150) {
            let key = "\(feed.feedURL)|\(a.guid)"
            if existing.contains(key) { continue }
            let article = Article(feedURL: feed.feedURL, guid: a.guid, title: a.title, link: a.link, author: a.author,
                                  summary: a.summary, contentHTML: a.contentHTML, imageURL: a.imageURL, publishedAt: a.publishedAt)
            article.feed = feed
            context.insert(article)
        }
    }

    private func fetchFeed(url: String, in context: ModelContext) throws -> Feed? {
        var d = FetchDescriptor<Feed>(predicate: #Predicate { $0.feedURL == url })
        d.fetchLimit = 1
        return try context.fetch(d).first
    }

    // MARK: OPML

    func importOPML(data: Data, preferExtensionBrowser: Bool, in context: ModelContext) async throws -> Int {
        let items = try OPMLCodec.parse(data: data)
        var added = 0
        for item in items {
            if try fetchFeed(url: item.feedURL, in: context) != nil { continue }
            context.insert(Feed(feedURL: item.feedURL, title: item.title, siteURL: item.siteURL,
                                folderName: item.folder, preferExtensionBrowser: preferExtensionBrowser))
            added += 1
        }
        try context.save()
        let feeds = try context.fetch(FetchDescriptor<Feed>())
        await refreshAll(feeds: feeds, in: context)
        return added
    }

    func exportOPML(feeds: [Feed]) -> String {
        OPMLCodec.export(items: feeds.map {
            OPMLOutlineItem(title: $0.title, feedURL: $0.feedURL, siteURL: $0.siteURL, folder: $0.folderName)
        })
    }
}

extension String {
    var nilIfEmpty: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
