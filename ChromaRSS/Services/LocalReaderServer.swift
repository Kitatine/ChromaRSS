import Foundation
import Network
import os
#if os(iOS)
import UIKit
#endif
import ChromaRSSCore

struct ReaderPageStore: Sendable {
    var pages: [String: Data] = [:]
    var order: [String] = []
}

/// Loopback-only HTTP server serving clean native-styled article HTML so Chrome WebExtensions
/// (such as Immersive Translate) inject and run directly inside the native reader view.
@MainActor
final class LocalReaderServer {
    static let shared = LocalReaderServer()

    private var listener: NWListener?
    private(set) var port: UInt16 = 0
    private var startTask: Task<UInt16, Error>?
    nonisolated private let store = OSAllocatedUnfairLock(initialState: ReaderPageStore())

    private init() {
        #if os(iOS)
        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.listener?.state != .ready {
                    self.restart()
                }
            }
        }
        #endif
    }

    func restart() {
        listener?.cancel()
        listener = nil
        port = 0
        startTask = nil
    }

    func publish(html: String, slug: String) async throws -> URL {
        let port = try await ensureStarted()
        let safeSlug = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "article"
        let htmlData = Data(html.utf8)
        store.withLock { state in
            state.pages[safeSlug] = htmlData
            state.order.removeAll { $0 == safeSlug }
            state.order.append(safeSlug)
            if state.order.count > 20 {
                let oldest = state.order.removeFirst()
                state.pages.removeValue(forKey: oldest)
            }
        }
        guard let rev = UUID().uuidString.split(separator: "-").first.map(String.init),
              let url = URL(string: "http://127.0.0.1:\(port)/reader/\(safeSlug)?v=\(rev)") else {
            throw URLError(.badURL)
        }
        return url
    }

    private func ensureStarted() async throws -> UInt16 {
        if port != 0, let listener, listener.state == .ready {
            return port
        }
        if let startTask {
            return try await startTask.value
        }

        let task = Task<UInt16, Error> { @MainActor [weak self] in
            guard let self else { throw URLError(.cancelled) }
            self.listener?.cancel()
            self.listener = nil
            self.port = 0

            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
            let newListener = try NWListener(using: params)
            let storeRef = self.store

            newListener.newConnectionHandler = { conn in
                Self.handleConnection(conn, store: storeRef)
            }

            let boundPort: UInt16 = try await withCheckedThrowingContinuation { cont in
                let done = OSAllocatedUnfairLock(initialState: false)
                let resumeOnce: @Sendable (Result<UInt16, Error>) -> Void = { result in
                    let shouldResume = done.withLock { flag -> Bool in
                        if flag { return false }
                        flag = true
                        return true
                    }
                    guard shouldResume else { return }
                    switch result {
                    case .success(let value): cont.resume(returning: value)
                    case .failure(let error): cont.resume(throwing: error)
                    }
                }

                newListener.stateUpdateHandler = { [weak self] state in
                    switch state {
                    case .ready:
                        let readyPort = newListener.port?.rawValue ?? 0
                        if readyPort > 0 {
                            resumeOnce(.success(readyPort))
                        } else {
                            resumeOnce(.failure(URLError(.cannotFindHost)))
                        }
                    case .failed(let error):
                        resumeOnce(.failure(error))
                        Task { @MainActor [weak self] in
                            guard let self, self.listener === newListener else { return }
                            self.listener?.cancel()
                            self.listener = nil
                            self.port = 0
                        }
                    case .cancelled:
                        resumeOnce(.failure(URLError(.cancelled)))
                        Task { @MainActor [weak self] in
                            guard let self, self.listener === newListener else { return }
                            self.listener = nil
                            self.port = 0
                        }
                    default:
                        break
                    }
                }

                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 4.0) {
                    let timedOut = done.withLock { flag -> Bool in
                        if flag { return false }
                        flag = true
                        return true
                    }
                    if timedOut {
                        newListener.cancel()
                        cont.resume(throwing: URLError(.timedOut))
                    }
                }

                newListener.start(queue: .global(qos: .userInitiated))
            }

            self.listener = newListener
            self.port = boundPort
            return boundPort
        }

        startTask = task
        do {
            let bound = try await task.value
            startTask = nil
            return bound
        } catch {
            startTask = nil
            throw error
        }
    }

    nonisolated private static func handleConnection(_ conn: NWConnection, store: OSAllocatedUnfairLock<ReaderPageStore>) {
        conn.start(queue: .global(qos: .userInitiated))
        let accumulator = HeaderAccumulator()
        receiveRequestLoop(conn: conn, accumulator: accumulator, store: store)
    }

    nonisolated private static func receiveRequestLoop(
        conn: NWConnection,
        accumulator: HeaderAccumulator,
        store: OSAllocatedUnfairLock<ReaderPageStore>
    ) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, isComplete, error in
            if error != nil {
                conn.cancel()
                return
            }

            if let data, !data.isEmpty {
                switch accumulator.append(data) {
                case .needMore:
                    if !isComplete {
                        receiveRequestLoop(conn: conn, accumulator: accumulator, store: store)
                        return
                    }
                case .ready(let requestString):
                    sendResponse(for: requestString, on: conn, store: store)
                    return
                case .tooLarge:
                    conn.cancel()
                    return
                }
            } else if !isComplete {
                receiveRequestLoop(conn: conn, accumulator: accumulator, store: store)
                return
            }

            if let fallbackReq = accumulator.currentString(),
               !fallbackReq.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sendResponse(for: fallbackReq, on: conn, store: store)
            } else {
                conn.cancel()
            }
        }
    }

    nonisolated private static func sendResponse(
        for req: String,
        on conn: NWConnection,
        store: OSAllocatedUnfairLock<ReaderPageStore>
    ) {
        let firstLine = req.split(separator: "\r\n").first ?? ""
        let rawTarget = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        let cleanPath = rawTarget.split(separator: "?").first.map(String.init) ?? rawTarget

        var bodyData: Data?
        if cleanPath.hasPrefix("/reader/") {
            let slug = String(cleanPath.dropFirst("/reader/".count))
            bodyData = store.withLock { $0.pages[slug] }
        }

        let body = bodyData ?? Data("<!doctype html><html><body><p>Article not found.</p></body></html>".utf8)
        let status = bodyData != nil ? "200 OK" : "404 Not Found"
        let header = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(body)
        conn.send(content: response, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.35) {
                conn.cancel()
            }
        })
    }
}

private final class HeaderAccumulator: @unchecked Sendable {
    enum State {
        case needMore
        case ready(String)
        case tooLarge
    }

    private static let maxBytes = 65_536
    private static let separator = Data("\r\n\r\n".utf8)
    private var buffer = Data()

    func append(_ chunk: Data) -> State {
        buffer.append(chunk)
        if buffer.count > Self.maxBytes {
            return .tooLarge
        }
        if let range = buffer.range(of: Self.separator) {
            let headerData = buffer[..<range.upperBound]
            return .ready(String(data: headerData, encoding: .utf8) ?? "")
        }
        return .needMore
    }

    func currentString() -> String? {
        guard !buffer.isEmpty else { return nil }
        return String(data: buffer, encoding: .utf8)
    }
}

enum NativeReaderHTMLBuilder {
    private static let scriptStyleRegex = try? NSRegularExpression(pattern: "(?is)<(script|style|noscript|iframe|form|svg|object|embed)[^>]*>.*?</\\1>")
    private static let emptySelfClosingRegex = try? NSRegularExpression(pattern: "(?is)<(script|style|iframe|link|meta|input)[^>]*/?>")
    private static let eventAttrRegex = try? NSRegularExpression(pattern: #"(?is)\s+on[a-z]+\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#)
    private static let fixedDimAttrRegex = try? NSRegularExpression(pattern: #"(?is)\s+(width|height|style|class|id)\s*=\s*("[^"]*"|'[^']*')"#)
    private static let firstTagRegex = try? NSRegularExpression(pattern: #"(?is)<(p|div|h[1-6]|ul|ol|blockquote|pre|article|section|figure|table|dl)\b"#)
    private static let inlineTagRegex = try? NSRegularExpression(pattern: #"(?is)<(a|abbr|audio|b|br|cite|code|del|em|i|img|ins|kbd|mark|picture|q|s|small|span|strong|sub|sup|u|video)(\s[^>]*)?/?>"#)
    private static let blankLineRegex = try? NSRegularExpression(pattern: #"\r?\n[ \t]*\r?\n\s*"#)

    @MainActor
    static func buildHTML(
        article: Article,
        bodyHTML: String,
        theme: ReaderTheme,
        headlineDesign: HeadlineDesign,
        accent: AccentStyle,
        fontScale: Double,
        titleOverride: String? = nil,
        authorOverride: String? = nil,
        baseURLOverride: URL? = nil
    ) -> String {
        buildHTML(
            title: titleOverride?.nilIfEmpty ?? article.title,
            sourceTitle: article.feed?.title ?? "Article",
            folderName: article.feed?.folderName?.nilIfEmpty,
            author: authorOverride?.nilIfEmpty ?? article.author?.nilIfEmpty,
            publishedAt: titleOverride == nil ? article.publishedAt : nil,
            summary: article.summary,
            imageURL: titleOverride == nil ? article.imageURL?.nilIfEmpty : nil,
            baseURL: baseURLOverride ?? article.resolvedURL,
            bodyHTML: bodyHTML,
            theme: theme,
            headlineDesign: headlineDesign,
            accent: accent,
            fontScale: fontScale
        )
    }

    @MainActor
    static func buildHTML(
        bookmark: BookmarkItem,
        bodyHTML: String,
        theme: ReaderTheme,
        headlineDesign: HeadlineDesign,
        accent: AccentStyle,
        fontScale: Double,
        titleOverride: String? = nil,
        authorOverride: String? = nil,
        baseURLOverride: URL? = nil,
        isLoadingFullText: Bool = false
    ) -> String {
        buildHTML(
            title: titleOverride?.nilIfEmpty ?? bookmark.title,
            sourceTitle: bookmark.sourceName?.nilIfEmpty ?? bookmark.displayHost,
            folderName: bookmark.isSnippet ? "Snippet Bookmark" : "Bookmark",
            author: authorOverride?.nilIfEmpty,
            publishedAt: titleOverride == nil ? bookmark.createdAt : nil,
            summary: bookmark.snippetText,
            imageURL: titleOverride == nil ? bookmark.imageURL?.nilIfEmpty : nil,
            baseURL: baseURLOverride ?? bookmark.resolvedURL,
            bodyHTML: bodyHTML,
            theme: theme,
            headlineDesign: headlineDesign,
            accent: accent,
            fontScale: fontScale,
            isBookmark: true,
            isLoadingFullText: isLoadingFullText,
            bookmarkURL: bookmark.resolvedURL
        )
    }

    @MainActor
    static func buildHTML(
        title: String,
        sourceTitle: String,
        folderName: String?,
        author: String?,
        publishedAt: Date?,
        summary: String?,
        imageURL: String?,
        baseURL: URL?,
        bodyHTML: String,
        theme: ReaderTheme,
        headlineDesign: HeadlineDesign,
        accent: AccentStyle,
        fontScale: Double,
        isBookmark: Bool = false,
        isLoadingFullText: Bool = false,
        bookmarkURL: URL? = nil
    ) -> String {
        let escapedTitle = escapeHTML(title)
        let escapedSource = escapeHTML(sourceTitle)
        let escapedFolder = folderName?.nilIfEmpty.map(escapeHTML)
        let escapedAuthor = author?.nilIfEmpty.map(escapeHTML)

        let formattedDate: String? = publishedAt.map {
            let df = DateFormatter()
            df.dateStyle = .medium
            df.timeStyle = .short
            return df.string(from: $0)
        }

        let sanitizedBody = prepareBodyHTML(
            bodyHTML,
            fallbackSummary: summary,
            isBookmark: isBookmark,
            isLoadingFullText: isLoadingFullText,
            bookmarkURL: bookmarkURL
        )
        let baseTag: String
        if let baseURL {
            baseTag = #"<base href="\#(escapeHTML(baseURL.absoluteString))">"#
        } else {
            baseTag = ""
        }

        let heroImageHTML: String
        if let imageURL = imageURL?.nilIfEmpty,
           !sanitizedBody.contains(imageURL),
           !sanitizedBody.prefix(700).localizedCaseInsensitiveContains("<img") {
            heroImageHTML = #"<figure class="chroma-hero"><img src="\#(escapeHTML(imageURL))" alt=""></figure>"#
        } else {
            heroImageHTML = ""
        }

        var metaBits: [String] = []
        if let escapedAuthor { metaBits.append(escapedAuthor) }
        if let formattedDate { metaBits.append(escapeHTML(formattedDate)) }
        let metaLine = metaBits.joined(separator: " · ")

        let langAttr = inferHTMLLang(title: title, body: bodyHTML)

        return """
        <!DOCTYPE html>
        <html lang="\(langAttr)" data-theme="\(theme.rawValue)" data-font="\(headlineDesign.rawValue)" style="--reader-scale: \(String(format: "%.2f", fontScale)); --accent: \(cssHex(accent));">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
          <meta name="color-scheme" content="light dark">
          \(baseTag)
          <title>\(escapedTitle)</title>
          <style>
            :root {
              --reader-scale: 1.00;
              --accent: #3B5BDB;
              --bg: #FFFFFF;
              --fg: #181A1F;
              --muted: #6C707D;
              --surface: #F3F5FA;
              --border: rgba(15, 23, 42, 0.10);
              --headline-font: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", "Hiragino Sans", sans-serif;
              --body-font: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", "Hiragino Sans", sans-serif;
            }
            html[data-font="serif"] {
              --headline-font: "New York", "Songti SC", "Hiragino Mincho ProN", Georgia, serif;
            }
            html[data-theme="light"] {
              --bg: #FFFFFF;
              --fg: #181A1F;
              --muted: #666B78;
              --surface: #F3F5FA;
              --border: rgba(15, 23, 42, 0.09);
            }
            html[data-theme="sepia"] {
              --bg: #FBF7EF;
              --fg: #342B20;
              --muted: #7C6A55;
              --surface: #F1E9DA;
              --border: rgba(115, 92, 61, 0.16);
            }
            html[data-theme="dark"] {
              --bg: #13161E;
              --fg: #EAEEF7;
              --muted: #98A2B8;
              --surface: #1D222E;
              --border: rgba(255, 255, 255, 0.11);
            }
            @media (prefers-color-scheme: dark) {
              html[data-theme="system"] {
                --bg: #13161E;
                --fg: #EAEEF7;
                --muted: #98A2B8;
                --surface: #1D222E;
                --border: rgba(255, 255, 255, 0.11);
              }
            }
            * { box-sizing: border-box; }
            html, body {
              margin: 0;
              padding: 0;
              background: var(--bg);
              color: var(--fg);
              font-family: var(--body-font);
              -webkit-text-size-adjust: 100%;
            }
            main.chroma-reader {
              max-width: 720px;
              margin: 0 auto;
              padding: 18px 20px 104px;
            }
            .chroma-source {
              display: flex;
              flex-wrap: wrap;
              align-items: center;
              gap: 8px;
              margin-bottom: 10px;
            }
            .chroma-badge {
              display: inline-flex;
              align-items: center;
              font-size: 12px;
              font-weight: 600;
              color: var(--accent);
              background: color-mix(in srgb, var(--accent) 13%, transparent);
              padding: 4px 10px;
              border-radius: 999px;
            }
            .chroma-folder {
              font-size: 12px;
              font-weight: 600;
              color: var(--muted);
            }
            h1.chroma-title {
              font-family: var(--headline-font);
              font-size: calc(27px * var(--reader-scale));
              line-height: 1.24;
              letter-spacing: -0.015em;
              margin: 0 0 10px;
              color: var(--fg);
              overflow-wrap: anywhere;
              word-break: break-word;
            }
            .chroma-meta {
              font-size: 13px;
              color: var(--muted);
              margin-bottom: 18px;
              line-height: 1.4;
            }
            hr.chroma-divider {
              border: 0;
              border-top: 1px solid var(--border);
              margin: 0 0 20px;
            }
            .chroma-hero {
              margin: 0 0 20px;
            }
            article.chroma-body {
              font-size: calc(17px * var(--reader-scale));
              line-height: 1.72;
              overflow-wrap: break-word;
            }
            article.chroma-body h1, article.chroma-body h2, article.chroma-body h3, article.chroma-body h4 {
              font-family: var(--headline-font);
              line-height: 1.3;
              margin: 1.45em 0 0.55em;
              color: var(--fg);
            }
            article.chroma-body h2 { font-size: calc(21px * var(--reader-scale)); }
            article.chroma-body h3 { font-size: calc(18.5px * var(--reader-scale)); }
            article.chroma-body p {
              margin: 0 0 1.05em;
            }
            article.chroma-body a {
              color: var(--accent);
              text-decoration: underline;
              text-decoration-thickness: 1.2px;
              text-underline-offset: 3px;
            }
            article.chroma-body img, figure.chroma-hero img {
              display: block;
              max-width: 100%;
              height: auto;
              border-radius: 14px;
              margin: 14px auto;
            }
            article.chroma-body figure {
              margin: 16px 0;
            }
            article.chroma-body figcaption {
              font-size: 13px;
              color: var(--muted);
              text-align: center;
              margin-top: 6px;
            }
            article.chroma-body blockquote {
              margin: 1.2em 0;
              padding: 12px 16px;
              background: var(--surface);
              border-left: 3.5px solid var(--accent);
              border-radius: 10px;
              color: var(--fg);
            }
            article.chroma-body pre {
              background: var(--surface);
              border: 1px solid var(--border);
              border-radius: 12px;
              padding: 13px 14px;
              overflow-x: auto;
              font-size: calc(13.5px * var(--reader-scale));
              line-height: 1.5;
            }
            article.chroma-body code {
              font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
              font-size: 0.9em;
            }
            article.chroma-body ul, article.chroma-body ol {
              padding-left: 1.35em;
              margin: 0 0 1.05em;
            }
            article.chroma-body li {
              margin-bottom: 0.4em;
            }
            article.chroma-body p code, article.chroma-body li code {
              background: var(--surface);
              padding: 2px 5px;
              border-radius: 6px;
            }
            article.chroma-body hr {
              border: 0;
              border-top: 1px solid var(--border);
              margin: 1.5em 0;
            }
            article.chroma-body table {
              width: 100%;
              border-collapse: collapse;
              margin: 1.2em 0;
              font-size: calc(14.5px * var(--reader-scale));
              display: block;
              overflow-x: auto;
            }
            article.chroma-body th, article.chroma-body td {
              border: 1px solid var(--border);
              padding: 8px 10px;
              text-align: left;
            }
            article.chroma-body th {
              background: var(--surface);
              font-weight: 600;
            }
            article.chroma-body mark {
              background: color-mix(in srgb, var(--accent) 20%, transparent);
              color: var(--fg);
              padding: 0 3px;
              border-radius: 4px;
            }
            article.chroma-body kbd {
              background: var(--surface);
              border: 1px solid var(--border);
              border-radius: 5px;
              padding: 1px 5px;
              font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
              font-size: 0.85em;
            }
            article.chroma-body details {
              background: var(--surface);
              border: 1px solid var(--border);
              border-radius: 10px;
              padding: 10px 14px;
              margin: 1em 0;
            }
            article.chroma-body summary {
              font-weight: 600;
              cursor: pointer;
            }
            article.chroma-body video {
              max-width: 100%;
              height: auto;
              border-radius: 12px;
            }
            .chroma-status {
              background: var(--surface);
              border: 1px solid var(--border);
              border-radius: 12px;
              padding: 14px 16px;
              color: var(--muted);
              font-size: calc(15px * var(--reader-scale));
              line-height: 1.55;
            }
          </style>
        </head>
        <body>
          <main class="chroma-reader">
            <div class="chroma-source">
              <span class="chroma-badge">\(escapedSource)</span>
              \(escapedFolder.map { "<span class=\"chroma-folder\">\($0)</span>" } ?? "")
            </div>
            <h1 class="chroma-title">\(escapedTitle)</h1>
            \(metaLine.isEmpty ? "" : "<div class=\"chroma-meta\">\(metaLine)</div>")
            <hr class="chroma-divider">
            \(heroImageHTML)
            <article class="chroma-body">
              \(sanitizedBody)
            </article>
          </main>
        </body>
        </html>
        """
    }

    static func prepareBodyHTML(
        _ rawHTML: String,
        fallbackSummary: String?,
        isBookmark: Bool = false,
        isLoadingFullText: Bool = false,
        bookmarkURL: URL? = nil
    ) -> String {
        let primary = rawHTML.trimmingCharacters(in: .whitespacesAndNewlines)
        if !primary.isEmpty, let cleaned = cleanMarkupOrPlain(primary) {
            return cleaned
        }

        if let summary = fallbackSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            if isBookmark {
                let statusBanner: String
                if isLoadingFullText {
                    let hostLabel = escapeHTML(bookmarkURL?.host ?? "the source site")
                    statusBanner = "<p class=\"chroma-status\">Fetching full readable article from <strong>\(hostLabel)</strong>…</p>"
                } else {
                    statusBanner = "<p class=\"chroma-status\">Full article text could not be extracted automatically. Showing saved excerpt below — tap <strong>Web</strong> in the top bar for the original page.</p>"
                }
                if let cleanedSummary = cleanMarkupOrPlain(summary) {
                    return statusBanner + "\n" + cleanedSummary
                }
            } else if let cleanedSummary = cleanMarkupOrPlain(summary) {
                return cleanedSummary
            }
        }

        if isBookmark {
            if isLoadingFullText {
                let hostLabel = escapeHTML(bookmarkURL?.host ?? "the source site")
                return "<p class=\"chroma-status\">Fetching full readable article from <strong>\(hostLabel)</strong>…</p>"
            }
            return "<p class=\"chroma-status\">Could not extract a simplified reader view for this page. Tap <strong>Web</strong> in the top bar to open the original webpage.</p>"
        }

        return "<p>No article body was included in the RSS feed. Tap <strong>Web</strong> in the top bar to load the original page.</p>"
    }

    private static let lazyImgRegex = try? NSRegularExpression(
        pattern: #"(?is)<img\b([^>]*?)\b(?:data-src|data-original|data-actualsrc)\s*=\s*("([^"]+)"|'([^']+)')([^>]*)>"#
    )
    private static let dataPlaceholderSrcRegex = try? NSRegularExpression(
        pattern: #"(?is)\bsrc\s*=\s*("data:image/[^"]*"|'data:image/[^']*')"#
    )

    private static func cleanMarkupOrPlain(_ candidate: String) -> String? {
        let range = NSRange(location: 0, length: (candidate as NSString).length)
        let hasBlockMarkup = firstTagRegex?.firstMatch(in: candidate, range: range) != nil
        let hasInlineMarkup = inlineTagRegex?.firstMatch(in: candidate, range: range) != nil

        if hasBlockMarkup || hasInlineMarkup {
            var cleaned = promoteLazyImages(in: candidate)
            cleaned = replace(cleaned, regex: scriptStyleRegex, with: "")
            cleaned = replace(cleaned, regex: emptySelfClosingRegex, with: "")
            cleaned = replace(cleaned, regex: eventAttrRegex, with: "")
            cleaned = replace(cleaned, regex: fixedDimAttrRegex, with: "")

            let plainVisible = HTMLTextExtractor.plainText(from: cleaned, maxLength: 0).trimmingCharacters(in: .whitespacesAndNewlines)
            if !plainVisible.isEmpty || cleaned.localizedCaseInsensitiveContains("<img") {
                guard !hasBlockMarkup else { return cleaned }
                return "<p>" + replace(cleaned, regex: blankLineRegex, with: "</p>\n<p>") + "</p>"
            }
            return nil
        }

        let plain = HTMLTextExtractor.plainText(from: candidate, maxLength: 0, preserveParagraphs: true)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plain.isEmpty else { return nil }

        let paragraphs = plain
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if paragraphs.isEmpty {
            return "<p>\(escapeHTML(plain))</p>"
        }
        return paragraphs.map { "<p>\(escapeHTML($0))</p>" }.joined(separator: "\n")
    }

    private static func promoteLazyImages(in html: String) -> String {
        guard let lazyImgRegex else { return html }
        var output = replace(html, regex: dataPlaceholderSrcRegex, with: "")
        let ns = output as NSString
        let matches = lazyImgRegex.matches(in: output, range: NSRange(location: 0, length: ns.length))
        for match in matches.reversed() {
            let fullTag = ns.substring(with: match.range)
            if fullTag.range(of: #"(?is)\bsrc\s*="#, options: .regularExpression) != nil {
                continue
            }
            let srcRange = match.range(at: 3).location != NSNotFound ? match.range(at: 3) : match.range(at: 4)
            guard srcRange.location != NSNotFound else { continue }
            let resolvedSrc = ns.substring(with: srcRange)
            let before = ns.substring(with: match.range(at: 1))
            let after = ns.substring(with: match.range(at: 5))
            let replacement = "<img\(before) src=\"\(resolvedSrc)\"\(after)>"
            output = (output as NSString).replacingCharacters(in: match.range, with: replacement)
        }
        return output
    }

    static func cssHex(_ accent: AccentStyle) -> String {
        switch accent {
        case .indigo: "#3B5BDB"
        case .ocean: "#1491A9"
        case .emerald: "#1EA26F"
        case .coral: "#E6524C"
        case .plum: "#814BC9"
        }
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func replace(_ s: String, regex: NSRegularExpression?, with template: String) -> String {
        guard let regex else { return s }
        let range = NSRange(location: 0, length: (s as NSString).length)
        return regex.stringByReplacingMatches(in: s, range: range, withTemplate: template)
    }

    private static func inferHTMLLang(title: String, body: String) -> String {
        let sample = title + body.prefix(200)
        for scalar in sample.unicodeScalars {
            if (0x3040...0x30FF).contains(scalar.value) { return "ja" }
        }
        return "en"
    }
}

struct ArticleFetchOutcome: Sendable {
    let article: ExtractedWebArticle?
    let accessNotice: ArticleAccessNotice?
    let shouldUseExtractedContent: Bool
    let httpStatusCode: Int?
    let usedAuthenticatedSession: Bool
}

/// Lightweight readability extractor that pulls clean article markup from the original webpage
/// when an RSS feed only ships a short excerpt.
enum ArticleContentFetcher {
    private static let noiseRegex = try? NSRegularExpression(
        pattern: "(?is)<(script|style|noscript|nav|header|footer|aside|form|template|svg)[^>]*>.*?</\\1>|<!--.*?-->"
    )
    private static let articleRegex = try? NSRegularExpression(pattern: "(?is)<article\\b[^>]*>(.*?)</article>")
    private static let mainRegex = try? NSRegularExpression(pattern: "(?is)<main\\b[^>]*>(.*?)</main>")
    private static let blockRegex = try? NSRegularExpression(pattern: "(?is)<(p|h2|h3|h4|blockquote|pre|figure)\\b[^>]*>.*?</\\1>")

    nonisolated static func fetchReadableHTML(from url: URL) async -> String? {
        await fetchExtractedArticle(from: url)?.contentHTML
    }

    static func fetchExtractedArticle(
        from url: URL,
        forceWebSession: Bool = false,
        allowRenderedFallback: Bool = false
    ) async -> ExtractedWebArticle? {
        await fetchExtractedArticleOutcome(
            from: url,
            forceWebSession: forceWebSession,
            allowRenderedFallback: allowRenderedFallback
        ).article
    }

    static func fetchExtractedArticleOutcome(
        from url: URL,
        existingPlainText: String = "",
        forceWebSession: Bool = false,
        allowRenderedFallback: Bool = false
    ) async -> ArticleFetchOutcome {
        let domainUsesSession = await SiteAuthSessionManager.shared.usesWebSession(for: url)
        let cookieHeader = await SiteAuthSessionManager.shared.cookieHeader(for: url)
        let hasStoredSession = domainUsesSession || cookieHeader != nil
        let preferWebSession = forceWebSession || domainUsesSession

        var selectedArticle: ExtractedWebArticle?
        var inspectedHTML: String?
        var finalURL: URL? = url
        var directHTTPStatus: Int?
        var usedAuthenticatedSession = false

        if preferWebSession,
           let rendered = await SiteAuthSessionManager.shared.fetchRenderedHTMLWithWebSession(from: url) {
            inspectedHTML = rendered.html
            finalURL = rendered.finalURL
            usedAuthenticatedSession = true
            if let extracted = await extractFromHTML(rendered.html, finalURL: rendered.finalURL, engineSuffix: "-auth") {
                let extractedPlain = HTMLTextExtractor.plainText(from: extracted.contentHTML, maxLength: 0)
                let evaluation = ArticleAccessPolicy.evaluate(
                    originalURL: url,
                    finalURL: finalURL,
                    httpStatusCode: nil,
                    rawHTML: inspectedHTML,
                    existingPlainText: existingPlainText,
                    extractedPlainText: extractedPlain,
                    hasStoredSession: hasStoredSession
                )
                return ArticleFetchOutcome(
                    article: extracted,
                    accessNotice: evaluation.notice,
                    shouldUseExtractedContent: evaluation.shouldUseExtractedContent,
                    httpStatusCode: nil,
                    usedAuthenticatedSession: true
                )
            }
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.assumesHTTP3Capable = false
        req.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_4 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        if let cookieHeader {
            req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }

        if let (data, resp) = try? await URLSession.shared.data(for: req) {
            let statusCode = (resp as? HTTPURLResponse)?.statusCode ?? 200
            directHTTPStatus = statusCode
            finalURL = resp.url ?? url
            if (200..<300).contains(statusCode) {
                let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? String(decoding: data, as: UTF8.self)
                if !html.isEmpty {
                    inspectedHTML = html
                    selectedArticle = await extractFromHTML(html, finalURL: finalURL ?? url, engineSuffix: "")
                }
            } else if statusCode == 401 || statusCode == 402 || statusCode == 403 {
                let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? String(decoding: data, as: UTF8.self)
                if !html.isEmpty {
                    inspectedHTML = html
                }
            }
        }

        let isPermanentNotFound = directHTTPStatus == 404 || directHTTPStatus == 410
        let plainLength = selectedArticle.map {
            HTMLTextExtractor.plainText(from: $0.contentHTML, maxLength: 0).count
        } ?? 0

        let shouldUseWebFallback: Bool
        if !preferWebSession && !isPermanentNotFound && plainLength < 260 {
            shouldUseWebFallback = allowRenderedFallback || cookieHeader != nil
        } else {
            shouldUseWebFallback = false
        }

        if shouldUseWebFallback,
           let rendered = await SiteAuthSessionManager.shared.fetchRenderedHTMLWithWebSession(from: url) {
            inspectedHTML = rendered.html
            finalURL = rendered.finalURL
            usedAuthenticatedSession = cookieHeader != nil || domainUsesSession
            if let webSessionExtracted = await extractFromHTML(rendered.html, finalURL: rendered.finalURL, engineSuffix: "-auth") {
                selectedArticle = webSessionExtracted
                // A rendered WKWebView DOM supersedes a blocked HTTP response code.
                directHTTPStatus = 200
            }
        }

        let extractedPlain = selectedArticle.map {
            HTMLTextExtractor.plainText(from: $0.contentHTML, maxLength: 0)
        }
        let evaluation = ArticleAccessPolicy.evaluate(
            originalURL: url,
            finalURL: finalURL,
            httpStatusCode: directHTTPStatus,
            rawHTML: inspectedHTML,
            existingPlainText: existingPlainText,
            extractedPlainText: extractedPlain,
            hasStoredSession: hasStoredSession
        )
        return ArticleFetchOutcome(
            article: selectedArticle,
            accessNotice: evaluation.notice,
            shouldUseExtractedContent: evaluation.shouldUseExtractedContent,
            httpStatusCode: directHTTPStatus,
            usedAuthenticatedSession: usedAuthenticatedSession
        )
    }

    private static func extractFromHTML(_ html: String, finalURL: URL, engineSuffix: String) async -> ExtractedWebArticle? {
        if let extracted = await DefuddleExtractor.shared.extract(rawHTML: html, pageURL: finalURL) {
            if engineSuffix.isEmpty {
                return extracted
            }
            return ExtractedWebArticle(
                title: extracted.title,
                author: extracted.author,
                published: extracted.published,
                contentHTML: extracted.contentHTML,
                wordCount: extracted.wordCount,
                domain: extracted.domain,
                engine: extracted.engine + engineSuffix
            )
        }

        guard let fallbackHTML = extractFallbackHTML(from: html) else { return nil }
        let words = HTMLTextExtractor.plainText(from: fallbackHTML, maxLength: 0).split(whereSeparator: \.isWhitespace).count
        return ExtractedWebArticle(
            title: nil,
            author: nil,
            published: nil,
            contentHTML: fallbackHTML,
            wordCount: words,
            domain: finalURL.host,
            engine: "fallback" + engineSuffix
        )
    }

    nonisolated private static func extractFallbackHTML(from html: String) -> String? {
        let stripped = stripNoise(html)
        if let articleInner = firstCapture(in: stripped, regex: articleRegex),
           HTMLTextExtractor.plainText(from: articleInner, maxLength: 0).count >= 260 {
            return articleInner
        }
        if let mainInner = firstCapture(in: stripped, regex: mainRegex),
           HTMLTextExtractor.plainText(from: mainInner, maxLength: 0).count >= 260 {
            return mainInner
        }

        if let blockRegex {
            let ns = stripped as NSString
            let matches = blockRegex.matches(in: stripped, range: NSRange(location: 0, length: ns.length))
            let blocks = matches
                .map { ns.substring(with: $0.range) }
                .filter { HTMLTextExtractor.plainText(from: $0, maxLength: 0).count >= 24 }
            let joined = blocks.joined(separator: "\n")
            if HTMLTextExtractor.plainText(from: joined, maxLength: 0).count >= 220 {
                return joined
            }
        }
        return nil
    }

    nonisolated private static func stripNoise(_ html: String) -> String {
        guard let noiseRegex else { return html }
        let range = NSRange(location: 0, length: (html as NSString).length)
        return noiseRegex.stringByReplacingMatches(in: html, range: range, withTemplate: "")
    }

    nonisolated private static func firstCapture(in html: String, regex: NSRegularExpression?) -> String? {
        guard let regex else { return nil }
        let ns = html as NSString
        guard let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return nil }
        return ns.substring(with: match.range(at: 1))
    }
}
