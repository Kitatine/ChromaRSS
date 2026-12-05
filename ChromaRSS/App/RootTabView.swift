import SwiftUI

struct RootTabView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ExtensionManager.self) private var manager
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var selectedTab: String = AppSettings.launchValue("--sim-tab") ?? "stream"

    var body: some View {
        @Bindable var m = manager
        Group {
            #if os(macOS)
            InoreaderWorkspaceView()
            #else
            if sizeClass == .regular {
                InoreaderWorkspaceView()
            } else {
                compactTabs
                    .sheet(item: $m.optionsRequest) { request in
                        ExtensionOptionsSheet(extensionContext: request.context)
                    }
                    .chromaBrowserPresentation(item: $m.standaloneBrowser) { req in
                        ExtensionBrowserView(target: req.target, existingSession: req.session)
                    }
            }
            #endif
        }
        .environment(\.chromaTheme, settings.readerTheme)
        .environment(\.chromaHeadlineDesign, settings.headlineDesign)
        .environment(\.chromaSurfaceStyle, settings.surfaceStyle)
        .environment(\.chromaAccent, settings.accentStyle)
        .tint(settings.accentStyle.color)
        .preferredColorScheme(settings.readerTheme.colorScheme)
    }

    private var compactTabs: some View {
        TabView(selection: $selectedTab) {
            Tab("Stream", systemImage: "newspaper.fill", value: "stream") {
                NavigationStack {
                    ArticleListView(
                        scope: .all,
                        title: "ChromaRSS",
                        showEmptyStarterButton: true,
                        enableGroupSwitcher: true
                    )
                }
            }
            Tab("Library", systemImage: "square.grid.2x2.fill", value: "library") {
                FeedsListView()
            }
            Tab("Plugins", systemImage: "puzzlepiece.extension.fill", value: "plugins") {
                ExtensionManagerView()
            }
            .badge(manager.enabledRecords.count)
            Tab("Settings", systemImage: "gearshape.fill", value: "settings") {
                SettingsView()
            }
        }
    }
}

#Preview {
    RootTabView()
        .chromaPreviewEnvironment()
}
