import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import WebKit
import Observation
import os

@MainActor
final class ChromaWebView: WKWebView {
    var onSaveSnippet: (() -> Void)?
    var hasSelectedText: (() -> Bool)?

    #if os(macOS)
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        guard hasSelectedText?() == true else { return }
        let item = NSMenuItem(
            title: "Save Snippet to ChromaRSS",
            action: #selector(handleSaveSnippetMenuAction),
            keyEquivalent: ""
        )
        item.target = self
        item.image = NSImage(systemSymbolName: "quote.bubble.fill", accessibilityDescription: "Save Snippet")
        menu.insertItem(item, at: 0)
        menu.insertItem(.separator(), at: 1)
    }

    @objc private func handleSaveSnippetMenuAction() {
        onSaveSnippet?()
    }
    #elseif os(iOS)
    private static let saveSnippetMenuID = UIMenu.Identifier("com.kitawu.ChromaRSS.saveSnippetMenu")

    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard hasSelectedText?() == true,
              builder.menu(for: Self.saveSnippetMenuID) == nil else {
            return
        }
        let action = UIAction(
            title: "Save Snippet",
            image: UIImage(systemName: "quote.bubble.fill")
        ) { [weak self] _ in
            self?.onSaveSnippet?()
        }
        let snippetMenu = UIMenu(
            title: "",
            image: nil,
            identifier: Self.saveSnippetMenuID,
            options: .displayInline,
            children: [action]
        )
        builder.insertChild(snippetMenu, atStartOfMenu: .standardEdit)
    }
    #endif
}

@MainActor
final class BrowserWindowAdapter: NSObject, WKWebExtensionWindow {
    weak var session: BrowserSession?

    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { session?.tabs ?? [] }
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { session?.activeTab }
    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }
    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState { .normal }
    func isPrivate(for context: WKWebExtensionContext) -> Bool { false }
    func frame(for context: WKWebExtensionContext) -> CGRect {
        session?.activeTab?.webView.window?.frame ?? CGRect(x: 0, y: 0, width: 390, height: 844)
    }
    #if os(macOS)
    func screenFrame(for context: WKWebExtensionContext) -> CGRect {
        session?.activeTab?.webView.window?.screen?.frame ?? NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    }
    #endif
    func focus(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) { completionHandler(nil) }
}

@MainActor
@Observable
final class BrowserTabAdapter: NSObject, WKWebExtensionTab, WKNavigationDelegate, WKUIDelegate, Identifiable {
    let id = UUID()
    @ObservationIgnored weak var session: BrowserSession?

    private(set) var webView: WKWebView
    private(set) var title: String = ""
    private(set) var url: URL?
    private(set) var pendingURL: URL?
    private(set) var isLoading = false
    private(set) var progress: Double = 0
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private static let logger = Logger(subsystem: "com.kitawu.ChromaRSS", category: "ReaderWebView")

    var effectiveURL: URL? {
        if let url, url.absoluteString != "about:blank" {
            return url
        }
        return pendingURL ?? url
    }

    private(set) var isExtensionPage: Bool
    private(set) var loadError: String?
    private(set) var loadErrorRevision: Int = 0
    private(set) var webProcessTerminatedCount: Int = 0

    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    init(session: BrowserSession, initialURL: URL?) {
        self.session = session
        let ext = initialURL?.scheme == "webkit-extension"
        self.isExtensionPage = ext
        self.pendingURL = initialURL
        self.webView = BrowserTabAdapter.makeWebView(session: session, forExtensionURL: initialURL)
        super.init()
        attach(webView)
        if let initialURL {
            let request: URLRequest
            if initialURL.host == "127.0.0.1" {
                request = URLRequest(url: initialURL, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 10)
            } else {
                request = URLRequest(url: initialURL)
            }
            webView.load(request)
        }
    }

    init(session: BrowserSession, popupConfiguration: WKWebViewConfiguration, initialURL: URL? = nil) {
        self.session = session
        self.isExtensionPage = false
        self.pendingURL = initialURL
        let wv = ChromaWebView(frame: .zero, configuration: popupConfiguration)
        wv.allowsBackForwardNavigationGestures = true
        wv.isInspectable = true
        wv.hasSelectedText = { [weak session] in
            !(session?.selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        wv.onSaveSnippet = { [weak session] in
            session?.onSaveSnippetAction?()
        }
        #if os(iOS)
        wv.scrollView.contentInsetAdjustmentBehavior = .automatic
        #endif
        self.webView = wv
        super.init()
        attach(wv)
    }

    private static func makeWebView(session: BrowserSession, forExtensionURL url: URL?) -> WKWebView {
        let wv = ChromaWebView(frame: .zero, configuration: session.makeConfiguration(for: url))
        wv.allowsBackForwardNavigationGestures = true
        wv.isInspectable = true
        wv.hasSelectedText = { [weak session] in
            !(session?.selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        wv.onSaveSnippet = { [weak session] in
            session?.onSaveSnippetAction?()
        }
        #if os(iOS)
        wv.scrollView.contentInsetAdjustmentBehavior = .automatic
        #endif
        return wv
    }

    private func attach(_ wv: WKWebView) {
        wv.navigationDelegate = self
        wv.uiDelegate = self
        observations = [
            wv.observe(\.title) { [weak self] _, _ in Task { @MainActor in self?.syncState() } },
            wv.observe(\.url) { [weak self] _, _ in Task { @MainActor in self?.syncState() } },
            wv.observe(\.isLoading) { [weak self] _, _ in Task { @MainActor in self?.syncState() } },
            wv.observe(\.estimatedProgress) { [weak self] _, _ in Task { @MainActor in self?.syncState() } },
            wv.observe(\.canGoBack) { [weak self] _, _ in Task { @MainActor in self?.syncState() } },
            wv.observe(\.canGoForward) { [weak self] _, _ in Task { @MainActor in self?.syncState() } }
        ]
        syncState()
    }

    private func syncState() {
        var changed: WKWebExtension.TabChangedProperties = []
        let newTitle = webView.title ?? ""
        if newTitle != title { changed.insert(.title) }
        if webView.url != url { changed.insert(.URL) }
        if webView.isLoading != isLoading { changed.insert(.loading) }
        title = newTitle
        url = webView.url
        if let committed = webView.url, committed.absoluteString != "about:blank" {
            pendingURL = nil
        }
        isLoading = webView.isLoading
        progress = webView.estimatedProgress
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        if !changed.isEmpty { session?.manager.controller.didChangeTabProperties(changed, for: self) }
    }

    // MARK: Loading

    func load(_ url: URL) {
        loadError = nil
        pendingURL = url
        session?.selectedText = ""
        let wantsExtension = url.scheme == "webkit-extension"
        if wantsExtension != isExtensionPage, let session {
            // Extension pages need the extension's own web view configuration (and vice versa).
            observations = []
            webView.navigationDelegate = nil
            webView.uiDelegate = nil
            webView.stopLoading()
            webView = BrowserTabAdapter.makeWebView(session: session, forExtensionURL: url)
            isExtensionPage = wantsExtension
            attach(webView)
        }
        let request: URLRequest
        if url.host == "127.0.0.1" {
            request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 10)
        } else {
            request = URLRequest(url: url)
        }
        webView.load(request)
    }

    func loadHTMLString(_ html: String, baseURL: URL?) {
        loadError = nil
        session?.selectedText = ""
        webView.loadHTMLString(html, baseURL: baseURL)
    }

    func stopOrReload() {
        if webView.isLoading { webView.stopLoading() } else { webView.reload() }
    }

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .allow }
        let scheme = (url.scheme ?? "").lowercased()
        let internalSchemes: Set<String> = ["http", "https", "about", "blob", "data", "file", "webkit-extension", "javascript"]
        if !internalSchemes.contains(scheme) {
            PlatformSupport.openExternalURL(url)
            return .cancel
        }
        let isMain = navigationAction.targetFrame?.isMainFrame ?? true
        if isMain, (scheme == "webkit-extension") != isExtensionPage, scheme != "about", scheme != "blob", scheme != "data" {
            load(url)
            return .cancel
        }
        if isMain, scheme == "http" || scheme == "https" {
            pendingURL = url
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        loadError = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loadError = nil
        if let committed = webView.url, committed.absoluteString != "about:blank" {
            url = committed
            pendingURL = nil
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        let nsError = error as NSError
        guard !(nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) else { return }
        let targetURL = webView.url?.absoluteString ?? "(unknown)"
        Self.logger.error("didFailProvisionalNavigation url=\(targetURL, privacy: .public) domain=\(nsError.domain, privacy: .public) code=\(nsError.code) error=\(error.localizedDescription, privacy: .public)")
        loadError = error.localizedDescription
        loadErrorRevision &+= 1
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        let nsError = error as NSError
        guard !(nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) else { return }
        let targetURL = webView.url?.absoluteString ?? "(unknown)"
        Self.logger.error("didFail url=\(targetURL, privacy: .public) domain=\(nsError.domain, privacy: .public) code=\(nsError.code) error=\(error.localizedDescription, privacy: .public)")
        loadError = error.localizedDescription
        loadErrorRevision &+= 1
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webProcessTerminatedCount &+= 1
        if webView.url != nil {
            webView.reload()
        }
    }

    // MARK: WKUIDelegate

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if isExtensionPage {
            if let url = navigationAction.request.url, url.absoluteString != "about:blank" {
                session?.openTab(url: url, activate: true)
            }
            return nil
        }
        if let session {
            let popupURL = navigationAction.request.url.flatMap { $0.absoluteString == "about:blank" ? nil : $0 }
            let popupTab = session.openPopupTab(configuration: configuration, initialURL: popupURL)
            return popupTab.webView
        }
        return nil
    }

    func webViewDidClose(_ webView: WKWebView) {
        session?.close(self)
    }

    // MARK: WKWebExtensionTab

    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { session?.window }

    func indexInWindow(for context: WKWebExtensionContext) -> Int {
        session?.tabs.firstIndex(where: { $0 === self }) ?? NSNotFound
    }

    func webView(for context: WKWebExtensionContext) -> WKWebView? { webView }
    func title(for context: WKWebExtensionContext) -> String? { webView.title }
    func url(for context: WKWebExtensionContext) -> URL? { webView.url }
    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { !webView.isLoading }
    func shouldGrantPermissionsOnUserGesture(for context: WKWebExtensionContext) -> Bool { true }
    func shouldBypassPermissions(for context: WKWebExtensionContext) -> Bool { true }

    func loadURL(_ url: URL, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        load(url)
        completionHandler(nil)
    }

    func reload(fromOrigin: Bool, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        if fromOrigin { webView.reloadFromOrigin() } else { webView.reload() }
        completionHandler(nil)
    }

    func goBack(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        webView.goBack()
        completionHandler(nil)
    }

    func goForward(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        webView.goForward()
        completionHandler(nil)
    }

    func activate(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        session?.select(self)
        completionHandler(nil)
    }

    func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        session?.close(self)
        completionHandler(nil)
    }
}

@MainActor
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private let onMessage: @MainActor (WKScriptMessage) -> Void

    init(onMessage: @escaping @MainActor (WKScriptMessage) -> Void) {
        self.onMessage = onMessage
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        onMessage(message)
    }
}

@MainActor
@Observable
final class BrowserSession {
    @ObservationIgnored let manager: ExtensionManager
    @ObservationIgnored let window = BrowserWindowAdapter()

    private(set) var tabs: [BrowserTabAdapter] = []
    private(set) var activeTabID: UUID?
    var selectedText: String = ""
    var shouldDismiss = false
    @ObservationIgnored var onSaveSnippetAction: (() -> Void)?
    @ObservationIgnored var onScrollProgress: ((Double, Double) -> Void)?
    @ObservationIgnored private var isEnded = false

    private static let selectionObserverScriptSource = """
    (function() {
      if (window.__chromaSelectionHooked) return;
      window.__chromaSelectionHooked = true;
      var timer = null;
      function emitSelection() {
        var text = (window.getSelection() ? window.getSelection().toString() : '').trim();
        if (text.length > 20000) { text = text.slice(0, 20000); }
        try {
          window.webkit.messageHandlers.chromaSelection.postMessage(text);
        } catch (e) {}
      }
      document.addEventListener('selectionchange', function() {
        if (timer) clearTimeout(timer);
        timer = setTimeout(emitSelection, 60);
      });
      document.addEventListener('mouseup', emitSelection, true);
      document.addEventListener('contextmenu', emitSelection, true);
    })();
    """

    private static let scrollObserverScriptSource = """
    (function() {
      if (window.__chromaScrollHooked) return;
      window.__chromaScrollHooked = true;
      var scrollTimer = null;
      function emitScroll() {
        var y = Math.max(0, window.scrollY || window.pageYOffset || 0);
        var doc = document.documentElement;
        var maxScroll = Math.max(0, (doc ? doc.scrollHeight : 0) - window.innerHeight);
        var ratio = maxScroll > 0 ? Math.min(1, Math.max(0, y / maxScroll)) : 0;
        try {
          window.webkit.messageHandlers.chromaScroll.postMessage({ y: y, ratio: ratio });
        } catch (e) {}
      }
      window.addEventListener('scroll', function() {
        if (scrollTimer) return;
        scrollTimer = setTimeout(function() {
          scrollTimer = null;
          emitScroll();
        }, 450);
      }, { passive: true });
    })();
    """

    var activeTab: BrowserTabAdapter? { tabs.first { $0.id == activeTabID } }

    init(manager: ExtensionManager) {
        self.manager = manager
        window.session = self
    }

    func start(initialURL: URL) {
        isEnded = false
        manager.activeSession = self
        manager.controller.didOpenWindow(window)
        manager.controller.didFocusWindow(window)
        openTab(url: initialURL, activate: true)
    }

    func end() {
        guard !isEnded else { return }
        isEnded = true
        for tab in tabs { manager.controller.didCloseTab(tab, windowIsClosing: true) }
        manager.controller.didCloseWindow(window)
        tabs.removeAll()
        activeTabID = nil
        if manager.activeSession === self { manager.activeSession = nil }
    }

    func navigateActiveTab(to url: URL) {
        if let activeTab {
            activeTab.load(url)
        } else {
            openTab(url: url, activate: true)
        }
    }

    func loadHTMLString(_ html: String, baseURL: URL?) {
        let targetTab = activeTab ?? openTab(url: nil, activate: true)
        targetTab.loadHTMLString(html, baseURL: baseURL)
    }

    @discardableResult
    func openTab(url: URL?, activate: Bool) -> BrowserTabAdapter {
        let tab = BrowserTabAdapter(session: self, initialURL: url)
        tabs.append(tab)
        manager.controller.didOpenTab(tab)
        if activate || activeTabID == nil { select(tab) }
        return tab
    }

    @discardableResult
    func openPopupTab(configuration: WKWebViewConfiguration, initialURL: URL? = nil) -> BrowserTabAdapter {
        let tab = BrowserTabAdapter(session: self, popupConfiguration: configuration, initialURL: initialURL)
        tabs.append(tab)
        manager.controller.didOpenTab(tab)
        select(tab)
        return tab
    }

    func select(_ tab: BrowserTabAdapter) {
        let previous = activeTab
        guard previous !== tab else { return }
        activeTabID = tab.id
        manager.controller.didActivateTab(tab, previousActiveTab: previous)
    }

    func close(_ tab: BrowserTabAdapter) {
        guard let idx = tabs.firstIndex(where: { $0 === tab }) else { return }
        let wasActive = tab.id == activeTabID
        tabs.remove(at: idx)
        manager.controller.didCloseTab(tab, windowIsClosing: tabs.isEmpty)
        if tabs.isEmpty {
            activeTabID = nil
            shouldDismiss = true
        } else if wasActive {
            let next = tabs[min(idx, tabs.count - 1)]
            activeTabID = next.id
            manager.controller.didActivateTab(next, previousActiveTab: nil)
        }
    }

    func makeConfiguration(for url: URL?) -> WKWebViewConfiguration {
        if let url, url.scheme == "webkit-extension",
           let ctx = manager.controller.extensionContext(for: url),
           let cfg = ctx.webViewConfiguration {
            return cfg
        }
        let cfg = WKWebViewConfiguration()
        cfg.webExtensionController = manager.controller
        cfg.websiteDataStore = .default()
        let contentController = cfg.userContentController
        contentController.addUserScript(
            WKUserScript(
                source: Self.selectionObserverScriptSource,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            )
        )
        contentController.add(
            WeakScriptMessageHandler { [weak self] message in
                if let text = message.body as? String {
                    self?.selectedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            },
            name: "chromaSelection"
        )
        contentController.addUserScript(
            WKUserScript(
                source: Self.scrollObserverScriptSource,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            )
        )
        contentController.add(
            WeakScriptMessageHandler { [weak self] message in
                guard let dict = message.body as? [String: Any],
                      let y = dict["y"] as? Double,
                      let ratio = dict["ratio"] as? Double else { return }
                self?.onScrollProgress?(y, ratio)
            },
            name: "chromaScroll"
        )
        #if os(iOS)
        cfg.allowsInlineMediaPlayback = true
        cfg.applicationNameForUserAgent = "Version/18.4 Mobile/15E148 Safari/604.1"
        #else
        cfg.applicationNameForUserAgent = "Version/18.4 Safari/605.1.15"
        #endif
        return cfg
    }
}
