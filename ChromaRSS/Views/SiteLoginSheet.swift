import SwiftUI
import WebKit
import Observation

@MainActor
@Observable
final class SiteLoginController: NSObject, WKNavigationDelegate {
    let webView: WKWebView

    var currentURL: URL
    var isLoading = false
    var canGoBack = false
    var canGoForward = false

    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    init(initialURL: URL) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.allowsBackForwardNavigationGestures = true
        wv.isInspectable = true
        self.webView = wv
        self.currentURL = initialURL
        super.init()

        wv.navigationDelegate = self
        observations = [
            wv.observe(\.url) { [weak self] view, _ in
                Task { @MainActor in
                    if let url = view.url {
                        self?.currentURL = url
                    }
                }
            },
            wv.observe(\.isLoading) { [weak self] view, _ in
                Task { @MainActor in self?.isLoading = view.isLoading }
            },
            wv.observe(\.canGoBack) { [weak self] view, _ in
                Task { @MainActor in self?.canGoBack = view.canGoBack }
            },
            wv.observe(\.canGoForward) { [weak self] view, _ in
                Task { @MainActor in self?.canGoForward = view.canGoForward }
            }
        ]
        wv.load(URLRequest(url: initialURL))
    }

    func goBack() {
        webView.goBack()
    }

    func goForward() {
        webView.goForward()
    }

    func reload() {
        webView.reload()
    }
}

/// Embedded sign-in sheet backed by `WKWebsiteDataStore.default()` so logging in once
/// persists cookies and web storage for automatic reuse in Native Reader & feed refreshes.
struct SiteLoginSheet: View {
    let siteURL: URL
    let siteTitle: String
    var onSignedIn: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaAccent) private var accent

    @State private var controller: SiteLoginController

    init(siteURL: URL, siteTitle: String, onSignedIn: (() -> Void)? = nil) {
        self.siteURL = siteURL
        self.siteTitle = siteTitle
        self.onSignedIn = onSignedIn
        _controller = State(initialValue: SiteLoginController(initialURL: siteURL))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: ChromaSpacing.xs) {
                    Image(systemName: "key.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent.color)
                    Text("Sign in once — ChromaRSS reuses this session to load full articles in Native Reader.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, ChromaSpacing.m)
                .padding(.vertical, ChromaSpacing.xs)
                .background(theme.elevatedColor)

                Divider()

                WebViewContainer(webView: controller.webView)
                    .ignoresSafeArea(edges: .bottom)

                Divider()

                HStack(spacing: ChromaSpacing.m) {
                    Button {
                        controller.goBack()
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(!controller.canGoBack)

                    Button {
                        controller.goForward()
                    } label: {
                        Image(systemName: "chevron.right")
                    }
                    .disabled(!controller.canGoForward)

                    Spacer()

                    Text(controller.currentURL.host ?? siteTitle)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer()

                    if controller.isLoading {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button {
                            controller.reload()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                }
                .padding(.horizontal, ChromaSpacing.m)
                .padding(.vertical, ChromaSpacing.s)
                .background(theme.elevatedColor)
            }
            .navigationTitle("Sign In · \(siteTitle)")
            .chromaInlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        SiteAuthSessionManager.shared.setUsesWebSession(true, for: siteURL)
                        SiteAuthSessionManager.shared.setUsesWebSession(true, for: controller.currentURL)
                        onSignedIn?()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 640, minHeight: 560)
        #else
        .presentationDetents([.large])
        #endif
    }
}
