import SwiftUI
import SwiftData

@main
struct ChromaRSSApp: App {
    @Environment(\.scenePhase) private var scenePhase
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

        StorageMaintenanceService.configureGlobalURLCache()

        let s = AppSettings()
        _settings = State(initialValue: s)
        _extensionManager = State(initialValue: ExtensionManager(settings: s))
        _profileManager = State(initialValue: ProfileManager(inMemoryOnly: outputDir != nil))
    }

    var body: some Scene {
        WindowGroup {
            @Bindable var pm = profileManager
            Group {
                #if os(macOS)
                if let outputDir = screenshotOutputDir {
                    ScreenshotHarnessView(outputDir: outputDir)
                        .modelContainer(profileManager.sharedContainer)
                } else {
                    RootTabView()
                        .frame(minWidth: 960, minHeight: 680)
                        .task(id: profileManager.activeProfileID) {
                            syncService.lastError = nil
                            await syncService.bootstrapFeedsIfNeeded(
                                settings: settings,
                                profileID: profileManager.activeProfileID,
                                allowStarterSeed: profileManager.activeProfile.isDefault,
                                in: profileManager.sharedContainer.mainContext
                            )
                        }
                }
                #else
                RootTabView()
                    .task(id: profileManager.activeProfileID) {
                        syncService.lastError = nil
                        await syncService.bootstrapFeedsIfNeeded(
                            settings: settings,
                            profileID: profileManager.activeProfileID,
                            allowStarterSeed: profileManager.activeProfile.isDefault,
                            in: profileManager.sharedContainer.mainContext
                        )
                    }
                #endif
            }
            .modelContainer(profileManager.sharedContainer)
            #if os(iOS)
            .fullScreenCover(isPresented: $pm.isShowingOnboarding) {
                ProfileOnboardingView(isFirstLaunch: !settings.hasCompletedOnboarding) {
                    refreshActiveProfileFeedsAfterOnboarding()
                }
                .environment(settings)
                .environment(extensionManager)
                .environment(syncService)
                .environment(profileManager)
                .environment(\.chromaTheme, settings.readerTheme)
                .environment(\.chromaHeadlineDesign, settings.headlineDesign)
                .environment(\.chromaSurfaceStyle, settings.surfaceStyle)
                .environment(\.chromaAccent, settings.accentStyle)
                .tint(settings.accentStyle.color)
            }
            #else
            .sheet(isPresented: $pm.isShowingOnboarding) {
                ProfileOnboardingView(isFirstLaunch: !settings.hasCompletedOnboarding) {
                    refreshActiveProfileFeedsAfterOnboarding()
                }
                .environment(settings)
                .environment(extensionManager)
                .environment(syncService)
                .environment(profileManager)
                .environment(\.chromaTheme, settings.readerTheme)
                .environment(\.chromaHeadlineDesign, settings.headlineDesign)
                .environment(\.chromaSurfaceStyle, settings.surfaceStyle)
                .environment(\.chromaAccent, settings.accentStyle)
                .tint(settings.accentStyle.color)
            }
            #endif
            .sheet(item: $pm.presentedSheetMode) { mode in
                ManageProfilesSheet(initialMode: mode)
                    .environment(settings)
                    .environment(extensionManager)
                    .environment(syncService)
                    .environment(profileManager)
                    .environment(\.chromaTheme, settings.readerTheme)
                    .environment(\.chromaHeadlineDesign, settings.headlineDesign)
                    .environment(\.chromaSurfaceStyle, settings.surfaceStyle)
                    .environment(\.chromaAccent, settings.accentStyle)
                    .tint(settings.accentStyle.color)
            }
            .task {
                profileManager.onWillSwitchOrDeleteProfile = { [syncService] in
                    syncService.cancelActiveRefreshes()
                }
                evaluateFirstLaunchOnboardingIfNeeded()
                LocalMCPServer.shared.configure(
                    settings: settings,
                    profileManager: profileManager,
                    syncService: syncService
                )
                await extensionManager.bootstrap()
                await extensionManager.runSimulatorHooksIfNeeded()
                await StorageMaintenanceService.shared.runStartupMaintenanceIfNeeded(
                    profileManager: profileManager,
                    in: profileManager.sharedContainer.mainContext
                )
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .background {
                    ReadingActivityStore.shared.flushNow()
                    WorkspaceBackupService.shared.createAutoBackupIfNeeded(
                        profileManager: profileManager,
                        in: profileManager.sharedContainer.mainContext,
                        reason: .scheduled
                    )
                }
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

    private func evaluateFirstLaunchOnboardingIfNeeded() {
        guard screenshotOutputDir == nil else { return }
        let args = CommandLine.arguments
        if args.contains("--sim-open-onboarding") {
            profileManager.isShowingOnboarding = true
            return
        }
        let hasOtherSimFlag = args.contains { $0.hasPrefix("--sim-") }
        guard !hasOtherSimFlag, !settings.hasCompletedOnboarding else { return }

        let pid = profileManager.activeProfileID
        let existingFeedCount = (try? profileManager.sharedContainer.mainContext.fetchCount(
            FetchDescriptor<Feed>(predicate: #Predicate { $0.profileID == pid })
        )) ?? 0
        if existingFeedCount > 0 || profileManager.profiles.count > 1 {
            settings.hasCompletedOnboarding = true
            return
        }
        profileManager.isShowingOnboarding = true
    }

    private func refreshActiveProfileFeedsAfterOnboarding() {
        let pid = profileManager.activeProfileID
        let activeContext = profileManager.sharedContainer.mainContext
        Task {
            let feeds = (try? activeContext.fetch(
                FetchDescriptor<Feed>(predicate: #Predicate { $0.profileID == pid })
            )) ?? []
            await syncService.refreshAll(feeds: feeds, in: activeContext)
        }
    }
}
