import Foundation
import Observation
import Security
import ChromaRSSCore

@MainActor
@Observable
final class AppSettings {
    private enum Key {
        static let showTranslation = "showTranslation"
        static let showPlugins = "showPlugins"
        static let showReadingActivity = "showReadingActivity"

        static let openInExtension = "defaultOpenInExtensionBrowser"
        static let autoGrant = "autoGrantExtensionPermissions"
        static let seededBundled = "hasSeededBundledExtension"
        static let seededFeeds = "hasSeededStarterFeeds"
        static let completedOnboarding = "hasCompletedOnboarding"
        static let streamLayout = "streamLayoutMode"
        static let readerTheme = "readerTheme"
        static let headlineDesign = "headlineDesign"
        static let surfaceStyle = "surfaceStyle"
        static let accentStyle = "accentStyle"
        static let autoTranslateInReader = "autoTranslateInReader"
        static let readerFontScale = "readerFontScale"
        static let rssHubInstanceURL = "rssHubInstanceURL"
        static let migratedBlockedRSSHubDefaultV1 = "didMigrateBlockedRSSHubDefaultV1"
        static let mcpBridgeEnabled = "mcpBridgeEnabled"
        static let mcpBridgePort = "mcpBridgePort"
        static let mcpAuthToken = "mcpAuthToken"
        static let readingProgressRetention = "readingProgressRetentionSeconds"
    }

    var showTranslation: Bool {
        didSet { UserDefaults.standard.set(showTranslation, forKey: Key.showTranslation) }
    }
    var showPlugins: Bool {
        didSet { UserDefaults.standard.set(showPlugins, forKey: Key.showPlugins) }
    }
    var showReadingActivity: Bool {
        didSet { UserDefaults.standard.set(showReadingActivity, forKey: Key.showReadingActivity) }
    }
    var defaultOpenInExtensionBrowser: Bool {
        didSet { UserDefaults.standard.set(defaultOpenInExtensionBrowser, forKey: Key.openInExtension) }
    }
    var autoGrantExtensionPermissions: Bool {
        didSet { UserDefaults.standard.set(autoGrantExtensionPermissions, forKey: Key.autoGrant) }
    }
    var hasSeededBundledExtension: Bool {
        didSet { UserDefaults.standard.set(hasSeededBundledExtension, forKey: Key.seededBundled) }
    }
    var hasSeededStarterFeeds: Bool {
        didSet { UserDefaults.standard.set(hasSeededStarterFeeds, forKey: Key.seededFeeds) }
    }
    var hasCompletedOnboarding: Bool {
        didSet { UserDefaults.standard.set(hasCompletedOnboarding, forKey: Key.completedOnboarding) }
    }
    var streamLayout: StreamLayoutMode {
        didSet { UserDefaults.standard.set(streamLayout.rawValue, forKey: Key.streamLayout) }
    }
    var readerTheme: ReaderTheme {
        didSet { UserDefaults.standard.set(readerTheme.rawValue, forKey: Key.readerTheme) }
    }
    var headlineDesign: HeadlineDesign {
        didSet { UserDefaults.standard.set(headlineDesign.rawValue, forKey: Key.headlineDesign) }
    }
    var surfaceStyle: SurfaceStyle {
        didSet { UserDefaults.standard.set(surfaceStyle.rawValue, forKey: Key.surfaceStyle) }
    }
    var accentStyle: AccentStyle {
        didSet { UserDefaults.standard.set(accentStyle.rawValue, forKey: Key.accentStyle) }
    }
    var autoTranslateInReader: Bool {
        didSet { UserDefaults.standard.set(autoTranslateInReader, forKey: Key.autoTranslateInReader) }
    }
    var readerFontScale: Double {
        didSet { UserDefaults.standard.set(readerFontScale, forKey: Key.readerFontScale) }
    }
    var rssHubInstanceURL: String {
        didSet { UserDefaults.standard.set(rssHubInstanceURL, forKey: Key.rssHubInstanceURL) }
    }
    var mcpBridgeEnabled: Bool {
        didSet { UserDefaults.standard.set(mcpBridgeEnabled, forKey: Key.mcpBridgeEnabled) }
    }
    var mcpBridgePort: Int {
        didSet { UserDefaults.standard.set(mcpBridgePort, forKey: Key.mcpBridgePort) }
    }
    var mcpAuthToken: String {
        didSet { UserDefaults.standard.set(mcpAuthToken, forKey: Key.mcpAuthToken) }
    }
    var readingProgressRetention: ReadingProgressRetention {
        didSet { UserDefaults.standard.set(readingProgressRetention.rawValue, forKey: Key.readingProgressRetention) }
    }

    init() {
        #if os(macOS)
        let defaultMCPEnabled = true
        #else
        let defaultMCPEnabled = false
        #endif

        let d = UserDefaults.standard
        d.register(defaults: [
            Key.openInExtension: true,
            Key.autoGrant: true,
            Key.seededBundled: false,
            Key.seededFeeds: false,
            Key.streamLayout: StreamLayoutMode.magazine.rawValue,
            Key.readerTheme: ReaderTheme.system.rawValue,
            Key.headlineDesign: HeadlineDesign.serif.rawValue,
            Key.surfaceStyle: SurfaceStyle.liquidGlass.rawValue,
            Key.accentStyle: AccentStyle.indigo.rawValue,
            Key.autoTranslateInReader: false,
            Key.readerFontScale: 1.0,
            Key.rssHubInstanceURL: RSSHubResolver.defaultInstanceURL,
            Key.mcpBridgeEnabled: defaultMCPEnabled,
            Key.mcpBridgePort: 41937,
            Key.readingProgressRetention: ReadingProgressRetention.defaultRetention.rawValue
        ])
        showTranslation = d.object(forKey: Key.showTranslation) as? Bool ?? true
        showPlugins = d.object(forKey: Key.showPlugins) as? Bool ?? true
        showReadingActivity = d.object(forKey: Key.showReadingActivity) as? Bool ?? true
        defaultOpenInExtensionBrowser = d.bool(forKey: Key.openInExtension)
        autoGrantExtensionPermissions = d.bool(forKey: Key.autoGrant)
        hasSeededBundledExtension = d.bool(forKey: Key.seededBundled)
        let seededFeeds = d.bool(forKey: Key.seededFeeds)
        hasSeededStarterFeeds = seededFeeds
        if d.object(forKey: Key.completedOnboarding) == nil {
            hasCompletedOnboarding = seededFeeds
        } else {
            hasCompletedOnboarding = d.bool(forKey: Key.completedOnboarding)
        }
        streamLayout = StreamLayoutMode(rawValue: d.string(forKey: Key.streamLayout) ?? "") ?? .magazine
        readerTheme = ReaderTheme(rawValue: d.string(forKey: Key.readerTheme) ?? "") ?? .system
        headlineDesign = HeadlineDesign(rawValue: d.string(forKey: Key.headlineDesign) ?? "") ?? .serif
        surfaceStyle = SurfaceStyle(rawValue: d.string(forKey: Key.surfaceStyle) ?? "") ?? .liquidGlass
        accentStyle = AccentStyle(rawValue: d.string(forKey: Key.accentStyle) ?? "") ?? .indigo
        autoTranslateInReader = d.bool(forKey: Key.autoTranslateInReader)
        let savedScale = d.double(forKey: Key.readerFontScale)
        readerFontScale = savedScale > 0.6 ? savedScale : 1.0
        var savedRSSHub = d.string(forKey: Key.rssHubInstanceURL)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if savedRSSHub == "https://rsshub.pseudoyu.com" || savedRSSHub == "rsshub.pseudoyu.com" {
            savedRSSHub = RSSHubResolver.defaultInstanceURL
            d.set(savedRSSHub, forKey: Key.rssHubInstanceURL)
        }
        if !d.bool(forKey: Key.migratedBlockedRSSHubDefaultV1) {
            if savedRSSHub == "https://rsshub.app" || savedRSSHub == "rsshub.app" {
                savedRSSHub = RSSHubResolver.defaultInstanceURL
                d.set(savedRSSHub, forKey: Key.rssHubInstanceURL)
            }
            d.set(true, forKey: Key.migratedBlockedRSSHubDefaultV1)
        }
        rssHubInstanceURL = savedRSSHub.isEmpty ? RSSHubResolver.defaultInstanceURL : savedRSSHub
        mcpBridgeEnabled = d.bool(forKey: Key.mcpBridgeEnabled)
        let savedMCPPort = d.integer(forKey: Key.mcpBridgePort)
        mcpBridgePort = (savedMCPPort > 1024 && savedMCPPort <= 65535) ? savedMCPPort : 41937

        let existingToken = d.string(forKey: Key.mcpAuthToken)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if existingToken.count >= 16 {
            mcpAuthToken = existingToken
        } else {
            let freshToken = Self.generateToken()
            mcpAuthToken = freshToken
            d.set(freshToken, forKey: Key.mcpAuthToken)
        }
        let savedRetention = d.object(forKey: Key.readingProgressRetention) != nil
            ? d.integer(forKey: Key.readingProgressRetention)
            : ReadingProgressRetention.defaultRetention.rawValue
        readingProgressRetention = ReadingProgressRetention(rawValue: savedRetention) ?? ReadingProgressRetention.defaultRetention

        let args = CommandLine.arguments
        if let raw = Self.launchValue("--sim-surface", in: args), let override = SurfaceStyle(rawValue: raw) {
            surfaceStyle = override
        }
        if let raw = Self.launchValue("--sim-theme", in: args), let override = ReaderTheme(rawValue: raw) {
            readerTheme = override
        }
        if let raw = Self.launchValue("--sim-accent", in: args), let override = AccentStyle(rawValue: raw) {
            accentStyle = override
        }
        if let raw = Self.launchValue("--sim-layout", in: args), let override = StreamLayoutMode(rawValue: raw) {
            streamLayout = override
        }
        if args.contains("--sim-enable-mcp") {
            mcpBridgeEnabled = true
        }
        if let raw = Self.launchValue("--sim-mcp-port", in: args), let overridePort = Int(raw), overridePort > 1024, overridePort <= 65535 {
            mcpBridgePort = overridePort
        }
    }

    func regenerateMCPAuthToken() {
        mcpAuthToken = Self.generateToken()
    }

    private static func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status == errSecSuccess {
            return bytes.map { String(format: "%02x", $0) }.joined()
        }
        return UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    static func launchValue(_ flag: String, in args: [String] = CommandLine.arguments) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    nonisolated static func currentRSSHubInstanceURL() -> String {
        let raw = UserDefaults.standard.string(forKey: "rssHubInstanceURL")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if raw.isEmpty || raw == "https://rsshub.pseudoyu.com" || raw == "rsshub.pseudoyu.com" {
            return RSSHubResolver.defaultInstanceURL
        }
        return raw
    }
}
