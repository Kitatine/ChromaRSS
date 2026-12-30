import SwiftUI
import SwiftData
import WebKit

@MainActor
private final class GuidePageDelegate: NSObject, WKNavigationDelegate {
    var failed: (() -> Void)?

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        // The website is an in-app comparison. Never hand links off to another app.
        let scheme = action.request.url?.scheme?.lowercased() ?? ""
        return ["https", "http", "about"].contains(scheme) ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { failed?() }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { failed?() }
    }
}

struct GuidedReader: View {
    let story: GuideStory
    let startWithSave: Bool
    let onSidebar: () -> Void
    let close: () -> Void
    @Environment(AppSettings.self) private var settings
    @Environment(ProfileManager.self) private var profiles
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var reader: ChromaWebView?
    @State private var website: WKWebView?
    @State private var pageDelegate = GuidePageDelegate()
    @State private var webFailed = false
    @State private var step = Step.translate
    @State private var translated = false
    @State private var translating = false
    @State private var error: String?
    @State private var bookmark: BookmarkItem?
    @State private var editing: BookmarkItem?
    @State private var draft: BookmarkDraft?
    @State private var selectedText = ""
    @State private var selectTargetRect: CGRect?

    private static let selectRectObserverScript = """
    (() => {
      let timer = 0;
      const post = (scrollIntoView) => {
        const body = document.querySelector('.chroma-body');
        if (!body || !body.classList.contains('practice-select')) return;
        const p = body.querySelector('p');
        if (!p) return;
        if (scrollIntoView) {
          p.scrollIntoView({ block: 'nearest' });
        }
        const rect = p.getBoundingClientRect();
        window.webkit?.messageHandlers?.chromaGuideRect?.postMessage({
          x: rect.left,
          y: rect.top,
          w: rect.width,
          h: rect.height
        });
      };
      const schedule = () => {
        if (timer) return;
        timer = setTimeout(() => { timer = 0; post(false); }, 32);
      };
      window.__chromaReportSelectTarget = (scrollIntoView) => {
        post(!!scrollIntoView);
        requestAnimationFrame(() => post(false));
      };
      window.addEventListener('scroll', schedule, { passive: true });
      window.addEventListener('resize', schedule, { passive: true });
    })();
    """

    private enum Step {
        case translate, web, reader, save, tag, select, snippet, finished

        var hint: String {
            switch self {
            case .translate: "Tap Translate to read Chinese below each English paragraph."
            case .web: "You’re in Reader. Tap Web to compare the original site inside ChromaRSS."
            case .reader: "You’re viewing the website in this app. Tap Reader to return to the article."
            case .save: "Tap the bookmark to save this entire page."
            case .tag: "Pick a quick tag below or use Edit to add your own."
            case .select:
                #if os(macOS)
                "Drag across just the words you want to keep."
                #else
                "Long-press a word. Drag the handles to select a passage."
                #endif
            case .snippet: "Tap Save Snippet below or in the selection menu. You can tag this quote separately."
            case .finished: "Snippet saved with its source. Find it in the sidebar."
            }
        }

        var barInfo: (title: String, number: Int, total: Int) {
            switch self {
            case .translate: ("Reading", 2, 4)
            case .web: ("Reading", 3, 4)
            case .reader: ("Reading", 4, 4)
            case .save: ("Save & Tag", 1, 5)
            case .tag: ("Save & Tag", 2, 5)
            case .select: ("Save & Tag", 3, 5)
            case .snippet: ("Save & Tag", 4, 5)
            case .finished: ("Save & Tag", 5, 5)
            }
        }
    }

    private var visibleStep: Step { website == nil ? step : .reader }

    private var currentCue: GuideCue? {
        switch visibleStep {
        case .translate:
            GuideCue(message: "Tap Translate to see Chinese below English", shade: 0.38)
        case .web:
            GuideCue(
                message: "Tap Web to compare the original site",
                shade: 0.18,
                alternative: "Skip Web",
                perform: finishReading
            )
        case .reader:
            GuideCue(
                message: webFailed
                    ? "Site unavailable — tap Reader to continue"
                    : "Tap Reader to return to your translation",
                shade: 0.18
            )
        case .save:
            GuideCue(
                message: "Tap Bookmark to save this whole page",
                shade: 0.38,
                alternative: "Just a snippet",
                perform: { step = .select }
            )
        case .tag:
            GuideCue(
                message: "Pick a tag to organize it",
                shade: 0.38,
                prefersAbove: true,
                alternative: "Skip tag",
                perform: { step = .select }
            )
        case .select:
            #if os(macOS)
            GuideCue(
                message: "Drag across the words you want to keep",
                symbol: "text.cursor",
                shade: 0.35,
                prefersAbove: true,
                alternative: "Try a sentence",
                perform: selectExample
            )
            #else
            GuideCue(
                message: "Long-press a word, then drag the handles",
                symbol: "text.cursor",
                shade: 0.35,
                prefersAbove: true,
                alternative: "Try a sentence",
                perform: selectExample
            )
            #endif
        case .snippet:
            GuideCue(
                message: "Tap Save Snippet to keep this quote",
                shade: 0.18,
                prefersAbove: true
            )
        case .finished:
            GuideCue(
                message: "Snippet saved — find it in the sidebar",
                symbol: "checkmark.circle.fill",
                shade: 0.18,
                prefersAbove: true
            )
        }
    }

    var body: some View {
        let bar = visibleStep.barInfo
        VStack(spacing: 0) {
            GuideBar(title: bar.title, number: bar.number, total: bar.total, close: close)
            VStack(spacing: 0) {
                toolbar
                Divider()
                ZStack(alignment: .bottom) {
                    if let reader {
                        // Keep the reader attached while Web is visible to retain its DOM and scroll position.
                        WebViewContainer(webView: reader)
                            .opacity(website == nil ? 1 : 0)
                            .accessibilityHidden(website != nil)
                            .allowsHitTesting(website == nil)
                            .overlay {
                                if website == nil && step == .select, let rect = selectTargetRect {
                                    GeometryReader { webGeo in
                                        let visible = rect.intersection(CGRect(origin: .zero, size: webGeo.size))
                                        if visible.width > 1, visible.height > 1 {
                                            Color.clear
                                                .frame(width: visible.width, height: visible.height)
                                                .offset(x: visible.minX, y: visible.minY)
                                                .allowsHitTesting(false)
                                                .guideFocus(true, outline: false)
                                        }
                                    }
                                    .allowsHitTesting(false)
                                }
                            }
                    } else if error == nil {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        Spacer()
                    }
                    if let website {
                        if webFailed {
                            ContentUnavailableView("Unable to load this site", systemImage: "wifi.exclamationmark",
                                                   description: Text("Tap Reader to continue offline."))
                        } else {
                            WebViewContainer(webView: website)
                        }
                    } else {
                        bookmarkControls
                    }
                }
                .overlay(alignment: .top) {
                    if let error {
                        errorBanner(error)
                    }
                }
            }
            .guideSpotlight(currentCue)
        }
        .sheet(item: $draft, onDismiss: {
            if step == .snippet && selectedText.isEmpty { step = .select }
        }) { item in
            AddBookmarkSheet(draft: item) { saved in
                guard saved.isSnippet else { return }
                step = .finished
                selectedText = ""
                reader?.evaluateJavaScript("window.CSS?.highlights?.delete('practice'); window.getSelection()?.removeAllRanges()")
            }
        }
        .sheet(item: $editing) { item in
            AddBookmarkSheet(existingBookmark: item) { _ in step = .select }
        }
        .task { await prepareReader() }
        .onChange(of: selectedText) { _, text in
            guard website == nil, draft == nil,
                  step == .select || step == .snippet || (step == .save && !text.isEmpty) else { return }
            if !text.isEmpty { error = nil }
            step = text.isEmpty ? .select : .snippet
        }
        .onChange(of: step) { _, next in
            let isSelecting = (next == .select)
            if !isSelecting {
                selectTargetRect = nil
            }
            let highlight = isSelecting ? "true" : "false"
            reader?.evaluateJavaScript(
                "document.querySelector('.chroma-body')?.classList.toggle('practice-select', \(highlight));"
                + (isSelecting ? " window.__chromaReportSelectTarget?.(true);" : "")
            )
            if isSelecting {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(250))
                    guard step == .select, selectTargetRect == nil else { return }
                    _ = try? await reader?.evaluateJavaScript("window.__chromaReportSelectTarget?.(true);")
                }
            }
            AccessibilityNotification.Announcement(next.hint).post()
        }
        .onDisappear {
            pageDelegate.failed = nil
            website?.stopLoading()
            let controller = reader?.configuration.userContentController
            controller?.removeScriptMessageHandler(forName: "chromaSelection")
            controller?.removeScriptMessageHandler(forName: "chromaGuideRect")
            reader?.onSaveSnippet = nil
            reader?.hasSelectedText = nil
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(ChromaPalette.coral)
            Text(message)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                error = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.bold())
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss error")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: ChromaRadius.m))
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            Label(website == nil ? "Reader" : "Web", systemImage: website == nil ? "doc.text" : "globe")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button(action: translate) {
                if typeSize.isAccessibilitySize {
                    Image(systemName: "character.bubble.fill").accessibilityLabel("Translate")
                } else {
                    Label("Translate", systemImage: "character.bubble.fill")
                }
            }
            .buttonStyle(.bordered)
            .tint(translated ? .green : .accentColor)
            .guideFocus(visibleStep == .translate)
            .disabled(reader == nil || translating || website != nil)
            Button(website == nil ? "Web" : "Reader",
                   systemImage: website == nil ? "globe" : "doc.text.fill", action: switchMode)
                .buttonStyle(.bordered)
                .guideFocus(visibleStep == .web || visibleStep == .reader)
                .disabled(translating || (step == .translate && error == nil))
            Button("Practice Bookmark", systemImage: bookmark == nil ? "bookmark" : "bookmark.fill",
                   action: savePage)
                .labelStyle(.iconOnly)
                .frame(minWidth: 36, minHeight: 40)
                .guideFocus(visibleStep == .save)
                .disabled(website != nil || step == .translate || step == .web || step == .reader)
        }
        .font(.subheadline.weight(.medium))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var bookmarkControls: some View {
        if step == .tag, let bookmark {
            QuickBookmarkTagBar(
                bookmark: bookmark, headline: "Saved to Bookmarks",
                suggestedTags: QuickBookmarkHelper.suggestedTags(profileID: profiles.activeProfileID, in: context),
                showRemoveButton: true,
                highlightSuggestedTag: true,
                onToggleTag: { tag in
                    QuickBookmarkHelper.toggleTag(tag, on: bookmark, in: context)
                    step = .select
                },
                onEditMore: { editing = bookmark },
                onRemove: {
                    context.delete(bookmark)
                    try? context.save()
                    self.bookmark = nil
                    step = .save
                },
                onDismiss: { step = .select }
            )
            .padding()
        } else if step == .snippet && !selectedText.isEmpty {
            VStack(spacing: 10) {
                Text(selectedText).font(.subheadline).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 9)
                    .overlay(alignment: .leading) { Rectangle().fill(Color.accentColor).frame(width: 3) }
                Button("Save Snippet", systemImage: "quote.bubble.fill", action: captureSelection)
                    .buttonStyle(.borderedProminent)
                    .guideFocus(true)
            }
            .padding()
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: ChromaRadius.l))
            .padding()
        } else if step == .finished {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Snippet saved")
                        .font(.subheadline.weight(.semibold))
                    Text("Find it from the sidebar")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: onSidebar) {
                    Label("Sidebar", systemImage: "arrow.right")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityLabel("Find in Sidebar")
                .guideFocus(true)
            }
            .padding()
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: ChromaRadius.l))
            .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
            .padding()
        }
    }

    private func prepareReader() async {
        guard reader == nil else { return }
        if startWithSave { step = .save }
        do {
            let html = try story.readerHTML(settings: settings)
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            let controller = config.userContentController
            controller.addUserScript(WKUserScript(source: BrowserSession.selectionObserverScriptSource,
                                                  injectionTime: .atDocumentEnd, forMainFrameOnly: true))
            controller.addUserScript(WKUserScript(source: Self.selectRectObserverScript,
                                                  injectionTime: .atDocumentEnd, forMainFrameOnly: true))
            controller.add(WeakScriptMessageHandler { [selection = $selectedText] message in
                selection.wrappedValue = message.body as? String ?? ""
            }, name: "chromaSelection")
            controller.add(WeakScriptMessageHandler { [rectBinding = $selectTargetRect] message in
                guard let dict = message.body as? [String: Double],
                      let x = dict["x"], let y = dict["y"],
                      let w = dict["w"], let h = dict["h"],
                      w > 1, h > 1 else {
                    rectBinding.wrappedValue = nil
                    return
                }
                rectBinding.wrappedValue = CGRect(x: x, y: y, width: w, height: h)
            }, name: "chromaGuideRect")
            let page = ChromaWebView(frame: .zero, configuration: config)
            page.hasSelectedText = { [selection = $selectedText] in !selection.wrappedValue.isEmpty }
            page.onSaveSnippet = captureSelection
            page.loadHTMLString(html, baseURL: nil)
            reader = page
            #if DEBUG
            if CommandLine.arguments.contains("--sim-guide-translate") {
                try await Task.sleep(for: .seconds(1))
                translate()
            }
            #endif
        } catch {
            self.error = "Sample unavailable. Choose Web to read the original."
        }
    }

    private func savePage() {
        if bookmark == nil {
            bookmark = QuickBookmarkHelper.upsertPageBookmark(
                url: story.url.absoluteString, title: story.title, sourceName: story.source,
                profileID: profiles.activeProfileID, in: context
            )
        }
        step = .tag
    }

    private func selectExample() {
        Task {
            let script = """
            const p = document.querySelector('.chroma-body p');
            if (!p?.firstChild) return '';
            p.scrollIntoView({block: 'center'});
            const node = p.firstChild;
            const r = document.createRange();
            r.setStart(node, 0);
            const end = node.textContent.search(/[.!?](?:\\s|$)/);
            r.setEnd(node, end < 0 ? node.textContent.length : end + 1);
            const selection = window.getSelection();
            selection.removeAllRanges();
            selection.addRange(r);
            if (window.CSS?.highlights && window.Highlight) {
              CSS.highlights.set('practice', new Highlight(r.cloneRange()));
              document.addEventListener('pointerdown', () => {
                CSS.highlights.delete('practice');
              }, {once: true});
            }
            return selection.toString().trim();
            """
            guard let text = try? await reader?.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page) as? String,
                  !text.isEmpty else {
                error = "Select some text in the article to continue."
                return
            }
            selectedText = text
            step = .snippet
        }
    }

    private func captureSelection() {
        let snapshot = selectedText
        Task {
            let current = try? await reader?.evaluateJavaScript("window.getSelection()?.toString()?.trim()") as? String
            let text = current?.nilIfEmpty ?? snapshot
            guard !text.isEmpty else { step = .select; return }
            draft = BookmarkDraft(url: story.url.absoluteString, title: story.title,
                                  sourceName: story.source, snippetText: String(text.prefix(20000)), isSnippetMode: true)
        }
    }

    private func translate() {
        guard let reader, !translating else { return }
        translating = true
        Task {
            defer { translating = false }
            do {
                let active = try await reader.callAsyncJavaScript(
                    "const status = await guide.toggle(); return status.active && status.translatedCount > 0;",
                    arguments: [:], in: nil, contentWorld: .page
                ) as? Bool
                translated = active == true
                error = nil
                if step == .translate || step == .web {
                    step = translated ? .web : .translate
                }
            } catch {
                self.error = "The sample is still loading. Try Translate again or open Web."
            }
        }
    }

    private func finishReading() {
        step = .save
    }

    private func switchMode() {
        error = nil
        if let website {
            pageDelegate.failed = nil
            website.stopLoading()
            self.website = nil
            if step == .reader { finishReading() }
        } else {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            let page = WKWebView(frame: .zero, configuration: config)
            webFailed = false
            pageDelegate.failed = { [binding = $webFailed] in binding.wrappedValue = true }
            page.navigationDelegate = pageDelegate
            page.load(URLRequest(url: story.url))
            website = page
            if step == .web || step == .translate { step = .reader }
        }
    }
}
