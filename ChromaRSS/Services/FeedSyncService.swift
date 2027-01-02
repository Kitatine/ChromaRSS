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
    private(set) var feedErrors: [String: String] = [:]
    @ObservationIgnored private var activeRefreshCount = 0
    @ObservationIgnored private var refreshGeneration = 0
    @ObservationIgnored private var errorAutoDismissTask: Task<Void, Never>?

    func errorMessage(for feed: Feed) -> String? {
        feedErrors["\(feed.profileID)|\(feed.feedURL)"]
    }

    private func setTransientError(_ message: String?, autoDismissAfter seconds: Double? = nil) {
        errorAutoDismissTask?.cancel()
        errorAutoDismissTask = nil
        lastError = message
        guard let message, let seconds else { return }
        errorAutoDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.lastError == message else { return }
            self.lastError = nil
        }
    }

    nonisolated static func isCancellationError(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    func cancelActiveRefreshes() {
        refreshGeneration &+= 1
        activeRefreshCount = 0
        isRefreshing = false
        errorAutoDismissTask?.cancel()
        errorAutoDismissTask = nil
    }

    private func beginRefresh() -> Int {
        activeRefreshCount += 1
        isRefreshing = true
        return refreshGeneration
    }

    private func endRefresh(for generation: Int) {
        guard generation == refreshGeneration else { return }
        activeRefreshCount = max(0, activeRefreshCount - 1)
        isRefreshing = activeRefreshCount > 0
    }

    // MARK: Subscribe

    @discardableResult
    func subscribe(
        urlInput: String,
        folderName: String?,
        preferExtensionBrowser: Bool,
        profileID: String = FeedProfile.defaultID,
        in context: ModelContext
    ) async throws -> Feed {
        let instanceURL = AppSettings.currentRSSHubInstanceURL()
        let (url, parsed) = try await FeedDiscovery.resolveFeed(from: urlInput, rssHubInstanceURL: instanceURL)
        let key = url.absoluteString
        let feed: Feed
        if let existing = try fetchFeed(url: key, profileID: profileID, in: context) {
            feed = existing
            if let newFolder = folderName?.nilIfEmpty {
                existing.folderName = newFolder
            }
        } else {
            feed = Feed(
                feedURL: key,
                title: parsed.title,
                siteURL: parsed.siteURL,
                feedDescription: parsed.description,
                iconURL: parsed.iconURL,
                folderName: folderName?.nilIfEmpty,
                preferExtensionBrowser: preferExtensionBrowser,
                profileID: profileID
            )
            context.insert(feed)
        }
        _ = apply(parsed, to: feed, in: context)
        try context.save()
        lastError = nil
        return feed
    }

    func seedPresetFeeds(
        _ presetFeeds: [ProfilePresetFeed],
        preferExtensionBrowser: Bool,
        profileID: String = FeedProfile.defaultID,
        in context: ModelContext
    ) {
        for preset in presetFeeds {
            if (try? fetchFeed(url: preset.url, profileID: profileID, in: context)) ?? nil != nil { continue }
            let feed = Feed(
                feedURL: preset.url,
                title: preset.title,
                folderName: preset.folder,
                preferExtensionBrowser: preferExtensionBrowser,
                profileID: profileID
            )
            context.insert(feed)
        }
        try? context.save()
    }

    func addStarterFeeds(
        preferExtensionBrowser: Bool,
        profileID: String = FeedProfile.defaultID,
        in context: ModelContext
    ) async {
        let gen = beginRefresh()
        defer { endRefresh(for: gen) }
        for preset in StarterFeedPreset.all {
            if (try? fetchFeed(url: preset.url, profileID: profileID, in: context)) ?? nil != nil { continue }
            // Insert immediately so the list isn't empty, then fill from the network.
            let feed = Feed(
                feedURL: preset.url,
                title: preset.title,
                folderName: preset.folder,
                preferExtensionBrowser: preferExtensionBrowser,
                profileID: profileID
            )
            context.insert(feed)
        }
        try? context.save()
        let pid = profileID
        let feeds = (try? context.fetch(FetchDescriptor<Feed>(predicate: #Predicate { $0.profileID == pid }))) ?? []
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
        let errorKey = "\(feed.profileID)|\(feed.feedURL)"
        do {
            let parsed = try await Self.fetch(feed.feedURL)
            _ = apply(parsed, to: feed, in: context)
            try context.save()
            feedErrors.removeValue(forKey: errorKey)
        } catch {
            if !Self.isCancellationError(error) {
                feedErrors[errorKey] = error.localizedDescription
            }
            throw error
        }
    }

    private actor FeedFetchQueue {
        private let urls: [String]
        private var nextIndex = 0

        init(urls: [String]) {
            self.urls = urls
        }

        func next() -> String? {
            guard nextIndex < urls.count else { return nil }
            let url = urls[nextIndex]
            nextIndex += 1
            return url
        }
    }

    private struct FeedFetchOutcome: Sendable {
        let url: String
        let parsed: ParsedFeed?
        let errorDescription: String?
        let isCancelled: Bool
    }

    nonisolated private static func fetchOutcome(for url: String) async -> FeedFetchOutcome {
        do {
            let parsed = try await Self.fetch(url)
            return FeedFetchOutcome(url: url, parsed: parsed, errorDescription: nil, isCancelled: false)
        } catch {
            let cancelled = Self.isCancellationError(error)
            return FeedFetchOutcome(
                url: url,
                parsed: nil,
                errorDescription: cancelled ? nil : error.localizedDescription,
                isCancelled: cancelled
            )
        }
    }

    func refreshAll(feeds: [Feed], isUserInitiated: Bool = false, in context: ModelContext) async {
        guard !feeds.isEmpty else { return }
        let startGeneration = beginRefresh()
        defer { endRefresh(for: startGeneration) }
        let feedByURL = Dictionary(uniqueKeysWithValues: feeds.map { ($0.feedURL, $0) })
        let urls = feeds.map(\.feedURL)
        let maxConcurrency = 8

        // Sliding-window worker pool (avoids `withTaskGroup` nested existential `Error`
        // tuples that crashed on Xcode 27.3 Release + iOS 26.5, and avoids batch tail blocking).
        let queue = FeedFetchQueue(urls: urls)
        let workerCount = min(maxConcurrency, urls.count)
        let workers: [Task<[FeedFetchOutcome], Never>] = (0..<workerCount).map { _ in
            Task<[FeedFetchOutcome], Never> {
                var local: [FeedFetchOutcome] = []
                while !Task.isCancelled, let url = await queue.next() {
                    local.append(await Self.fetchOutcome(for: url))
                }
                return local
            }
        }
        var outcomes: [FeedFetchOutcome] = []
        outcomes.reserveCapacity(urls.count)
        for worker in workers {
            outcomes.append(contentsOf: await worker.value)
        }

        // Skip writing results if the user switched or deleted a profile mid-refresh.
        guard startGeneration == refreshGeneration, !Task.isCancelled else { return }

        let targetProfileID = feeds.first?.profileID ?? FeedProfile.defaultID
        var failedFeeds: [(title: String, reason: String)] = []
        var succeededCount = 0
        var totalArticleChanges = 0
        var dirty = false
        var listedKeysByFeedURL: [String: Set<String>] = [:]
        for outcome in outcomes {
            let url = outcome.url
            let feed = feedByURL[url]
            let feedLabel = feed?.title.nilIfEmpty ?? URL(string: url)?.host ?? url
            let errorKey = "\(targetProfileID)|\(url)"
            if let parsed = outcome.parsed {
                succeededCount += 1
                feedErrors.removeValue(forKey: errorKey)
                if let feed {
                    let prevUpdated = feed.lastUpdated
                    listedKeysByFeedURL[url] = Set(parsed.articles.map {
                        Article.makeUniqueKey(profileID: feed.profileID, feedURL: url, guid: $0.guid)
                    })
                    let changed = apply(parsed, to: feed, in: context)
                    totalArticleChanges += changed
                    if changed > 0 || feed.lastUpdated != prevUpdated {
                        dirty = true
                    }
                }
            } else if outcome.isCancelled {
                continue
            } else {
                let reason = outcome.errorDescription ?? "Unknown error"
                feedErrors[errorKey] = reason
                Self.logger.error("Refresh failed for \(feedLabel, privacy: .public) (\(url, privacy: .public)): \(reason, privacy: .public)")
                failedFeeds.append((title: feedLabel, reason: reason))
            }
        }
        if dirty {
            try? context.save()
            await Task.yield()
        }
        if totalArticleChanges > 0 {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, self.refreshGeneration == startGeneration else { return }
                let prunedCount = self.pruneOldArticles(
                    listedKeysByFeedURL: listedKeysByFeedURL,
                    profileID: targetProfileID,
                    in: context
                )
                if prunedCount > 0 {
                    try? context.save()
                }
            }
        }
        if failedFeeds.isEmpty {
            setTransientError(nil)
        } else if succeededCount == 0 {
            if failedFeeds.count == 1, let first = failedFeeds.first {
                setTransientError("Failed to refresh \(first.title): \(first.reason)")
            } else {
                setTransientError("Unable to refresh feeds. Check your internet connection.")
            }
        } else if isUserInitiated {
            if failedFeeds.count == 1, let first = failedFeeds.first {
                setTransientError("Couldn't refresh \(first.title): \(first.reason)", autoDismissAfter: 5)
            } else {
                let names = failedFeeds.prefix(2).map(\.title).joined(separator: ", ")
                let suffix = failedFeeds.count > 2 ? ", …" : ""
                setTransientError("\(failedFeeds.count) feeds couldn't refresh: \(names)\(suffix)", autoDismissAfter: 5)
            }
        } else {
            // Partial failures during background/startup auto-refresh stay recorded per-feed without pinning a banner.
            setTransientError(nil)
        }
    }

    /// Prunes only feeds present in `listedKeysByFeedURL`. A feed that failed to refresh has an unknown listing.
    @discardableResult
    func pruneOldArticles(
        listedKeysByFeedURL: [String: Set<String>],
        profileID: String = FeedProfile.defaultID,
        in context: ModelContext
    ) -> Int {
        let pid = profileID
        guard let allArticles = try? context.fetch(FetchDescriptor<Article>(predicate: #Predicate { $0.profileID == pid })),
              !allArticles.isEmpty else {
            return 0
        }
        let allBookmarks = (try? context.fetch(FetchDescriptor<BookmarkItem>(predicate: #Predicate { $0.profileID == pid }))) ?? []
        let bookmarkedKeys = Set(
            allBookmarks
                .map { $0.canonicalURL.isEmpty ? BookmarkMergeLogic.canonicalURLKey(for: $0.url) : $0.canonicalURL }
                .filter { !$0.isEmpty }
        )

        let candidates = allArticles.compactMap { article -> ArticleRetentionCandidate? in
            guard let listedKeys = listedKeysByFeedURL[article.feedURL] else { return nil }
            let key = BookmarkMergeLogic.canonicalURLKey(for: article.link)
            return ArticleRetentionCandidate(
                id: article.uniqueKey,
                feedURL: article.feedURL,
                sortDate: article.sortDate,
                isRead: article.isRead,
                isStarred: article.isStarred,
                isBookmarked: !key.isEmpty && bookmarkedKeys.contains(key),
                isStillListed: listedKeys.contains(article.uniqueKey)
            )
        }
        let doomedIDs = ArticleRetentionPolicy.idsToPrune(from: candidates)
        guard !doomedIDs.isEmpty else { return 0 }

        var deleted = 0
        for article in allArticles where doomedIDs.contains(article.uniqueKey) {
            context.delete(article)
            deleted += 1
        }
        return deleted
    }

    func bootstrapFeedsIfNeeded(
        settings: AppSettings,
        profileID: String = FeedProfile.defaultID,
        allowStarterSeed: Bool = true,
        in context: ModelContext
    ) async {
        let pid = profileID
        let legacyMigrations: [(deadURL: String, title: String, replacementURL: String, fallbackFolder: String)] = [
            ("http://www.aaronsw.com/2002/feeds/pgessays.rss", "Daring Fireball", "https://daringfireball.net/feeds/main", "Tech"),
            ("https://finance.yahoo.com/news/rssindex", "WSJ Markets", "https://feeds.content.dowjones.io/public/rss/RSSMarketsMain", "Markets & Macro"),
            ("https://www.itsnicethat.com/rss", "Design Milk", "https://design-milk.com/feed/", "Visual & Creative")
        ]
        var migratedAny = false
        for migration in legacyMigrations {
            if let deadFeed = try? fetchFeed(url: migration.deadURL, profileID: pid, in: context),
               deadFeed.articles.isEmpty {
                let preservedFolder = deadFeed.folderName ?? migration.fallbackFolder
                context.delete(deadFeed)
                feedErrors.removeValue(forKey: "\(pid)|\(migration.deadURL)")
                if (try? fetchFeed(url: migration.replacementURL, profileID: pid, in: context)) ?? nil == nil {
                    context.insert(Feed(
                        feedURL: migration.replacementURL,
                        title: migration.title,
                        folderName: preservedFolder,
                        preferExtensionBrowser: settings.defaultOpenInExtensionBrowser,
                        profileID: pid
                    ))
                }
                migratedAny = true
            }
        }
        if migratedAny {
            try? context.save()
        }

        let feeds = (try? context.fetch(FetchDescriptor<Feed>(predicate: #Predicate { $0.profileID == pid }))) ?? []
        if allowStarterSeed && settings.hasCompletedOnboarding && feeds.isEmpty && !settings.hasSeededStarterFeeds {
            settings.hasSeededStarterFeeds = true
            await addStarterFeeds(preferExtensionBrowser: settings.defaultOpenInExtensionBrowser, profileID: pid, in: context)
        } else if !feeds.isEmpty {
            await refreshAll(feeds: feeds, in: context)
        }
    }

    @discardableResult
    private func apply(_ parsed: ParsedFeed, to feed: Feed, in context: ModelContext) -> Int {
        if feed.title.isEmpty || feed.title == feed.feedURL { feed.title = parsed.title.isEmpty ? feed.title : parsed.title }
        if let incomingSite = parsed.siteURL, incomingSite != feed.siteURL { feed.siteURL = incomingSite }
        if let incomingDesc = parsed.description, incomingDesc != feed.feedDescription { feed.feedDescription = incomingDesc }
        if let incomingIcon = parsed.iconURL, incomingIcon != feed.iconURL { feed.iconURL = incomingIcon }
        let existingByKey = Dictionary(feed.articles.map { ($0.uniqueKey, $0) }, uniquingKeysWith: { first, _ in first })
        let pid = feed.profileID
        var insertedOrUpdatedCount = 0
        for a in parsed.articles.prefix(150) {
            let key = Article.makeUniqueKey(profileID: pid, feedURL: feed.feedURL, guid: a.guid)
            if let existing = existingByKey[key] {
                if existing.commentsURL == nil, let incomingComments = a.commentsURL, !incomingComments.isEmpty {
                    existing.commentsURL = incomingComments
                    insertedOrUpdatedCount += 1
                }
                continue
            }
            let article = Article(
                feedURL: feed.feedURL,
                guid: a.guid,
                title: a.title,
                link: a.link,
                author: a.author,
                summary: a.summary,
                contentHTML: a.contentHTML,
                imageURL: a.imageURL,
                publishedAt: a.publishedAt,
                commentsURL: a.commentsURL,
                profileID: pid
            )
            article.feed = feed
            context.insert(article)
            insertedOrUpdatedCount += 1
        }
        let now = Date()
        if insertedOrUpdatedCount > 0 || feed.lastUpdated == nil || now.timeIntervalSince(feed.lastUpdated!) > 60 {
            feed.lastUpdated = now
        }
        return insertedOrUpdatedCount
    }

    private func fetchFeed(url: String, profileID: String = FeedProfile.defaultID, in context: ModelContext) throws -> Feed? {
        let pid = profileID
        var d = FetchDescriptor<Feed>(predicate: #Predicate { $0.profileID == pid && $0.feedURL == url })
        d.fetchLimit = 1
        return try context.fetch(d).first
    }

    // MARK: OPML

    func importOPML(
        data: Data,
        preferExtensionBrowser: Bool,
        profileID: String = FeedProfile.defaultID,
        in context: ModelContext
    ) async throws -> Int {
        let pid = profileID
        let items = try OPMLCodec.parse(data: data)
        var added = 0
        for item in items {
            if try fetchFeed(url: item.feedURL, profileID: pid, in: context) != nil { continue }
            context.insert(Feed(
                feedURL: item.feedURL,
                title: item.title,
                siteURL: item.siteURL,
                folderName: item.folder,
                preferExtensionBrowser: preferExtensionBrowser,
                profileID: pid
            ))
            added += 1
        }
        try context.save()
        let feeds = try context.fetch(FetchDescriptor<Feed>(predicate: #Predicate { $0.profileID == pid }))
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
