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

/// Memory + disk backed image cache that downsamples decoded images off the main thread.
@MainActor
final class ChromaImageCache {
    static let shared = ChromaImageCache()

    private let memoryCache: NSCache<NSString, ChromaPlatformImage> = {
        let c = NSCache<NSString, ChromaPlatformImage>()
        c.countLimit = 300
        c.totalCostLimit = 48 * 1024 * 1024
        return c
    }()

    private var inFlight: [String: Task<CGImage?, Never>] = [:]

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(
            memoryCapacity: 20 * 1024 * 1024,
            diskCapacity: 100 * 1024 * 1024
        )
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.timeoutIntervalForRequest = 12
        return URLSession(configuration: config)
    }()

    func cachedImage(for url: URL, maxPixelSize: Int) -> Image? {
        let key = cacheKey(url: url, maxPixelSize: maxPixelSize)
        guard let image = memoryCache.object(forKey: key as NSString) else { return nil }
        return Self.swiftUIImage(from: image)
    }

    func loadImage(for url: URL, maxPixelSize: Int) async -> Image? {
        let key = cacheKey(url: url, maxPixelSize: maxPixelSize)
        if let cached = memoryCache.object(forKey: key as NSString) {
            return Self.swiftUIImage(from: cached)
        }

        if let existingTask = inFlight[key] {
            guard let cgImage = await existingTask.value else { return nil }
            let platformImg = Self.platformImage(from: cgImage)
            return Self.swiftUIImage(from: platformImg)
        }

        let session = self.session
        let task = Task<CGImage?, Never> {
            var request = URLRequest(url: url)
            request.cachePolicy = .returnCacheDataElseLoad
            guard let (data, response) = try? await session.data(for: request) else { return nil }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            return await Task.detached(priority: .utility) {
                Self.decodeThumbnail(data: data, maxPixelSize: maxPixelSize)
            }.value
        }

        inFlight[key] = task
        let cgImage = await task.value
        inFlight.removeValue(forKey: key)

        if let cgImage {
            let platformImg = Self.platformImage(from: cgImage)
            let cost = maxPixelSize * maxPixelSize * 4
            memoryCache.setObject(platformImg, forKey: key as NSString, cost: cost)
            return Self.swiftUIImage(from: platformImg)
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
    var maxPixelSize: Int = 256
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var loadedImage: Image?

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
            if ChromaImageCache.shared.cachedImage(for: url, maxPixelSize: maxPixelSize) != nil {
                return
            }
            loadedImage = await ChromaImageCache.shared.loadImage(for: url, maxPixelSize: maxPixelSize)
        }
    }
}
