import Foundation
import Network
import Observation
import SwiftData
import ChromaRSSCore

/// Localhost MCP (Streamable HTTP JSON-RPC 2.0) and REST/OpenAPI 3.1 bridge
/// that exposes ChromaRSS profiles, feeds, articles, bookmarks, and write actions
/// to AI assistants (Claude, Gemini, Antigravity, ChatGPT).
@MainActor
@Observable
final class LocalMCPServer {
    static let shared = LocalMCPServer()
    static let defaultPort: Int = 41937

    private(set) var isRunning = false
    private(set) var listeningPort: Int = 0
    private(set) var lastError: String?
    private(set) var discoveryFileURL: URL?

    private weak var settings: AppSettings?
    private weak var profileManager: ProfileManager?
    private weak var syncService: FeedSyncService?

    private var listener: NWListener?
    private let networkQueue = DispatchQueue(label: "com.chromarss.local-mcp-server")
    private let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private init() {}

    func configure(settings: AppSettings, profileManager: ProfileManager, syncService: FeedSyncService) {
        self.settings = settings
        self.profileManager = profileManager
        self.syncService = syncService
        syncLifecycle()
    }

    func syncLifecycle() {
        guard let settings else { return }
        if settings.mcpBridgeEnabled {
            startIfNeeded()
        } else {
            stop()
        }
    }

    func startIfNeeded() {
        guard listener == nil else {
            writeDiscoveryFileIfReady()
            return
        }
        guard let settings else { return }

        lastError = nil
        let preferredPort = settings.mcpBridgePort
        let nwPort: NWEndpoint.Port = (preferredPort > 1024 && preferredPort <= 65535)
            ? (NWEndpoint.Port(rawValue: UInt16(preferredPort)) ?? .any)
            : .any

        startListener(on: nwPort, allowFallbackToEphemeral: nwPort != .any)
    }

    private func startListener(on port: NWEndpoint.Port, allowFallbackToEphemeral: Bool) {
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: port)

            let newListener = try NWListener(using: params)
            newListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.listeningPort = Int(newListener.port?.rawValue ?? 0)
                        self.isRunning = self.listeningPort > 0
                        self.lastError = nil
                        self.writeDiscoveryFileIfReady()
                    case .failed(let error):
                        self.listener?.cancel()
                        self.listener = nil
                        self.isRunning = false
                        self.listeningPort = 0
                        if allowFallbackToEphemeral {
                            self.startListener(on: .any, allowFallbackToEphemeral: false)
                        } else {
                            self.lastError = "MCP server failed: \(error.localizedDescription)"
                            self.removeDiscoveryFile()
                        }
                    case .cancelled:
                        self.isRunning = false
                        self.listeningPort = 0
                    default:
                        break
                    }
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }

            listener = newListener
            newListener.start(queue: networkQueue)
        } catch {
            if allowFallbackToEphemeral {
                startListener(on: .any, allowFallbackToEphemeral: false)
            } else {
                isRunning = false
                listeningPort = 0
                lastError = "Failed to bind MCP server: \(error.localizedDescription)"
            }
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
        listeningPort = 0
        removeDiscoveryFile()
    }

    var effectivePort: Int {
        if listeningPort > 0 { return listeningPort }
        return settings?.mcpBridgePort ?? Self.defaultPort
    }

    var baseURLString: String {
        "http://127.0.0.1:\(effectivePort)"
    }

    var mcpEndpointURLString: String {
        "\(baseURLString)/mcp"
    }

    var openAPIURLString: String {
        "\(baseURLString)/openapi.json"
    }

    var healthURLString: String {
        "\(baseURLString)/health"
    }

    func claudeGeminiMCPConfigJSON(stdioScriptPath: String = "/path/to/ChromaRSS/mcp/chromarss_mcp.py") -> String {
        let token = settings?.mcpAuthToken ?? "<token>"
        let config: [String: Any] = [
            "mcpServers": [
                "chromarss": [
                    "command": "python3",
                    "args": [stdioScriptPath],
                    "env": [
                        "CHROMARSS_MCP_URL": mcpEndpointURLString,
                        "CHROMARSS_MCP_TOKEN": token
                    ]
                ],
                "chromarss-http": [
                    "url": mcpEndpointURLString,
                    "headers": [
                        "Authorization": "Bearer \(token)"
                    ]
                ]
            ]
        ]
        return Self.prettyJSONString(config) ?? "{}"
    }

    func writeDiscoveryFileIfReady() {
        guard isRunning, listeningPort > 0, let settings else { return }
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return
        }
        let dirURL = appSupport.appendingPathComponent("ChromaRSS", isDirectory: true)
        let fileURL = dirURL.appendingPathComponent("mcp-bridge.json")
        #if os(macOS)
        let platform = "macOS"
        #else
        let platform = "iOS"
        #endif

        let payload: [String: Any] = [
            "version": 1,
            "pid": Int(ProcessInfo.processInfo.processIdentifier),
            "platform": platform,
            "port": listeningPort,
            "baseURL": baseURLString,
            "mcpEndpoint": mcpEndpointURLString,
            "openApiURL": openAPIURLString,
            "healthURL": healthURLString,
            "token": settings.mcpAuthToken,
            "updatedAt": isoFormatter.string(from: Date())
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else {
            return
        }

        do {
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: fileURL.path)
            discoveryFileURL = fileURL
        } catch {
            lastError = "Unable to write discovery file: \(error.localizedDescription)"
        }
    }

    private func removeDiscoveryFile() {
        guard let url = discoveryFileURL else { return }
        try? FileManager.default.removeItem(at: url)
        discoveryFileURL = nil
    }

    // MARK: - HTTP Connection Lifecycle

    nonisolated private func accept(_ connection: NWConnection) {
        let queue = DispatchQueue(label: "com.chromarss.local-mcp-conn.\(UUID().uuidString)")
        let buffer = HTTPRequestBuffer()
        connection.start(queue: queue)
        receiveChunk(on: connection, buffer: buffer, queue: queue)
    }

    nonisolated private func receiveChunk(on connection: NWConnection, buffer: HTTPRequestBuffer, queue: DispatchQueue) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if let error {
                _ = error
                connection.cancel()
                return
            }

            if let data, !data.isEmpty {
                switch buffer.append(data) {
                case .incomplete:
                    if !isComplete {
                        self.receiveChunk(on: connection, buffer: buffer, queue: queue)
                    } else {
                        self.sendHTTPResponse(on: connection, status: 400, statusText: "Bad Request", json: ["error": "Incomplete HTTP request"])
                    }
                case .tooLarge:
                    self.sendHTTPResponse(on: connection, status: 413, statusText: "Payload Too Large", json: ["error": "Request exceeds 2 MB limit"])
                case .malformed(let reason):
                    self.sendHTTPResponse(on: connection, status: 400, statusText: "Bad Request", json: ["error": reason])
                case .ready(let request):
                    Task { @MainActor [weak self] in
                        guard let self else {
                            connection.cancel()
                            return
                        }
                        let response = await self.handleHTTPRequest(request)
                        self.sendRawHTTPResponse(on: connection, response: response)
                    }
                }
            } else if isComplete {
                connection.cancel()
            } else {
                self.receiveChunk(on: connection, buffer: buffer, queue: queue)
            }
        }
    }

    nonisolated private func sendHTTPResponse(
        on connection: NWConnection,
        status: Int,
        statusText: String,
        json: Any
    ) {
        let body = (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])) ?? Data("{}".utf8)
        let response = HTTPResponsePayload(status: status, statusText: statusText, body: body)
        sendRawHTTPResponse(on: connection, response: response)
    }

    nonisolated private func sendRawHTTPResponse(on connection: NWConnection, response: HTTPResponsePayload) {
        var header = "HTTP/1.1 \(response.status) \(response.statusText)\r\n"
        header += "Content-Type: \(response.contentType)\r\n"
        header += "Content-Length: \(response.body.count)\r\n"
        header += "Access-Control-Allow-Origin: *\r\n"
        header += "Access-Control-Allow-Headers: Authorization, Content-Type, Mcp-Session-Id\r\n"
        header += "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n"
        header += "Cache-Control: no-store\r\n"
        header += "Connection: close\r\n\r\n"

        var payload = Data(header.utf8)
        payload.append(response.body)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - HTTP Router

    private func handleHTTPRequest(_ request: HTTPRequestPayload) async -> HTTPResponsePayload {
        if request.method == "OPTIONS" {
            return HTTPResponsePayload(status: 204, statusText: "No Content", body: Data(), contentType: "text/plain")
        }

        if request.path == "/health" && request.method == "GET" {
            return HTTPResponsePayload.json(200, "OK", [
                "status": "ok",
                "app": "ChromaRSS",
                "port": effectivePort,
                "protocolVersion": "2025-03-26",
                "activeProfile": profileManager?.activeProfile.name ?? "Default",
                "profilesCount": profileManager?.profiles.count ?? 1
            ])
        }

        if request.path == "/openapi.json" && request.method == "GET" {
            return HTTPResponsePayload.json(200, "OK", buildOpenAPISpec())
        }

        guard isAuthorized(request.authorizationHeader) else {
            return HTTPResponsePayload.json(401, "Unauthorized", [
                "error": "Unauthorized",
                "message": "Provide Authorization: Bearer <mcpAuthToken> from ChromaRSS Settings."
            ])
        }

        if request.path == "/mcp" && request.method == "POST" {
            return await handleMCPRequest(body: request.body)
        }

        switch (request.method, request.path) {
        case ("GET", "/api/profiles"):
            return HTTPResponsePayload.json(200, "OK", toolListProfiles())
        case ("GET", "/api/feeds"):
            return HTTPResponsePayload.json(200, "OK", toolListFeeds(args: request.queryParameters))
        case ("GET", "/api/articles"):
            return HTTPResponsePayload.json(200, "OK", toolGetArticles(args: request.queryParameters))
        case ("GET", "/api/articles/content"):
            let result = await toolGetArticleContent(args: request.queryParameters)
            if let errorMessage = result["error"] as? String {
                return HTTPResponsePayload.json(404, "Not Found", ["error": errorMessage])
            }
            return HTTPResponsePayload.json(200, "OK", result)
        case ("GET", "/api/bookmarks"):
            return HTTPResponsePayload.json(200, "OK", toolListBookmarks(args: request.queryParameters))
        case ("POST", "/api/bookmarks"):
            let bodyArgs = (try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]) ?? [:]
            let result = toolSaveBookmark(args: bodyArgs)
            if let errorMessage = result["error"] as? String {
                return HTTPResponsePayload.json(400, "Bad Request", ["error": errorMessage])
            }
            return HTTPResponsePayload.json(200, "OK", result)
        case ("POST", "/api/feeds"):
            let bodyArgs = (try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]) ?? [:]
            let result = await toolSubscribeFeed(args: bodyArgs)
            if let errorMessage = result["error"] as? String {
                return HTTPResponsePayload.json(400, "Bad Request", ["error": errorMessage])
            }
            return HTTPResponsePayload.json(200, "OK", result)
        case ("POST", "/api/articles/mark-read"):
            let bodyArgs = (try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]) ?? [:]
            let result = toolMarkArticlesRead(args: bodyArgs)
            if let errorMessage = result["error"] as? String {
                return HTTPResponsePayload.json(400, "Bad Request", ["error": errorMessage])
            }
            return HTTPResponsePayload.json(200, "OK", result)
        default:
            return HTTPResponsePayload.json(404, "Not Found", [
                "error": "Not Found",
                "path": request.path
            ])
        }
    }

    private func isAuthorized(_ authorizationHeader: String?) -> Bool {
        guard let token = settings?.mcpAuthToken, !token.isEmpty else { return false }
        guard let header = authorizationHeader?.trimmingCharacters(in: .whitespacesAndNewlines),
              header.lowercased().hasPrefix("bearer ") else {
            return false
        }
        let provided = String(header.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.constantTimeEquals(provided, token)
    }

    private static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (byteA, byteB) in zip(a, b) {
            diff |= byteA ^ byteB
        }
        return diff == 0
    }

    // MARK: - MCP JSON-RPC 2.0 Dispatcher

    private func handleMCPRequest(body: Data) async -> HTTPResponsePayload {
        guard let object = try? JSONSerialization.jsonObject(with: body) else {
            return HTTPResponsePayload.json(400, "Bad Request", jsonRPCError(id: NSNull(), code: -32700, message: "Parse error"))
        }

        if let rpcObject = object as? [String: Any] {
            guard let response = await dispatchJSONRPCObject(rpcObject) else {
                return HTTPResponsePayload(status: 202, statusText: "Accepted", body: Data(), contentType: "application/json")
            }
            return HTTPResponsePayload.json(200, "OK", response)
        }

        if let batch = object as? [[String: Any]] {
            var responses: [[String: Any]] = []
            for item in batch {
                if let resp = await dispatchJSONRPCObject(item) {
                    responses.append(resp)
                }
            }
            if responses.isEmpty {
                return HTTPResponsePayload(status: 202, statusText: "Accepted", body: Data(), contentType: "application/json")
            }
            return HTTPResponsePayload.json(200, "OK", responses)
        }

        return HTTPResponsePayload.json(400, "Bad Request", jsonRPCError(id: NSNull(), code: -32600, message: "Invalid Request"))
    }

    private func dispatchJSONRPCObject(_ rpc: [String: Any]) async -> [String: Any]? {
        let requestID = rpc["id"]
        guard let method = rpc["method"] as? String else {
            if requestID == nil { return nil }
            return jsonRPCError(id: requestID ?? NSNull(), code: -32600, message: "Invalid Request: missing method")
        }

        let params = rpc["params"] as? [String: Any] ?? [:]

        switch method {
        case "notifications/initialized", "notifications/cancelled":
            return nil
        case "initialize":
            let requestedVersion = (params["protocolVersion"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let version = (requestedVersion?.isEmpty == false) ? requestedVersion! : "2025-03-26"
            let result: [String: Any] = [
                "protocolVersion": version,
                "capabilities": [
                    "tools": [
                        "listChanged": false
                    ]
                ],
                "serverInfo": [
                    "name": "chromarss",
                    "version": "1.0.0"
                ],
                "instructions": "Use ChromaRSS tools to read profiles, RSS/RSSHub feeds, unread/starred articles, full article text, bookmarks, and snippets, or save new bookmarks and subscriptions."
            ]
            return jsonRPCResult(id: requestID ?? NSNull(), result: result)
        case "ping":
            return jsonRPCResult(id: requestID ?? NSNull(), result: [String: Any]())
        case "tools/list":
            return jsonRPCResult(id: requestID ?? NSNull(), result: ["tools": Self.mcpToolDefinitions])
        case "tools/call":
            guard let name = params["name"] as? String, !name.isEmpty else {
                return jsonRPCError(id: requestID ?? NSNull(), code: -32602, message: "Missing tool name")
            }
            let args = params["arguments"] as? [String: Any] ?? [:]
            let toolPayload = await executeTool(named: name, arguments: args)
            let isError = (toolPayload["error"] as? String) != nil
            let prettyText = Self.prettyJSONString(toolPayload) ?? "{}"
            return jsonRPCResult(id: requestID ?? NSNull(), result: [
                "content": [
                    [
                        "type": "text",
                        "text": prettyText
                    ]
                ],
                "structuredContent": toolPayload,
                "isError": isError
            ])
        default:
            if requestID == nil { return nil }
            return jsonRPCError(id: requestID ?? NSNull(), code: -32601, message: "Method not found: \(method)")
        }
    }

    private func jsonRPCResult(id: Any, result: Any) -> [String: Any] {
        [
            "jsonrpc": "2.0",
            "id": id,
            "result": result
        ]
    }

    private func jsonRPCError(id: Any, code: Int, message: String) -> [String: Any] {
        [
            "jsonrpc": "2.0",
            "id": id,
            "error": [
                "code": code,
                "message": message
            ]
        ]
    }

    // MARK: - Tool Implementations

    private func executeTool(named name: String, arguments: [String: Any]) async -> [String: Any] {
        switch name {
        case "list_profiles":
            return toolListProfiles()
        case "list_feeds":
            return toolListFeeds(args: arguments)
        case "get_articles":
            return toolGetArticles(args: arguments)
        case "get_article_content":
            return await toolGetArticleContent(args: arguments)
        case "list_bookmarks":
            return toolListBookmarks(args: arguments)
        case "save_bookmark":
            return toolSaveBookmark(args: arguments)
        case "subscribe_feed":
            return await toolSubscribeFeed(args: arguments)
        case "mark_articles_read":
            return toolMarkArticlesRead(args: arguments)
        default:
            return ["error": "Unknown tool: \(name)"]
        }
    }

    private func context(for profileArgument: Any?) -> (FeedProfile, ModelContext)? {
        guard let profileManager else { return nil }
        let profile = profileManager.profile(matching: profileArgument as? String)
        let modelContext = profileManager.container(for: profile).mainContext
        return (profile, modelContext)
    }

    private func toolListProfiles() -> [String: Any] {
        guard let profileManager else {
            return ["error": "ProfileManager unavailable"]
        }
        let items: [[String: Any]] = profileManager.profiles.map { profile in
            [
                "id": profile.id,
                "name": profile.name,
                "icon": profile.icon,
                "colorName": profile.colorName,
                "isDefault": profile.isDefault,
                "isActive": profile.id == profileManager.activeProfile.id,
                "feedCount": profileManager.feedCount(for: profile),
                "folderOrder": profile.folderOrder ?? []
            ]
        }
        return [
            "activeProfileId": profileManager.activeProfile.id,
            "profiles": items
        ]
    }

    private func toolListFeeds(args: [String: Any]) -> [String: Any] {
        guard let (profile, modelContext) = context(for: args["profile"]) else {
            return ["error": "ProfileManager unavailable"]
        }
        let folderFilter = (args["folder"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        let pid = profile.id
        let descriptor = FetchDescriptor<Feed>(
            predicate: #Predicate { $0.profileID == pid },
            sortBy: [SortDescriptor(\.title, order: .forward)]
        )
        let allFeeds = (try? modelContext.fetch(descriptor)) ?? []
        let filtered = allFeeds.filter { feed in
            guard let folderFilter, !folderFilter.isEmpty else { return true }
            return (feed.folderName ?? "").caseInsensitiveCompare(folderFilter) == .orderedSame
        }

        let feedPayloads: [[String: Any]] = filtered.map { feed in
            var dict: [String: Any] = [
                "feedURL": feed.feedURL,
                "title": feed.title,
                "unreadCount": feed.unreadCount,
                "totalArticles": feed.articles.count,
                "createdAt": isoFormatter.string(from: feed.createdAt)
            ]
            if let siteURL = feed.siteURL { dict["siteURL"] = siteURL }
            if let description = feed.feedDescription { dict["description"] = description }
            if let folderName = feed.folderName { dict["folder"] = folderName }
            if let lastUpdated = feed.lastUpdated { dict["lastUpdated"] = isoFormatter.string(from: lastUpdated) }
            return dict
        }

        return [
            "profile": profile.name,
            "profileId": profile.id,
            "count": feedPayloads.count,
            "feeds": feedPayloads
        ]
    }

    private func toolGetArticles(args: [String: Any]) -> [String: Any] {
        guard let (profile, modelContext) = context(for: args["profile"]) else {
            return ["error": "ProfileManager unavailable"]
        }

        let feedURLFilter = (args["feed_url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let unreadOnly = Self.boolArg(args["unread_only"])
        let starredOnly = Self.boolArg(args["starred_only"])
        let includeContent = Self.boolArg(args["include_content"])
        let query = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let limit = min(max(Self.intArg(args["limit"], defaultValue: 30), 1), 200)

        let pid = profile.id
        let descriptor = FetchDescriptor<Article>(
            predicate: #Predicate { $0.profileID == pid },
            sortBy: [SortDescriptor(\.sortDate, order: .reverse)]
        )
        let fetched = (try? modelContext.fetch(descriptor)) ?? []

        var matched: [[String: Any]] = []
        matched.reserveCapacity(limit)

        for article in fetched {
            if let feedURLFilter, !feedURLFilter.isEmpty,
               article.feedURL.caseInsensitiveCompare(feedURLFilter) != .orderedSame {
                continue
            }
            if unreadOnly && article.isRead { continue }
            if starredOnly && !article.isStarred { continue }

            let summaryText = HTMLTextExtractor.plainText(from: article.summary ?? "", maxLength: 600)
            if !query.isEmpty {
                let haystack = [
                    article.title,
                    article.author ?? "",
                    summaryText,
                    article.feed?.title ?? "",
                    article.link
                ].joined(separator: " ").lowercased()
                if !haystack.contains(query) { continue }
            }

            var item: [String: Any] = [
                "uniqueKey": article.uniqueKey,
                "feedURL": article.feedURL,
                "feedTitle": article.feed?.title ?? article.feedURL,
                "title": article.title,
                "link": article.link,
                "isRead": article.isRead,
                "isStarred": article.isStarred,
                "sortDate": isoFormatter.string(from: article.sortDate)
            ]
            if let author = article.author { item["author"] = author }
            if !summaryText.isEmpty { item["summary"] = summaryText }
            if let publishedAt = article.publishedAt {
                item["publishedAt"] = isoFormatter.string(from: publishedAt)
            }
            if includeContent {
                let bodyText = HTMLTextExtractor.plainText(
                    from: article.contentHTML ?? article.summary ?? "",
                    maxLength: 8000,
                    preserveParagraphs: true
                )
                item["contentText"] = bodyText
            }
            matched.append(item)
            if matched.count >= limit { break }
        }

        return [
            "profile": profile.name,
            "profileId": profile.id,
            "count": matched.count,
            "articles": matched
        ]
    }

    private func toolGetArticleContent(args: [String: Any]) async -> [String: Any] {
        guard let (profile, modelContext) = context(for: args["profile"]) else {
            return ["error": "ProfileManager unavailable"]
        }

        let articleKey = (args["article_key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawURL = (args["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fetchFull = Self.boolArg(args["fetch_full"])

        guard !articleKey.isEmpty || !rawURL.isEmpty else {
            return ["error": "Provide either article_key or url."]
        }

        let pid = profile.id
        var article: Article?
        if !articleKey.isEmpty {
            let descriptor = FetchDescriptor<Article>(predicate: #Predicate { $0.profileID == pid && $0.uniqueKey == articleKey })
            article = try? modelContext.fetch(descriptor).first
        } else if !rawURL.isEmpty {
            let descriptor = FetchDescriptor<Article>(predicate: #Predicate { $0.profileID == pid && $0.link == rawURL })
            article = try? modelContext.fetch(descriptor).first
        }

        let targetURL = article?.resolvedURL ?? URL(string: rawURL)
        var text = HTMLTextExtractor.plainText(
            from: article?.contentHTML ?? article?.summary ?? "",
            maxLength: 24000,
            preserveParagraphs: true
        )
        var engine = "rss"

        if fetchFull || text.count < 200, let targetURL {
            if let extracted = await ArticleContentFetcher.fetchExtractedArticle(from: targetURL, forceWebSession: false) {
                let extractedText = HTMLTextExtractor.plainText(
                    from: extracted.contentHTML,
                    maxLength: 24000,
                    preserveParagraphs: true
                )
                if !extractedText.isEmpty {
                    text = extractedText
                    engine = extracted.engine
                    if let article {
                        article.contentHTML = extracted.contentHTML
                        try? modelContext.save()
                    }
                }
            }
        }

        if article == nil && text.isEmpty {
            return ["error": "Article not found and live extraction returned no readable content."]
        }

        var response: [String: Any] = [
            "profile": profile.name,
            "engine": engine,
            "title": article?.title ?? targetURL?.host ?? rawURL,
            "url": article?.link ?? targetURL?.absoluteString ?? rawURL,
            "contentText": text
        ]
        if let uniqueKey = article?.uniqueKey { response["uniqueKey"] = uniqueKey }
        if let author = article?.author { response["author"] = author }
        if let feedTitle = article?.feed?.title { response["feedTitle"] = feedTitle }
        if let publishedAt = article?.publishedAt { response["publishedAt"] = isoFormatter.string(from: publishedAt) }
        return response
    }

    private func toolListBookmarks(args: [String: Any]) -> [String: Any] {
        guard let (profile, modelContext) = context(for: args["profile"]) else {
            return ["error": "ProfileManager unavailable"]
        }

        let tagFilter = (args["tag"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let snippetsOnly = Self.boolArg(args["snippets_only"])
        let query = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let limit = min(max(Self.intArg(args["limit"], defaultValue: 50), 1), 200)

        let pid = profile.id
        let descriptor = FetchDescriptor<BookmarkItem>(
            predicate: #Predicate { $0.profileID == pid },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        let fetched = (try? modelContext.fetch(descriptor)) ?? []

        var matched: [[String: Any]] = []
        matched.reserveCapacity(limit)

        for item in fetched {
            if snippetsOnly && !item.isSnippet { continue }
            if !tagFilter.isEmpty && !item.tags.contains(where: { $0.lowercased() == tagFilter }) {
                continue
            }
            if !query.isEmpty {
                let haystack = [
                    item.title,
                    item.url,
                    item.sourceName ?? "",
                    item.snippetText ?? "",
                    item.note ?? "",
                    item.tags.joined(separator: " ")
                ].joined(separator: " ").lowercased()
                if !haystack.contains(query) { continue }
            }

            var payload: [String: Any] = [
                "id": item.id.uuidString,
                "url": item.url,
                "title": item.title,
                "tags": item.tags,
                "isSnippet": item.isSnippet,
                "createdAt": isoFormatter.string(from: item.createdAt)
            ]
            if let sourceName = item.sourceName { payload["sourceName"] = sourceName }
            if let snippet = item.snippetText { payload["snippetText"] = snippet }
            if let note = item.note { payload["note"] = note }
            matched.append(payload)
            if matched.count >= limit { break }
        }

        return [
            "profile": profile.name,
            "profileId": profile.id,
            "count": matched.count,
            "bookmarks": matched
        ]
    }

    private func toolSaveBookmark(args: [String: Any]) -> [String: Any] {
        guard let (profile, modelContext) = context(for: args["profile"]) else {
            return ["error": "ProfileManager unavailable"]
        }

        let rawURL = (args["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !rawURL.isEmpty, let normalizedURL = FeedDiscovery.normalizedURL(from: rawURL)?.absoluteString else {
            return ["error": "Valid url is required."]
        }

        let rawTitle = (args["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedTitle = rawTitle.isEmpty ? normalizedURL : rawTitle
        let snippet = (args["snippet"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = (args["note"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let sourceName = (args["source_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawTags = (args["tags"] as? [String]) ?? []
        let normalizedTags = BookmarkTagCodec.normalize(rawTags)

        let bookmark: BookmarkItem
        if let snippet, !snippet.isEmpty {
            if let existing = QuickBookmarkHelper.findSnippetBookmark(
                for: normalizedURL,
                snippetText: snippet,
                profileID: profile.id,
                in: modelContext
            ) {
                existing.title = BookmarkMergeLogic.pickBestTitle(existing: existing.title, incoming: resolvedTitle, url: normalizedURL)
                existing.sourceName = (sourceName?.isEmpty == true ? nil : sourceName) ?? existing.sourceName
                existing.note = BookmarkMergeLogic.mergeNotes(existing.note, note)
                existing.tags = BookmarkMergeLogic.mergeTags(existing.tags, normalizedTags)
                existing.createdAt = Date()
                do {
                    try modelContext.save()
                } catch {
                    return ["error": "Failed to save bookmark: \(error.localizedDescription)"]
                }
                bookmark = existing
            } else {
                let created = BookmarkItem(
                    url: normalizedURL,
                    title: resolvedTitle,
                    sourceName: sourceName?.isEmpty == true ? nil : sourceName,
                    snippetText: snippet,
                    note: note?.isEmpty == true ? nil : note,
                    tags: normalizedTags,
                    profileID: profile.id
                )
                modelContext.insert(created)
                do {
                    try modelContext.save()
                } catch {
                    return ["error": "Failed to save bookmark: \(error.localizedDescription)"]
                }
                bookmark = created
            }
        } else {
            bookmark = QuickBookmarkHelper.upsertPageBookmark(
                url: normalizedURL,
                title: resolvedTitle,
                sourceName: sourceName?.isEmpty == true ? nil : sourceName,
                note: note?.isEmpty == true ? nil : note,
                tags: normalizedTags,
                mergeExistingTags: true,
                profileID: profile.id,
                in: modelContext
            )
        }

        return [
            "saved": true,
            "profile": profile.name,
            "bookmark": [
                "id": bookmark.id.uuidString,
                "url": bookmark.url,
                "title": bookmark.title,
                "tags": bookmark.tags,
                "isSnippet": bookmark.isSnippet,
                "createdAt": isoFormatter.string(from: bookmark.createdAt)
            ]
        ]
    }

    private func toolSubscribeFeed(args: [String: Any]) async -> [String: Any] {
        guard let syncService else {
            return ["error": "FeedSyncService unavailable"]
        }
        guard let (profile, modelContext) = context(for: args["profile"]) else {
            return ["error": "ProfileManager unavailable"]
        }

        let urlInput = (args["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !urlInput.isEmpty else {
            return ["error": "url is required (supports https:// and rsshub:// routes)."]
        }
        let folderName = (args["folder"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let preferExt = Self.boolArg(args["prefer_extension_browser"])

        do {
            let feed = try await syncService.subscribe(
                urlInput: urlInput,
                folderName: folderName?.isEmpty == true ? nil : folderName,
                preferExtensionBrowser: preferExt,
                profileID: profile.id,
                in: modelContext
            )
            return [
                "subscribed": true,
                "profile": profile.name,
                "feed": [
                    "feedURL": feed.feedURL,
                    "title": feed.title,
                    "folder": feed.folderName ?? "",
                    "unreadCount": feed.unreadCount
                ]
            ]
        } catch {
            return ["error": "Subscription failed: \(error.localizedDescription)"]
        }
    }

    private func toolMarkArticlesRead(args: [String: Any]) -> [String: Any] {
        guard let (profile, modelContext) = context(for: args["profile"]) else {
            return ["error": "ProfileManager unavailable"]
        }

        let keys = (args["article_keys"] as? [String])?.filter { !$0.isEmpty } ?? []
        let feedURL = (args["feed_url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let markAsRead: Bool
        if let explicit = args["is_read"] {
            markAsRead = Self.boolArg(explicit)
        } else {
            markAsRead = true
        }

        guard !keys.isEmpty || !feedURL.isEmpty else {
            return ["error": "Provide article_keys or feed_url."]
        }

        let pid = profile.id
        let descriptor = FetchDescriptor<Article>(predicate: #Predicate { $0.profileID == pid })
        let allArticles = (try? modelContext.fetch(descriptor)) ?? []
        let keySet = Set(keys)

        var updatedCount = 0
        for article in allArticles {
            let matchesKey = !keySet.isEmpty && keySet.contains(article.uniqueKey)
            let matchesFeed = !feedURL.isEmpty && article.feedURL.caseInsensitiveCompare(feedURL) == .orderedSame
            if matchesKey || matchesFeed {
                if article.isRead != markAsRead {
                    article.isRead = markAsRead
                    updatedCount += 1
                }
            }
        }

        do {
            try modelContext.save()
        } catch {
            return ["error": "Failed to update articles: \(error.localizedDescription)"]
        }

        return [
            "updated": updatedCount,
            "isRead": markAsRead,
            "profile": profile.name
        ]
    }

    // MARK: - OpenAPI 3.1 + MCP Tool Schemas

    private func buildOpenAPISpec() -> [String: Any] {
        [
            "openapi": "3.1.0",
            "info": [
                "title": "ChromaRSS Local AI & MCP API",
                "version": "1.0.0",
                "description": "Local loopback REST + MCP bridge for reading ChromaRSS profiles, RSS/RSSHub feeds, unread/starred articles, full article text, and managing bookmarks or subscriptions."
            ],
            "servers": [
                ["url": baseURLString, "description": "Local running ChromaRSS instance"]
            ],
            "components": [
                "securitySchemes": [
                    "bearerAuth": [
                        "type": "http",
                        "scheme": "bearer",
                        "bearerFormat": "OpaqueToken"
                    ]
                ]
            ],
            "security": [
                ["bearerAuth": []]
            ],
            "paths": [
                "/api/profiles": [
                    "get": [
                        "operationId": "listProfiles",
                        "summary": "List ChromaRSS workspace profiles",
                        "responses": ["200": ["description": "Profile list"]]
                    ]
                ],
                "/api/feeds": [
                    "get": [
                        "operationId": "listFeeds",
                        "summary": "List subscribed RSS and RSSHub feeds",
                        "parameters": [
                            ["name": "profile", "in": "query", "schema": ["type": "string"]],
                            ["name": "folder", "in": "query", "schema": ["type": "string"]]
                        ],
                        "responses": ["200": ["description": "Feed list"]]
                    ],
                    "post": [
                        "operationId": "subscribeFeed",
                        "summary": "Subscribe to an RSS/Atom/JSON feed or rsshub:// route",
                        "requestBody": [
                            "required": true,
                            "content": [
                                "application/json": [
                                    "schema": [
                                        "type": "object",
                                        "required": ["url"],
                                        "properties": [
                                            "url": ["type": "string"],
                                            "folder": ["type": "string"],
                                            "profile": ["type": "string"]
                                        ]
                                    ]
                                ]
                            ]
                        ],
                        "responses": ["200": ["description": "Subscribed feed summary"]]
                    ]
                ],
                "/api/articles": [
                    "get": [
                        "operationId": "getArticles",
                        "summary": "Query recent, unread, starred, or search-matched articles",
                        "parameters": [
                            ["name": "profile", "in": "query", "schema": ["type": "string"]],
                            ["name": "feed_url", "in": "query", "schema": ["type": "string"]],
                            ["name": "unread_only", "in": "query", "schema": ["type": "boolean"]],
                            ["name": "starred_only", "in": "query", "schema": ["type": "boolean"]],
                            ["name": "query", "in": "query", "schema": ["type": "string"]],
                            ["name": "limit", "in": "query", "schema": ["type": "integer"]],
                            ["name": "include_content", "in": "query", "schema": ["type": "boolean"]]
                        ],
                        "responses": ["200": ["description": "Matching articles"]]
                    ]
                ],
                "/api/articles/content": [
                    "get": [
                        "operationId": "getArticleContent",
                        "summary": "Extract clean full-text content for an article or URL",
                        "parameters": [
                            ["name": "profile", "in": "query", "schema": ["type": "string"]],
                            ["name": "article_key", "in": "query", "schema": ["type": "string"]],
                            ["name": "url", "in": "query", "schema": ["type": "string"]],
                            ["name": "fetch_full", "in": "query", "schema": ["type": "boolean"]]
                        ],
                        "responses": ["200": ["description": "Extracted article plain text"]]
                    ]
                ],
                "/api/bookmarks": [
                    "get": [
                        "operationId": "listBookmarks",
                        "summary": "List saved bookmarks and text snippets filtered by tag or search query",
                        "parameters": [
                            ["name": "profile", "in": "query", "schema": ["type": "string"]],
                            ["name": "tag", "in": "query", "schema": ["type": "string"]],
                            ["name": "snippets_only", "in": "query", "schema": ["type": "boolean"]],
                            ["name": "query", "in": "query", "schema": ["type": "string"]],
                            ["name": "limit", "in": "query", "schema": ["type": "integer"]]
                        ],
                        "responses": ["200": ["description": "Bookmarks list"]]
                    ],
                    "post": [
                        "operationId": "saveBookmark",
                        "summary": "Save a webpage bookmark or highlighted snippet with tags and notes",
                        "requestBody": [
                            "required": true,
                            "content": [
                                "application/json": [
                                    "schema": [
                                        "type": "object",
                                        "required": ["url"],
                                        "properties": [
                                            "url": ["type": "string"],
                                            "title": ["type": "string"],
                                            "snippet": ["type": "string"],
                                            "note": ["type": "string"],
                                            "tags": ["type": "array", "items": ["type": "string"]],
                                            "source_name": ["type": "string"],
                                            "profile": ["type": "string"]
                                        ]
                                    ]
                                ]
                            ]
                        ],
                        "responses": ["200": ["description": "Saved bookmark metadata"]]
                    ]
                ],
                "/api/articles/mark-read": [
                    "post": [
                        "operationId": "markArticlesRead",
                        "summary": "Mark specific articles or an entire feed as read or unread",
                        "requestBody": [
                            "required": true,
                            "content": [
                                "application/json": [
                                    "schema": [
                                        "type": "object",
                                        "properties": [
                                            "article_keys": ["type": "array", "items": ["type": "string"]],
                                            "feed_url": ["type": "string"],
                                            "is_read": ["type": "boolean"],
                                            "profile": ["type": "string"]
                                        ]
                                    ]
                                ]
                            ]
                        ],
                        "responses": ["200": ["description": "Updated count"]]
                    ]
                ]
            ]
        ]
    }

    static let mcpToolDefinitions: [[String: Any]] = [
        [
            "name": "list_profiles",
            "description": "List all ChromaRSS workspace profiles, active profile ID, folder ordering, and feed counts.",
            "inputSchema": [
                "type": "object",
                "properties": [:]
            ]
        ],
        [
            "name": "list_feeds",
            "description": "List subscribed RSS/Atom/JSON and rsshub:// feeds with unread counts and folder groups.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "profile": ["type": "string", "description": "Optional profile ID or name. Defaults to active profile."],
                    "folder": ["type": "string", "description": "Optional folder/group name filter."]
                ]
            ]
        ],
        [
            "name": "get_articles",
            "description": "Query articles by feed URL, unread/starred state, or keyword search.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "profile": ["type": "string"],
                    "feed_url": ["type": "string"],
                    "unread_only": ["type": "boolean"],
                    "starred_only": ["type": "boolean"],
                    "query": ["type": "string", "description": "Case-insensitive keyword filter across title, author, summary, and feed title."],
                    "limit": ["type": "integer", "minimum": 1, "maximum": 200],
                    "include_content": ["type": "boolean"]
                ]
            ]
        ],
        [
            "name": "get_article_content",
            "description": "Fetch full clean plain-text content for a saved article_key or arbitrary article URL (runs Defuddle reader extraction if fetch_full=true).",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "profile": ["type": "string"],
                    "article_key": ["type": "string"],
                    "url": ["type": "string"],
                    "fetch_full": ["type": "boolean"]
                ]
            ]
        ],
        [
            "name": "list_bookmarks",
            "description": "List saved bookmarks and text snippets, optionally filtered by tag, snippets_only, or keyword.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "profile": ["type": "string"],
                    "tag": ["type": "string"],
                    "snippets_only": ["type": "boolean"],
                    "query": ["type": "string"],
                    "limit": ["type": "integer", "minimum": 1, "maximum": 200]
                ]
            ]
        ],
        [
            "name": "save_bookmark",
            "description": "Save a URL bookmark or highlighted text snippet into ChromaRSS with optional tags and notes.",
            "inputSchema": [
                "type": "object",
                "required": ["url"],
                "properties": [
                    "profile": ["type": "string"],
                    "url": ["type": "string"],
                    "title": ["type": "string"],
                    "snippet": ["type": "string"],
                    "note": ["type": "string"],
                    "tags": ["type": "array", "items": ["type": "string"]],
                    "source_name": ["type": "string"]
                ]
            ]
        ],
        [
            "name": "subscribe_feed",
            "description": "Subscribe to a new RSS/Atom/JSON feed URL or rsshub:// route in a ChromaRSS profile.",
            "inputSchema": [
                "type": "object",
                "required": ["url"],
                "properties": [
                    "profile": ["type": "string"],
                    "url": ["type": "string"],
                    "folder": ["type": "string"],
                    "prefer_extension_browser": ["type": "boolean"]
                ]
            ]
        ],
        [
            "name": "mark_articles_read",
            "description": "Mark specific article_keys or an entire feed_url as read or unread.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "profile": ["type": "string"],
                    "article_keys": ["type": "array", "items": ["type": "string"]],
                    "feed_url": ["type": "string"],
                    "is_read": ["type": "boolean"]
                ]
            ]
        ]
    ]

    // MARK: - Helpers

    private static func boolArg(_ raw: Any?) -> Bool {
        if let boolVal = raw as? Bool { return boolVal }
        if let numVal = raw as? NSNumber { return numVal.boolValue }
        if let strVal = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            return strVal == "true" || strVal == "1" || strVal == "yes"
        }
        return false
    }

    private static func intArg(_ raw: Any?, defaultValue: Int) -> Int {
        if let intVal = raw as? Int { return intVal }
        if let numVal = raw as? NSNumber { return numVal.intValue }
        if let strVal = raw as? String, let parsed = Int(strVal) { return parsed }
        return defaultValue
    }

    private static func prettyJSONString(_ object: Any) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - Nonisolated HTTP Framing Helpers

private struct HTTPRequestPayload: Sendable {
    let method: String
    let path: String
    let queryParameters: [String: String]
    let headers: [String: String]
    let body: Data

    var authorizationHeader: String? {
        headers["authorization"]
    }
}

private struct HTTPResponsePayload: Sendable {
    let status: Int
    let statusText: String
    let body: Data
    var contentType: String = "application/json; charset=utf-8"

    static func json(_ status: Int, _ statusText: String, _ object: Any) -> HTTPResponsePayload {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return HTTPResponsePayload(status: status, statusText: statusText, body: data)
    }
}

private enum HTTPBufferState: Sendable {
    case incomplete
    case tooLarge
    case malformed(String)
    case ready(HTTPRequestPayload)
}

private final class HTTPRequestBuffer: @unchecked Sendable {
    private static let maxRequestBytes = 2 * 1024 * 1024
    private static let headerSeparator = Data("\r\n\r\n".utf8)

    private var data = Data()
    private var parsedHeader: ParsedHTTPHeader?

    private struct ParsedHTTPHeader {
        let method: String
        let path: String
        let queryParameters: [String: String]
        let headers: [String: String]
        let contentLength: Int
        let bodyOffset: Int
    }

    func append(_ chunk: Data) -> HTTPBufferState {
        data.append(chunk)
        if data.count > Self.maxRequestBytes {
            return .tooLarge
        }

        if parsedHeader == nil {
            guard let range = data.range(of: Self.headerSeparator) else {
                return .incomplete
            }
            let headerData = data[..<range.lowerBound]
            guard let headerString = String(data: headerData, encoding: .utf8) else {
                return .malformed("Non-UTF8 HTTP headers")
            }
            let lines = headerString.components(separatedBy: "\r\n")
            guard let requestLine = lines.first else {
                return .malformed("Empty request line")
            }
            let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2 else {
                return .malformed("Malformed request line")
            }
            let method = String(parts[0]).uppercased()
            let rawTarget = String(parts[1])

            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }

            let contentLength = max(Int(headers["content-length"] ?? "0") ?? 0, 0)
            if range.upperBound + contentLength > Self.maxRequestBytes {
                return .tooLarge
            }

            let components = URLComponents(string: "http://127.0.0.1\(rawTarget)")
            let path = components?.path ?? rawTarget
            var queryDict: [String: String] = [:]
            for item in components?.queryItems ?? [] {
                if let value = item.value {
                    queryDict[item.name] = value
                }
            }

            parsedHeader = ParsedHTTPHeader(
                method: method,
                path: path,
                queryParameters: queryDict,
                headers: headers,
                contentLength: contentLength,
                bodyOffset: range.upperBound
            )
        }

        guard let header = parsedHeader else {
            return .incomplete
        }
        let expectedEnd = header.bodyOffset + header.contentLength
        guard data.count >= expectedEnd else {
            return .incomplete
        }

        let body = header.contentLength > 0 ? Data(data[header.bodyOffset..<expectedEnd]) : Data()
        return .ready(
            HTTPRequestPayload(
                method: header.method,
                path: header.path,
                queryParameters: header.queryParameters,
                headers: header.headers,
                body: body
            )
        )
    }
}
