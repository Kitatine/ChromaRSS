import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import WebKit
import Observation
import ChromaRSSCore

struct InstalledExtensionRecord: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var version: String
    var descriptionText: String
    var manifestVersion: Int
    /// Path from `Extensions/<id>/` to the folder containing manifest.json ("" when at the root).
    var manifestRelativePath: String
    var isEnabled: Bool
    var wasPatchedForiOS: Bool
    var isBundled: Bool
    var installedAt: Date
}

enum ExtensionInstallError: LocalizedError {
    case invalidInput
    case download(String)
    case notAPackage
    case loadFailed(String)
    case noActiveBrowser

    var errorDescription: String? {
        switch self {
        case .invalidInput:
            return "Enter a Chrome Web Store link, an extension ID, or a direct .crx/.zip URL."
        case .download(let m):
            return "Download failed: \(m)"
        case .notAPackage:
            return "The server didn't return an extension package (Chrome Web Store may be blocked on this network). Download the extension's .zip from its GitHub Releases page and import it from Files instead."
        case .loadFailed(let m):
            return "WebKit couldn't load this extension: \(m)"
        case .noActiveBrowser:
            return "No browser window is open."
        }
    }
}

struct OptionsRequest: Identifiable {
    let id = UUID()
    let context: WKWebExtensionContext
}

struct StandaloneBrowserRequest: Identifiable {
    let id = UUID()
    let target: BrowserTarget
    let session: BrowserSession
}

@MainActor
@Observable
final class ExtensionManager: NSObject, WKWebExtensionControllerDelegate {
    static let desktopUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    static let bundledID = "chromarss-bilingual-helper"
    static let immersiveTranslateCWSID = "bpoadfkcbjbfhfodiogcnhhhpibjhbnh"

    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored let controller: WKWebExtensionController
    @ObservationIgnored weak var activeSession: BrowserSession?
    @ObservationIgnored private var didBootstrap = false
    #if os(iOS)
    @ObservationIgnored private weak var presentedPopupController: UIViewController?
    @ObservationIgnored private weak var presentedPopupAction: WKWebExtension.Action?
    #endif

    private(set) var records: [InstalledExtensionRecord] = []
    private(set) var contexts: [String: WKWebExtensionContext] = [:]
    private(set) var loadErrors: [String: String] = [:]
    /// Bumped whenever an extension action changes so toolbars refresh.
    private(set) var revision = 0
    var optionsRequest: OptionsRequest?
    var standaloneBrowser: StandaloneBrowserRequest?

    init(settings: AppSettings) {
        self.settings = settings
        self.controller = WKWebExtensionController(configuration: .default())
        super.init()
        controller.delegate = self
    }

    // MARK: Paths

    private var extensionsDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("ChromaRSS/Extensions", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var registryURL: URL { extensionsDir.appendingPathComponent("registry.json") }

    private func directory(for record: InstalledExtensionRecord) -> URL {
        var url = extensionsDir.appendingPathComponent(record.id, isDirectory: true)
        if !record.manifestRelativePath.isEmpty { url = url.appendingPathComponent(record.manifestRelativePath, isDirectory: true) }
        return url
    }

    private func loadRegistry() {
        guard let data = try? Data(contentsOf: registryURL),
              let decoded = try? JSONDecoder().decode([InstalledExtensionRecord].self, from: data) else { return }
        records = decoded
    }

    private func saveRegistry() {
        if let data = try? JSONEncoder().encode(records) { try? data.write(to: registryURL, options: .atomic) }
    }

    // MARK: Bootstrap

    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        loadRegistry()
        cleanupOrphanedDirectories()
        let existingBundled = records.first(where: { $0.id == Self.bundledID })
        let needsBundledUpgrade: Bool = {
            guard let bundledVer = bundledExtensionVersion() else { return false }
            guard let existingBundled else { return !settings.hasSeededBundledExtension }
            return existingBundled.version != bundledVer
        }()
        if !settings.hasSeededBundledExtension || needsBundledUpgrade {
            await seedBundledExtension(preservingEnabled: existingBundled?.isEnabled ?? true)
        }
        if records.contains(where: { !$0.isBundled && $0.isEnabled }),
           let bundledIdx = records.firstIndex(where: { $0.id == Self.bundledID && $0.isEnabled }) {
            records[bundledIdx].isEnabled = false
            saveRegistry()
        }
        for record in records where record.isEnabled {
            do { try await load(record: record) } catch { loadErrors[record.id] = error.localizedDescription }
        }
    }

    private func cleanupOrphanedDirectories() {
        let knownIDs = Set(records.map(\.id))
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: extensionsDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        for entry in entries {
            let name = entry.lastPathComponent
            if name == "registry.json" || knownIDs.contains(name) { continue }
            if (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                try? FileManager.default.removeItem(at: entry)
            }
        }
    }

    func restoreBundledExtension() async {
        if let existing = records.first(where: { $0.isBundled }) { try? removeExtension(id: existing.id) }
        await seedBundledExtension()
        if let record = records.first(where: { $0.isBundled }) {
            do { try await load(record: record) } catch { loadErrors[record.id] = error.localizedDescription }
        }
    }

    private func bundledExtensionVersion() -> String? {
        guard let src = Bundle.main.url(forResource: "bilingual-helper", withExtension: nil) else { return nil }
        let manifestURL = src.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = json["version"] as? String else { return nil }
        return version
    }

    private func seedBundledExtension(preservingEnabled: Bool = true) async {
        guard let src = Bundle.main.url(forResource: "bilingual-helper", withExtension: nil) else { return }
        let dest = extensionsDir.appendingPathComponent(Self.bundledID, isDirectory: true)
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.copyItem(at: src, to: dest)
            let info = try ManifestNormalizer.prepareExtensionDirectory(at: dest)
            let record = InstalledExtensionRecord(
                id: Self.bundledID, name: info.name, version: info.version, descriptionText: info.description,
                manifestVersion: info.manifestVersion, manifestRelativePath: relativePath(of: info.manifestDirectoryURL, in: dest),
                isEnabled: preservingEnabled, wasPatchedForiOS: info.wasPatchedForiOS, isBundled: true, installedAt: Date())
            records.removeAll { $0.id == record.id }
            records.append(record)
            saveRegistry()
            settings.hasSeededBundledExtension = true
        } catch {
            loadErrors[Self.bundledID] = error.localizedDescription
        }
    }

    private func relativePath(of dir: URL, in root: URL) -> String {
        let d = dir.standardizedFileURL.path, r = root.standardizedFileURL.path
        guard d.hasPrefix(r) else { return "" }
        return String(d.dropFirst(r.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    // MARK: Load / unload

    private func grantAll(_ ctx: WKWebExtensionContext, _ ext: WKWebExtension) {
        ctx.hasAccessToPrivateData = true
        for perm in ext.requestedPermissions { ctx.setPermissionStatus(.grantedExplicitly, for: perm) }
        for perm in ext.optionalPermissions { ctx.setPermissionStatus(.grantedExplicitly, for: perm) }
        for pattern in ext.requestedPermissionMatchPatterns { ctx.setPermissionStatus(.grantedExplicitly, for: pattern) }
        for pattern in ext.optionalPermissionMatchPatterns { ctx.setPermissionStatus(.grantedExplicitly, for: pattern) }
        for pattern in ext.allRequestedMatchPatterns { ctx.setPermissionStatus(.grantedExplicitly, for: pattern) }
        ctx.setPermissionStatus(.grantedExplicitly, for: WKWebExtension.MatchPattern.allURLs())
    }

    private func load(record: InstalledExtensionRecord) async throws {
        let dir = directory(for: record)
        if let info = try? ManifestNormalizer.prepareExtensionDirectory(at: dir),
           info.wasPatchedForiOS,
           let idx = records.firstIndex(where: { $0.id == record.id }),
           !records[idx].wasPatchedForiOS {
            records[idx].wasPatchedForiOS = true
            saveRegistry()
        }
        let ext = try await WKWebExtension(resourceBaseURL: dir)
        let ctx = WKWebExtensionContext(for: ext)
        // Stable identity: keeps chrome.storage / settings across launches.
        ctx.uniqueIdentifier = record.id
        ctx.isInspectable = true
        ctx.inspectionName = record.name
        if settings.autoGrantExtensionPermissions { grantAll(ctx, ext) }
        try controller.load(ctx)
        contexts[record.id] = ctx
        loadErrors[record.id] = nil
        revision += 1
        if ext.hasBackgroundContent {
            // Warm up MV3 service workers asynchronously; awaiting inline can hang on iOS 18.4.
            Task { @MainActor [weak ctx] in
                try? await ctx?.loadBackgroundContent()
            }
        }
    }

    private func unload(id: String) {
        if let ctx = contexts[id] { try? controller.unload(ctx) }
        contexts[id] = nil
        revision += 1
    }

    func setEnabled(_ enabled: Bool, for id: String) async {
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
        records[idx].isEnabled = enabled
        saveRegistry()
        if enabled {
            do { try await load(record: records[idx]) } catch { loadErrors[id] = error.localizedDescription }
        } else {
            unload(id: id)
        }
    }

    func reload(id: String) async {
        guard let record = records.first(where: { $0.id == id }), record.isEnabled else { return }
        unload(id: id)
        do { try await load(record: record) } catch { loadErrors[id] = error.localizedDescription }
    }

    func removeExtension(id: String) throws {
        unload(id: id)
        try? FileManager.default.removeItem(at: extensionsDir.appendingPathComponent(id, isDirectory: true))
        records.removeAll { $0.id == id }
        loadErrors[id] = nil
        saveRegistry()
    }

    // MARK: Install

    nonisolated private static func unpack(data: Data, to staging: URL) async throws -> NormalizedExtensionInfo {
        let zip = try CRXUnpacker.extractZIPData(fromCRXOrZIP: data)
        try ZIPExtractor.unzip(data: zip, to: staging)
        return try ManifestNormalizer.prepareExtensionDirectory(at: staging)
    }

    @discardableResult
    func installFromFile(url: URL) async throws -> InstalledExtensionRecord {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        return try await install(packageData: data)
    }

    @discardableResult
    func installImmersiveTranslate() async throws -> InstalledExtensionRecord {
        do {
            return try await installFromRemoteInput(Self.immersiveTranslateCWSID)
        } catch {
            var req = URLRequest(url: URL(string: "https://api.github.com/repos/immersive-translate/immersive-translate/releases/latest")!)
            req.timeoutInterval = 30
            req.assumesHTTP3Capable = false
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.setValue(Self.desktopUserAgent, forHTTPHeaderField: "User-Agent")
            let (releaseData, releaseResp) = try await fetchDataWithRetry(req)
            if let http = releaseResp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw error
            }
            guard let json = try? JSONSerialization.jsonObject(with: releaseData) as? [String: Any],
                  let assets = json["assets"] as? [[String: Any]],
                  let assetURL = assets.compactMap({ asset -> String? in
                      guard let name = asset["name"] as? String,
                            let url = asset["browser_download_url"] as? String,
                            name.lowercased().contains("chrome"),
                            name.lowercased().hasSuffix(".zip") else { return nil }
                      return url
                  }).first else {
                throw error
            }
            return try await installFromRemoteInput(assetURL)
        }
    }

    @discardableResult
    func installFromRemoteInput(_ input: String) async throws -> InstalledExtensionRecord {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let url: URL
        if let cws = ChromeWebStoreURL.crxDownloadURL(from: trimmed) {
            url = cws.url
        } else if let u = URL(string: trimmed), ["http", "https"].contains(u.scheme?.lowercased() ?? "") {
            url = u
        } else {
            throw ExtensionInstallError.invalidInput
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 60
        req.assumesHTTP3Capable = false
        req.setValue(Self.desktopUserAgent, forHTTPHeaderField: "User-Agent")
        let data: Data
        do {
            let (d, resp) = try await fetchDataWithRetry(req)
            if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw ExtensionInstallError.download("HTTP \(http.statusCode)")
            }
            data = d
        } catch let e as ExtensionInstallError {
            throw e
        } catch {
            throw ExtensionInstallError.download(error.localizedDescription)
        }
        guard data.count > 4, data.starts(with: [0x43, 0x72, 0x32, 0x34]) || data.starts(with: [0x50, 0x4B]) else {
            throw ExtensionInstallError.notAPackage
        }
        return try await install(packageData: data)
    }

    private func fetchDataWithRetry(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await URLSession.shared.data(for: request)
        } catch let nsError as NSError
            where nsError.domain == NSURLErrorDomain
                && (nsError.code == NSURLErrorNetworkConnectionLost || nsError.code == NSURLErrorTimedOut) {
            return try await URLSession.shared.data(for: request)
        }
    }

    private func install(packageData: Data) async throws -> InstalledExtensionRecord {
        let staging = extensionsDir.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        let info = try await Self.unpack(data: packageData, to: staging)

        // Re-installing an extension with the same name keeps its identity (and therefore its stored settings).
        let existing = records.first(where: { $0.name == info.name && !$0.isBundled })
        let id = existing?.id ?? UUID().uuidString.lowercased()
        if let existing { unload(id: existing.id) }
        let finalDir = extensionsDir.appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.removeItem(at: finalDir)
        let relative = relativePath(of: info.manifestDirectoryURL, in: staging)
        try FileManager.default.moveItem(at: staging, to: finalDir)

        let record = InstalledExtensionRecord(
            id: id, name: info.name, version: info.version, descriptionText: info.description,
            manifestVersion: info.manifestVersion, manifestRelativePath: relative, isEnabled: true,
            wasPatchedForiOS: info.wasPatchedForiOS, isBundled: false, installedAt: Date())
        do {
            try await load(record: record)
        } catch {
            try? FileManager.default.removeItem(at: finalDir)
            records.removeAll { $0.id == id }
            saveRegistry()
            throw ExtensionInstallError.loadFailed(error.localizedDescription)
        }
        records.removeAll { $0.id == id }
        records.append(record)
        saveRegistry()
        if records.contains(where: { $0.id == Self.bundledID && $0.isEnabled }) {
            await setEnabled(false, for: Self.bundledID)
        }
        return record
    }

    // MARK: Actions

    var installedImmersiveRecord: InstalledExtensionRecord? {
        records.first {
            !$0.isBundled && ($0.name.localizedCaseInsensitiveContains("Immersive") || $0.name.contains("沉浸式"))
        }
    }

    func performAction(for id: String, in tab: BrowserTabAdapter?) {
        guard let ctx = contexts[id] else { return }
        if let tab {
            ctx.userGesturePerformed(in: tab)
        }
        ctx.performAction(for: tab)
    }

    struct ExtensionCommandItem: Identifiable {
        let id: String
        let title: String
        let systemImage: String
        let command: WKWebExtension.Command
    }

    var preferredTranslationExtensionRecord: InstalledExtensionRecord? {
        if let immersive = installedImmersiveRecord,
           immersive.isEnabled,
           contexts[immersive.id] != nil {
            return immersive
        }
        return enabledRecords.first { translateCommand(for: $0.id) != nil }
    }

    func command(withID commandID: String, for id: String) -> WKWebExtension.Command? {
        contexts[id]?.commands.first(where: { $0.id == commandID })
    }

    func translateCommand(for id: String) -> WKWebExtension.Command? {
        guard let commands = contexts[id]?.commands else { return nil }
        return commands.first(where: { $0.id == "toggleTranslatePage" })
            ?? commands.first(where: { $0.id.localizedCaseInsensitiveContains("translatepage") })
    }

    func primaryTranslateCommands(for id: String) -> [ExtensionCommandItem] {
        let specs: [(String, String, String)] = [
            ("toggleTranslatePage", "Toggle Bilingual Translation", "character.bubble.fill"),
            ("toggleOnlyTransation", "Translation Only / Bilingual", "text.alignleft"),
            ("toggleTranslateToThePageEndImmediately", "Translate Entire Article Now", "arrow.down.doc.fill")
        ]
        return specs.compactMap { cmdID, title, icon in
            guard let cmd = command(withID: cmdID, for: id) else { return nil }
            return ExtensionCommandItem(id: cmdID, title: title, systemImage: icon, command: cmd)
        }
    }

    func engineTranslateCommands(for id: String) -> [ExtensionCommandItem] {
        let specs: [(String, String, String)] = [
            ("translateWithOpenAI", "OpenAI", "sparkles"),
            ("translateWithClaude", "Claude", "brain.head.profile"),
            ("translateWithGemini", "Gemini", "wand.and.stars"),
            ("translateWithDeepL", "DeepL", "character.book.closed"),
            ("translateWithGoogle", "Google Translate", "globe"),
            ("translateWithBing", "Bing Translator", "globe.americas")
        ]
        return specs.compactMap { cmdID, title, icon in
            guard let cmd = command(withID: cmdID, for: id) else { return nil }
            return ExtensionCommandItem(id: cmdID, title: title, systemImage: icon, command: cmd)
        }
    }

    func performCommand(_ command: WKWebExtension.Command, for id: String, in tab: BrowserTabAdapter?) {
        guard let ctx = contexts[id] else { return }
        if let tab {
            ctx.userGesturePerformed(in: tab)
        }
        ctx.performCommand(command)
    }

    func openOptions(for id: String) {
        #if os(iOS)
        dismissPresentedPopupIfNeeded()
        #endif
        guard let ctx = contexts[id], let url = ctx.optionsPageURL else { return }
        if let session = activeSession {
            session.openTab(url: url, activate: true)
        } else {
            let session = BrowserSession(manager: self)
            session.start(initialURL: url)
            standaloneBrowser = StandaloneBrowserRequest(
                target: BrowserTarget(url: url, title: ctx.webExtension.displayName ?? "Options", article: nil),
                session: session
            )
        }
    }

    func icon(for id: String, size: CGFloat = 28) -> PlatformImage? {
        let s = CGSize(width: size, height: size)
        if let ctx = contexts[id], let img = ctx.action(for: nil)?.icon(for: s) { return img }
        return contexts[id]?.webExtension.icon(for: s)
    }

    func badge(for id: String, tab: BrowserTabAdapter?) -> String {
        contexts[id]?.action(for: tab)?.badgeText ?? ""
    }

    var enabledRecords: [InstalledExtensionRecord] { records.filter { $0.isEnabled && contexts[$0.id] != nil } }

    // MARK: WKWebExtensionControllerDelegate

    func webExtensionController(_ controller: WKWebExtensionController, openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
        activeSession.map { [$0.window] } ?? []
    }

    func webExtensionController(_ controller: WKWebExtensionController, focusedWindowFor extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        activeSession?.window
    }

    func webExtensionController(_ controller: WKWebExtensionController, openNewWindowUsing configuration: WKWebExtension.WindowConfiguration,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionWindow)?, (any Error)?) -> Void) {
        #if os(iOS)
        dismissPresentedPopupIfNeeded()
        #endif
        let urls = configuration.tabURLs
        if let session = activeSession {
            if urls.isEmpty {
                session.openTab(url: URL(string: "about:blank"), activate: configuration.shouldBeFocused)
            } else {
                for (index, url) in urls.enumerated() {
                    session.openTab(url: url, activate: index == 0 && configuration.shouldBeFocused)
                }
            }
            completionHandler(session.window, nil)
            return
        }
        let firstURL = urls.first ?? URL(string: "about:blank")!
        let session = BrowserSession(manager: self)
        session.start(initialURL: firstURL)
        for extraURL in urls.dropFirst() {
            session.openTab(url: extraURL, activate: false)
        }
        standaloneBrowser = StandaloneBrowserRequest(
            target: BrowserTarget(url: firstURL, title: extensionContext.webExtension.displayName ?? "Browser", article: nil),
            session: session
        )
        completionHandler(session.window, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, openNewTabUsing configuration: WKWebExtension.TabConfiguration,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        #if os(iOS)
        if configuration.shouldBeActive {
            dismissPresentedPopupIfNeeded()
        }
        #endif
        if let session = activeSession {
            let tab = session.openTab(url: configuration.url, activate: configuration.shouldBeActive)
            completionHandler(tab, nil)
            return
        }
        let url = configuration.url ?? URL(string: "about:blank")!
        let session = BrowserSession(manager: self)
        session.start(initialURL: url)
        standaloneBrowser = StandaloneBrowserRequest(
            target: BrowserTarget(url: url, title: extensionContext.webExtension.displayName ?? "Browser", article: nil),
            session: session
        )
        completionHandler(session.activeTab, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, openOptionsPageFor extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        #if os(iOS)
        dismissPresentedPopupIfNeeded()
        #endif
        if let session = activeSession, let url = extensionContext.optionsPageURL {
            session.openTab(url: url, activate: true)
        } else if let url = extensionContext.optionsPageURL {
            let session = BrowserSession(manager: self)
            session.start(initialURL: url)
            standaloneBrowser = StandaloneBrowserRequest(
                target: BrowserTarget(url: url, title: extensionContext.webExtension.displayName ?? "Options", article: nil),
                session: session
            )
        } else {
            optionsRequest = OptionsRequest(context: extensionContext)
        }
        completionHandler(nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissions permissions: Set<WKWebExtension.Permission>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void) {
        guard settings.autoGrantExtensionPermissions else { completionHandler([], nil); return }
        for p in permissions { extensionContext.setPermissionStatus(.grantedExplicitly, for: p) }
        completionHandler(permissions, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionToAccess urls: Set<URL>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<URL>, Date?) -> Void) {
        guard settings.autoGrantExtensionPermissions else { completionHandler([], nil); return }
        for u in urls { extensionContext.setPermissionStatus(.grantedExplicitly, for: u) }
        completionHandler(urls, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void) {
        guard settings.autoGrantExtensionPermissions else { completionHandler([], nil); return }
        for p in matchPatterns { extensionContext.setPermissionStatus(.grantedExplicitly, for: p) }
        completionHandler(matchPatterns, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, didUpdate action: WKWebExtension.Action,
                                forExtensionContext context: WKWebExtensionContext) {
        revision += 1
    }

    func webExtensionController(_ controller: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action,
                                for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        #if os(iOS)
        guard let vc = action.popupViewController else {
            completionHandler(nil)
            return
        }
        guard vc.presentingViewController == nil else {
            completionHandler(nil)
            return
        }
        let prevAction = presentedPopupAction
        let prevController = presentedPopupController
        if let existing = prevController, existing !== vc, existing.presentingViewController != nil {
            if let prevAction, prevAction !== action {
                prevAction.closePopup()
            }
            presentedPopupAction = nil
            presentedPopupController = nil
            existing.dismiss(animated: false) { [weak self] in
                guard let self else {
                    completionHandler(nil)
                    return
                }
                self.presentPopupViewController(vc, action: action, completionHandler: completionHandler)
            }
            return
        }
        if let prevAction, prevAction !== action {
            prevAction.closePopup()
        }
        presentedPopupAction = nil
        presentedPopupController = nil
        presentPopupViewController(vc, action: action, completionHandler: completionHandler)
        #elseif os(macOS)
        if let popover = action.popupPopover,
           let window = NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first,
           let contentView = window.contentView {
            popover.show(relativeTo: CGRect(x: contentView.bounds.midX - 1, y: 44, width: 2, height: 2),
                         of: contentView, preferredEdge: .maxY)
        }
        completionHandler(nil)
        #endif
    }

    #if os(iOS)
    private func presentPopupViewController(_ vc: UIViewController, action: WKWebExtension.Action,
                                            completionHandler: @escaping ((any Error)?) -> Void) {
        guard vc.presentingViewController == nil,
              let top = Self.topViewController(),
              !top.isBeingDismissed,
              let anchorView = top.view else {
            completionHandler(nil)
            return
        }
        if let popover = vc.popoverPresentationController {
            popover.sourceView = anchorView
            let x = max(16, anchorView.bounds.maxX - anchorView.safeAreaInsets.right - 44)
            let y = max(16, anchorView.safeAreaInsets.top + 44)
            popover.sourceRect = CGRect(x: x, y: y, width: 1, height: 1)
            popover.permittedArrowDirections = [.up, .right]
            let sheet = popover.adaptiveSheetPresentationController
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        } else {
            vc.modalPresentationStyle = .pageSheet
            if let sheet = vc.sheetPresentationController {
                sheet.detents = [.medium(), .large()]
                sheet.prefersGrabberVisible = true
            }
        }
        action.popupWebView?.isInspectable = true
        presentedPopupController = vc
        presentedPopupAction = action
        top.present(vc, animated: true) { completionHandler(nil) }
    }

    private func dismissPresentedPopupIfNeeded() {
        presentedPopupAction?.closePopup()
        if let vc = presentedPopupController, vc.presentingViewController != nil {
            vc.dismiss(animated: true)
        }
        presentedPopupAction = nil
        presentedPopupController = nil
    }

    static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive } ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        var top = scene?.keyWindow?.rootViewController ?? scene?.windows.first?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
    #endif

    // MARK: Simulator Verification Hooks

    func runSimulatorHooksIfNeeded() async {
        let args = CommandLine.arguments
        let wantsInstall = args.contains("--sim-install-immersive")
        let wantsOptions = args.contains("--sim-open-options")
        let urlString = AppSettings.launchValue("--sim-open-url", in: args)
        let wantsTranslate = args.contains("--sim-trigger-translate")
        let wantsGoogleTranslate = args.contains("--sim-trigger-google")
        let wantsPopup = args.contains("--sim-open-popup")

        guard wantsInstall || wantsOptions || urlString != nil || wantsTranslate || wantsGoogleTranslate || wantsPopup else {
            return
        }

        var simInstallError: String?
        if wantsInstall && installedImmersiveRecord == nil {
            do {
                _ = try await installImmersiveTranslate()
            } catch {
                simInstallError = error.localizedDescription
            }
        }

        if wantsOptions, let imt = installedImmersiveRecord {
            try? await Task.sleep(for: .milliseconds(500))
            openOptions(for: imt.id)
        }

        var domSummary: [String: Any] = [:]
        if let urlString, let url = URL(string: urlString) {
            let session = BrowserSession(manager: self)
            session.start(initialURL: url)
            standaloneBrowser = StandaloneBrowserRequest(
                target: BrowserTarget(url: url, title: url.host ?? "Article", article: nil),
                session: session
            )

            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(300))
                if let tab = session.activeTab, !tab.isLoading, tab.url != nil {
                    break
                }
            }
            try? await Task.sleep(for: .milliseconds(1500))

            if wantsGoogleTranslate, let imt = installedImmersiveRecord,
               let cmd = contexts[imt.id]?.commands.first(where: { $0.id == "translateWithGoogle" }) {
                performCommand(cmd, for: imt.id, in: session.activeTab)
                try? await Task.sleep(for: .milliseconds(4500))
            } else if wantsTranslate, let translator = preferredTranslationExtensionRecord, let cmd = translateCommand(for: translator.id) {
                performCommand(cmd, for: translator.id, in: session.activeTab)
                try? await Task.sleep(for: .milliseconds(4500))
            }

            if wantsPopup, let imt = installedImmersiveRecord {
                performAction(for: imt.id, in: session.activeTab)
                try? await Task.sleep(for: .milliseconds(1500))
            }

            if let wv = session.activeTab?.webView {
                let js = """
                (() => {
                  const host = document.querySelector('#immersive-translate-popup');
                  const wrappers = document.querySelectorAll('.chroma-bilingual-translation:not(.chroma-bilingual-loading), .immersive-translate-target-wrapper, [class*="immersive-translate-target"], font.immersive-translate-target-inner').length;
                  return JSON.stringify({
                    url: location.href,
                    title: document.title,
                    hasFloatingHost: !!host,
                    hasShadowRoot: !!(host && host.shadowRoot),
                    floatingHostHTML: host && host.shadowRoot ? host.shadowRoot.innerHTML.slice(0, 240) : '',
                    bilingualWrappers: wrappers,
                    bodySample: (document.body?.innerText || '').slice(0, 300)
                  });
                })()
                """
                if let raw = try? await wv.evaluateJavaScript(js) as? String,
                   let data = raw.data(using: .utf8),
                   let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    domSummary = parsed
                }
            }
        }

        let payload: [String: Any] = [
            "simInstallError": simInstallError ?? "",
            "installedRecords": records.map { [
                "id": $0.id,
                "name": $0.name,
                "version": $0.version,
                "enabled": $0.isEnabled,
                "bundled": $0.isBundled,
                "patched": $0.wasPatchedForiOS
            ] },
            "hasInjectedContent": contexts.mapValues { $0.hasInjectedContent },
            "errors": contexts.mapValues { $0.errors.map(\.localizedDescription) },
            "loadErrors": loadErrors,
            "commands": contexts.mapValues { $0.commands.map(\.id) },
            "domResult": domSummary
        ]
        if let json = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted]) {
            try? json.write(to: URL(fileURLWithPath: "/tmp/chroma-imt-diag.json"))
            let appTmp = FileManager.default.temporaryDirectory.appendingPathComponent("chroma-imt-diag.json")
            try? json.write(to: appTmp)
        }
    }
}
