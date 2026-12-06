import SwiftUI
import SwiftData

@main
struct ChromaRSSApp: App {
    @State private var settings: AppSettings
    @State private var extensionManager: ExtensionManager
    @State private var syncService = FeedSyncService()
    private let container: ModelContainer
    private let screenshotOutputDir: String?

    init() {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--capture-screenshots"), idx + 1 < args.count {
            screenshotOutputDir = args[idx + 1]
        } else {
            screenshotOutputDir = nil
        }

        let s = AppSettings()
        _settings = State(initialValue: s)
        _extensionManager = State(initialValue: ExtensionManager(settings: s))
        do {
            let config = ModelConfiguration(isStoredInMemoryOnly: screenshotOutputDir != nil)
            container = try ModelContainer(for: Feed.self, Article.self, configurations: config)
        } catch {
            fatalError("Failed to create SwiftData container: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                #if os(macOS)
                if let outputDir = screenshotOutputDir {
                    ScreenshotHarnessView(outputDir: outputDir)
                } else {
                    RootTabView()
                        .frame(minWidth: 960, minHeight: 680)
                        .task {
                            await extensionManager.bootstrap()
                            await extensionManager.runSimulatorHooksIfNeeded()
                            await syncService.bootstrapFeedsIfNeeded(settings: settings, in: container.mainContext)
                        }
                }
                #else
                RootTabView()
                    .task {
                        await extensionManager.bootstrap()
                        await extensionManager.runSimulatorHooksIfNeeded()
                        await syncService.bootstrapFeedsIfNeeded(settings: settings, in: container.mainContext)
                    }
                #endif
            }
            .environment(settings)
            .environment(extensionManager)
            .environment(syncService)
            .environment(\.chromaTheme, settings.readerTheme)
            .environment(\.chromaHeadlineDesign, settings.headlineDesign)
            .environment(\.chromaSurfaceStyle, settings.surfaceStyle)
            .environment(\.chromaAccent, settings.accentStyle)
            .tint(settings.accentStyle.color)
        }
        .modelContainer(container)
    }
}
