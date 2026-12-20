import SwiftUI
import SwiftData
import WebKit
import ChromaRSSCore

struct SettingsView: View {
    var embedsNavigationStack: Bool = true

    @Environment(AppSettings.self) private var settings
    @Environment(ExtensionManager.self) private var manager
    @Environment(FeedSyncService.self) private var sync
    @Environment(ProfileManager.self) private var profileManager
    @Environment(\.chromaTheme) private var theme
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Feed.title) private var allFeeds: [Feed]

    private var feeds: [Feed] {
        let pid = profileManager.activeProfileID
        return allFeeds.filter { $0.profileID == pid }
    }

    @State private var importing = false
    @State private var exporting = false
    @State private var exportDoc = OPMLDocument(text: "")
    @State private var message: String?

    var body: some View {
        @Bindable var settings = settings
        if embedsNavigationStack {
            NavigationStack {
                settingsContent(settings: settings)
            }
        } else {
            settingsContent(settings: settings)
        }
    }

    private func settingsContent(settings: AppSettings) -> some View {
        @Bindable var settings = settings
        return ScrollViewReader { proxy in
                Form {
                Section {
                    HStack(spacing: ChromaSpacing.s) {
                        ProfileAvatarView(profile: profileManager.activeProfile, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(profileManager.activeProfile.name)
                                    .font(.headline)
                                Text("Active")
                                    .font(.caption2.bold())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(profileManager.activeProfile.accentStyle.color, in: Capsule())
                            }
                            Text("\(feeds.count) feed(s) in this profile · \(profileManager.profiles.count) profile(s) total")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Button {
                        profileManager.presentedSheetMode = .manage
                    } label: {
                        Label("Switch or Manage Profiles…", systemImage: "person.2.fill")
                    }
                    Button {
                        profileManager.presentedSheetMode = .createBlank
                    } label: {
                        Label("New Blank Profile…", systemImage: "person.crop.circle.badge.plus")
                    }
                    Button {
                        profileManager.isShowingOnboarding = true
                    } label: {
                        Label("Browse Preset Profiles…", systemImage: "sparkles.rectangle.stack")
                    }
                } header: {
                    Text("Reading Profiles")
                } footer: {
                    Text("Each profile has its own separate feeds and folders. Chrome extensions stay shared across all profiles.")
                }

                Section("Surface Material & Accent") {
                    surfaceStyleStudio(settings: settings)
                    accentColorStudio(settings: settings)
                }
                Section("Appearance & Layout") {
                    Picker("Stream Layout", selection: $settings.streamLayout) {
                        ForEach(StreamLayoutMode.allCases) { mode in
                            Label(mode.title, systemImage: mode.systemImage).tag(mode)
                        }
                    }
                    Picker("Headline Typography", selection: $settings.headlineDesign) {
                        ForEach(HeadlineDesign.allCases) { design in
                            Text(design.title).tag(design)
                        }
                    }
                    Picker("Reading Theme", selection: $settings.readerTheme) {
                        ForEach(ReaderTheme.allCases) { item in
                            Label(item.title, systemImage: item.systemImage).tag(item)
                        }
                    }
                }
                Section {
                    Toggle("Auto-translate articles in Native Reader", isOn: $settings.autoTranslateInReader)
                    Stepper(value: $settings.readerFontScale, in: 0.8...1.5, step: 0.1) {
                        HStack {
                            Text("Reader Text Size")
                            Spacer()
                            Text("\(Int(settings.readerFontScale * 100))%")
                                .foregroundStyle(.secondary)
                        }
                    }
                    Picker("Resume Reading Progress", selection: $settings.readingProgressRetention) {
                        ForEach(ReadingProgressRetention.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    if ReadingProgressStore.shared.hasSavedProgress {
                        Button(role: .destructive) {
                            ReadingProgressStore.shared.clearAll()
                            message = "Cleared saved reading positions."
                        } label: {
                            HStack {
                                Text("Clear Saved Reading Progress")
                                Spacer()
                                Text(ReadingProgressStore.shared.entryCountSummary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Toggle("Open articles in extension browser (fallback)", isOn: $settings.defaultOpenInExtensionBrowser)
                } header: {
                    Text("Reading")
                } footer: {
                    Text("Articles open in the Native Immersive Reader with Chrome extensions active inline. Scroll positions and feed resume cards stay lightweight in metadata only and auto-expire after \(settings.readingProgressRetention.title.lowercased()).")
                }
                Section {
                    Toggle("Auto-grant extension permissions", isOn: $settings.autoGrantExtensionPermissions)
                    Button("Restore Built-in Helper Extension") { Task { await manager.restoreBundledExtension() } }
                } header: {
                    Text("Chrome Extensions")
                } footer: {
                    Text("Granting access to all websites lets translation extensions activate automatically without prompts.")
                }
                Section("Subscriptions") {
                    Button("Import OPML…") { importing = true }
                    Button("Export OPML…") {
                        exportDoc = OPMLDocument(text: sync.exportOPML(feeds: feeds))
                        exporting = true
                    }
                    .disabled(feeds.isEmpty)
                }
                Section {
                    TextField("https://rsshub.rssforever.com", text: $settings.rssHubInstanceURL)
                        .chromaURLField()
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: ChromaSpacing.xs) {
                            ForEach(RSSHubResolver.publicInstancePresets) { preset in
                                let isSelected = RSSHubResolver.normalizedBaseURL(settings.rssHubInstanceURL)?.absoluteString == preset.url
                                Button(preset.name) {
                                    settings.rssHubInstanceURL = preset.url
                                }
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .chromaPillSurface(theme: theme, isSelected: isSelected)
                                .buttonStyle(.plain)
                            }
                            Button("Reset") {
                                settings.rssHubInstanceURL = RSSHubResolver.defaultInstanceURL
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .chromaPillSurface(theme: theme, isSelected: false)
                            .buttonStyle(.plain)
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("RSSHub Instance")
                } footer: {
                    Text("Feeds using rsshub:// routes resolve through this server and automatically fail over across healthy public mirrors if a public host blocks requests. Custom self-hosted instances stay private without failover.")
                }
                .id("rsshubSection")
                mcpIntegrationSection(settings: settings)
                .id("mcpSection")
                Section {
                    Button("Clear Website Cache") {
                        Task {
                            let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache]
                            await WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast)
                            message = "Website cache cleared. Extension settings were kept."
                        }
                    }
                }
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .onAppear {
                    if CommandLine.arguments.contains("--sim-scroll-rsshub") {
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(150))
                            proxy.scrollTo("rsshubSection", anchor: .center)
                        }
                    } else if CommandLine.arguments.contains("--sim-scroll-mcp") {
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(250))
                            proxy.scrollTo("mcpSection", anchor: .center)
                        }
                    }
                }
            }
            .chromaCanvasBackground()
            .navigationTitle("Settings")
            .fileImporter(isPresented: $importing, allowedContentTypes: [.xml, .plainText, .data]) { result in
                Task { await importOPML(result) }
            }
            .fileExporter(isPresented: $exporting, document: exportDoc, contentType: .xml,
                          defaultFilename: "ChromaRSS-Subscriptions.opml") { _ in }
            .alert("ChromaRSS", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(message ?? "") }
    }

    private func surfaceStyleStudio(settings: AppSettings) -> some View {
        VStack(alignment: .leading, spacing: ChromaSpacing.s) {
            Text("Card & Glass Style")
                .font(.subheadline.weight(.medium))

            HStack(spacing: ChromaSpacing.xs) {
                ForEach(SurfaceStyle.allCases) { style in
                    let isSelected = settings.surfaceStyle == style
                    Button {
                        withAnimation(.snappy(duration: 0.22)) {
                            settings.surfaceStyle = style
                        }
                    } label: {
                        VStack(spacing: 6) {
                            surfaceMiniPreview(style: style, accent: settings.accentStyle)
                            Text(style.title)
                                .font(.caption.weight(isSelected ? .bold : .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.caption)
                                .foregroundStyle(isSelected ? settings.accentStyle.color : Color.secondary.opacity(0.45))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 6)
                        .background(
                            isSelected ? settings.accentStyle.color.opacity(0.10) : theme.elevatedColor.opacity(0.55),
                            in: RoundedRectangle(cornerRadius: ChromaRadius.m)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: ChromaRadius.m)
                                .strokeBorder(isSelected ? settings.accentStyle.color : theme.borderColor,
                                              lineWidth: isSelected ? 1.5 : 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func surfaceMiniPreview(style: SurfaceStyle, accent: AccentStyle) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(theme.canvasColor)
            if style != .solid {
                Circle()
                    .fill(accent.color.opacity(0.45))
                    .frame(width: 28, height: 28)
                    .blur(radius: 6)
                    .offset(x: -14, y: -8)
                Circle()
                    .fill(accent.secondaryColor.opacity(0.40))
                    .frame(width: 24, height: 24)
                    .blur(radius: 6)
                    .offset(x: 14, y: 10)
            }
            Group {
                switch style {
                case .liquidGlass:
                    RoundedRectangle(cornerRadius: 6)
                        .fill(.ultraThinMaterial)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(Color.white.opacity(0.8), lineWidth: 1)
                        )
                case .frostedGlass:
                    RoundedRectangle(cornerRadius: 6)
                        .fill(.regularMaterial)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(Color.white.opacity(0.45), lineWidth: 1)
                        )
                case .solid:
                    RoundedRectangle(cornerRadius: 6)
                        .fill(theme.surfaceColor)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(theme.borderColor, lineWidth: 1)
                        )
                }
            }
            .padding(7)

            Image(systemName: style.systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(style == .solid ? AnyShapeStyle(.secondary) : AnyShapeStyle(accent.color))
        }
        .frame(height: 48)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func accentColorStudio(settings: AppSettings) -> some View {
        HStack(spacing: ChromaSpacing.s) {
            Text("Accent Tint")
                .font(.subheadline.weight(.medium))
            Spacer()
            HStack(spacing: 10) {
                ForEach(AccentStyle.allCases) { accent in
                    let isSelected = settings.accentStyle == accent
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            settings.accentStyle = accent
                        }
                    } label: {
                        Circle()
                            .fill(LinearGradient(colors: [accent.color, accent.secondaryColor],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 24, height: 24)
                            .overlay {
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.caption2.bold())
                                        .foregroundStyle(.white)
                                }
                            }
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.primary.opacity(isSelected ? 0.35 : 0.12), lineWidth: isSelected ? 2 : 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(accent.title) Accent")
                }
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func mcpIntegrationSection(settings: AppSettings) -> some View {
        @Bindable var bindableSettings = settings
        let mcpServer = LocalMCPServer.shared

        Section {
            Toggle("Local MCP & AI Bridge", isOn: $bindableSettings.mcpBridgeEnabled)

            HStack(spacing: ChromaSpacing.s) {
                Circle()
                    .fill(mcpServer.isRunning ? Color.green : Color.secondary.opacity(0.45))
                    .frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        mcpServer.isRunning
                            ? "Listening on 127.0.0.1:\(mcpServer.listeningPort)"
                            : (mcpServer.lastError ?? "Bridge stopped")
                    )
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(mcpServer.lastError != nil ? Color.red : Color.primary)

                    Text("MCP: \(mcpServer.mcpEndpointURLString)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Text("v2025-03-26")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Bearer Token")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(maskedToken(settings.mcpAuthToken))
                        .font(.caption.monospaced())
                }
                Spacer()
                Button("Copy Token") {
                    ChromaClipboard.copy(settings.mcpAuthToken)
                    message = "Copied MCP Bearer token to clipboard."
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .chromaPillSurface(theme: theme, isSelected: false)
                .buttonStyle(.plain)

                Button("Rotate") {
                    settings.regenerateMCPAuthToken()
                    message = "Generated a new MCP Bearer token. Update external AI clients."
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .chromaPillSurface(theme: theme, isSelected: false)
                .buttonStyle(.plain)
            }

            Button {
                ChromaClipboard.copy(mcpServer.claudeGeminiMCPConfigJSON())
                message = "Copied Claude / Gemini / Antigravity MCP config JSON to clipboard."
            } label: {
                Label("Copy Claude / Gemini MCP JSON", systemImage: "curlybraces.square")
            }

            Button {
                ChromaClipboard.copy(mcpServer.openAPIURLString)
                message = "Copied OpenAPI 3.1 schema URL (\(mcpServer.openAPIURLString)) to clipboard."
            } label: {
                Label("Copy ChatGPT OpenAPI URL", systemImage: "network")
            }
        } header: {
            Text("AI & MCP Integration")
        } footer: {
            Text("Exposes your profiles, RSS/RSSHub feeds, unread articles, full reader text, bookmarks, and write actions to Claude, Gemini, Antigravity, and ChatGPT over loopback HTTP + OpenAPI 3.1.")
        }
    }

    private func maskedToken(_ token: String) -> String {
        guard token.count > 12 else { return token }
        return "\(token.prefix(8))••••••••\(token.suffix(4))"
    }

    private func importOPML(_ result: Result<URL, Error>) async {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            let n = try await sync.importOPML(
                data: data,
                preferExtensionBrowser: settings.defaultOpenInExtensionBrowser,
                profileID: profileManager.activeProfileID,
                in: modelContext
            )
            message = "Imported \(n) new feed(s)."
        } catch {
            message = error.localizedDescription
        }
    }
}

#Preview {
    SettingsView()
        .chromaPreviewEnvironment()
}
