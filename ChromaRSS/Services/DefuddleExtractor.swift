import Foundation
import WebKit
import ChromaRSSCore

struct ExtractedWebArticle: Sendable {
    let title: String?
    let author: String?
    let published: String?
    let contentHTML: String
    let wordCount: Int
    let domain: String?
    let engine: String
}

/// Runs Obsidian's MIT-licensed Defuddle extractor inside a single reusable offscreen `WKWebView`
/// using `DOMParser` so arbitrary HTML can be cleaned without executing third-party scripts.
@MainActor
final class DefuddleExtractor: NSObject, WKNavigationDelegate {
    static let shared = DefuddleExtractor()

    private var webView: WKWebView?
    private var isLoaded = false
    private var readyContinuations: [CheckedContinuation<Bool, Never>] = []

    private override init() {
        super.init()
    }

    func extract(rawHTML: String, pageURL: URL) async -> ExtractedWebArticle? {
        guard !rawHTML.isEmpty else { return nil }
        guard await ensureReady() else { return nil }
        guard let webView else { return nil }

        let js = """
        const Ctor = globalThis.Defuddle?.default || globalThis.Defuddle;
        if (!Ctor) return null;
        const doc = new DOMParser().parseFromString(html, 'text/html');
        if (pageURL && doc.head) {
          const base = doc.createElement('base');
          base.setAttribute('href', pageURL);
          doc.head.prepend(base);
        }
        const parsed = new Ctor(doc, {
          url: pageURL,
          removeExactSelectors: true,
          removePartialSelectors: true
        }).parse();
        if (!parsed || !parsed.content) return null;
        return {
          title: typeof parsed.title === 'string' ? parsed.title : null,
          author: typeof parsed.author === 'string' ? parsed.author : null,
          published: typeof parsed.published === 'string' ? parsed.published : null,
          content: String(parsed.content),
          wordCount: typeof parsed.wordCount === 'number' ? parsed.wordCount : 0,
          domain: typeof parsed.domain === 'string' ? parsed.domain : null
        };
        """

        guard let rawResult = try? await webView.callAsyncJavaScript(
            js,
            arguments: ["html": rawHTML, "pageURL": pageURL.absoluteString],
            in: nil,
            contentWorld: .page
        ) as? [String: Any] else {
            return nil
        }

        guard let contentHTML = (rawResult["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !contentHTML.isEmpty else {
            return nil
        }

        let plainText = HTMLTextExtractor.plainText(from: contentHTML, maxLength: 0)
        guard plainText.count >= 120 else {
            return nil
        }

        let wordCount = (rawResult["wordCount"] as? NSNumber)?.intValue ?? plainText.split(whereSeparator: \.isWhitespace).count

        return ExtractedWebArticle(
            title: (rawResult["title"] as? String)?.nilIfEmpty,
            author: (rawResult["author"] as? String)?.nilIfEmpty,
            published: (rawResult["published"] as? String)?.nilIfEmpty,
            contentHTML: contentHTML,
            wordCount: wordCount,
            domain: (rawResult["domain"] as? String)?.nilIfEmpty,
            engine: "defuddle"
        )
    }

    private func ensureReady() async -> Bool {
        if isLoaded, webView != nil {
            return true
        }

        guard let bundleURL = Bundle.main.url(forResource: "defuddle.min", withExtension: "js")
            ?? Bundle.main.url(forResource: "defuddle.min", withExtension: "js", subdirectory: "Resources"),
              let scriptSource = try? String(contentsOf: bundleURL, encoding: .utf8) else {
            return false
        }

        return await withCheckedContinuation { continuation in
            readyContinuations.append(continuation)
            guard webView == nil else { return }

            let controller = WKUserContentController()
            let userScript = WKUserScript(source: scriptSource, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
            controller.addUserScript(userScript)

            let config = WKWebViewConfiguration()
            config.userContentController = controller
            config.websiteDataStore = .nonPersistent()

            let view = WKWebView(frame: .zero, configuration: config)
            view.navigationDelegate = self
            self.webView = view
            view.loadHTMLString("<!doctype html><html><head><meta charset=\"utf-8\"></head><body></body></html>", baseURL: nil)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoaded = true
        let waiters = readyContinuations
        readyContinuations.removeAll()
        waiters.forEach { $0.resume(returning: true) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failInitialization()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failInitialization()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        failInitialization()
    }

    private func failInitialization() {
        isLoaded = false
        webView = nil
        let waiters = readyContinuations
        readyContinuations.removeAll()
        waiters.forEach { $0.resume(returning: false) }
    }
}
