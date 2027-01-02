import SwiftUI
import SwiftData
import WebKit
import ChromaRSSCore

struct SettingsView: View {
    var embedsNavigationStack: Bool = true

    @Environment(AppSettings.self) private var settings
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
    @State private var importingBackup = false
    @State private var exportingBackup = false
    @State private var backupExportDoc = ChromaBackupDocument()
    @State private var confirmRestoreAutoBackup = false
    @State private var pickingCloudFolder = false
    @State private var confirmRestoreCloudBackup = false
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
                    ReplayReadingGuideButton()
                    ExploreToolsButton()
                }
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

                Section("Appearance & Layout") {
                    DisclosureGroup("Surface Material & Accent") {
                        surfaceStyleStudio(settings: settings)
                        accentColorStudio(settings: settings)
                    }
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
                } header: {
                    Text("Reading")
                } footer: {
                    Text("Articles open in the Native Immersive Reader with Chrome extensions active inline. Scroll positions and feed resume cards stay lightweight in metadata only and auto-expire after \(settings.readingProgressRetention.title.lowercased()).")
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
                backupAndStorageSection()
                .id("backupStorageSection")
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
                    } else if CommandLine.arguments.contains("--sim-scroll-storage") {
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(250))
                            proxy.scrollTo("backupStorageSection", anchor: .center)
                        }
                    }
                }
            }
            .chromaCanvasBackground()
            .navigationTitle("Settings")
            .task {
                WorkspaceBackupService.shared.refreshMetadata()
                await WorkspaceBackupService.shared.refreshCloudMetadata()
                _ = await StorageMaintenanceService.shared.measureStorageUsage()
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.xml, .plainText, .data]) { result in
                Task { await importOPML(result) }
            }
            .fileExporter(isPresented: $exporting, document: exportDoc, contentType: .xml,
                          defaultFilename: "ChromaRSS-Subscriptions.opml") { _ in }
            .background {
                Color.clear
                    .fileImporter(isPresented: $importingBackup, allowedContentTypes: [.json]) { result in
                        Task { await importBackupJSON(result) }
                    }
                    .fileExporter(
                        isPresented: $exportingBackup,
                        document: backupExportDoc,
                        contentType: .json,
                        defaultFilename: backupExportFilename()
                    ) { result in
                        if case .failure(let error) = result {
                            message = error.localizedDescription
                        }
                    }
            }
            .background {
                Color.clear
                    .fileImporter(isPresented: $pickingCloudFolder, allowedContentTypes: [.folder]) { result in
                        Task { await selectCloudBackupFolder(result) }
                    }
            }
            .confirmationDialog(
                "Restore Latest Auto-Backup?",
                isPresented: $confirmRestoreAutoBackup,
                titleVisibility: .visible
            ) {
                Button("Merge & Restore") {
                    restoreLatestAutoBackup()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Missing profiles, feeds, and bookmarks will be restored without deleting or duplicating current data.")
            }
            .confirmationDialog(
                "Restore Latest Cloud Backup?",
                isPresented: $confirmRestoreCloudBackup,
                titleVisibility: .visible
            ) {
                Button("Merge & Restore") {
                    Task { await restoreLatestCloudBackup() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Missing profiles, feeds, and bookmarks from your connected cloud folder will be restored without deleting or duplicating current data.")
            }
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

    @ViewBuilder
    private func backupAndStorageSection() -> some View {
        let backupService = WorkspaceBackupService.shared
        let storageService = StorageMaintenanceService.shared

        Section {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Automatic Metadata Backup")
                        .font(.subheadline.weight(.medium))
                    if let lastDate = backupService.lastAutoBackupDate {
                        Text("\(lastDate.formatted(date: .abbreviated, time: .shortened)) · \(backupService.autoBackupCount) snapshot(s) · \(formatBytes(backupService.autoBackupTotalBytes))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Not backed up yet")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName: backupService.autoBackupCount > 0 ? "checkmark.shield.fill" : "clock")
                    .foregroundStyle(backupService.autoBackupCount > 0 ? Color.green : Color.secondary)
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cloud Auto-Backup (iCloud Drive)")
                        .font(.subheadline.weight(.medium))
                    if backupService.isCloudSyncConfigured {
                        if let cloudDate = backupService.cloudLastBackupDate, backupService.cloudBackupCount > 0 {
                            Text("Folder: \(backupService.cloudFolderDisplayLabel) · \(cloudDate.formatted(date: .abbreviated, time: .shortened)) · \(backupService.cloudBackupCount) snapshot(s) · \(formatBytes(backupService.cloudBackupTotalBytes))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Folder: \(backupService.cloudFolderDisplayLabel) · Waiting for first backup")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("Off (Local Only) — Pick an iCloud Drive folder to auto-sync across reinstalls & devices.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let cloudErr = backupService.lastCloudSyncError {
                        Text(cloudErr)
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }
                }
                Spacer()
                Image(systemName: backupService.isCloudSyncConfigured ? "icloud.fill" : "icloud.slash")
                    .foregroundStyle(
                        backupService.isCloudSyncConfigured
                            ? (backupService.cloudBackupCount > 0 ? Color.green : theme.canvasColor == .black ? Color.cyan : Color.blue)
                            : Color.secondary
                    )
            }

            Button {
                pickingCloudFolder = true
            } label: {
                Label(
                    backupService.cloudFolderName != nil
                        ? "Change Cloud Folder…"
                        : "Choose iCloud Drive Folder…",
                    systemImage: "folder.badge.plus"
                )
            }

            if backupService.isCloudSyncConfigured {
                Button {
                    confirmRestoreCloudBackup = true
                } label: {
                    Label("Restore Latest Cloud Backup", systemImage: "icloud.and.arrow.down")
                }
                .disabled(backupService.cloudBackupCount == 0)
            }

            if backupService.cloudFolderName != nil {
                Button(role: .destructive) {
                    backupService.clearCloudSyncFolder()
                    message = "Disconnected cloud backup folder. Existing backup files in iCloud Drive were kept."
                } label: {
                    Label("Disconnect Cloud Folder", systemImage: "icloud.slash")
                }
            }

            Button {
                let saved = backupService.createAutoBackupIfNeeded(
                    profileManager: profileManager,
                    in: modelContext,
                    reason: .manual
                )
                Task {
                    _ = await storageService.measureStorageUsage()
                }
                message = saved
                    ? "Saved a new local backup snapshot."
                    : "Unable to create backup snapshot in preview/in-memory mode."
            } label: {
                Label("Back Up Now", systemImage: "arrow.clockwise.circle")
            }

            Button {
                do {
                    let data = try backupService.exportJSONData(
                        profileManager: profileManager,
                        in: modelContext
                    )
                    backupExportDoc = ChromaBackupDocument(data: data)
                    exportingBackup = true
                } catch {
                    message = error.localizedDescription
                }
            } label: {
                Label("Export Full Backup (JSON)…", systemImage: "square.and.arrow.up")
            }

            Button {
                importingBackup = true
            } label: {
                Label("Restore from Backup (JSON)…", systemImage: "square.and.arrow.down")
            }

            Button {
                confirmRestoreAutoBackup = true
            } label: {
                Label("Restore Latest Auto-Backup", systemImage: "clock.arrow.circlepath")
            }
            .disabled(backupService.autoBackupCount == 0)

            if let breakdown = storageService.breakdown {
                storageMetricRow("Database", bytes: breakdown.databaseBytes)
                storageMetricRow("Auto-Backups", bytes: breakdown.autoBackupsBytes)
                storageMetricRow("Web & Image Caches", bytes: breakdown.cachesBytes)
                storageMetricRow("Total Managed Storage", bytes: breakdown.totalBytes, emphasized: true)
            } else {
                HStack {
                    Text("Calculating storage usage…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    ProgressView()
                        .controlSize(.small)
                }
            }

            Button {
                Task {
                    let freed = await storageService.cleanCachesNow(
                        profileManager: profileManager,
                        in: modelContext
                    )
                    message = freed > 0
                        ? "Cleaned caches and reclaimed \(formatBytes(freed)). Logins, extensions, feeds, bookmarks, and backups were kept."
                        : "Caches are already clean. Logins, extensions, feeds, bookmarks, and backups were kept."
                }
            } label: {
                HStack {
                    Label("Clean Caches Now", systemImage: "trash")
                    if storageService.isCleaning {
                        Spacer()
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(storageService.isCleaning)
        } header: {
            Text("Backup & Storage")
        } footer: {
            Text("Both local storage and the optional iCloud Drive folder keep up to 5 rolling metadata snapshots (≤ 5 MB) of profiles, feeds, and bookmarks (with tags, notes, and snippets). Only ChromaRSS-created snapshots are managed; unrelated files in your folder are never touched. WebKit and image caches auto-trim over 150 MB or every 7 days.")
        }
    }

    private func storageMetricRow(_ label: String, bytes: Int64, emphasized: Bool = false) -> some View {
        HStack {
            Text(label)
                .font(emphasized ? .subheadline.weight(.semibold) : .subheadline)
                .foregroundStyle(emphasized ? Color.primary : Color.secondary)
            Spacer()
            Text(formatBytes(bytes))
                .font(emphasized ? .subheadline.monospacedDigit().weight(.semibold) : .caption.monospacedDigit())
                .foregroundStyle(emphasized ? Color.primary : Color.secondary)
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    private func backupExportFilename() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return "ChromaRSS-Backup-\(formatter.string(from: Date())).json"
    }

    private func restoreLatestAutoBackup() {
        do {
            let summary = try WorkspaceBackupService.shared.restoreLatestAutoBackup(
                into: profileManager,
                in: modelContext
            )
            message = "Restored \(summary.profilesRestored) profile(s), \(summary.feedsRestored) feed(s), and \(summary.bookmarksRestored) bookmark(s)."
        } catch {
            message = error.localizedDescription
        }
    }

    private func selectCloudBackupFolder(_ result: Result<URL, Error>) async {
        do {
            let url = try result.get()
            try await WorkspaceBackupService.shared.setCloudSyncFolder(
                url,
                profileManager: profileManager,
                in: modelContext
            )
            message = "Connected \"\(WorkspaceBackupService.shared.cloudFolderDisplayLabel)\" for automatic cloud backup (max 5 snapshots, ≤ 5 MB)."
        } catch {
            message = error.localizedDescription
        }
    }

    private func restoreLatestCloudBackup() async {
        do {
            let summary = try await WorkspaceBackupService.shared.restoreLatestCloudBackup(
                into: profileManager,
                in: modelContext
            )
            message = "Restored \(summary.profilesRestored) profile(s), \(summary.feedsRestored) feed(s), and \(summary.bookmarksRestored) bookmark(s) from cloud backup."
        } catch {
            message = error.localizedDescription
        }
    }

    private func importBackupJSON(_ result: Result<URL, Error>) async {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            let summary = try WorkspaceBackupService.shared.restore(
                from: data,
                into: profileManager,
                in: modelContext
            )
            message = "Restored \(summary.profilesRestored) profile(s), \(summary.feedsRestored) feed(s), and \(summary.bookmarksRestored) bookmark(s)."
        } catch {
            message = error.localizedDescription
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

private struct ExploreToolsButton: View {
    @State private var showing = false
    @State private var activity = false
    @Environment(AppSettings.self) private var settings
    @Environment(ExtensionManager.self) private var manager

    var body: some View {
        Button { showing = true } label: {
            Label("Explore", systemImage: "sparkles")
        }
        .sheet(isPresented: $showing) {
            NavigationStack {
                tools
                    .navigationTitle("Explore")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showing = false }
                        }
                    }
            }
            #if os(macOS)
            .frame(minWidth: 540, minHeight: 540)
            #endif
        }
    }

    private var tools: some View {
        @Bindable var settings = settings
        return Form {
            Section {
                ReplayReadingGuideButton()
                Toggle("Show Translate in Reader", isOn: $settings.showTranslation)
                if settings.showTranslation {
                    NavigationLink("Manage Translation Extensions") { ExtensionManagerView(embedsNavigationStack: false) }
                    Toggle("Auto-translate in Native Reader", isOn: $settings.autoTranslateInReader)
                }
            } header: {
                Text("Read across languages")
            } footer: {
                Text("Choose Translate in an article. The built-in helper sends text to Google Translate or MyMemory for English–Chinese translation. Web opens the original site in the app.")
            }

            Section {
                Toggle("Show Reading Heatmap", isOn: $settings.showReadingActivity)
                if settings.showReadingActivity {
                    Button("View Reading Activity") { activity = true }
                        .sheet(isPresented: $activity) { ReadingHeatmapSheet() }
                }
            } footer: {
                Text("Open the heatmap from the sidebar and select a day to review your reading.")
            }

            Section {
                Toggle("Show Plugin Controls", isOn: $settings.showPlugins)
                if settings.showPlugins {
                    NavigationLink("Manage Chrome Plugins") { ExtensionManagerView(embedsNavigationStack: false) }
                    Toggle("Open articles in extension browser (fallback)", isOn: $settings.defaultOpenInExtensionBrowser)
                    Toggle("Auto-grant extension permissions", isOn: $settings.autoGrantExtensionPermissions)
                    Button("Restore Built-in Helper Extension") { Task { await manager.restoreBundledExtension() } }
                }
            } footer: {
                Text("Install a Chrome extension from Plugins in the sidebar. Hiding controls keeps installed plugins running. Auto-grant allows access to all websites.")
            }
        }
        .formStyle(.grouped)
    }
}
