import SwiftUI
import WebKit
import ChromaRSSCore

enum ReaderDisplayMode: Hashable {
    case nativeReader
    case webPage
}

/// Native Reeder-style article reading experience powered under the hood by `LocalReaderServer`
/// and `WKWebExtensionController`, allowing extensions like Immersive Translate to inject
/// directly into clean typography without a Chrome-style browser shell.
struct NativeArticleReaderView: View {
    let article: Article
    var isEmbedded: Bool = false

    @Environment(ExtensionManager.self) private var manager
    @Environment(AppSettings.self) private var settings
    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaHeadlineDesign) private var headlineDesign
    @Environment(\.chromaAccent) private var accent
    @Environment(\.colorScheme) private var systemColorScheme

    @State private var session: BrowserSession?
    @State private var mode: ReaderDisplayMode = .nativeReader
    @State private var readerURL: URL?
    @State private var activeBodyHTML: String = ""
    @State private var isFetchingFullText = false
    @State private var hasTriggeredAutoTranslate = false
    @State private var isTranslationActive = false
    @State private var statusBanner: String?
    @State private var showSiteLogin = false

    private var readerBackgroundColor: Color {
        switch settings.readerTheme {
        case .light: .white
        case .sepia: Color(red: 0.984, green: 0.969, blue: 0.937)
        case .dark: Color(red: 0.075, green: 0.086, blue: 0.118)
        case .system: systemColorScheme == .dark ? Color(red: 0.075, green: 0.086, blue: 0.118) : .white
        }
    }

    var body: some View {
        let _ = manager.revision
        let activeTab = session?.activeTab

        ZStack(alignment: .top) {
            readerBackgroundColor
                .ignoresSafeArea()

            if let activeTab {
                WebViewContainer(webView: activeTab.webView)
                    .ignoresSafeArea(edges: .bottom)
            } else {
                ProgressView("Preparing Reader…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if activeTab?.isExtensionPage == true, let readerURL {
                HStack(spacing: ChromaSpacing.s) {
                    Image(systemName: "puzzlepiece.extension.fill")
                        .foregroundStyle(accent.color)
                    Text("Extension Page")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Button("Back to Article") {
                        mode = .nativeReader
                        activeTab?.load(readerURL)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(.horizontal, ChromaSpacing.m)
                .padding(.vertical, ChromaSpacing.xs)
                .background(.ultraThinMaterial)
            } else if let statusBanner {
                Text(statusBanner)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color.black.opacity(0.78), in: Capsule())
                    .padding(.top, ChromaSpacing.xs)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .navigationTitle("")
        .chromaInlineTitle()
        #if os(iOS)
        .toolbar(isEmbedded ? .automatic : .hidden, for: .tabBar)
        #endif
        .toolbar {
            ToolbarItemGroup(placement: .chromaTrailing) {
                translatePillButton(tab: activeTab)
                pluginMenuButton(tab: activeTab)

                if article.resolvedURL != nil {
                    modeToggleButton(tab: activeTab)
                }

                moreOptionsMenu(tab: activeTab)
            }
        }
        .task(id: article.uniqueKey) {
            await prepareReader()
        }
        .onDisappear {
            session?.end()
            session = nil
        }
        .onChange(of: activeTab?.isLoading ?? true) { _, isLoading in
            guard !isLoading else { return }
            maybeRunAutoTranslate(tab: activeTab)
        }
        .onChange(of: settings.readerFontScale) { _, newScale in
            applyLiveStyleJS("document.documentElement.style.setProperty('--reader-scale', '\(String(format: "%.2f", newScale))');")
        }
        .onChange(of: settings.readerTheme) { _, newTheme in
            applyLiveStyleJS("document.documentElement.dataset.theme = '\(newTheme.rawValue)';")
        }
        .onChange(of: settings.headlineDesign) { _, newDesign in
            applyLiveStyleJS("document.documentElement.dataset.font = '\(newDesign.rawValue)';")
        }
        .onChange(of: settings.accentStyle) { _, newAccent in
            applyLiveStyleJS("document.documentElement.style.setProperty('--accent', '\(NativeReaderHTMLBuilder.cssHex(newAccent))');")
        }
        .sheet(isPresented: $showSiteLogin) {
            if let url = article.resolvedURL {
                SiteLoginSheet(siteURL: url, siteTitle: article.feed?.title ?? url.host ?? "Site") {
                    Task { await fetchFullArticleAndReload(force: true) }
                }
            }
        }
    }

    @ViewBuilder
    private func translatePillButton(tab: BrowserTabAdapter?) -> some View {
        if let record = manager.preferredTranslationExtensionRecord {
            Button {
                triggerPrimaryTranslate(record: record, tab: tab)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "character.bubble.fill")
                        .font(.caption.weight(.semibold))
                    Text("Translate")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(isTranslationActive ? .white : accent.color)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    isTranslationActive ? accent.color : accent.color.opacity(0.14),
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Translate Article with \(record.name)")
        }
    }

    @ViewBuilder
    private func pluginMenuButton(tab: BrowserTabAdapter?) -> some View {
        @Bindable var settings = settings
        if let record = manager.preferredTranslationExtensionRecord {
            let primaryCommands = manager.primaryTranslateCommands(for: record.id)
            let engineCommands = manager.engineTranslateCommands(for: record.id)

            Menu {
                Section(record.name) {
                    ForEach(primaryCommands) { item in
                        Button {
                            manager.performCommand(item.command, for: record.id, in: tab)
                            if item.id == "toggleTranslatePage" {
                                isTranslationActive.toggle()
                            }
                        } label: {
                            Label(item.title, systemImage: item.systemImage)
                        }
                    }

                    if !engineCommands.isEmpty {
                        Menu("Switch Engine", systemImage: "cpu") {
                            ForEach(engineCommands) { item in
                                Button {
                                    manager.performCommand(item.command, for: record.id, in: tab)
                                    isTranslationActive = true
                                } label: {
                                    Label(item.title, systemImage: item.systemImage)
                                }
                            }
                        }
                    }
                }

                Section {
                    Toggle("Auto-Translate in Reader", isOn: $settings.autoTranslateInReader)
                }

                Section {
                    Button {
                        manager.performAction(for: record.id, in: tab)
                    } label: {
                        Label("Plugin Popup", systemImage: "rectangle.stack.badge.play")
                    }

                    Button {
                        manager.openOptions(for: record.id)
                    } label: {
                        Label("Sign In / Plugin Settings", systemImage: "person.crop.circle")
                    }
                }
            } label: {
                if let img = manager.icon(for: record.id, size: 22) {
                    PlatformSupport.image(from: img)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 22, height: 22)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                } else {
                    Image(systemName: "puzzlepiece.extension.fill")
                }
            }
            .accessibilityLabel("Plugin Controls")
        }
    }

    private func modeToggleButton(tab: BrowserTabAdapter?) -> some View {
        Button {
            switchDisplayMode(tab: tab)
        } label: {
            Label(
                mode == .nativeReader ? "Web" : "Reader",
                systemImage: mode == .nativeReader ? "safari" : "doc.text.fill"
            )
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(theme.elevatedColor, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode == .nativeReader ? "View Original Webpage" : "Back to Native Reader")
    }

    private func moreOptionsMenu(tab: BrowserTabAdapter?) -> some View {
        @Bindable var settings = settings
        return Menu {
            Section("Text Size") {
                Button {
                    settings.readerFontScale = max(0.8, settings.readerFontScale - 0.1)
                } label: {
                    Label("Smaller Text", systemImage: "textformat.size.smaller")
                }
                Button {
                    settings.readerFontScale = 1.0
                } label: {
                    Label("Default Size (100%)", systemImage: "arrow.counterclockwise")
                }
                Button {
                    settings.readerFontScale = min(1.5, settings.readerFontScale + 0.1)
                } label: {
                    Label("Larger Text", systemImage: "textformat.size.larger")
                }
            }

            Picker("Reading Theme", selection: $settings.readerTheme) {
                ForEach(ReaderTheme.allCases) { item in
                    Label(item.title, systemImage: item.systemImage).tag(item)
                }
            }

            Picker("Headline Font", selection: $settings.headlineDesign) {
                ForEach(HeadlineDesign.allCases) { design in
                    Text(design.title).tag(design)
                }
            }

            if mode == .nativeReader, article.resolvedURL != nil {
                Button {
                    Task { await fetchFullArticleAndReload(force: true) }
                } label: {
                    Label(isFetchingFullText ? "Fetching Full Text…" : "Fetch Full Article", systemImage: "doc.text.magnifyingglass")
                }
                .disabled(isFetchingFullText)
            }

            Divider()

            Button {
                article.isStarred.toggle()
            } label: {
                Label(article.isStarred ? "Remove Bookmark" : "Bookmark Article",
                      systemImage: article.isStarred ? "bookmark.slash" : "bookmark")
            }

            if let url = article.resolvedURL {
                Button {
                    showSiteLogin = true
                } label: {
                    Label("Sign In for Full Article…", systemImage: "person.badge.key.fill")
                }
                ShareLink(item: url, subject: Text(article.title)) {
                    Label("Share Article", systemImage: "square.and.arrow.up")
                }
                Button {
                    PlatformSupport.openExternalURL(url)
                } label: {
                    Label("Open in Safari", systemImage: "safari")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("Reader Options")
    }

    // MARK: Lifecycle & Extension Wiring

    private func prepareReader() async {
        hasTriggeredAutoTranslate = false
        isTranslationActive = false
        mode = .nativeReader
        activeBodyHTML = article.contentHTML ?? article.summary ?? ""

        let slug = article.uniqueKey
            .data(using: .utf8)?
            .base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
            .prefix(24) ?? "article"

        let initialHTML = NativeReaderHTMLBuilder.buildHTML(
            article: article,
            bodyHTML: activeBodyHTML,
            theme: settings.readerTheme,
            headlineDesign: settings.headlineDesign,
            accent: settings.accentStyle,
            fontScale: settings.readerFontScale
        )

        guard let localURL = try? await LocalReaderServer.shared.publish(html: initialHTML, slug: String(slug)) else {
            return
        }
        readerURL = localURL

        if let existingSession = session {
            existingSession.navigateActiveTab(to: localURL)
        } else {
            let newSession = BrowserSession(manager: manager)
            session = newSession
            newSession.start(initialURL: localURL)
        }
        configureWebViewAppearance(session?.activeTab?.webView)

        let plainCount = HTMLTextExtractor.plainText(from: activeBodyHTML, maxLength: 0).count
        if plainCount < 360, article.resolvedURL != nil {
            await fetchFullArticleAndReload(force: false)
        }
    }

    private func fetchFullArticleAndReload(force: Bool) async {
        guard let url = article.resolvedURL, !isFetchingFullText else { return }
        isFetchingFullText = true
        defer { isFetchingFullText = false }

        if let extracted = await ArticleContentFetcher.fetchExtractedArticle(from: url) {
            let currentPlain = HTMLTextExtractor.plainText(from: activeBodyHTML, maxLength: 0).count
            let fetchedPlain = HTMLTextExtractor.plainText(from: extracted.contentHTML, maxLength: 0).count
            guard force || fetchedPlain > currentPlain + 140 else { return }

            activeBodyHTML = extracted.contentHTML
            let updatedHTML = NativeReaderHTMLBuilder.buildHTML(
                article: article,
                bodyHTML: extracted.contentHTML,
                theme: settings.readerTheme,
                headlineDesign: settings.headlineDesign,
                accent: settings.accentStyle,
                fontScale: settings.readerFontScale
            )
            if let existingSlug = readerURL?.lastPathComponent, mode == .nativeReader {
                let banner: String
                switch extracted.engine {
                case "defuddle-auth": banner = "Full article · Signed-in Defuddle"
                case "fallback-auth": banner = "Full article · Signed-in Session"
                case "defuddle": banner = "Full article · Defuddle"
                default: banner = "Loaded full article"
                }
                await publishAndShowHTML(updatedHTML, slug: existingSlug, tab: session?.activeTab, banner: banner)
            }
        }
    }

    private func openWebpageInReader(url: URL, tab: BrowserTabAdapter?) async {
        guard !isFetchingFullText else { return }
        isFetchingFullText = true
        defer { isFetchingFullText = false }

        guard let extracted = await ArticleContentFetcher.fetchExtractedArticle(from: url) else {
            if let localURL = readerURL {
                mode = .nativeReader
                tab?.load(localURL)
            }
            showStatus("Could not extract article text")
            return
        }

        let html = NativeReaderHTMLBuilder.buildHTML(
            article: article,
            bodyHTML: extracted.contentHTML,
            theme: settings.readerTheme,
            headlineDesign: settings.headlineDesign,
            accent: settings.accentStyle,
            fontScale: settings.readerFontScale,
            titleOverride: extracted.title ?? url.host,
            authorOverride: extracted.author,
            baseURLOverride: url
        )
        let slug = "web-\(UInt(bitPattern: url.absoluteString.hashValue))"
        let banner = extracted.engine == "defuddle" ? "Webpage converted · Defuddle" : "Webpage converted to Reader"
        await publishAndShowHTML(html, slug: slug, tab: tab, banner: banner)
    }

    private func publishAndShowHTML(_ html: String, slug: String, tab: BrowserTabAdapter?, banner: String) async {
        guard let republishedURL = try? await LocalReaderServer.shared.publish(html: html, slug: slug) else {
            return
        }
        readerURL = republishedURL
        mode = .nativeReader
        hasTriggeredAutoTranslate = false
        isTranslationActive = false
        tab?.load(republishedURL)
        showStatus(banner)
    }

    private func configureWebViewAppearance(_ webView: WKWebView?) {
        guard let webView else { return }
        #if os(iOS)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        #endif
    }

    private func switchDisplayMode(tab: BrowserTabAdapter?) {
        if mode == .nativeReader {
            guard let webURL = article.resolvedURL else { return }
            mode = .webPage
            tab?.load(webURL)
        } else {
            if let currentURL = tab?.url,
               currentURL.host != "127.0.0.1",
               isDifferentArticlePage(currentURL, from: article.resolvedURL) {
                Task { await openWebpageInReader(url: currentURL, tab: tab) }
            } else if let localURL = readerURL {
                mode = .nativeReader
                tab?.load(localURL)
            }
        }
    }

    private func isDifferentArticlePage(_ current: URL, from original: URL?) -> Bool {
        guard let original else { return true }
        let normHostA = current.host?.lowercased().replacingOccurrences(of: "www.", with: "")
        let normHostB = original.host?.lowercased().replacingOccurrences(of: "www.", with: "")
        let pathA = current.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let pathB = original.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return normHostA != normHostB || pathA != pathB
    }

    private func triggerPrimaryTranslate(record: InstalledExtensionRecord, tab: BrowserTabAdapter?) {
        if let cmd = manager.translateCommand(for: record.id) {
            manager.performCommand(cmd, for: record.id, in: tab)
            withAnimation(.snappy(duration: 0.2)) {
                isTranslationActive.toggle()
            }
        } else {
            manager.performAction(for: record.id, in: tab)
        }
    }

    private func maybeRunAutoTranslate(tab: BrowserTabAdapter?) {
        let forceSimTranslate = CommandLine.arguments.contains("--sim-reader-translate")
        guard (settings.autoTranslateInReader || forceSimTranslate),
              mode == .nativeReader,
              !hasTriggeredAutoTranslate,
              let record = manager.preferredTranslationExtensionRecord,
              let tab,
              tab.url?.host == "127.0.0.1" else { return }

        hasTriggeredAutoTranslate = true
        Task { @MainActor in
            // Wait for content_guard.js + content_main.js to finish mounting command listeners.
            try? await Task.sleep(for: .milliseconds(1100))
            guard mode == .nativeReader, !isTranslationActive else { return }
            triggerPrimaryTranslate(record: record, tab: tab)
        }
    }

    private func applyLiveStyleJS(_ script: String) {
        guard mode == .nativeReader, let webView = session?.activeTab?.webView else { return }
        webView.evaluateJavaScript(script)
    }

    private func showStatus(_ text: String) {
        withAnimation(.snappy(duration: 0.2)) {
            statusBanner = text
        }
        Task {
            try? await Task.sleep(for: .seconds(1.8))
            withAnimation(.snappy(duration: 0.2)) {
                if statusBanner == text {
                    statusBanner = nil
                }
            }
        }
    }
}
