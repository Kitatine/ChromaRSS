import SwiftUI
import SwiftData

@main
struct ChromaRSSApp: App {
    @State private var settings: AppSettings
    @State private var extensionManager: ExtensionManager
    @State private var syncService = FeedSyncService()
    @State private var profileManager: ProfileManager
    private let screenshotOutputDir: String?

    init() {
        let args = CommandLine.arguments
        let outputDir: String?
        if let idx = args.firstIndex(of: "--capture-screenshots"), idx + 1 < args.count {
            outputDir = args[idx + 1]
        } else {
            outputDir = nil
        }
        screenshotOutputDir = outputDir

        let s = AppSettings()
        _settings = State(initialValue: s)
        _extensionManager = State(initialValue: ExtensionManager(settings: s))
        _profileManager = State(initialValue: ProfileManager(inMemoryOnly: outputDir != nil))
    }

    var body: some Scene {
        WindowGroup {
            Group {
                #if os(macOS)
                if let outputDir = screenshotOutputDir {
                    ScreenshotHarnessView(outputDir: outputDir)
                        .modelContainer(profileManager.activeContainer)
                } else {
                    RootTabView()
                        .frame(minWidth: 960, minHeight: 680)
                        .id(profileManager.activeProfileID)
                        .modelContainer(profileManager.activeContainer)
                        .task(id: profileManager.activeProfileID) {
                            syncService.lastError = nil
                            await syncService.bootstrapFeedsIfNeeded(
                                settings: settings,
                                allowStarterSeed: profileManager.activeProfile.isDefault,
                                in: profileManager.activeContainer.mainContext
                            )
                        }
                }
                #else
                RootTabView()
                    .id(profileManager.activeProfileID)
                    .modelContainer(profileManager.activeContainer)
                    .task(id: profileManager.activeProfileID) {
                        syncService.lastError = nil
                        await syncService.bootstrapFeedsIfNeeded(
                            settings: settings,
                            allowStarterSeed: profileManager.activeProfile.isDefault,
                            in: profileManager.activeContainer.mainContext
                        )
                    }
                #endif
            }
            .task {
                LocalMCPServer.shared.configure(
                    settings: settings,
                    profileManager: profileManager,
                    syncService: syncService
                )
                await extensionManager.bootstrap()
                await extensionManager.runSimulatorHooksIfNeeded()
            }
            .onChange(of: settings.mcpBridgeEnabled) { _, _ in
                LocalMCPServer.shared.syncLifecycle()
            }
            .onChange(of: settings.mcpBridgePort) { _, _ in
                LocalMCPServer.shared.stop()
                LocalMCPServer.shared.syncLifecycle()
            }
            .onChange(of: settings.mcpAuthToken) { _, _ in
                LocalMCPServer.shared.writeDiscoveryFileIfReady()
            }
            .environment(settings)
            .environment(extensionManager)
            .environment(syncService)
            .environment(profileManager)
            .environment(LocalMCPServer.shared)
            .environment(\.chromaTheme, settings.readerTheme)
            .environment(\.chromaHeadlineDesign, settings.headlineDesign)
            .environment(\.chromaSurfaceStyle, settings.surfaceStyle)
            .environment(\.chromaAccent, settings.accentStyle)
            .tint(settings.accentStyle.color)
        }
    }
}
