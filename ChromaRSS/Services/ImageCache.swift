import Foundation
import ImageIO
import SwiftUI
import ChromaRSSCore

#if canImport(UIKit)
import UIKit
typealias ChromaPlatformImage = UIImage
#elseif canImport(AppKit)
import AppKit
typealias ChromaPlatformImage = NSImage
#endif

/// Caches HTML-stripped article excerpts so scrolling cards never re-run regex parsing on the main thread.
@MainActor
final class ArticleExcerptCache {
    static let shared = ArticleExcerptCache()

    private let cache: NSCache<NSString, NSString> = {
        let c = NSCache<NSString, NSString>()
        c.countLimit = 800
        return c
    }()

    func excerpt(for article: Article, maxLength: Int) -> String? {
        guard let raw = article.summary ?? article.contentHTML, !raw.isEmpty else { return nil }
        let key = "\(article.uniqueKey)|\(maxLength)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached.length == 0 ? nil : (cached as String)
        }
        let plain = HTMLTextExtractor.plainText(from: raw, maxLength: maxLength)
        cache.setObject(plain as NSString, forKey: key)
        return plain.isEmpty ? nil : plain
    }
}

/// Static relative-time string formatter that avoids live per-second SwiftUI timer invalidations on every card.
enum CompactDateFormatter {
    private static let shortDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "MMM d"
        return df
    }()

    static func relativeString(from date: Date, now: Date = Date()) -> String {
        let delta = max(0, now.timeIntervalSince(date))
        if delta < 60 { return "Now" }
        let minutes = Int(delta / 60)
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h" }
        let days = hours / 24
        if days < 7 { return "\(days)d" }
        return shortDateFormatter.string(from: date)
    }
}

/// Caches normalized canonical URL keys so scrolling lists never re-parse `URLComponents`.
@MainActor
final class CanonicalURLCache {
    static let shared = CanonicalURLCache()

    private let cache: NSCache<NSString, NSString> = {
        let c = NSCache<NSString, NSString>()
        c.countLimit = 2000
        return c
    }()

    func key(for rawURL: String) -> String {
        guard !rawURL.isEmpty else { return "" }
        let nsKey = rawURL as NSString
        if let cached = cache.object(forKey: nsKey) {
            return cached as String
        }
        let normalized = BookmarkMergeLogic.canonicalURLKey(for: rawURL)
        cache.setObject(normalized as NSString, forKey: nsKey)
        return normalized
    }
}

private actor ImageDecodeLimiter {
    private let maxConcurrent: Int
    private var activeCount = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(maxConcurrent: Int) {
        self.maxConcurrent = max(1, maxConcurrent)
    }

    func acquire() async {
        if activeCount < maxConcurrent {
            activeCount += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            activeCount = max(0, activeCount - 1)
        }
    }
}

/// Memory + disk backed image cache that downsamples decoded images off the main thread.
@MainActor
final class ChromaImageCache {
    static let shared = ChromaImageCache()

    private static let failureTTLSeconds: TimeInterval = 300
    private static let maxFailureEntries = 500

    private let memoryCache: NSCache<NSString, ChromaPlatformImage> = {
        let c = NSCache<NSString, ChromaPlatformImage>()
        c.countLimit = 600
        c.totalCostLimit = 48 * 1024 * 1024
        return c
    }()

    private var failedURLs: [String: Date] = [:]
    private var inFlight: [String: Task<CGImage?, Never>] = [:]
    private let decodeLimiter = ImageDecodeLimiter(maxConcurrent: 6)

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(
            memoryCapacity: 20 * 1024 * 1024,
            diskCapacity: 50 * 1024 * 1024
        )
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.timeoutIntervalForRequest = 12
        return URLSession(configuration: config)
    }()

    func clearCache() {
        memoryCache.removeAllObjects()
        failedURLs.removeAll()
        session.configuration.urlCache?.removeAllCachedResponses()
    }

    func cachedImage(for url: URL, maxPixelSize: Int) -> Image? {
        let key = cacheKey(url: url, maxPixelSize: maxPixelSize)
        guard let image = memoryCache.object(forKey: key as NSString) else { return nil }
        return Self.swiftUIImage(from: image)
    }

    func isRecentlyFailed(url: URL, maxPixelSize: Int) -> Bool {
        let key = cacheKey(url: url, maxPixelSize: maxPixelSize)
        guard let failedAt = failedURLs[key] else { return false }
        if Date().timeIntervalSince(failedAt) < Self.failureTTLSeconds {
            return true
        }
        failedURLs.removeValue(forKey: key)
        return false
    }

    func loadImage(for url: URL, maxPixelSize: Int) async -> Image? {
        let key = cacheKey(url: url, maxPixelSize: maxPixelSize)
        if let cached = memoryCache.object(forKey: key as NSString) {
            return Self.swiftUIImage(from: cached)
        }
        if isRecentlyFailed(url: url, maxPixelSize: maxPixelSize) {
            return nil
        }

        if let existingTask = inFlight[key] {
            guard let cgImage = await existingTask.value else { return nil }
            let platformImg = Self.platformImage(from: cgImage)
            return Self.swiftUIImage(from: platformImg)
        }

        let session = self.session
        let limiter = self.decodeLimiter
        let task = Task<CGImage?, Never> {
            await limiter.acquire()
            defer { Task { await limiter.release() } }
            guard !Task.isCancelled else { return nil }
            var request = URLRequest(url: url)
            request.cachePolicy = .returnCacheDataElseLoad
            guard let (data, response) = try? await session.data(for: request) else { return nil }
            guard !Task.isCancelled else { return nil }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            return await Task.detached(priority: .utility) {
                guard !Task.isCancelled else { return nil }
                return Self.decodeThumbnail(data: data, maxPixelSize: maxPixelSize)
            }.value
        }

        inFlight[key] = task
        let cgImage = await task.value
        inFlight.removeValue(forKey: key)

        if let cgImage {
            failedURLs.removeValue(forKey: key)
            let platformImg = Self.platformImage(from: cgImage)
            let cost = maxPixelSize * maxPixelSize * 4
            memoryCache.setObject(platformImg, forKey: key as NSString, cost: cost)
            return Self.swiftUIImage(from: platformImg)
        }
        if !Task.isCancelled {
            if failedURLs.count >= Self.maxFailureEntries {
                failedURLs.removeAll(keepingCapacity: true)
            }
            failedURLs[key] = Date()
        }
        return nil
    }

    private func cacheKey(url: URL, maxPixelSize: Int) -> String {
        "\(url.absoluteString)#\(maxPixelSize)"
    }

    private static func platformImage(from cgImage: CGImage) -> ChromaPlatformImage {
        #if canImport(UIKit)
        UIImage(cgImage: cgImage)
        #elseif canImport(AppKit)
        NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        #endif
    }

    private static func swiftUIImage(from platformImage: ChromaPlatformImage) -> Image {
        #if canImport(UIKit)
        Image(uiImage: platformImage)
        #elseif canImport(AppKit)
        Image(nsImage: platformImage)
        #endif
    }

    nonisolated private static func decodeThumbnail(data: Data, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(32, maxPixelSize)
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// Fast synchronous-hit cached image view eliminating scroll flicker and duplicate network requests.
struct CachedAsyncImage<Placeholder: View>: View {
    let url: URL
    var maxPixelSize: Int
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var loadedImage: Image?

    init(url: URL, maxPixelSize: Int = 256, @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.url = url
        self.maxPixelSize = maxPixelSize
        self.placeholder = placeholder
        _loadedImage = State(initialValue: ChromaImageCache.shared.cachedImage(for: url, maxPixelSize: maxPixelSize))
    }

    var body: some View {
        let resolved = loadedImage ?? ChromaImageCache.shared.cachedImage(for: url, maxPixelSize: maxPixelSize)
        Group {
            if let resolved {
                resolved
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            if let cached = ChromaImageCache.shared.cachedImage(for: url, maxPixelSize: maxPixelSize) {
                if loadedImage == nil {
                    loadedImage = cached
                }
                return
            }
            if ChromaImageCache.shared.isRecentlyFailed(url: url, maxPixelSize: maxPixelSize) {
                return
            }
            let image = await ChromaImageCache.shared.loadImage(for: url, maxPixelSize: maxPixelSize)
            if !Task.isCancelled, let image {
                loadedImage = image
            }
        }
    }
}
