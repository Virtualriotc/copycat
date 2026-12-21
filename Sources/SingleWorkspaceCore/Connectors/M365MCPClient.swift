import CryptoKit
import Foundation
import Network

public struct M365UserProfile: Codable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let email: String

    public init(id: String, displayName: String, email: String) {
        self.id = id
        self.displayName = displayName
        self.email = email
    }
}

public struct DiscoveredLocalMCPServer: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { url }
    public let name: String
    public let url: String
    public let detectedFrom: String
    public let isLikelyWorkspaceChat: Bool

    public init(name: String, url: String, detectedFrom: String, isLikelyWorkspaceChat: Bool) {
        self.name = name
        self.url = url
        self.detectedFrom = detectedFrom
        self.isLikelyWorkspaceChat = isLikelyWorkspaceChat
    }
}

/// Read-only local discovery of Streamable HTTP MCP servers already configured in the user's
/// local AI tools (Claude Code, Cursor, Codex, Antigravity, Claude Desktop).
/// Reads ONLY server names & validated HTTPS/localhost URLs — never touches auth tokens or secrets.
public enum LocalMCPDiscovery {
    private static let chatKeywords = [
        "chat", "m365", "microsoft", "teams", "outlook", "office", "graph", "mail", "inbox", "workspace"
    ]

    public static func discoverAll() -> [DiscoveredLocalMCPServer] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let jsonSources: [(URL, String)] = [
            (home.appendingPathComponent(".claude.json"), "Claude Code"),
            (home.appendingPathComponent(".cursor/mcp.json"), "Cursor"),
            (home.appendingPathComponent(".gemini/antigravity/mcp_config.json"), "Antigravity"),
            (home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json"), "Claude Desktop")
        ]

        var found: [DiscoveredLocalMCPServer] = []
        var seenURLs = Set<String>()

        func appendUnique(_ servers: [DiscoveredLocalMCPServer]) {
            for s in servers where !seenURLs.contains(s.url) {
                seenURLs.insert(s.url)
                found.append(s)
            }
        }

        for (fileURL, label) in jsonSources {
            if let data = try? Data(contentsOf: fileURL) {
                appendUnique(parseJSONConfig(data: data, sourceLabel: label))
            }
        }

        let codexTOML = home.appendingPathComponent(".codex/config.toml")
        if let text = try? String(contentsOf: codexTOML, encoding: .utf8) {
            appendUnique(parseCodexTOML(text: text, sourceLabel: "Codex"))
        }

        return found.sorted { lhs, rhs in
            if lhs.isLikelyWorkspaceChat != rhs.isLikelyWorkspaceChat {
                return lhs.isLikelyWorkspaceChat
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    public static func parseJSONConfig(data: Data, sourceLabel: String) -> [DiscoveredLocalMCPServer] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let servers = (root["mcpServers"] as? [String: Any])
            ?? (root["mcp_servers"] as? [String: Any])
            ?? [:]

        var results: [DiscoveredLocalMCPServer] = []
        for (name, rawVal) in servers {
            guard let cfg = rawVal as? [String: Any] else { continue }
            let rawURL = (cfg["url"] as? String)
                ?? (cfg["serverUrl"] as? String)
                ?? (cfg["httpUrl"] as? String)
            guard let rawURL, let valid = M365MCPClient.validateEndpointURL(rawURL) else { continue }
            let normalized = valid.absoluteString
            results.append(DiscoveredLocalMCPServer(
                name: name,
                url: normalized,
                detectedFrom: sourceLabel,
                isLikelyWorkspaceChat: isWorkspaceChatCandidate(name: name, url: normalized)
            ))
        }
        return results
    }

    public static func parseCodexTOML(text: String, sourceLabel: String) -> [DiscoveredLocalMCPServer] {
        var results: [DiscoveredLocalMCPServer] = []
        var currentServer: String? = nil

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                let section = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                if section.hasPrefix("mcp_servers.") {
                    let rest = String(section.dropFirst("mcp_servers.".count))
                    // Ignore nested tables like `[mcp_servers.foo.http_headers]`
                    currentServer = rest.contains(".") ? nil : rest.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                } else {
                    currentServer = nil
                }
                continue
            }
            guard let serverName = currentServer, line.hasPrefix("url") else { continue }
            guard let eqIdx = line.firstIndex(of: "=") else { continue }
            let rhs = String(line[line.index(after: eqIdx)...])
                .trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if let valid = M365MCPClient.validateEndpointURL(rhs) {
                let normalized = valid.absoluteString
                results.append(DiscoveredLocalMCPServer(
                    name: serverName,
                    url: normalized,
                    detectedFrom: sourceLabel,
                    isLikelyWorkspaceChat: isWorkspaceChatCandidate(name: serverName, url: normalized)
                ))
            }
        }
        return results
    }

    private static func isWorkspaceChatCandidate(name: String, url: String) -> Bool {
        let combined = "\(name) \(url)".lowercased()
        return chatKeywords.contains { combined.contains($0) }
    }
}

public struct M365AuthStatus: Equatable, Sendable {
    public let configuredURL: String
    public let serverName: String
    public let detectedFrom: String?
    public let signedIn: Bool
    public let userName: String?
    public let userEmail: String?
    public let message: String

    public init(
        configuredURL: String = "",
        serverName: String = "Teams & Outlook MCP",
        detectedFrom: String? = nil,
        signedIn: Bool,
        userName: String? = nil,
        userEmail: String? = nil,
        message: String
    ) {
        self.configuredURL = configuredURL
        self.serverName = serverName
        self.detectedFrom = detectedFrom
        self.signedIn = signedIn
        self.userName = userName
        self.userEmail = userEmail
        self.message = message
    }
}

public struct OAuthServerMetadata: Codable, Equatable, Sendable {
    public let authorizationEndpoint: URL
    public let tokenEndpoint: URL
    public let registrationEndpoint: URL?
    public let scope: String

    public init(
        authorizationEndpoint: URL,
        tokenEndpoint: URL,
        registrationEndpoint: URL?,
        scope: String
    ) {
        self.authorizationEndpoint = authorizationEndpoint
        self.tokenEndpoint = tokenEndpoint
        self.registrationEndpoint = registrationEndpoint
        self.scope = scope
    }
}

private struct StoredOAuthTokens: Codable, Sendable {
    let endpointURL: String
    let clientId: String
    let accessToken: String
    let refreshToken: String?
    let expiresAt: Date?
    let tokenEndpointURL: String
}

public enum M365MCPError: Error, LocalizedError, Sendable {
    case endpointNotConfigured
    case invalidEndpointURL(String)
    case notSignedIn
    case oauthDiscoveryFailed(String)
    case oauthRegistrationFailed(String)
    case oauthCancelledOrTimedOut(String)
    case tokenExchangeFailed(String)
    case sessionRefreshUnavailable
    case rpcFailed(String)
    case serverToolError(String)

    public var errorDescription: String? {
        switch self {
        case .endpointNotConfigured: "Enter your Microsoft 365 MCP server URL in Connections first."
        case .invalidEndpointURL(let u): "Invalid MCP server URL: \(u). Use https:// (or http://localhost for local dev)."
        case .notSignedIn: "Sign in to your Microsoft 365 MCP server to sync or send Teams & Outlook messages."
        case .oauthDiscoveryFailed(let m): "Could not discover OAuth 2.1 endpoints: \(m)"
        case .oauthRegistrationFailed(let m): "OAuth client registration failed: \(m)"
        case .oauthCancelledOrTimedOut(let m): "Sign-in did not complete: \(m)"
        case .tokenExchangeFailed(let m): "OAuth token exchange failed: \(m)"
        case .sessionRefreshUnavailable: "Your Microsoft 365 server can't renew the session right now. You're still signed in, and Copycat will try again."
        case .rpcFailed(let m): "MCP request failed: \(m)"
        case .serverToolError(let m): m
        }
    }
}

/// What one sync fetched from Teams or Outlook.
/// `threads` contains freshly fetched threads to upsert; `preservedThreadIds` lists unchanged cached
/// thread IDs still active on the server so SQLite pruning keeps them without overwriting hydrated messages.
public struct M365SourceSync: Sendable {
    public var threads: [ThreadDetail]
    public var preservedThreadIds: Set<String>
    public var outcome: SourceSyncOutcome

    public var totalActiveCount: Int {
        var ids = preservedThreadIds
        for t in threads { ids.insert(t.id) }
        return ids.count
    }

    public init(
        threads: [ThreadDetail],
        preservedThreadIds: Set<String> = [],
        outcome: SourceSyncOutcome
    ) {
        self.threads = threads
        self.preservedThreadIds = preservedThreadIds
        self.outcome = outcome
    }
}

public struct M365SyncResult: Sendable {
    public let profile: M365UserProfile
    public let teams: M365SourceSync
    public let outlook: M365SourceSync

    public init(profile: M365UserProfile, teams: M365SourceSync, outlook: M365SourceSync) {
        self.profile = profile
        self.teams = teams
        self.outlook = outlook
    }
}

/// Pure native Swift 6.3 OAuth 2.1 PKCE + Streamable HTTP MCP client for Microsoft Teams & Outlook.
/// Works with ANY standards-compliant MCP server exposing Microsoft Graph tools (via RFC 9728 / RFC 8414 discovery
/// and dynamic `tools/list` routing). Zero Node sidecars, zero idle sockets, Keychain-stored tokens.
public actor M365MCPClient {
    private static let tokenKeychainAccount = "m365.mcp.oauth.tokens"
    private static let endpointDefaultsKey = "sw.m365.mcpEndpointURL"
    private static let subscribedChannelsKey = "sw.m365.subscribedChannelIds"
    private static let customizedChannelsKey = "sw.m365.customizedChannelSubscriptions"
    private static let cachedProfileDefaultsKey = "sw.m365.cachedProfile.v1"
    private static let cachedToolStrategyDefaultsKey = "sw.m365.cachedToolStrategy.v1"
    private static let cachedChannelDescriptorsDefaultsKey = "sw.m365.cachedChannelDescriptors.v1"

    private enum ToolStrategy: Sendable {
        case dispatcher(toolName: String, area: String)
        case direct(nameByOp: [String: String])
    }

    private struct CachedProfileRecord: Codable, Sendable {
        let endpointURL: String
        let profile: M365UserProfile
        let savedAt: Date
    }

    private struct CachedToolStrategyRecord: Codable, Sendable {
        let endpointURL: String
        let savedAt: Date
        let dispatcherToolName: String?
        let dispatcherArea: String?
        let directMap: [String: String]?

        var strategy: ToolStrategy? {
            if let tool = dispatcherToolName, let area = dispatcherArea {
                return .dispatcher(toolName: tool, area: area)
            }
            if let map = directMap, !map.isEmpty {
                return .direct(nameByOp: map)
            }
            return nil
        }
    }

    private struct CachedChannelDescriptorsRecord: Codable, Sendable {
        let endpointURL: String
        let savedAt: Date
        let channels: [TeamsChannelDescriptor]
    }

    private enum CachedChannelState: Sendable {
        case thread(id: String, updatedAt: Date)
        case empty
    }

    public struct CachedTeamsChatEntry: Sendable {
        public let chatId: String
        public let threadId: String
        public let lastMessageAt: Date
        public let displayTitle: String
        public let memberCount: Int
        public let lastRank: Int
        public let lastUpdatedDate: Date?
        public let lastReadDate: Date?
        public let lastPreviewId: String?
        public let lastPreviewDate: Date?
        public let lastPreviewText: String?
        public let isPreviewOnly: Bool
        public let fetchedAt: Date

        public init(
            chatId: String,
            threadId: String,
            lastMessageAt: Date,
            displayTitle: String = "",
            memberCount: Int = 2,
            lastRank: Int,
            lastUpdatedDate: Date?,
            lastReadDate: Date?,
            lastPreviewId: String? = nil,
            lastPreviewDate: Date? = nil,
            lastPreviewText: String? = nil,
            isPreviewOnly: Bool = false,
            fetchedAt: Date
        ) {
            self.chatId = chatId
            self.threadId = threadId
            self.lastMessageAt = lastMessageAt
            self.displayTitle = displayTitle
            self.memberCount = memberCount
            self.lastRank = lastRank
            self.lastUpdatedDate = lastUpdatedDate
            self.lastReadDate = lastReadDate
            self.lastPreviewId = lastPreviewId
            self.lastPreviewDate = lastPreviewDate
            self.lastPreviewText = lastPreviewText
            self.isPreviewOnly = isPreviewOnly
            self.fetchedAt = fetchedAt
        }
    }

    private let keychain: KeychainStore
    private let session: URLSession
    private var endpointURLString: String
    private var endpointDisplayName: String
    private var endpointDetectedFrom: String?
    private var discoveredServers: [DiscoveredLocalMCPServer]
    private var tokens: StoredOAuthTokens?
    private var didLoadStoredTokens: Bool = false
    private var restoreSessionTask: Task<Void, Never>?
    private var sessionGeneration: UInt64 = 0
    private var mcpSessionId: String?
    private var isInitialized: Bool = false
    private var toolStrategy: ToolStrategy?
    private var usedCachedToolStrategy: Bool = false
    private var initTask: Task<Void, Error>?
    private var refreshToolsTask: Task<Void, Error>?
    private var refreshTask: Task<Void, Error>?
    private var profileVerifyTask: Task<Void, Never>?
    private var rpcCounter: Int = 1
    private var inFlightRPCs: Int = 0
    private var rpcWaiters: [(id: UUID, cont: CheckedContinuation<Void, Error>)] = []
    private static let maxInFlightRPCs: Int = 3
    private var cachedProfile: M365UserProfile?
    private var didVerifyProfileThisSession: Bool = false
    private var cachedChannels: [TeamsChannelDescriptor] = []
    private var lastChannelListFetch: Date?
    private var cachedChannelStates: [String: CachedChannelState] = [:]
    private var lastChannelThreadsSyncAt: Date?
    private var dirtyCounter: UInt64 = 0
    private var dirtyChatSeq: [String: UInt64] = [:]
    private var dirtyChannelSeq: [String: UInt64] = [:]
    private var cachedChatEntries: [String: CachedTeamsChatEntry] = [:]
    private var lastTeamsSyncAt: Date?
    private var chatListPreviewSupport: Bool?
    private var chatListPreviewRetryAfter: Date?
    private var cachedTodayEvents: [CalendarEventSummary] = []
    private var lastEventsFetchAt: Date?
    private var consecutiveRateLimits: Int = 0
    private var rateLimitBackoffUntil: Date?
    private var mailParentFolders: [String: String] = [:]
    private var cachedMailFolders: [OutlookMailFolder] = []
    private var lastMailFoldersFetch: Date?

    public init(
        keychain: KeychainStore = KeychainStore(),
        initialEndpointURL: String? = nil,
        autoDiscoverLocalMCP: Bool = true
    ) {
        self.keychain = keychain
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 45
        cfg.httpMaximumConnectionsPerHost = 4
        self.session = URLSession(configuration: cfg)

        // Never call SecItemCopyMatching synchronously in init(): if an ad-hoc rebuild triggers
        // a macOS Keychain ACL prompt, blocking init() freezes main-thread window creation.
        // Tokens are hydrated off-thread via `restoreStoredSession()` after the window opens.
        self.tokens = nil

        let discovered = autoDiscoverLocalMCP ? LocalMCPDiscovery.discoverAll() : []
        self.discoveredServers = discovered

        let envURL = (
            ProcessInfo.processInfo.environment["COPYCAT_MCP_URL"]
            ?? ProcessInfo.processInfo.environment["SINGLE_WORKSPACE_MCP_URL"]
        )?.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedURL = UserDefaults.standard.string(forKey: Self.endpointDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let resolvedURL: String
        if let explicit = initialEndpointURL?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            resolvedURL = explicit
        } else if let envURL, !envURL.isEmpty {
            resolvedURL = envURL
        } else if let savedURL, !savedURL.isEmpty {
            resolvedURL = savedURL
        } else if let preferred = discovered.first(where: { $0.isLikelyWorkspaceChat }) {
            resolvedURL = preferred.url
        } else {
            resolvedURL = ""
        }

        self.endpointURLString = resolvedURL
        if let matched = discovered.first(where: { $0.url == resolvedURL }) {
            self.endpointDisplayName = matched.name
            self.endpointDetectedFrom = matched.detectedFrom
        } else if let host = URL(string: resolvedURL)?.host, !host.isEmpty {
            self.endpointDisplayName = host
            self.endpointDetectedFrom = nil
        } else {
            self.endpointDisplayName = "Teams & Outlook MCP"
            self.endpointDetectedFrom = nil
        }
    }

    // MARK: - Configuration & Status

    public func discoveredLocalServers() -> [DiscoveredLocalMCPServer] {
        discoveredServers
    }

    public func configuredEndpointURL() -> String {
        endpointURLString
    }

    public func setEndpointURL(_ rawURL: String, serverName: String? = nil) throws {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            endpointURLString = ""
            endpointDisplayName = "Teams & Outlook MCP"
            endpointDetectedFrom = nil
            UserDefaults.standard.removeObject(forKey: Self.endpointDefaultsKey)
            signOut()
            return
        }
        guard let validated = Self.validateEndpointURL(trimmed) else {
            throw M365MCPError.invalidEndpointURL(trimmed)
        }
        let normalized = validated.absoluteString
        if let matched = discoveredServers.first(where: { $0.url == normalized }) {
            endpointDisplayName = serverName ?? matched.name
            endpointDetectedFrom = matched.detectedFrom
        } else {
            endpointDisplayName = serverName ?? (validated.host ?? normalized)
            endpointDetectedFrom = nil
        }
        if normalized != endpointURLString {
            sessionGeneration &+= 1
            drainRPCWaiters(throwing: M365MCPError.notSignedIn)
            refreshTask?.cancel()
            refreshTask = nil
            initTask?.cancel()
            initTask = nil
            refreshToolsTask?.cancel()
            refreshToolsTask = nil
            profileVerifyTask?.cancel()
            profileVerifyTask = nil
            endpointURLString = normalized
            UserDefaults.standard.set(normalized, forKey: Self.endpointDefaultsKey)
            mcpSessionId = nil
            isInitialized = false
            toolStrategy = nil
            usedCachedToolStrategy = false
            clearTransientSyncCaches()
            if tokens?.endpointURL != normalized {
                tokens = nil
                cachedProfile = nil
                didVerifyProfileThisSession = false
                keychain.delete(account: Self.tokenKeychainAccount)
                clearPersistedSyncCaches()
            }
        }
    }

    public static func validateEndpointURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else {
            return nil
        }
        if scheme == "https" { return url }
        if scheme == "http" && (host == "127.0.0.1" || host == "localhost") { return url }
        return nil
    }

    /// Hydrates saved OAuth tokens from macOS Keychain off the main thread and off Swift's
    /// cooperative thread pool so Keychain IPC or ACL prompts can never stall window boot.
    /// Concurrent callers share the same in-flight restore task so nothing sees half-restored state.
    public func restoreStoredSession() async {
        if let existing = restoreSessionTask {
            await existing.value
            return
        }
        guard !didLoadStoredTokens else { return }
        let kc = keychain
        let task = Task { [self] in
            let loaded: StoredOAuthTokens? = await withCheckedContinuation { cont in
                DispatchQueue.global(qos: .userInitiated).async {
                    cont.resume(returning: Self.loadTokens(from: kc))
                }
            }
            self.finishRestoreStoredSession(loaded: loaded)
        }
        restoreSessionTask = task
        await task.value
        if restoreSessionTask == task {
            restoreSessionTask = nil
        }
    }

    private func finishRestoreStoredSession(loaded: StoredOAuthTokens?) {
        didLoadStoredTokens = true
        guard tokens == nil, let loaded else { return }
        tokens = loaded
        if endpointURLString.isEmpty, !loaded.endpointURL.isEmpty {
            endpointURLString = loaded.endpointURL
            if let matched = discoveredServers.first(where: { $0.url == loaded.endpointURL }) {
                endpointDisplayName = matched.name
                endpointDetectedFrom = matched.detectedFrom
            } else if let host = URL(string: loaded.endpointURL)?.host, !host.isEmpty {
                endpointDisplayName = host
                endpointDetectedFrom = nil
            }
        }
    }

    public func isSignedIn() -> Bool {
        guard let tokens, !endpointURLString.isEmpty else { return false }
        return tokens.endpointURL == endpointURLString
    }

    public func currentProfile() -> M365UserProfile? {
        cachedProfile
    }

    public func authStatus() -> M365AuthStatus {
        if isSignedIn() {
            return M365AuthStatus(
                configuredURL: endpointURLString,
                serverName: endpointDisplayName,
                detectedFrom: endpointDetectedFrom,
                signedIn: true,
                userName: cachedProfile?.displayName,
                userEmail: cachedProfile?.email,
                message: cachedProfile.map { "Signed in via \(endpointDisplayName) as \($0.email)" } ?? "Connected via \(endpointDisplayName)"
            )
        }
        if endpointURLString.isEmpty {
            return M365AuthStatus(
                configuredURL: "",
                serverName: "Teams & Outlook MCP",
                detectedFrom: nil,
                signedIn: false,
                message: "Paste your Teams & Outlook MCP server URL to sign in"
            )
        }
        let sourceHint = endpointDetectedFrom.map { " (auto-detected from \($0))" } ?? ""
        return M365AuthStatus(
            configuredURL: endpointURLString,
            serverName: endpointDisplayName,
            detectedFrom: endpointDetectedFrom,
            signedIn: false,
            message: "Ready to sign in with \(endpointDisplayName)\(sourceHint)"
        )
    }

    public func signOut() {
        sessionGeneration &+= 1
        drainRPCWaiters(throwing: M365MCPError.notSignedIn)
        refreshTask?.cancel()
        refreshTask = nil
        initTask?.cancel()
        initTask = nil
        refreshToolsTask?.cancel()
        refreshToolsTask = nil
        profileVerifyTask?.cancel()
        profileVerifyTask = nil
        didLoadStoredTokens = true
        tokens = nil
        mcpSessionId = nil
        isInitialized = false
        toolStrategy = nil
        usedCachedToolStrategy = false
        cachedProfile = nil
        didVerifyProfileThisSession = false
        clearTransientSyncCaches()
        keychain.delete(account: Self.tokenKeychainAccount)
        clearPersistedSyncCaches()
    }

    private func clearTransientSyncCaches() {
        cachedChannels = []
        lastChannelListFetch = nil
        cachedChannelStates = [:]
        lastChannelThreadsSyncAt = nil
        dirtyChatSeq = [:]
        dirtyChannelSeq = [:]
        cachedChatEntries = [:]
        lastTeamsSyncAt = nil
        chatListPreviewSupport = nil
        chatListPreviewRetryAfter = nil
        cachedTodayEvents = []
        lastEventsFetchAt = nil
        consecutiveRateLimits = 0
        rateLimitBackoffUntil = nil
        mailParentFolders = [:]
        cachedMailFolders = []
        lastMailFoldersFetch = nil
    }

    private func clearPersistedSyncCaches() {
        let ud = UserDefaults.standard
        ud.removeObject(forKey: Self.subscribedChannelsKey)
        ud.removeObject(forKey: Self.customizedChannelsKey)
        ud.removeObject(forKey: Self.cachedProfileDefaultsKey)
        ud.removeObject(forKey: Self.cachedToolStrategyDefaultsKey)
        ud.removeObject(forKey: Self.cachedChannelDescriptorsDefaultsKey)
    }

    /// Returns extra seconds the caller should wait before polling again when the MCP server recently throttled (`429`).
    public func recommendedPollCooldownSeconds() -> Double {
        guard let until = rateLimitBackoffUntil else { return 0 }
        return max(0, until.timeIntervalSinceNow)
    }

    private func isRateLimited() -> Bool {
        guard let until = rateLimitBackoffUntil else { return false }
        return until > Date()
    }

    private func markChatDirty(_ chatId: String) {
        guard !chatId.isEmpty else { return }
        dirtyCounter &+= 1
        dirtyChatSeq[chatId] = dirtyCounter
    }

    private func markChannelDirty(_ channelKey: String) {
        guard !channelKey.isEmpty else { return }
        dirtyCounter &+= 1
        dirtyChannelSeq[channelKey] = dirtyCounter
    }

    // MARK: - Dynamic OAuth 2.1 Discovery (RFC 9728 + RFC 8414) + PKCE Loopback Sign-In

    public func signIn(endpointURL: String? = nil, openBrowser: @Sendable (URL) -> Void) async throws -> M365UserProfile {
        if let endpointURL {
            try setEndpointURL(endpointURL)
        }
        guard let mcpEndpoint = Self.validateEndpointURL(endpointURLString) else {
            throw endpointURLString.isEmpty
                ? M365MCPError.endpointNotConfigured
                : M365MCPError.invalidEndpointURL(endpointURLString)
        }

        // 1. Discover OAuth 2.1 Authorization Server metadata (RFC 9728 -> RFC 8414 -> convention fallback)
        let metadata = try await discoverOAuthMetadata(for: mcpEndpoint)

        // 2. PKCE S256 verifier + challenge + CSRF state
        let verifier = Self.randomBase64URL(byteCount: 32)
        let challenge = Self.sha256Base64URL(verifier)
        let state = Self.randomBase64URL(byteCount: 24)

        // 3. Start ephemeral localhost loopback server (0 idle sockets when not signing in)
        let callbackServer = try LoopbackOAuthServer(expectedState: state)
        defer { callbackServer.stop() }

        let port = try await callbackServer.startAndGetPort()
        let redirectURI = "http://127.0.0.1:\(port)/callback"

        // 4. Dynamic Client Registration (RFC 7591)
        guard let regEndpoint = metadata.registrationEndpoint else {
            throw M365MCPError.oauthRegistrationFailed("Server does not advertise a dynamic client registration_endpoint.")
        }
        let clientId = try await registerDynamicClient(registrationEndpoint: regEndpoint, redirectURI: redirectURI)

        guard var comps = URLComponents(url: metadata.authorizationEndpoint, resolvingAgainstBaseURL: false) else {
            throw M365MCPError.oauthDiscoveryFailed("Invalid authorization endpoint URL")
        }
        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "resource", value: mcpEndpoint.absoluteString)
        ]
        if !metadata.scope.isEmpty {
            queryItems.append(URLQueryItem(name: "scope", value: metadata.scope))
        }
        comps.queryItems = queryItems
        guard let authURL = comps.url else {
            throw M365MCPError.oauthDiscoveryFailed("Could not compose authorize URL")
        }

        // 5. Deliver sign-in URL to UI (for copyable Anthropic-style modal + browser launch) & wait for loopback callback
        openBrowser(authURL)
        let callbackResult = try await callbackServer.waitForCode(expectedState: state, timeoutSeconds: 300)

        // 6. Exchange authorization code for access + refresh tokens
        let newTokens = try await exchangeCode(
            tokenEndpoint: metadata.tokenEndpoint,
            mcpEndpoint: mcpEndpoint,
            code: callbackResult.code,
            clientId: clientId,
            redirectURI: redirectURI,
            codeVerifier: verifier
        )
        self.sessionGeneration &+= 1
        self.drainRPCWaiters(throwing: M365MCPError.notSignedIn)
        self.profileVerifyTask?.cancel()
        self.profileVerifyTask = nil
        self.refreshToolsTask?.cancel()
        self.refreshToolsTask = nil
        self.clearTransientSyncCaches()
        self.clearPersistedSyncCaches()
        self.didLoadStoredTokens = true
        self.tokens = newTokens
        self.mcpSessionId = nil
        self.isInitialized = false
        self.toolStrategy = nil
        self.usedCachedToolStrategy = false
        self.cachedProfile = nil
        self.didVerifyProfileThisSession = false
        saveTokens(newTokens)

        // 7. Verify session & load user's Microsoft 365 profile
        let profile = try await fetchMyProfile(forceRefresh: true)
        return profile
    }

    private func discoverOAuthMetadata(for mcpEndpoint: URL) async throws -> OAuthServerMetadata {
        guard var originComps = URLComponents(url: mcpEndpoint, resolvingAgainstBaseURL: false) else {
            throw M365MCPError.oauthDiscoveryFailed("Invalid endpoint URL")
        }
        let endpointPath = originComps.path
        originComps.path = ""
        originComps.query = nil
        originComps.fragment = nil
        guard let originURL = originComps.url else {
            throw M365MCPError.oauthDiscoveryFailed("Missing server origin")
        }

        // Step A: RFC 9728 Protected Resource Metadata (exact path-insertion via URLComponents)
        var discoveredAuthServers: [URL] = []
        var protectedScopes: [String] = []
        var prmCandidates: [URL] = []
        var prmWithPath = originComps
        prmWithPath.path = "/.well-known/oauth-protected-resource" + endpointPath
        if let u = prmWithPath.url { prmCandidates.append(u) }
        var prmRoot = originComps
        prmRoot.path = "/.well-known/oauth-protected-resource"
        if let u = prmRoot.url { prmCandidates.append(u) }

        for candidate in prmCandidates {
            if let json = await fetchJSON(url: candidate) {
                if let servers = json["authorization_servers"] as? [String] {
                    discoveredAuthServers = servers.compactMap { Self.validateEndpointURL($0) }
                }
                if let scopes = json["scopes_supported"] as? [String] {
                    protectedScopes = scopes
                }
                if let resName = json["resource_name"] as? String, !resName.isEmpty {
                    self.endpointDisplayName = resName
                }
                if !discoveredAuthServers.isEmpty { break }
            }
        }

        // Step B: RFC 8414 Authorization Server Metadata (prefer metadata advertising registration_endpoint)
        var asMetadataCandidates: [URL] = []
        for authServer in discoveredAuthServers {
            if var c = URLComponents(url: authServer, resolvingAgainstBaseURL: false) {
                let p = c.path == "/" ? "" : c.path
                c.path = "/.well-known/oauth-authorization-server" + p
                if let u = c.url { asMetadataCandidates.append(u) }
            }
            asMetadataCandidates.append(authServer.appendingPathComponent(".well-known/oauth-authorization-server"))
        }
        asMetadataCandidates.append(originURL.appendingPathComponent(".well-known/oauth-authorization-server"))

        var fallbackMeta: OAuthServerMetadata? = nil
        for candidate in asMetadataCandidates {
            if let json = await fetchJSON(url: candidate),
               let parsed = Self.parseOAuthMetadata(json: json, fallbackScopes: protectedScopes) {
                if parsed.registrationEndpoint != nil {
                    return parsed
                }
                if fallbackMeta == nil { fallbackMeta = parsed }
            }
        }
        if let fallbackMeta { return fallbackMeta }

        // Step C: Standard MCP relative fallback (`/oauth/authorize`, `/oauth/token`, `/oauth/register`)
        let base = mcpEndpoint.absoluteString.hasSuffix("/")
            ? String(mcpEndpoint.absoluteString.dropLast())
            : mcpEndpoint.absoluteString
        guard let authURL = URL(string: "\(base)/oauth/authorize"),
              let tokenURL = URL(string: "\(base)/oauth/token"),
              let regURL = URL(string: "\(base)/oauth/register") else {
            throw M365MCPError.oauthDiscoveryFailed("Could not resolve OAuth endpoints for \(mcpEndpoint.host ?? "")")
        }
        return OAuthServerMetadata(
            authorizationEndpoint: authURL,
            tokenEndpoint: tokenURL,
            registrationEndpoint: regURL,
            scope: protectedScopes.first ?? "mcp"
        )
    }

    public static func parseOAuthMetadata(json: [String: Any], fallbackScopes: [String] = []) -> OAuthServerMetadata? {
        guard let authStr = json["authorization_endpoint"] as? String,
              let tokenStr = json["token_endpoint"] as? String,
              let authURL = validateEndpointURL(authStr),
              let tokenURL = validateEndpointURL(tokenStr) else {
            return nil
        }
        let regURL = (json["registration_endpoint"] as? String).flatMap { validateEndpointURL($0) }
        let advertisedScopes = (json["scopes_supported"] as? [String]) ?? fallbackScopes
        let chosenScope: String
        if advertisedScopes.contains("mcp") {
            chosenScope = "mcp"
        } else if let first = advertisedScopes.first {
            chosenScope = first
        } else {
            chosenScope = "mcp"
        }
        return OAuthServerMetadata(
            authorizationEndpoint: authURL,
            tokenEndpoint: tokenURL,
            registrationEndpoint: regURL,
            scope: chosenScope
        )
    }

    private func fetchJSON(url: URL) async -> [String: Any]? {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return json
    }

    // MARK: - Real Microsoft 365 Reads (Teams + Outlook)

    public func fetchMyProfile(forceRefresh: Bool = false) async throws -> M365UserProfile {
        if !forceRefresh, let cachedProfile { return cachedProfile }
        if !forceRefresh, let persisted = loadPersistedProfile() {
            self.cachedProfile = persisted
            return persisted
        }
        let gen = sessionGeneration
        let json = try await callM365(op: "graphs__get_my_profile", args: [:])
        guard let id = (json["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
            throw M365MCPError.serverToolError("Could not read Microsoft 365 profile ID.")
        }
        let name = (json["displayName"] as? String) ?? "You"
        let email = (json["mail"] as? String) ?? (json["userPrincipalName"] as? String) ?? ""
        let profile = M365UserProfile(id: id, displayName: name, email: email)
        if sessionGeneration == gen && isSignedIn() {
            self.cachedProfile = profile
            self.didVerifyProfileThisSession = true
            savePersistedProfile(profile)
        }
        return profile
    }

    private func loadPersistedProfile() -> M365UserProfile? {
        guard !endpointURLString.isEmpty,
              let data = UserDefaults.standard.data(forKey: Self.cachedProfileDefaultsKey),
              let rec = try? JSONDecoder().decode(CachedProfileRecord.self, from: data),
              rec.endpointURL == endpointURLString,
              Date().timeIntervalSince(rec.savedAt) < 7 * 86_400 else { return nil }
        return rec.profile
    }

    private func savePersistedProfile(_ profile: M365UserProfile) {
        guard !endpointURLString.isEmpty else { return }
        let rec = CachedProfileRecord(endpointURL: endpointURLString, profile: profile, savedAt: Date())
        if let data = try? JSONEncoder().encode(rec) {
            UserDefaults.standard.set(data, forKey: Self.cachedProfileDefaultsKey)
        }
    }

    /// Teams and Outlook succeed or fail on their own. Throws only when the account itself can't be reached.
    /// When `onSourceReady` is provided, each source is delivered the instant it finishes (e.g. Outlook paints
    /// in ~0.8s without waiting for Teams chats/channels).
    public func syncTeamsAndOutlook(
        chatLimit: Int = 18,
        mailLimit: Int = 25,
        forceFull: Bool = false,
        activeExternalId: String? = nil,
        onSourceReady: (@Sendable (SourceKind, M365SourceSync, M365UserProfile) async -> Void)? = nil
    ) async throws -> M365SyncResult {
        let gen = sessionGeneration
        try await ensureInitialized()
        let profile = try await fetchMyProfile()
        guard sessionGeneration == gen && isSignedIn() else { throw M365MCPError.notSignedIn }

        async let outlookTask: M365SourceSync = { [self] in
            let res = await self.syncOutlook(profile: profile, limit: mailLimit, expectedGen: gen)
            if let onSourceReady, await self.isSessionActive(gen: gen) {
                await onSourceReady(.outlook, res, profile)
            }
            return res
        }()
        async let teamsTask: M365SourceSync = { [self] in
            let res = await self.syncTeams(
                profile: profile,
                chatLimit: chatLimit,
                forceFull: forceFull,
                activeExternalId: activeExternalId,
                expectedGen: gen
            )
            if let onSourceReady, await self.isSessionActive(gen: gen) {
                await onSourceReady(.teams, res, profile)
            }
            return res
        }()

        let (teams, outlook) = await (teamsTask, outlookTask)
        guard sessionGeneration == gen && isSignedIn() else { throw M365MCPError.notSignedIn }

        // Quietly refresh persisted profile once per session without blocking initial sync.
        if !didVerifyProfileThisSession && profileVerifyTask == nil && !isRateLimited() {
            didVerifyProfileThisSession = true
            profileVerifyTask = Task { [self] in
                _ = try? await self.fetchMyProfile(forceRefresh: true)
            }
        }
        return M365SyncResult(profile: profile, teams: teams, outlook: outlook)
    }

    private func isSessionActive(gen: UInt64) -> Bool {
        sessionGeneration == gen && isSignedIn()
    }

    private func syncTeams(
        profile: M365UserProfile,
        chatLimit: Int,
        forceFull: Bool,
        activeExternalId: String?,
        expectedGen: UInt64
    ) async -> M365SourceSync {
        async let channelsTask = syncSubscribedTeamsChannels(
            profile: profile,
            forceFull: forceFull,
            activeExternalId: activeExternalId,
            expectedGen: expectedGen
        )
        let chats: (threads: [ThreadDetail], preservedIds: Set<String>, missed: Int)
        do {
            chats = try await syncTeamsChats(
                profile: profile,
                limit: chatLimit,
                forceFull: forceFull,
                activeChatId: activeExternalId,
                expectedGen: expectedGen
            )
        } catch {
            let channels = await channelsTask
            return M365SourceSync(
                threads: channels.threads,
                preservedThreadIds: channels.preservedIds,
                outcome: .failed(error.localizedDescription)
            )
        }
        let channels = await channelsTask
        let missed = chats.missed + channels.missed
        let outcome: SourceSyncOutcome
        if missed > 0 {
            outcome = .incomplete(missed == 1 ? "1 conversation couldn't be loaded" : "\(missed) conversations couldn't be loaded")
        } else if channels.listFailed {
            outcome = .incomplete("some channels couldn't be loaded")
        } else {
            outcome = .updated
        }
        return M365SourceSync(
            threads: chats.threads + channels.threads,
            preservedThreadIds: chats.preservedIds.union(channels.preservedIds),
            outcome: outcome
        )
    }

    private func syncOutlook(profile: M365UserProfile, limit: Int, expectedGen: UInt64) async -> M365SourceSync {
        do {
            return M365SourceSync(
                threads: try await syncOutlookMail(profile: profile, limit: limit, expectedGen: expectedGen),
                outcome: .updated
            )
        } catch {
            return M365SourceSync(threads: [], outcome: .failed(error.localizedDescription))
        }
    }

    // MARK: - Teams Channels Discovery & Subscription

    public func subscribedChannelIds() -> Set<String> {
        let saved = UserDefaults.standard.stringArray(forKey: Self.subscribedChannelsKey) ?? []
        return Set(saved)
    }

    public func setChannelSubscribed(_ channel: TeamsChannelDescriptor, subscribed: Bool) {
        var ids = subscribedChannelIds()
        if subscribed {
            ids.insert(channel.id)
            markChannelDirty(channel.id)
        } else {
            ids.remove(channel.id)
            cachedChannelStates.removeValue(forKey: channel.id)
        }
        UserDefaults.standard.set(Array(ids).sorted(), forKey: Self.subscribedChannelsKey)
        UserDefaults.standard.set(true, forKey: Self.customizedChannelsKey)
        var saved = loadPersistedSubscribedChannels(ignoreTTL: true)
        saved.removeAll { $0.id == channel.id }
        if subscribed {
            saved.append(channel)
        }
        savePersistedSubscribedChannels(saved)
    }

    private func loadPersistedSubscribedChannels(ignoreTTL: Bool = false) -> [TeamsChannelDescriptor] {
        guard !endpointURLString.isEmpty,
              let data = UserDefaults.standard.data(forKey: Self.cachedChannelDescriptorsDefaultsKey),
              let rec = try? JSONDecoder().decode(CachedChannelDescriptorsRecord.self, from: data),
              rec.endpointURL == endpointURLString else { return [] }
        if !ignoreTTL && Date().timeIntervalSince(rec.savedAt) >= 86_400 {
            return []
        }
        return rec.channels
    }

    private func savePersistedSubscribedChannels(_ channels: [TeamsChannelDescriptor]) {
        guard !endpointURLString.isEmpty else { return }
        let rec = CachedChannelDescriptorsRecord(endpointURL: endpointURLString, savedAt: Date(), channels: channels)
        if let data = try? JSONEncoder().encode(rec) {
            UserDefaults.standard.set(data, forKey: Self.cachedChannelDescriptorsDefaultsKey)
        }
    }

    public func fetchAvailableTeamsChannels(forceRefresh: Bool = false) async throws -> [TeamsChannelDescriptor] {
        try await fetchAvailableTeamsChannelsWithStatus(forceRefresh: forceRefresh).channels
    }

    private func fetchAvailableTeamsChannelsWithStatus(
        forceRefresh: Bool = false
    ) async throws -> (channels: [TeamsChannelDescriptor], hadPartialError: Bool) {
        if !forceRefresh, !cachedChannels.isEmpty,
           let last = lastChannelListFetch, Date().timeIntervalSince(last) < 3600 {
            return (cachedChannels, false)
        }
        let gen = sessionGeneration
        let teamsResp = try await callM365(op: "graphs__list_teams", args: [:])
        let teamDicts = teamsResp["value"] as? [[String: Any]] ?? []
        guard !teamDicts.isEmpty else {
            if isSessionActive(gen: gen) {
                cachedChannels = []
                lastChannelListFetch = Date()
            }
            return ([], false)
        }

        let limitedTeams = Array(teamDicts.prefix(12))
        let (discovered, hadPartialListError): ([TeamsChannelDescriptor], Bool) = await withTaskGroup(
            of: (channels: [TeamsChannelDescriptor], failed: Bool).self,
            returning: ([TeamsChannelDescriptor], Bool).self
        ) { group in
            let maxConcurrent = 3
            var nextIdx = 0
            var localDiscovered: [TeamsChannelDescriptor] = []
            var localPartialError = false

            func enqueueNext() {
                while nextIdx < limitedTeams.count {
                    guard !self.isRateLimited() else {
                        localPartialError = true
                        nextIdx = limitedTeams.count
                        return
                    }
                    let team = limitedTeams[nextIdx]
                    nextIdx += 1
                    guard let teamId = team["id"] as? String else { continue }
                    let teamName = ((team["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "Team"
                    group.addTask { [self] in
                        await self.fetchChannelsForTeam(teamId: teamId, teamName: teamName)
                    }
                    return
                }
            }

            for _ in 0..<min(maxConcurrent, limitedTeams.count) {
                enqueueNext()
            }
            while let item = await group.next() {
                if item.failed { localPartialError = true }
                localDiscovered.append(contentsOf: item.channels)
                enqueueNext()
            }
            return (localDiscovered, localPartialError)
        }

        let sorted = discovered.sorted { lhs, rhs in
            if lhs.teamName != rhs.teamName { return lhs.teamName.localizedCaseInsensitiveCompare(rhs.teamName) == .orderedAscending }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }
        if isSessionActive(gen: gen) {
            if !hadPartialListError {
                cachedChannels = sorted
                lastChannelListFetch = Date()
            } else {
                // Keep an incomplete list out of the cache, so the next sync asks again.
                cachedChannels = sorted
                lastChannelListFetch = nil
            }
        }
        return (sorted, hadPartialListError)
    }

    private func syncSubscribedTeamsChannels(
        profile: M365UserProfile,
        forceFull: Bool = false,
        activeExternalId: String? = nil,
        expectedGen: UInt64
    ) async -> (threads: [ThreadDetail], preservedIds: Set<String>, missed: Int, listFailed: Bool) {
        // Some servers offer chats and mail only. That is not a failure.
        guard offersTool("graphs__list_teams") else { return ([], [], 0, false) }
        guard isSessionActive(gen: expectedGen) else { return ([], [], 0, false) }

        let customized = UserDefaults.standard.bool(forKey: Self.customizedChannelsKey)
        let subIds = subscribedChannelIds()
        // If user explicitly unsubscribed from all channels, skip the entire 13-call team/channel scan!
        if customized && subIds.isEmpty {
            cachedChannelStates = [:]
            return ([], [], 0, false)
        }

        let targetChannels: [TeamsChannelDescriptor]
        var listFailed = false
        let persisted = loadPersistedSubscribedChannels().filter { subIds.contains($0.id) }
        let persistedCoversAll = !subIds.isEmpty && Set(persisted.map(\.id)) == subIds
        if !forceFull && persistedCoversAll {
            // Fast path: jump straight to subscribed channels without calling list_teams + 12x list_channels!
            targetChannels = persisted
        } else {
            let allChannels: [TeamsChannelDescriptor]
            do {
                let fetched = try await fetchAvailableTeamsChannelsWithStatus(forceRefresh: forceFull || !persistedCoversAll)
                allChannels = fetched.channels
                listFailed = fetched.hadPartialError
            } catch {
                return ([], [], 0, true)
            }
            guard isSessionActive(gen: expectedGen) else { return ([], [], 0, false) }
            guard !allChannels.isEmpty else { return ([], [], 0, listFailed) }
            if customized {
                let validChannels = allChannels.filter { subIds.contains($0.id) }
                // If full directory succeeded cleanly, prune any vanished/deleted subscribed channel IDs so sync never bricks.
                if !listFailed {
                    let validIds = Set(validChannels.map(\.id))
                    if validIds != subIds {
                        UserDefaults.standard.set(Array(validIds).sorted(), forKey: Self.subscribedChannelsKey)
                    }
                }
                targetChannels = validChannels
            } else {
                // Smart default on first connect: auto-subscribe up to 4 top channels (preferring non-General active topic channels first)
                let nonGeneral = allChannels.filter { $0.displayName.lowercased() != "general" }
                let chosen = Array((nonGeneral + allChannels.filter { $0.displayName.lowercased() == "general" }).prefix(4))
                if !listFailed {
                    UserDefaults.standard.set(chosen.map(\.id), forKey: Self.subscribedChannelsKey)
                }
                targetChannels = chosen
            }
            if !listFailed {
                savePersistedSubscribedChannels(targetChannels)
            }
        }
        guard !targetChannels.isEmpty else { return ([], [], 0, listFailed) }

        // On routine 60s background polls, preserve cached channel thread IDs if synced <110s ago and none are open/dirty.
        let now = Date()
        let activeMatchesChannel = activeExternalId.map { ext in targetChannels.contains { $0.id == ext } } ?? false
        let hasDirtyChannel = targetChannels.contains { dirtyChannelSeq[$0.id] != nil }
        if !forceFull,
           !activeMatchesChannel,
           !hasDirtyChannel,
           let lastSync = lastChannelThreadsSyncAt,
           now.timeIntervalSince(lastSync) < 110,
           targetChannels.allSatisfy({ cachedChannelStates[$0.id] != nil }) {
            let preserved = Set(targetChannels.compactMap { ch -> String? in
                if case .thread(let threadId, _) = cachedChannelStates[ch.id] { return threadId }
                return nil
            })
            return ([], preserved, 0, listFailed)
        }

        let fetchStartSeq = dirtyCounter
        let (results, missed): ([ThreadDetail], Int) = await withTaskGroup(
            of: (String, FetchedThread).self,
            returning: ([ThreadDetail], Int).self
        ) { group in
            let maxConcurrent = 2
            var nextIdx = 0
            var localResults: [ThreadDetail] = []
            var localMissed = 0

            func enqueueNext() {
                guard nextIdx < targetChannels.count else { return }
                guard !self.isRateLimited() else {
                    localMissed += (targetChannels.count - nextIdx)
                    nextIdx = targetChannels.count
                    return
                }
                let ch = targetChannels[nextIdx]
                nextIdx += 1
                group.addTask { [self] in
                    (ch.id, await self.fetchSingleChannelThread(
                        channel: ch,
                        myUserId: profile.id,
                        myDisplayName: profile.displayName
                    ))
                }
            }

            for _ in 0..<min(maxConcurrent, targetChannels.count) {
                enqueueNext()
            }
            while let (chId, item) = await group.next() {
                switch item {
                case .loaded(let thread):
                    localResults.append(thread)
                    if isSessionActive(gen: expectedGen) {
                        cachedChannelStates[chId] = .thread(id: thread.id, updatedAt: thread.summary.updatedAt)
                        if let seq = dirtyChannelSeq[chId], seq <= fetchStartSeq {
                            dirtyChannelSeq.removeValue(forKey: chId)
                        }
                    }
                case .empty:
                    if isSessionActive(gen: expectedGen) {
                        cachedChannelStates[chId] = .empty
                        if let seq = dirtyChannelSeq[chId], seq <= fetchStartSeq {
                            dirtyChannelSeq.removeValue(forKey: chId)
                        }
                    }
                case .failed:
                    localMissed += 1
                }
                enqueueNext()
            }
            return (localResults, localMissed)
        }
        if isSessionActive(gen: expectedGen) {
            if missed == 0 {
                lastChannelThreadsSyncAt = now
            } else if persistedCoversAll && !isRateLimited() {
                // Reconcile both persisted descriptors AND the 1h in-memory channel cache on failure (e.g. deleted channel).
                UserDefaults.standard.removeObject(forKey: Self.cachedChannelDescriptorsDefaultsKey)
                cachedChannels = []
                lastChannelListFetch = nil
            }
        }
        return (results.sorted { $0.summary.updatedAt > $1.summary.updatedAt }, [], missed, listFailed)
    }

    /// A conversation with no messages and one that could not be fetched are different things.
    private enum FetchedThread: Sendable {
        case loaded(ThreadDetail)
        case empty
        case failed

        init(_ thread: ThreadDetail?) {
            self = thread.map(FetchedThread.loaded) ?? .empty
        }
    }

    private func offersTool(_ op: String) -> Bool {
        guard case .direct(let map) = toolStrategy else { return true }
        let shortOp = op.replacingOccurrences(of: "graphs__", with: "")
        return map[op] != nil || map["microsoft_365__\(op)"] != nil || map[shortOp] != nil
    }

    private func fetchChannelsForTeam(teamId: String, teamName: String) async -> (channels: [TeamsChannelDescriptor], failed: Bool) {
        guard let chResp = try? await callM365(op: "graphs__list_channels", args: ["teamId": teamId]),
              let chDicts = chResp["value"] as? [[String: Any]] else {
            return ([], true)
        }
        let list = chDicts.compactMap { ch -> TeamsChannelDescriptor? in
            guard let chId = ch["id"] as? String,
                  let name = (ch["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else { return nil }
            return TeamsChannelDescriptor(
                teamId: teamId,
                teamName: teamName,
                channelId: chId,
                displayName: name,
                webUrl: ch["webUrl"] as? String
            )
        }
        return (list, false)
    }

    private func fetchSingleChannelThread(
        channel: TeamsChannelDescriptor,
        myUserId: String,
        myDisplayName: String
    ) async -> FetchedThread {
        guard let resp = try? await callM365(
            op: "graphs__list_channel_messages",
            args: ["teamId": channel.teamId, "channelId": channel.channelId, "top": 8]
        ) else { return .failed }
        var rawMsgs = resp["value"] as? [[String: Any]] ?? []
        if let latestPostId = Self.newestChannelRootPostId(in: rawMsgs),
           let repliesResp = try? await callM365(
            op: "graphs__list_channel_replies",
            args: ["teamId": channel.teamId, "channelId": channel.channelId, "messageId": latestPostId, "top": 8]
           ),
           let replies = repliesResp["value"] as? [[String: Any]] {
            rawMsgs.append(contentsOf: replies)
        }
        return FetchedThread(Self.buildTeamsChannelThread(
            channel: channel,
            rawMessages: rawMsgs,
            myUserId: myUserId,
            myDisplayName: myDisplayName
        ))
    }

    public func fetchLatestChannelMessages(teamId: String, channelId: String, threadId: String) async throws -> [MessageItem] {
        let profile = try await fetchMyProfile()
        let resp = try await callM365(op: "graphs__list_channel_messages", args: ["teamId": teamId, "channelId": channelId, "top": 15])
        var rawMsgs = resp["value"] as? [[String: Any]] ?? []
        if let latestPostId = Self.newestChannelRootPostId(in: rawMsgs),
           let repliesResp = try? await callM365(
            op: "graphs__list_channel_replies",
            args: ["teamId": teamId, "channelId": channelId, "messageId": latestPostId, "top": 12]
           ),
           let replies = repliesResp["value"] as? [[String: Any]] {
            rawMsgs.append(contentsOf: replies)
        }
        return Self.parseTeamsMessages(rawMessages: rawMsgs, threadId: threadId, myUserId: profile.id)
    }

    public func fetchTodayEvents(forceRefresh: Bool = false) async -> [CalendarEventSummary] {
        guard isSignedIn() else { return [] }
        let gen = sessionGeneration
        let now = Date()
        if !forceRefresh,
           let last = lastEventsFetchAt,
           Calendar.current.isDate(last, inSameDayAs: now),
           now.timeIntervalSince(last) < 300 {
            return cachedTodayEvents.filter { $0.endAt > now }
        }
        guard !isRateLimited() else {
            return cachedTodayEvents.filter { $0.endAt > now }
        }
        let start = now.addingTimeInterval(-10 * 60)
        let cal = Calendar.current
        let endOfDay = cal.date(bySettingHour: 23, minute: 59, second: 59, of: now) ?? now.addingTimeInterval(12 * 3600)
        let fmt = Date.ISO8601FormatStyle()
        let args: [String: Any] = [
            "startDateTime": fmt.format(start),
            "endDateTime": fmt.format(endOfDay),
            "top": 10
        ]
        guard let resp = try? await callM365(op: "graphs__list_events", args: args),
              let items = resp["value"] as? [[String: Any]] else {
            return isSessionActive(gen: gen) ? cachedTodayEvents.filter { $0.endAt > now } : []
        }
        let parsed = items.compactMap { item -> CalendarEventSummary? in
            if (item["isCancelled"] as? Bool) == true { return nil }
            guard let id = item["id"] as? String else { return nil }
            let subject = ((item["subject"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "Meeting"
            let startObj = item["start"] as? [String: Any]
            let endObj = item["end"] as? [String: Any]
            guard let startStr = startObj?["dateTime"] as? String,
                  let startAt = Self.parseGraphEventDate(startStr, timeZone: startObj?["timeZone"] as? String) else {
                return nil
            }
            let endAt = (endObj?["dateTime"] as? String).flatMap {
                Self.parseGraphEventDate($0, timeZone: endObj?["timeZone"] as? String)
            } ?? startAt.addingTimeInterval(1800)

            let online = item["onlineMeeting"] as? [String: Any]
            let joinUrl = (online?["joinUrl"] as? String)
                ?? (item["onlineMeetingUrl"] as? String)
                ?? (item["webLink"] as? String)
            let loc = (item["location"] as? [String: Any])?["displayName"] as? String
            let org = ((item["organizer"] as? [String: Any])?["emailAddress"] as? [String: Any])?["name"] as? String
            return CalendarEventSummary(
                id: id,
                subject: subject,
                startAt: startAt,
                endAt: endAt,
                joinUrl: joinUrl,
                location: (loc?.isEmpty == false) ? loc : nil,
                organizerName: org
            )
        }
        .filter { $0.endAt > now }
        .sorted { $0.startAt < $1.startAt }
        if isSessionActive(gen: gen) {
            cachedTodayEvents = parsed
            lastEventsFetchAt = now
            return parsed
        }
        return []
    }

    public func searchPeople(query: String) async -> [ColleagueContact] {
        guard isSignedIn() else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var args: [String: Any] = ["top": 12]
        if !trimmed.isEmpty { args["search"] = trimmed }
        guard let resp = try? await callM365(op: "graphs__list_people", args: args),
              let items = resp["value"] as? [[String: Any]] else {
            return []
        }
        var contacts: [ColleagueContact] = []
        var seen = Set<String>()
        for p in items {
            let name = (p["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let scored = p["scoredEmailAddresses"] as? [[String: Any]]
            let email = (scored?.first?["address"] as? String)
                ?? (p["userPrincipalName"] as? String)
                ?? (p["mail"] as? String)
                ?? ""
            guard email.contains("@"), !seen.contains(email.lowercased()) else { continue }
            seen.insert(email.lowercased())
            contacts.append(ColleagueContact(name: name.isEmpty ? email : name, email: email))
        }
        return contacts
    }

    /// Pure incremental chat-refresh planner for `graphs__list_chats`.
    /// Microsoft Graph orders `/me/chats` by newest activity, so any chat receiving a new message either stays at
    /// index 0, jumps UP in rank, or updates its `lastMessagePreview`/`viewpoint`/`lastUpdatedDateTime`.
    /// Also applies a rolling staleness floor (`>= 180s`, max 2/tick) so no chat is ever stale even on servers
    /// without strict recency ordering — cutting routine 60s polls from 18 RPCs down to ~1-3 RPCs!
    public static func selectTeamsChatsToRefresh(
        orderedMetas: [TeamsChatMeta],
        cache: [String: CachedTeamsChatEntry],
        lastSyncAt: Date?,
        now: Date = Date(),
        dirtyChatIds: Set<String> = [],
        activeChatId: String? = nil,
        forceFull: Bool = false,
        stalenessInterval: TimeInterval = 180,
        maxStaleRollPerTick: Int = 2
    ) -> Set<String> {
        if forceFull || cache.isEmpty || lastSyncAt == nil {
            return Set(orderedMetas.map(\.chatId))
        }

        let cutoff = (lastSyncAt ?? now).addingTimeInterval(-120)
        var refreshIds = Set<String>()
        var consecutiveUnchangedOld = 0
        var frontierOpen = true

        for (idx, meta) in orderedMetas.enumerated() {
            guard let cached = cache[meta.chatId] else {
                refreshIds.insert(meta.chatId)
                consecutiveUnchangedOld = 0
                continue
            }

            let movedUp = idx < cached.lastRank
            let metadataChanged: Bool = {
                switch (meta.lastUpdatedDate, cached.lastUpdatedDate) {
                case (nil, nil): return false
                case let (a?, b?): return abs(a.timeIntervalSince(b)) > 0.001
                default: return true
                }
            }()
            let identityChanged = meta.displayTitle != cached.displayTitle || meta.memberCount != cached.memberCount
            let readStateChanged: Bool = {
                switch (meta.lastReadDate, cached.lastReadDate) {
                case (nil, nil): return false
                case let (a?, b?): return abs(a.timeIntervalSince(b)) > 0.001
                default: return true
                }
            }()
            let previewChanged: Bool = {
                if let newId = meta.lastMessagePreviewId, newId != cached.lastPreviewId { return true }
                if let newDate = meta.lastMessagePreviewDate {
                    if let oldDate = cached.lastPreviewDate {
                        if abs(newDate.timeIntervalSince(oldDate)) > 0.001 { return true }
                    } else {
                        return true
                    }
                }
                if meta.lastMessagePreviewIsDeleted && cached.lastPreviewText != nil {
                    return true
                }
                if let newText = meta.lastMessagePreviewText, newText != cached.lastPreviewText {
                    return true
                }
                return false
            }()
            let isDirtyOrActive = dirtyChatIds.contains(meta.chatId) || activeChatId == meta.chatId
            let isTopChatWithoutExactPreview = ((idx == 0 || cached.lastRank == 0)
                && meta.lastMessagePreviewId == nil && meta.lastMessagePreviewDate == nil)

            if movedUp || metadataChanged || identityChanged || readStateChanged || previewChanged || isDirtyOrActive || isTopChatWithoutExactPreview {
                refreshIds.insert(meta.chatId)
                if movedUp || previewChanged {
                    consecutiveUnchangedOld = 0
                }
                continue
            }

            // If server supplies exact `lastMessagePreview` with an explicit message ID, unchanged ID proves no new messages!
            if meta.lastMessagePreviewId != nil {
                continue
            }

            // Otherwise check whether we're still above the recency watermark frontier.
            if frontierOpen {
                if cached.lastMessageAt >= cutoff {
                    refreshIds.insert(meta.chatId)
                    consecutiveUnchangedOld = 0
                } else {
                    consecutiveUnchangedOld += 1
                    if consecutiveUnchangedOld >= 2 {
                        frontierOpen = false
                    }
                }
            }
        }

        // Rolling staleness sweep: refresh up to `maxStaleRollPerTick` oldest cached chats (>= 3 min old)
        // when the server does not provide an exact `lastMessagePreview` ID, so nothing stays stale with zero burst load.
        let staleCandidates = orderedMetas
            .compactMap { meta -> (String, Date)? in
                guard !refreshIds.contains(meta.chatId),
                      let cached = cache[meta.chatId],
                      now.timeIntervalSince(cached.fetchedAt) >= stalenessInterval else { return nil }
                if meta.lastMessagePreviewId != nil,
                   meta.lastMessagePreviewId == cached.lastPreviewId,
                   !meta.lastMessagePreviewIsDeleted {
                    return nil
                }
                return (meta.chatId, cached.fetchedAt)
            }
            .sorted { $0.1 < $1.1 }
            .prefix(maxStaleRollPerTick)

        for (chatId, _) in staleCandidates {
            refreshIds.insert(chatId)
        }
        return refreshIds
    }

    /// Detects MCP/schema/Graph argument rejection when probing opt-in `includeLastMessagePreview: true`.
    /// Never matches auth (`401`/`403`), throttling (`429`), outages (`5xx`), or local cancellation/network errors.
    public static func isUnsupportedPreviewArgumentError(_ error: Error) -> Bool {
        if error is CancellationError || error is URLError { return false }
        let message: String
        switch error {
        case M365MCPError.serverToolError(let m), M365MCPError.rpcFailed(let m):
            message = m
        default:
            return false
        }
        let lower = message.lowercased()
        if lower.contains("401") || lower.contains("403") || lower.contains("429")
            || lower.contains("http 500") || lower.contains("http 502")
            || lower.contains("http 503") || lower.contains("http 504")
            || lower.contains("status 500") || lower.contains("status 502")
            || lower.contains("status 503") || lower.contains("status 504")
            || lower.contains("internal server error") || lower.contains("bad gateway")
            || lower.contains("service unavailable") || lower.contains("temporarily unavailable")
            || lower.contains("unauthorized") || lower.contains("forbidden")
            || lower.contains("rate limit") || lower.contains("too many requests")
            || lower.contains("timed out") || lower.contains("timeout")
            || lower.contains("unknown tool") || lower.contains("tool not found")
            || lower.contains("no such tool") || lower.contains("method not found") {
            return false
        }
        let needles = [
            "unrecognized key",
            "unrecognized_keys",
            "additionalproperties",
            "additional properties",
            "unknown argument",
            "unknown parameter",
            "unexpected property",
            "unsupported property",
            "unsupported parameter",
            "unsupported argument",
            "not allowed",
            "invalid params",
            "invalid_params",
            "invalid argument",
            "invalid_arguments",
            "invalid $expand",
            "schema validation",
            "validation error",
            "-32602",
            "http 400"
        ]
        return needles.contains { lower.contains($0) }
    }

    /// Requests `graphs__list_chats` with opt-in `includeLastMessagePreview: true` when supported.
    /// Automatically falls back to plain `["top": limit]` if the MCP server rejects unknown arguments,
    /// re-probing every 15 minutes or on manual Refresh (`forceProbe`) so preview support auto-activates with zero restart.
    private func fetchTeamsChatListPage(limit: Int, forceProbe: Bool) async throws -> [String: Any] {
        let now = Date()
        let shouldTryPreview: Bool = {
            if forceProbe { return true }
            if let supported = chatListPreviewSupport {
                if supported { return true }
                if let retryAfter = chatListPreviewRetryAfter, now >= retryAfter { return true }
                return false
            }
            return true
        }()

        guard shouldTryPreview else {
            return try await callM365(op: "graphs__list_chats", args: ["top": limit])
        }

        let gen = sessionGeneration
        do {
            let resp = try await callM365(
                op: "graphs__list_chats",
                args: ["top": limit, "includeLastMessagePreview": true]
            )
            if isSessionActive(gen: gen) {
                chatListPreviewSupport = true
                chatListPreviewRetryAfter = nil
            }
            return resp
        } catch {
            guard Self.isUnsupportedPreviewArgumentError(error) else {
                throw error
            }
            if isSessionActive(gen: gen) {
                chatListPreviewSupport = false
                chatListPreviewRetryAfter = Date().addingTimeInterval(900)
            }
            return try await callM365(op: "graphs__list_chats", args: ["top": limit])
        }
    }

    private func syncTeamsChats(
        profile: M365UserProfile,
        limit: Int,
        forceFull: Bool = false,
        activeChatId: String? = nil,
        expectedGen: UInt64
    ) async throws -> (threads: [ThreadDetail], preservedIds: Set<String>, missed: Int) {
        let chatsResp = try await fetchTeamsChatListPage(limit: limit, forceProbe: forceFull)
        guard isSessionActive(gen: expectedGen) else { throw M365MCPError.notSignedIn }
        let chatDicts = chatsResp["value"] as? [[String: Any]] ?? []
        guard !chatDicts.isEmpty else {
            cachedChatEntries = [:]
            return ([], [], 0)
        }

        let now = Date()
        // compactMap BEFORE enumerated so indices strictly match selectTeamsChatsToRefresh!
        let validMetas: [TeamsChatMeta] = Array(chatDicts.prefix(limit)).compactMap { chat in
            guard (chat["id"] as? String) != nil else { return nil }
            return Self.extractChatMeta(chat: chat, myUserId: profile.id, myEmail: profile.email)
        }
        let orderedMetas = Array(validMetas.enumerated())
        let dirtySet = Set(dirtyChatSeq.keys)
        let fetchStartSeq = dirtyCounter
        let refreshIds = Self.selectTeamsChatsToRefresh(
            orderedMetas: validMetas,
            cache: cachedChatEntries,
            lastSyncAt: lastTeamsSyncAt,
            now: now,
            dirtyChatIds: dirtySet,
            activeChatId: activeChatId,
            forceFull: forceFull
        )

        let priorMsgTimestamps: [String: Date] = Dictionary(
            uniqueKeysWithValues: cachedChatEntries.map { ($0.key, $0.value.lastMessageAt) }
        )
        var fetchedResults: [(Int, ThreadDetail)] = []
        var preservedIds = Set<String>()
        var toFetch: [(Int, TeamsChatMeta)] = []
        for (idx, meta) in orderedMetas {
            if refreshIds.contains(meta.chatId) || cachedChatEntries[meta.chatId] == nil {
                let canUsePreviewOnly = !forceFull
                    && activeChatId != meta.chatId
                    && !dirtySet.contains(meta.chatId)
                if canUsePreviewOnly,
                   let previewThread = Self.buildTeamsThreadFromPreview(
                    meta: meta,
                    myUserId: profile.id,
                    myDisplayName: profile.displayName
                   ) {
                    fetchedResults.append((idx, previewThread))
                    preservedIds.remove(previewThread.id)
                    if isSessionActive(gen: expectedGen) {
                        cachedChatEntries[meta.chatId] = CachedTeamsChatEntry(
                            chatId: meta.chatId,
                            threadId: previewThread.id,
                            lastMessageAt: previewThread.summary.updatedAt,
                            displayTitle: meta.displayTitle,
                            memberCount: meta.memberCount,
                            lastRank: idx,
                            lastUpdatedDate: meta.lastUpdatedDate,
                            lastReadDate: meta.lastReadDate,
                            lastPreviewId: meta.lastMessagePreviewId,
                            lastPreviewDate: meta.lastMessagePreviewDate,
                            lastPreviewText: meta.lastMessagePreviewText,
                            isPreviewOnly: true,
                            fetchedAt: now
                        )
                    }
                } else {
                    toFetch.append((idx, meta))
                }
            } else if let cached = cachedChatEntries[meta.chatId] {
                // Keep thread ID in preservedIds WITHOUT re-upserting a stale ThreadDetail over hydrated SQLite messages!
                preservedIds.insert(cached.threadId)
                cachedChatEntries[meta.chatId] = CachedTeamsChatEntry(
                    chatId: meta.chatId,
                    threadId: cached.threadId,
                    lastMessageAt: cached.lastMessageAt,
                    displayTitle: meta.displayTitle,
                    memberCount: meta.memberCount,
                    lastRank: idx,
                    lastUpdatedDate: meta.lastUpdatedDate,
                    lastReadDate: meta.lastReadDate,
                    lastPreviewId: meta.lastMessagePreviewId,
                    lastPreviewDate: meta.lastMessagePreviewDate,
                    lastPreviewText: meta.lastMessagePreviewText ?? cached.lastPreviewText,
                    isPreviewOnly: cached.isPreviewOnly,
                    fetchedAt: cached.fetchedAt
                )
            }
        }

        let groupOutcome: (loaded: [(Int, TeamsChatMeta, ThreadDetail)], emptyIds: [String], missed: Int) = await withTaskGroup(
            of: (Int, TeamsChatMeta, FetchedThread).self,
            returning: ([(Int, TeamsChatMeta, ThreadDetail)], [String], Int).self
        ) { group in
            var nextIdx = 0
            let maxConcurrent = 3
            var localLoaded: [(Int, TeamsChatMeta, ThreadDetail)] = []
            var localEmpty: [String] = []
            var localMissed = 0

            func enqueueNext() {
                guard nextIdx < toFetch.count else { return }
                guard !self.isRateLimited() else {
                    localMissed += (toFetch.count - nextIdx)
                    nextIdx = toFetch.count
                    return
                }
                let (idx, chatMeta) = toFetch[nextIdx]
                nextIdx += 1
                group.addTask { [self] in
                    (idx, chatMeta, await self.fetchSingleTeamsThread(
                        meta: chatMeta,
                        myUserId: profile.id,
                        myDisplayName: profile.displayName
                    ))
                }
            }

            for _ in 0..<min(maxConcurrent, toFetch.count) {
                enqueueNext()
            }

            while let (idx, chatMeta, item) = await group.next() {
                switch item {
                case .loaded(let thread):
                    localLoaded.append((idx, chatMeta, thread))
                case .empty:
                    localEmpty.append(chatMeta.chatId)
                case .failed:
                    // Do NOT fall back to stale ThreadDetail; `missed > 0` already preserves SQLite via `pruneSource: nil`.
                    localMissed += 1
                }
                enqueueNext()
            }
            return (localLoaded, localEmpty, localMissed)
        }

        var missed = groupOutcome.missed
        var changedIndices = Set<Int>()
        for (idx, chatMeta, thread) in groupOutcome.loaded {
            fetchedResults.append((idx, thread))
            preservedIds.remove(thread.id)
            if let prevTs = priorMsgTimestamps[chatMeta.chatId] {
                if thread.summary.updatedAt.timeIntervalSince(prevTs) > 0.001 {
                    changedIndices.insert(idx)
                }
            } else {
                // Brand-new chat entering rank 0 should also trigger cascade check on rank 1..2.
                changedIndices.insert(idx)
            }
            if isSessionActive(gen: expectedGen) {
                cachedChatEntries[chatMeta.chatId] = CachedTeamsChatEntry(
                    chatId: chatMeta.chatId,
                    threadId: thread.id,
                    lastMessageAt: thread.summary.updatedAt,
                    displayTitle: chatMeta.displayTitle,
                    memberCount: chatMeta.memberCount,
                    lastRank: idx,
                    lastUpdatedDate: chatMeta.lastUpdatedDate,
                    lastReadDate: chatMeta.lastReadDate,
                    lastPreviewId: chatMeta.lastMessagePreviewId,
                    lastPreviewDate: chatMeta.lastMessagePreviewDate,
                    lastPreviewText: chatMeta.lastMessagePreviewText,
                    isPreviewOnly: false,
                    fetchedAt: Date()
                )
                if let seq = dirtyChatSeq[chatMeta.chatId], seq <= fetchStartSeq {
                    dirtyChatSeq.removeValue(forKey: chatMeta.chatId)
                }
            }
        }
        if isSessionActive(gen: expectedGen) {
            for emptyChatId in groupOutcome.emptyIds {
                cachedChatEntries.removeValue(forKey: emptyChatId)
                if let seq = dirtyChatSeq[emptyChatId], seq <= fetchStartSeq {
                    dirtyChatSeq.removeValue(forKey: emptyChatId)
                }
            }
        }

        // Dynamic cascade when rank 0 actually changed on a server without `lastMessagePreview`:
        // catches simultaneous messages arriving at rank 0 AND rank 1..2 in the same poll window with 0 quiet-poll cost!
        if !forceFull && missed == 0 && !isRateLimited() && isSessionActive(gen: expectedGen) && changedIndices.contains(0) {
            for cascadeIdx in 1..<min(3, orderedMetas.count) {
                guard !isRateLimited(), isSessionActive(gen: expectedGen) else { break }
                let (idx, meta) = orderedMetas[cascadeIdx]
                guard !refreshIds.contains(meta.chatId), meta.lastMessagePreviewId == nil else { continue }
                let fetched = await fetchSingleTeamsThread(
                    meta: meta,
                    myUserId: profile.id,
                    myDisplayName: profile.displayName
                )
                switch fetched {
                case .loaded(let thread):
                    fetchedResults.append((idx, thread))
                    preservedIds.remove(thread.id)
                    var cascadeChanged = false
                    if let prevTs = priorMsgTimestamps[meta.chatId],
                       thread.summary.updatedAt.timeIntervalSince(prevTs) > 0.001 {
                        changedIndices.insert(idx)
                        cascadeChanged = true
                    }
                    if isSessionActive(gen: expectedGen) {
                        cachedChatEntries[meta.chatId] = CachedTeamsChatEntry(
                            chatId: meta.chatId,
                            threadId: thread.id,
                            lastMessageAt: thread.summary.updatedAt,
                            displayTitle: meta.displayTitle,
                            memberCount: meta.memberCount,
                            lastRank: idx,
                            lastUpdatedDate: meta.lastUpdatedDate,
                            lastReadDate: meta.lastReadDate,
                            lastPreviewId: meta.lastMessagePreviewId,
                            lastPreviewDate: meta.lastMessagePreviewDate,
                            lastPreviewText: meta.lastMessagePreviewText,
                            isPreviewOnly: false,
                            fetchedAt: Date()
                        )
                        if let seq = dirtyChatSeq[meta.chatId], seq <= fetchStartSeq {
                            dirtyChatSeq.removeValue(forKey: meta.chatId)
                        }
                    }
                    if !cascadeChanged { break }
                case .empty:
                    if isSessionActive(gen: expectedGen) {
                        if let prev = cachedChatEntries.removeValue(forKey: meta.chatId) {
                            preservedIds.remove(prev.threadId)
                        }
                        if let seq = dirtyChatSeq[meta.chatId], seq <= fetchStartSeq {
                            dirtyChatSeq.removeValue(forKey: meta.chatId)
                        }
                    }
                    break
                case .failed:
                    missed += 1
                }
                if !changedIndices.contains(idx) { break }
            }
        }

        // Trim evicted chats so in-memory cache stays bounded to the active top window.
        if isSessionActive(gen: expectedGen) {
            let activeIds = Set(validMetas.map(\.chatId))
            cachedChatEntries = cachedChatEntries.filter { activeIds.contains($0.key) }
            if missed == 0 {
                lastTeamsSyncAt = Date()
            }
        }

        return (fetchedResults.sorted { $0.0 < $1.0 }.map(\.1), preservedIds, missed)
    }

    private func fetchSingleTeamsThread(meta: TeamsChatMeta, myUserId: String, myDisplayName: String) async -> FetchedThread {
        guard let msgsResp = try? await callM365(
            op: "graphs__list_chat_messages",
            args: ["chatId": meta.chatId, "top": 10]
        ) else {
            return .failed
        }
        let rawMsgs = msgsResp["value"] as? [[String: Any]] ?? []
        return FetchedThread(Self.buildTeamsThread(meta: meta, rawMessages: rawMsgs, myUserId: myUserId, myDisplayName: myDisplayName))
    }

    private func syncOutlookMail(profile: M365UserProfile, limit: Int, expectedGen: UInt64) async throws -> [ThreadDetail] {
        let items: [[String: Any]]
        let fetchedFromInboxFolder: Bool
        if offersTool("graphs__list_folder_mail") {
            do {
                let folderResp = try await callM365(
                    op: "graphs__list_folder_mail",
                    args: ["folderId": "inbox", "top": limit],
                    suppressStrategyReset: true
                )
                items = folderResp["value"] as? [[String: Any]] ?? []
                fetchedFromInboxFolder = true
            } catch {
                let msg = error.localizedDescription.lowercased()
                let unsupported = msg.contains("unknown") || msg.contains("not found") || msg.contains("unsupported") || msg.contains("no such")
                guard unsupported else { throw error }
                let mailResp = try await callM365(op: "graphs__list_mail", args: ["top": limit])
                items = mailResp["value"] as? [[String: Any]] ?? []
                fetchedFromInboxFolder = false
            }
        } else {
            let mailResp = try await callM365(op: "graphs__list_mail", args: ["top": limit])
            items = mailResp["value"] as? [[String: Any]] ?? []
            fetchedFromInboxFolder = false
        }
        if isSessionActive(gen: expectedGen) {
            for item in items {
                if let id = item["id"] as? String {
                    if let pf = item["parentFolderId"] as? String, !pf.isEmpty {
                        mailParentFolders[id] = pf
                    } else if fetchedFromInboxFolder {
                        mailParentFolders[id] = "inbox"
                    }
                }
            }
        }
        return items.compactMap { Self.buildOutlookThread(rawMail: $0, myEmail: profile.email) }
    }

    public struct HydratedMailPayload: Sendable {
        public let body: String?
        public let toSummary: String?
        public let ccSummary: String?
        public let attachments: [MailAttachmentSummary]
        public let attachmentsLoadFailed: Bool

        public init(
            body: String?,
            toSummary: String?,
            ccSummary: String?,
            attachments: [MailAttachmentSummary],
            attachmentsLoadFailed: Bool = false
        ) {
            self.body = body
            self.toSummary = toSummary
            self.ccSummary = ccSummary
            self.attachments = attachments
            self.attachmentsLoadFailed = attachmentsLoadFailed
        }
    }

    public func fetchFullMailBody(messageId: String) async throws -> String? {
        try await fetchFullMailDetail(messageId: messageId).body
    }

    public func fetchFullMailDetail(messageId: String) async throws -> HydratedMailPayload {
        let gen = sessionGeneration
        let resp = try await callM365(op: "graphs__get_mail", args: ["messageId": messageId])
        if isSessionActive(gen: gen), let pf = resp["parentFolderId"] as? String, !pf.isEmpty {
            mailParentFolders[messageId] = pf
        }
        let toSum = Self.extractRecipientSummary(from: resp, key: "toRecipients")
        let ccSum = Self.extractRecipientSummary(from: resp, key: "ccRecipients")
        let hasAtt = (resp["hasAttachments"] as? Bool) ?? false

        var bodyText: String? = nil
        if let body = resp["body"] as? [String: Any], let content = body["content"] as? String, !content.isEmpty {
            let type = (body["contentType"] as? String)?.lowercased() ?? "html"
            bodyText = (type == "html") ? Self.stripHTML(content) : content.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let readable = resp["readableText"] as? String, !readable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            bodyText = readable.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let preview = resp["bodyPreview"] as? String, !preview.isEmpty {
            bodyText = preview
        }

        var attachments: [MailAttachmentSummary] = []
        var attachmentsLoadFailed = false
        if hasAtt {
            do {
                let attResp = try await callM365(op: "graphs__list_mail_attachments", args: ["messageId": messageId, "top": 12])
                if let attItems = attResp["value"] as? [[String: Any]] {
                    attachments = attItems.compactMap { item in
                        guard (item["isInline"] as? Bool) != true,
                              let id = item["id"] as? String,
                              let name = item["name"] as? String else { return nil }
                        return MailAttachmentSummary(
                            id: id,
                            name: name,
                            sizeBytes: (item["size"] as? Int) ?? 0,
                            contentType: (item["contentType"] as? String) ?? "application/octet-stream"
                        )
                    }
                }
            } catch {
                attachmentsLoadFailed = true
            }
        }
        return HydratedMailPayload(
            body: bodyText,
            toSummary: toSum,
            ccSummary: ccSum,
            attachments: attachments,
            attachmentsLoadFailed: attachmentsLoadFailed
        )
    }

    public func markOutlookMailRead(messageId: String, isRead: Bool) async {
        guard isSignedIn(), !messageId.isEmpty else { return }
        _ = try? await callM365(op: "graphs__update_mail", args: [
            "messageId": messageId,
            "changes": ["isRead": isRead]
        ])
    }

    public func fetchLatestTeamsMessages(chatId: String, threadId: String) async throws -> [MessageItem] {
        let profile = try await fetchMyProfile()
        let resp = try await callM365(op: "graphs__list_chat_messages", args: ["chatId": chatId, "top": 20])
        let rawMsgs = resp["value"] as? [[String: Any]] ?? []
        return Self.parseTeamsMessages(rawMessages: rawMsgs, threadId: threadId, myUserId: profile.id)
    }

    // MARK: - REAL External Delivery (ONLY on Explicit User Action)

    public func sendTeamsMessage(
        chatId: String,
        recipientType: String,
        recipientTarget: String,
        text: String
    ) async -> ExternalDeliveryResult {
        guard isSignedIn() else {
            return ExternalDeliveryResult(delivered: false, message: "Sign in to Microsoft 365 in Connections to send to Teams.")
        }

        let recipientObj: [String: Any]
        switch recipientType {
        case "self":
            recipientObj = ["type": "self"]
        case "people":
            let people = recipientTarget
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !people.isEmpty else {
                return ExternalDeliveryResult(delivered: false, message: "Missing Teams recipient email for this 1:1 chat.")
            }
            recipientObj = ["type": "people", "people": people]
        default:
            recipientObj = ["type": "chat", "name": recipientTarget, "id": chatId]
        }

        do {
            let formattedHTML = TeamsMessageFormatter.formatHTML(text)
            let resp = try await callM365(op: "graphs__send_chat_message", args: [
                "chatId": chatId,
                "recipient": recipientObj,
                "body": [
                    "contentType": "html",
                    "content": formattedHTML
                ]
            ])
            let rawMsgId = resp["id"] as? String
            let normalizedMsgId = rawMsgId.map { $0.hasPrefix("teams-msg-") ? $0 : "teams-msg-\($0)" }
            markChatDirty(chatId)
            return ExternalDeliveryResult(delivered: true, serverMessageId: normalizedMsgId, message: "Delivered to \(recipientTarget) on Teams")
        } catch {
            return ExternalDeliveryResult(delivered: false, message: error.localizedDescription)
        }
    }

    public func sendTeamsChannelMessage(
        teamId: String,
        channelId: String,
        replyToMessageId: String?,
        channelLabel: String,
        text: String
    ) async -> ExternalDeliveryResult {
        guard isSignedIn() else {
            return ExternalDeliveryResult(delivered: false, message: "Sign in to Microsoft 365 in Connections to post to Teams channels.")
        }
        do {
            let formattedHTML = TeamsMessageFormatter.formatHTML(text)
            let op: String
            var args: [String: Any] = [
                "teamId": teamId,
                "channelId": channelId,
                "body": [
                    "contentType": "html",
                    "content": formattedHTML
                ]
            ]
            if let replyTo = replyToMessageId, !replyTo.isEmpty {
                op = "graphs__reply_to_channel_message"
                args["messageId"] = replyTo
            } else {
                op = "graphs__send_channel_message"
            }
            let resp = try await callM365(op: op, args: args)
            let rawMsgId = resp["id"] as? String
            let normalizedMsgId = rawMsgId.map { $0.hasPrefix("teams-msg-") ? $0 : "teams-msg-\($0)" }
            markChannelDirty("\(teamId)|\(channelId)")
            return ExternalDeliveryResult(delivered: true, serverMessageId: normalizedMsgId, message: "Posted to \(channelLabel) on Teams")
        } catch {
            return ExternalDeliveryResult(delivered: false, message: error.localizedDescription)
        }
    }

    public func sendNewOutlookMail(
        to: [String],
        cc: [String] = [],
        subject: String,
        body: String
    ) async -> ExternalDeliveryResult {
        guard isSignedIn() else {
            return ExternalDeliveryResult(delivered: false, message: "Sign in to Microsoft 365 in Connections to send email.")
        }
        let cleanTo = to.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.contains("@") }
        guard !cleanTo.isEmpty else {
            return ExternalDeliveryResult(delivered: false, message: "Add at least one valid recipient email address.")
        }
        var messageObj: [String: Any] = [
            "subject": subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(No subject)" : subject,
            "body": [
                "contentType": "text",
                "content": body
            ],
            "toRecipients": cleanTo.map { ["emailAddress": ["address": $0]] }
        ]
        let cleanCC = cc.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.contains("@") }
        if !cleanCC.isEmpty {
            messageObj["ccRecipients"] = cleanCC.map { ["emailAddress": ["address": $0]] }
        }
        do {
            _ = try await callM365(op: "graphs__send_mail", args: ["message": messageObj])
            return ExternalDeliveryResult(delivered: true, message: "Email sent to \(cleanTo.joined(separator: ", "))")
        } catch {
            return ExternalDeliveryResult(delivered: false, message: error.localizedDescription)
        }
    }

    public func replyToOutlookMail(messageId: String, comment: String, replyAll: Bool = false) async -> ExternalDeliveryResult {
        guard isSignedIn() else {
            return ExternalDeliveryResult(delivered: false, message: "Sign in to Microsoft 365 in Connections to send Outlook replies.")
        }
        do {
            _ = try await callM365(op: "graphs__reply_to_mail", args: [
                "messageId": messageId,
                "comment": comment,
                "replyAll": replyAll
            ])
            return ExternalDeliveryResult(delivered: true, message: "Email reply sent via Outlook")
        } catch {
            return ExternalDeliveryResult(delivered: false, message: error.localizedDescription)
        }
    }

    // MARK: - Direct Write Actions (Delete / Archive / Move / Forward Outlook Mail + Start New Teams DM)

    private func resolveSourceFolderId(for messageId: String) async -> String {
        if let known = mailParentFolders[messageId], !known.isEmpty {
            return known
        }
        if let resp = try? await callM365(op: "graphs__get_mail", args: ["messageId": messageId]),
           let pf = resp["parentFolderId"] as? String, !pf.isEmpty {
            mailParentFolders[messageId] = pf
            return pf
        }
        return "inbox"
    }

    public func deleteOutlookMail(messageId: String, subject: String) async -> ExternalDeliveryResult {
        guard isSignedIn() else {
            return ExternalDeliveryResult(delivered: false, message: "Sign in to Microsoft 365 in Connections to delete mail.")
        }
        guard !messageId.isEmpty else {
            return ExternalDeliveryResult(delivered: false, message: "Missing Outlook message ID.")
        }
        let sourceFolderId = await resolveSourceFolderId(for: messageId)
        do {
            _ = try await callM365(op: "graphs__delete_mail", args: [
                "messageId": messageId,
                "sourceFolderId": sourceFolderId
            ])
            mailParentFolders.removeValue(forKey: messageId)
            return ExternalDeliveryResult(delivered: true, message: "Deleted \"\(subject.prefix(40))\" in Outlook")
        } catch {
            return ExternalDeliveryResult(delivered: false, message: error.localizedDescription)
        }
    }

    public func moveOutlookMail(
        messageId: String,
        destinationId: String,
        destinationLabel: String
    ) async -> ExternalDeliveryResult {
        guard isSignedIn() else {
            return ExternalDeliveryResult(delivered: false, message: "Sign in to Microsoft 365 in Connections to move mail.")
        }
        guard !messageId.isEmpty, !destinationId.isEmpty else {
            return ExternalDeliveryResult(delivered: false, message: "Missing Outlook message or destination folder.")
        }
        let sourceFolderId = await resolveSourceFolderId(for: messageId)
        do {
            let resp = try await callM365(op: "graphs__move_mail", args: [
                "messageId": messageId,
                "sourceFolderId": sourceFolderId,
                "destinationId": destinationId
            ])
            mailParentFolders.removeValue(forKey: messageId)
            let movedId = resp["id"] as? String
            return ExternalDeliveryResult(
                delivered: true,
                serverMessageId: movedId,
                message: destinationId == "archive" ? "Archived in Outlook" : "Moved to \(destinationLabel) in Outlook"
            )
        } catch {
            return ExternalDeliveryResult(delivered: false, message: error.localizedDescription)
        }
    }

    public func forwardOutlookMail(messageId: String, to: [String], comment: String) async -> ExternalDeliveryResult {
        guard isSignedIn() else {
            return ExternalDeliveryResult(delivered: false, message: "Sign in to Microsoft 365 in Connections to forward mail.")
        }
        let cleanTo = to.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.contains("@") }
        guard !cleanTo.isEmpty else {
            return ExternalDeliveryResult(delivered: false, message: "Add at least one valid recipient email address.")
        }
        let recipients: [[String: Any]] = cleanTo.map { ["emailAddress": ["address": $0]] }
        do {
            _ = try await callM365(op: "graph_forward_mail", args: [
                "messageId": messageId,
                "comment": comment,
                "toRecipients": recipients
            ])
            return ExternalDeliveryResult(delivered: true, message: "Forwarded to \(cleanTo.joined(separator: ", "))")
        } catch {
            return ExternalDeliveryResult(delivered: false, message: error.localizedDescription)
        }
    }

    public func fetchOutlookMailFolders(forceRefresh: Bool = false) async -> [OutlookMailFolder] {
        guard isSignedIn() else { return [] }
        if !forceRefresh, !cachedMailFolders.isEmpty,
           let last = lastMailFoldersFetch, Date().timeIntervalSince(last) < 600 {
            return cachedMailFolders
        }
        guard let resp = try? await callM365(op: "graphs__list_mail_folders", args: ["top": 40]),
              let items = resp["value"] as? [[String: Any]] else {
            return cachedMailFolders
        }
        let parsed = Self.parseOutlookMailFolders(items)
        cachedMailFolders = parsed
        lastMailFoldersFetch = Date()
        return parsed
    }

    public static func parseOutlookMailFolders(_ rawFolders: [[String: Any]]) -> [OutlookMailFolder] {
        rawFolders.compactMap { item -> OutlookMailFolder? in
            guard let id = item["id"] as? String, !id.isEmpty,
                  let name = (item["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else { return nil }
            let unread = (item["unreadItemCount"] as? Int) ?? 0
            let total = (item["totalItemCount"] as? Int) ?? 0
            return OutlookMailFolder(id: id, displayName: name, unreadItemCount: unread, totalItemCount: total)
        }
        .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    public func createAndSendTeamsDM(
        recipientEmail: String,
        recipientName: String,
        text: String
    ) async -> ExternalDeliveryResult {
        guard isSignedIn() else {
            return ExternalDeliveryResult(delivered: false, message: "Sign in to Microsoft 365 in Connections to message on Teams.")
        }
        let cleanEmail = recipientEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanEmail.contains("@") else {
            return ExternalDeliveryResult(delivered: false, message: "Enter a colleague's work email address.")
        }
        do {
            let profile = try await fetchMyProfile()
            let myIdentifier = profile.id.isEmpty ? profile.email : profile.id
            guard !myIdentifier.isEmpty else {
                return ExternalDeliveryResult(delivered: false, message: "Could not resolve your Microsoft 365 user ID.")
            }
            let isSelf = (!profile.email.isEmpty && cleanEmail.caseInsensitiveCompare(profile.email) == .orderedSame)
                || cleanEmail == profile.id
            if isSelf {
                let selfResp = try await callM365(op: "graphs__resolve_self_chat", args: [:])
                guard let chatId = (selfResp["id"] as? String) ?? (selfResp["chatId"] as? String), !chatId.isEmpty else {
                    return ExternalDeliveryResult(delivered: false, message: "Could not resolve your Teams Notes to self chat.")
                }
                return await sendTeamsMessage(
                    chatId: chatId,
                    recipientType: "self",
                    recipientTarget: "Yourself",
                    text: text
                )
            }
            let createResp = try await callM365(op: "graphs__create_chat", args: [
                "chatType": "oneOnOne",
                "memberUserIds": [myIdentifier, cleanEmail]
            ])
            guard let chatId = (createResp["id"] as? String) ?? (createResp["chatId"] as? String), !chatId.isEmpty else {
                return ExternalDeliveryResult(delivered: false, message: "Could not resolve Teams 1:1 chat for \(cleanEmail).")
            }
            return await sendTeamsMessage(
                chatId: chatId,
                recipientType: "people",
                recipientTarget: cleanEmail,
                text: text
            )
        } catch {
            return ExternalDeliveryResult(delivered: false, message: error.localizedDescription)
        }
    }

    // MARK: - Pure M365 Parsers & Smart Signal-to-Noise Classifiers (Unit-Testable)

    public struct TeamsChatMeta: Sendable {
        public let chatId: String
        public let chatType: String
        public let topic: String?
        public let displayTitle: String
        public let memberCount: Int
        public let hasOtherMembers: Bool
        public let otherMemberEmails: [String]
        public let lastReadDate: Date?
        public let lastUpdatedDate: Date?
        public let lastMessagePreviewId: String?
        public let lastMessagePreviewDate: Date?
        public let lastMessagePreviewText: String?
        public let lastMessagePreviewAuthorId: String?
        public let lastMessagePreviewAuthorName: String?
        public let lastMessagePreviewMessageType: String?
        public let lastMessagePreviewIsDeleted: Bool
        public let lastMessagePreviewTruncated: Bool
        public let webUrl: String?

        public init(
            chatId: String,
            chatType: String,
            topic: String?,
            displayTitle: String,
            memberCount: Int,
            hasOtherMembers: Bool,
            otherMemberEmails: [String],
            lastReadDate: Date?,
            lastUpdatedDate: Date?,
            lastMessagePreviewId: String? = nil,
            lastMessagePreviewDate: Date? = nil,
            lastMessagePreviewText: String? = nil,
            lastMessagePreviewAuthorId: String? = nil,
            lastMessagePreviewAuthorName: String? = nil,
            lastMessagePreviewMessageType: String? = nil,
            lastMessagePreviewIsDeleted: Bool = false,
            lastMessagePreviewTruncated: Bool = false,
            webUrl: String? = nil
        ) {
            self.chatId = chatId
            self.chatType = chatType
            self.topic = topic
            self.displayTitle = displayTitle
            self.memberCount = memberCount
            self.hasOtherMembers = hasOtherMembers
            self.otherMemberEmails = otherMemberEmails
            self.lastReadDate = lastReadDate
            self.lastUpdatedDate = lastUpdatedDate
            self.lastMessagePreviewId = lastMessagePreviewId
            self.lastMessagePreviewDate = lastMessagePreviewDate
            self.lastMessagePreviewText = lastMessagePreviewText
            self.lastMessagePreviewAuthorId = lastMessagePreviewAuthorId
            self.lastMessagePreviewAuthorName = lastMessagePreviewAuthorName
            self.lastMessagePreviewMessageType = lastMessagePreviewMessageType
            self.lastMessagePreviewIsDeleted = lastMessagePreviewIsDeleted
            self.lastMessagePreviewTruncated = lastMessagePreviewTruncated
            self.webUrl = webUrl
        }
    }

    public static func extractChatMeta(chat: [String: Any], myUserId: String, myEmail: String) -> TeamsChatMeta {
        let chatId = (chat["id"] as? String) ?? UUID().uuidString
        let chatType = (chat["chatType"] as? String) ?? "group"
        let topic = (chat["topic"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let webUrl = chat["webUrl"] as? String

        let members = chat["members"] as? [[String: Any]] ?? []
        var otherNames: [String] = []
        var otherEmails: [String] = []
        var otherMemberCount = 0
        for m in members {
            let uid = m["userId"] as? String
            let email = m["email"] as? String
            let name = (m["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let isMe = (uid != nil && uid == myUserId)
                || (email != nil && !myEmail.isEmpty && email!.lowercased() == myEmail.lowercased())
            if !isMe {
                otherMemberCount += 1
                if let name, !name.isEmpty { otherNames.append(name) }
                if let email, !email.isEmpty { otherEmails.append(email) }
            }
        }

        let displayTitle: String
        if let topic, !topic.isEmpty {
            displayTitle = topic
        } else if !otherNames.isEmpty {
            displayTitle = otherNames.prefix(3).joined(separator: ", ")
        } else {
            displayTitle = "Notes to self"
        }

        let viewpoint = chat["viewpoint"] as? [String: Any]
        let lastReadDate = parseISO8601(viewpoint?["lastMessageReadDateTime"] as? String)
        let lastUpdatedDate = parseISO8601(chat["lastUpdatedDateTime"] as? String)
        let previewObj = chat["lastMessagePreview"] as? [String: Any]
        let lastMessagePreviewId = (previewObj?["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let lastMessagePreviewDate = parseISO8601(previewObj?["createdDateTime"] as? String)
        let lastMessagePreviewIsDeleted = ((previewObj?["isDeleted"] as? Bool) == true)
            || ((previewObj?["deletedDateTime"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
        let lastMessagePreviewMessageType = (previewObj?["messageType"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let lastMessagePreviewTruncated = ((previewObj?["readableTextTruncated"] as? Bool) == true)
            || ((previewObj?["previewTextOmitted"] as? Bool) == true)

        let lastMessagePreviewText: String? = {
            guard !lastMessagePreviewIsDeleted, let previewObj else { return nil }
            if let readable = (previewObj["readableText"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !readable.isEmpty {
                return readable
            }
            if let body = previewObj["body"] as? [String: Any],
               let content = body["content"] as? String {
                let cleaned = Self.stripHTML(content)
                if !cleaned.isEmpty { return cleaned }
                if content.lowercased().contains("<img") { return "🖼 Shared an image" }
            }
            return nil
        }()

        let previewFromObj = previewObj?["from"] as? [String: Any]
        let previewUserObj = previewFromObj?["user"] as? [String: Any]
        let previewAppObj = previewFromObj?["application"] as? [String: Any]
        let rawAuthorId = (previewUserObj?["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawAuthorName = ((previewUserObj?["displayName"] as? String)
            ?? (previewAppObj?["displayName"] as? String)
            ?? (previewObj?["from"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines)

        return TeamsChatMeta(
            chatId: chatId,
            chatType: chatType,
            topic: (topic?.isEmpty == false) ? topic : nil,
            displayTitle: displayTitle,
            memberCount: max(members.count, otherNames.count + 1),
            hasOtherMembers: otherMemberCount > 0 || !otherNames.isEmpty || !otherEmails.isEmpty,
            otherMemberEmails: otherEmails,
            lastReadDate: lastReadDate,
            lastUpdatedDate: lastUpdatedDate,
            lastMessagePreviewId: (lastMessagePreviewId?.isEmpty == false) ? lastMessagePreviewId : nil,
            lastMessagePreviewDate: lastMessagePreviewDate,
            lastMessagePreviewText: lastMessagePreviewText,
            lastMessagePreviewAuthorId: (rawAuthorId?.isEmpty == false) ? rawAuthorId : nil,
            lastMessagePreviewAuthorName: (rawAuthorName?.isEmpty == false) ? rawAuthorName : nil,
            lastMessagePreviewMessageType: (lastMessagePreviewMessageType?.isEmpty == false) ? lastMessagePreviewMessageType : nil,
            lastMessagePreviewIsDeleted: lastMessagePreviewIsDeleted,
            lastMessagePreviewTruncated: lastMessagePreviewTruncated,
            webUrl: webUrl
        )
    }

    /// Synthesizes an instant 1-message Teams inbox row directly from `lastMessagePreview` returned by
    /// `graphs__list_chats`, delegating classification to `buildTeamsThread` so zero routing rules diverge.
    /// Returns `nil` for deleted/system/omitted/unattributed previews so caller falls back to full chat fetch.
    public static func buildTeamsThreadFromPreview(
        meta: TeamsChatMeta,
        myUserId: String,
        myDisplayName: String = ""
    ) -> ThreadDetail? {
        guard !meta.lastMessagePreviewIsDeleted,
              let previewId = meta.lastMessagePreviewId, !previewId.isEmpty,
              let previewDate = meta.lastMessagePreviewDate,
              let previewText = meta.lastMessagePreviewText, !previewText.isEmpty else {
            return nil
        }
        if let msgType = meta.lastMessagePreviewMessageType, !msgType.isEmpty, msgType != "message" {
            return nil
        }
        guard meta.lastMessagePreviewAuthorId != nil || meta.lastMessagePreviewAuthorName != nil else {
            return nil
        }
        var userObj: [String: Any] = [:]
        if let authorId = meta.lastMessagePreviewAuthorId {
            userObj["id"] = authorId
        }
        if let authorName = meta.lastMessagePreviewAuthorName {
            userObj["displayName"] = authorName
        }
        let rawMsg: [String: Any] = [
            "id": previewId,
            "createdDateTime": Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(previewDate),
            "messageType": "message",
            "readableText": previewText,
            "from": ["user": userObj]
        ]
        guard let thread = buildTeamsThread(
            meta: meta,
            rawMessages: [rawMsg],
            myUserId: myUserId,
            myDisplayName: myDisplayName
        ) else {
            return nil
        }

        // Preserve conversation-level @mention/question detection in multi-person chats:
        // if an unread group/meeting burst's latest message didn't mention you or come from you,
        // an earlier unread message in the burst might have — fall back to full chat fetch!
        let isDirect = meta.chatType == "oneOnOne" || meta.memberCount <= 2
        let isUnreadBurst = meta.lastReadDate.map { previewDate > $0.addingTimeInterval(2) } ?? true
        if !isDirect && thread.summary.bucket != .needsYou && thread.summary.replyState != .youReplied && isUnreadBurst {
            return nil
        }

        // Tag explicit truncation provenance so LocalDatabase only preserves longer hydrated bodies
        // when the preview itself was truncated by the server (never blocking real user edits).
        guard meta.lastMessagePreviewTruncated, let first = thread.messages.first else {
            return thread
        }
        let tagged = MessageItem(
            id: first.id,
            threadId: first.threadId,
            authorName: first.authorName,
            isFromUser: first.isFromUser,
            isFromAgent: first.isFromAgent,
            agentHarness: first.agentHarness,
            body: first.body,
            timestamp: first.timestamp,
            isPreviewTruncated: true
        )
        return ThreadDetail(
            summary: thread.summary,
            whereLabel: thread.whereLabel,
            statusCallout: thread.statusCallout,
            agentAskTitle: thread.agentAskTitle,
            agentAskBody: thread.agentAskBody,
            messages: [tagged],
            steps: thread.steps,
            draftRecipientLabel: thread.draftRecipientLabel,
            draftedReply: thread.draftedReply,
            optionsPrompt: thread.optionsPrompt,
            options: thread.options,
            rawTerminalTail: thread.rawTerminalTail
        )
    }

    public static func parseTeamsMessages(
        rawMessages: [[String: Any]],
        threadId: String,
        myUserId: String
    ) -> [MessageItem] {
        var parsed: [MessageItem] = []
        for msg in rawMessages {
            guard let id = msg["id"] as? String else { continue }
            if let deleted = msg["deletedDateTime"] as? String, !deleted.isEmpty {
                continue
            }
            let rawType = (msg["messageType"] as? String)?.lowercased() ?? "message"
            guard rawType == "message" else { continue }
            var text = (msg["readableText"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if text.isEmpty, let bodyObj = msg["body"] as? [String: Any], let html = bodyObj["content"] as? String {
                let cleaned = Self.stripHTML(html)
                if !cleaned.isEmpty { text = cleaned }
            }
            if text.isEmpty {
                let attachments = msg["attachments"] as? [[String: Any]] ?? []
                if let firstName = attachments.first?["name"] as? String, !firstName.isEmpty {
                    text = "📎 Shared file: \(firstName)"
                } else if !attachments.isEmpty {
                    text = "📎 Shared an attachment"
                } else if let html = (msg["body"] as? [String: Any])?["content"] as? String, html.lowercased().contains("<img") {
                    text = "🖼 Shared an image"
                }
            }
            guard !text.isEmpty else { continue }

            let fromObj = msg["from"] as? [String: Any]
            let userObj = fromObj?["user"] as? [String: Any]
            let appObj = fromObj?["application"] as? [String: Any]
            let fromUserId = userObj?["id"] as? String
            let authorName = (userObj?["displayName"] as? String)
                ?? (appObj?["displayName"] as? String)
                ?? (msg["from"] as? String)
                ?? "Teams"
            let isFromUser = (fromUserId != nil && fromUserId == myUserId)
            let ts = parseISO8601(msg["createdDateTime"] as? String) ?? Date()

            parsed.append(MessageItem(
                id: "teams-msg-\(id)",
                threadId: threadId,
                authorName: isFromUser ? "You" : authorName,
                isFromUser: isFromUser,
                body: text,
                timestamp: ts
            ))
        }
        return parsed.sorted { $0.timestamp < $1.timestamp }
    }

    /// Checks whether a message explicitly mentions the user's first name or full name (word-boundary safe),
    /// handling both `"First Last"` and Active Directory `"Last, First"` formats plus 2-letter `@first` names.
    public static func textMentionsUser(_ text: String, displayName: String) -> Bool {
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, trimmedName.lowercased() != "you" else { return false }

        let punctuation = CharacterSet.punctuationCharacters.union(.whitespaces)
        var exactNeedles: [String] = [trimmedName]
        var firstName: String?

        if trimmedName.contains(",") {
            let commaParts = trimmedName.split(separator: ",", maxSplits: 1).map {
                String($0).trimmingCharacters(in: punctuation)
            }
            if commaParts.count == 2, !commaParts[1].isEmpty {
                let givenTokens = commaParts[1].split(separator: " ").map { String($0).trimmingCharacters(in: punctuation) }.filter { !$0.isEmpty }
                if let given = givenTokens.first {
                    firstName = given
                }
                let natural = "\(commaParts[1]) \(commaParts[0])".trimmingCharacters(in: .whitespaces)
                if !natural.isEmpty { exactNeedles.append(natural) }
            }
        } else {
            let parts = trimmedName.split(separator: " ").map { String($0).trimmingCharacters(in: punctuation) }.filter { !$0.isEmpty }
            firstName = parts.first
        }

        if let first = firstName, first.count >= 3 {
            exactNeedles.append(first)
        }
        for needle in exactNeedles {
            let escaped = NSRegularExpression.escapedPattern(for: needle)
            let pattern = "(?i)(?:@|\\b)\(escaped)\\b"
            if text.range(of: pattern, options: .regularExpression) != nil {
                return true
            }
        }
        if let first = firstName, first.count == 2 {
            let escaped = NSRegularExpression.escapedPattern(for: first)
            let atPattern = "(?i)@\(escaped)\\b"
            if text.range(of: atPattern, options: .regularExpression) != nil {
                return true
            }
        }
        return false
    }

    private static func rawMessagesContainStructuredMention(
        rawMessages: [[String: Any]],
        matchingMessageIds: Set<String>,
        myUserId: String
    ) -> Bool {
        guard !myUserId.isEmpty, !matchingMessageIds.isEmpty else { return false }
        for raw in rawMessages {
            guard let id = raw["id"] as? String,
                  matchingMessageIds.contains("teams-msg-\(id)"),
                  let mentions = raw["mentions"] as? [[String: Any]] else { continue }
            for mention in mentions {
                let mentioned = mention["mentioned"] as? [String: Any]
                let user = mentioned?["user"] as? [String: Any]
                if let uid = user?["id"] as? String, uid == myUserId {
                    return true
                }
            }
        }
        return false
    }

    private static func newestChannelRootPostId(in rawMessages: [[String: Any]]) -> String? {
        let rootCandidates: [(id: String, date: Date)] = rawMessages.compactMap { raw in
            guard let id = raw["id"] as? String, !id.isEmpty else { return nil }
            if let deleted = raw["deletedDateTime"] as? String, !deleted.isEmpty { return nil }
            if let replyTo = raw["replyToId"] as? String, !replyTo.isEmpty { return nil }
            let rawType = (raw["messageType"] as? String)?.lowercased() ?? "message"
            guard rawType == "message" else { return nil }
            let date = parseISO8601(raw["createdDateTime"] as? String) ?? .distantPast
            return (id, date)
        }
        return rootCandidates.max(by: { $0.date < $1.date })?.id
    }

    public static func buildTeamsThread(
        meta: TeamsChatMeta,
        rawMessages: [[String: Any]],
        myUserId: String,
        myDisplayName: String = ""
    ) -> ThreadDetail? {
        let threadId = "teams-live-\(meta.chatId)"
        let messages = parseTeamsMessages(rawMessages: rawMessages, threadId: threadId, myUserId: myUserId)
        guard let latest = messages.last else { return nil }

        let youRepliedLast = latest.isFromUser
        let isUnread: Bool
        if youRepliedLast {
            isUnread = false
        } else if let lastRead = meta.lastReadDate {
            isUnread = latest.timestamp > lastRead.addingTimeInterval(2)
        } else {
            isUnread = true
        }

        // Messages from others since your last reply (or last 3 messages)
        let recentOthers: [MessageItem] = {
            if let lastMineIdx = messages.lastIndex(where: { $0.isFromUser }) {
                return Array(messages[(lastMineIdx + 1)...])
            }
            return Array(messages.suffix(3))
        }()
        let recentOtherIds = Set(recentOthers.map(\.id))
        let mentionedYou = recentOthers.contains { textMentionsUser($0.body, displayName: myDisplayName) }
            || rawMessagesContainStructuredMention(rawMessages: rawMessages, matchingMessageIds: recentOtherIds, myUserId: myUserId)
        let asksQuestion = recentOthers.contains {
            let noURL = $0.body.replacingOccurrences(of: "https?://\\S+", with: "", options: .regularExpression)
            return noURL.contains("?")
        }

        let isDirect = meta.chatType == "oneOnOne" || meta.memberCount <= 2
        let isLargeOrMeeting = meta.chatType == "meeting" || meta.memberCount >= 7

        let replyState: ReplyState
        let bucket: InboxBucket
        let priority: ThreadPriority
        var whyBadge: String? = nil
        var hiddenReason: String? = nil

        if youRepliedLast {
            replyState = .youReplied
            bucket = .inProgress
            priority = .low
            whyBadge = "You replied"
        } else if isDirect {
            if Self.isPureClosingAcknowledgment(latest.body) && messages.contains(where: { $0.isFromUser }) {
                replyState = .none
                bucket = .inProgress
                priority = .low
                whyBadge = "Acknowledged"
            } else {
                replyState = .needsYourReply
                bucket = .needsYou
                priority = isUnread ? .high : .medium
                whyBadge = "Direct"
            }
        } else if isLargeOrMeeting {
            if mentionedYou {
                replyState = .needsYourReply
                bucket = .needsYou
                priority = .high
                whyBadge = "Mentioned"
            } else {
                replyState = .automated
                bucket = .hidden
                priority = .low
                hiddenReason = meta.chatType == "meeting"
                    ? "Meeting chat (\(meta.memberCount))"
                    : "\(meta.memberCount)-person chat"
            }
        } else {
            // Small group (3-6 people): only surface to Needs reply if mentioned or asked a question
            if mentionedYou || asksQuestion {
                replyState = .needsYourReply
                bucket = .needsYou
                priority = mentionedYou ? .high : (isUnread ? .medium : .low)
                whyBadge = mentionedYou ? "Mentioned" : nil
            } else {
                replyState = .none
                bucket = .inProgress
                priority = .low
                whyBadge = "Group update"
            }
        }

        let recipientType: String
        let recipientTarget: String
        if !meta.hasOtherMembers && meta.otherMemberEmails.isEmpty && meta.topic == nil {
            recipientType = "self"
            recipientTarget = "Yourself"
        } else if meta.chatType == "oneOnOne", let firstEmail = meta.otherMemberEmails.first {
            recipientType = "people"
            recipientTarget = firstEmail
        } else if let topic = meta.topic {
            recipientType = "chat"
            recipientTarget = topic
        } else if !meta.otherMemberEmails.isEmpty {
            recipientType = "people"
            recipientTarget = meta.otherMemberEmails.joined(separator: ",")
        } else {
            recipientType = "chat"
            recipientTarget = meta.displayTitle
        }

        let cleanPreview = OrcaBridge.cleanPreviewText(latest.body, maxLength: 150)
        let senderLabel = (meta.chatType == "oneOnOne") ? meta.displayTitle : latest.authorName
        let channelLabel: String? = (meta.chatType == "oneOnOne") ? nil : meta.displayTitle
        let titleText = (meta.chatType == "oneOnOne")
            ? String(cleanPreview.prefix(92))
            : meta.displayTitle
        let previewText = (meta.chatType == "oneOnOne")
            ? (youRepliedLast ? "You: \(cleanPreview)" : cleanPreview)
            : (youRepliedLast ? "You: \(cleanPreview)" : "\(latest.authorName): \(cleanPreview)")

        let whereLabel = meta.chatType == "oneOnOne"
            ? "Direct chat on Microsoft Teams"
            : "\(meta.displayTitle) on Microsoft Teams"

        return ThreadDetail(
            summary: InboxRowSummary(
                id: threadId,
                source: .teams,
                scope: .work,
                bucket: bucket,
                replyState: replyState,
                priority: priority,
                isUnread: bucket == .hidden ? false : isUnread,
                senderName: senderLabel,
                channelOrWorkspace: channelLabel,
                title: titleText,
                preview: String(previewText.prefix(150)),
                whyBadge: whyBadge,
                hiddenReason: hiddenReason,
                updatedAt: latest.timestamp,
                externalId: meta.chatId,
                recipientType: recipientType,
                recipientTarget: recipientTarget,
                webUrl: meta.webUrl
            ),
            whereLabel: whereLabel,
            messages: messages,
            draftRecipientLabel: "Reply in \(meta.displayTitle)"
        )
    }

    /// Builds a clean ThreadDetail for a subscribed Microsoft Teams Channel.
    public static func buildTeamsChannelThread(
        channel: TeamsChannelDescriptor,
        rawMessages: [[String: Any]],
        myUserId: String,
        myDisplayName: String
    ) -> ThreadDetail? {
        let threadId = "teams-live-ch-\(channel.teamId)-\(channel.channelId)"
        let messages = parseTeamsMessages(rawMessages: rawMessages, threadId: threadId, myUserId: myUserId)
        guard let latest = messages.last else { return nil }

        let latestRootPostId: String = {
            // Graph's `reply_to_channel_message` REQUIRES a top-level root post ID (`replyToId == nil`),
            // never a child reply ID (which returns HTTP 400/404).
            if let newestRoot = newestChannelRootPostId(in: rawMessages) {
                return newestRoot
            }
            return latest.id.replacingOccurrences(of: "teams-msg-", with: "")
        }()
        let youRepliedLast = latest.isFromUser
        let recentOthers = Array(messages.suffix(4)).filter { !$0.isFromUser }
        let recentOtherIds = Set(recentOthers.map(\.id))
        let mentionedYou = recentOthers.contains { textMentionsUser($0.body, displayName: myDisplayName) }
            || rawMessagesContainStructuredMention(rawMessages: rawMessages, matchingMessageIds: recentOtherIds, myUserId: myUserId)
        let asksQuestion = recentOthers.contains {
            let noURL = $0.body.replacingOccurrences(of: "https?://\\S+", with: "", options: .regularExpression)
            return noURL.contains("?")
        }

        let bucket: InboxBucket
        let replyState: ReplyState
        let priority: ThreadPriority
        var whyBadge: String? = nil

        if youRepliedLast {
            bucket = .inProgress
            replyState = .youReplied
            priority = .low
            whyBadge = "You posted"
        } else if mentionedYou {
            bucket = .needsYou
            replyState = .needsYourReply
            priority = .high
            whyBadge = "Mentioned"
        } else if asksQuestion {
            bucket = .needsYou
            replyState = .needsYourReply
            priority = .medium
            whyBadge = "Channel"
        } else {
            bucket = .inProgress
            replyState = .none
            priority = .low
            whyBadge = "Channel"
        }

        let label = "#\(channel.displayName)"
        let fullChannel = "#\(channel.displayName) · \(channel.teamName)"
        let cleanPreview = OrcaBridge.cleanPreviewText(latest.body, maxLength: 145)
        let previewText = youRepliedLast ? "You: \(cleanPreview)" : "\(latest.authorName): \(cleanPreview)"

        return ThreadDetail(
            summary: InboxRowSummary(
                id: threadId,
                source: .teams,
                scope: .work,
                bucket: bucket,
                replyState: replyState,
                priority: priority,
                isUnread: mentionedYou && !youRepliedLast,
                senderName: latest.authorName,
                channelOrWorkspace: label,
                projectName: channel.teamName,
                title: fullChannel,
                preview: String(previewText.prefix(150)),
                whyBadge: whyBadge,
                updatedAt: latest.timestamp,
                externalId: "\(channel.teamId)|\(channel.channelId)",
                recipientType: "channel",
                recipientTarget: "\(channel.teamId)|\(channel.channelId)|\(latestRootPostId)",
                webUrl: channel.webUrl
            ),
            whereLabel: "\(fullChannel) · Teams Channel",
            messages: messages,
            draftRecipientLabel: "Reply in \(label)"
        )
    }

    public static func buildOutlookThread(rawMail: [String: Any], myEmail: String) -> ThreadDetail? {
        guard let id = rawMail["id"] as? String else { return nil }
        let subject = ((rawMail["subject"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "(No subject)"
        // Support both raw Graph `bodyPreview` and compact MCP gateways that expose `preview`.
        let rawPreview = (rawMail["bodyPreview"] as? String) ?? (rawMail["preview"] as? String) ?? ""
        let preview = OrcaBridge.cleanPreviewText(rawPreview, maxLength: 150)
        let isRead = (rawMail["isRead"] as? Bool) ?? true
        let webUrl = rawMail["webLink"] as? String
        let hasAttachments = (rawMail["hasAttachments"] as? Bool) ?? false
        let toSummary = extractRecipientSummary(from: rawMail, key: "toRecipients")
        let ccSummary = extractRecipientSummary(from: rawMail, key: "ccRecipients")
        let receivedAt = parseISO8601(rawMail["receivedDateTime"] as? String)
            ?? parseISO8601(rawMail["sentDateTime"] as? String)
            ?? Date()

        let (senderName, senderEmail) = Self.extractOutlookSender(from: rawMail)
        let resolvedSender = !senderName.isEmpty ? senderName : (!senderEmail.isEmpty ? senderEmail : "Unknown sender")

        let automationReason = classifyAutomatedEmail(senderName: resolvedSender, senderEmail: senderEmail, subject: subject, preview: preview)
        let isFromMe = !myEmail.isEmpty && senderEmail.lowercased() == myEmail.lowercased()

        let bucket: InboxBucket
        let replyState: ReplyState
        let priority: ThreadPriority
        if automationReason != nil {
            bucket = .hidden
            replyState = .automated
            priority = .low
        } else if isFromMe {
            bucket = .inProgress
            replyState = .youReplied
            priority = .low
        } else {
            bucket = .needsYou
            replyState = .needsYourReply
            priority = isRead ? .medium : .high
        }

        let threadId = "outlook-live-\(id)"
        return ThreadDetail(
            summary: InboxRowSummary(
                id: threadId,
                source: .outlook,
                scope: .work,
                bucket: bucket,
                replyState: replyState,
                priority: priority,
                isUnread: !isRead && automationReason == nil && !isFromMe,
                senderName: resolvedSender,
                channelOrWorkspace: nil,
                title: subject,
                preview: preview,
                whyBadge: isFromMe ? "You sent" : nil,
                hiddenReason: automationReason,
                updatedAt: receivedAt,
                externalId: id,
                recipientType: "mail",
                recipientTarget: senderEmail.isEmpty ? resolvedSender : senderEmail,
                webUrl: webUrl,
                hasAttachments: hasAttachments,
                toRecipientsSummary: toSummary,
                ccRecipientsSummary: ccSummary
            ),
            whereLabel: "Outlook · \(senderEmail.isEmpty ? resolvedSender : senderEmail)",
            messages: [
                MessageItem(
                    id: "outlook-msg-\(id)",
                    threadId: threadId,
                    authorName: isFromMe ? "You" : resolvedSender,
                    isFromUser: isFromMe,
                    body: preview.isEmpty ? subject : preview,
                    timestamp: receivedAt
                )
            ],
            draftRecipientLabel: "Reply to \(resolvedSender)"
        )
    }

    public static func extractRecipientSummary(from rawMail: [String: Any], key: String) -> String? {
        if let list = rawMail[key] as? [[String: Any]], !list.isEmpty {
            let labels = list.compactMap { item -> String? in
                let ea = (item["emailAddress"] as? [String: Any]) ?? item
                let name = (ea["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let addr = (ea["address"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !name.isEmpty { return name }
                return addr.isEmpty ? nil : addr
            }
            guard !labels.isEmpty else { return nil }
            if labels.count <= 3 { return labels.joined(separator: ", ") }
            return labels.prefix(3).joined(separator: ", ") + " +\(labels.count - 3)"
        }
        // Compact MCP mail lists return flat strings under `"to"` / `"cc"` (e.g. `"Müller, Hans" <h@x.com>, Bob <b@x.com>`).
        let flatKey = key == "toRecipients" ? "to" : (key == "ccRecipients" ? "cc" : key)
        if let rawStr = rawMail[flatKey] as? String {
            let entries = splitFlatRecipientHeader(rawStr).compactMap { token -> String? in
                let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { return nil }
                if let lt = t.firstIndex(of: "<"), let gt = t.firstIndex(of: ">"), lt < gt {
                    let name = String(t[..<lt]).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                    if !name.isEmpty { return name }
                    let addr = String(t[t.index(after: lt)..<gt]).trimmingCharacters(in: .whitespacesAndNewlines)
                    return addr.isEmpty ? nil : addr
                }
                return t.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            }
            guard !entries.isEmpty else { return nil }
            if entries.count <= 3 { return entries.joined(separator: ", ") }
            return entries.prefix(3).joined(separator: ", ") + " +\(entries.count - 3)"
        }
        return nil
    }

    private static func splitFlatRecipientHeader(_ raw: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var inQuotes = false
        var angleDepth = 0
        for ch in raw {
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
            } else if !inQuotes && ch == "<" {
                angleDepth += 1
                current.append(ch)
            } else if !inQuotes && ch == ">" && angleDepth > 0 {
                angleDepth -= 1
                current.append(ch)
            } else if ch == "," && !inQuotes && angleDepth == 0 {
                parts.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    /// Extracts sender name and email from standard Microsoft Graph dicts (`from.emailAddress`, `sender.emailAddress`)
    /// as well as flat string representations (`"Name <email@domain>"` or `"email@domain"`).
    public static func extractOutlookSender(from rawMail: [String: Any]) -> (name: String, email: String) {
        for key in ["from", "sender"] {
            if let wrapper = rawMail[key] as? [String: Any] {
                let ea = (wrapper["emailAddress"] as? [String: Any]) ?? wrapper
                let name = (ea["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let addr = (ea["address"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    ?? (ea["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    ?? ""
                if !name.isEmpty || !addr.isEmpty {
                    return (name, addr)
                }
            } else if let str = rawMail[key] as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                if let lt = trimmed.firstIndex(of: "<"), let gt = trimmed.firstIndex(of: ">"), lt < gt {
                    let name = String(trimmed[..<lt]).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                    let addr = String(trimmed[trimmed.index(after: lt)..<gt]).trimmingCharacters(in: .whitespacesAndNewlines)
                    return (name, addr)
                }
                if trimmed.contains("@") {
                    return ("", trimmed)
                }
                return (trimmed, "")
            }
        }
        return ("", "")
    }

    /// Detects short closing acknowledgments (`"thanks man"`, `"awesome!!"`, `"ok"`, `"👍"`) that don't require another reply.
    public static func isPureClosingAcknowledgment(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 32, !trimmed.contains("?") else { return false }
        let normalized = trimmed.lowercased()
            .replacingOccurrences(of: "[^a-z0-9\\s👍🙏👌✅🎉]", with: "", options: .regularExpression)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let words = normalized.split(separator: " ")
        guard words.count <= 4 else { return false }
        let ackSet: Set<String> = [
            "ok", "okay", "k", "kk", "got it", "noted", "roger", "sure", "yep", "yes", "ya",
            "thanks", "thank you", "thx", "ty", "thnaks", "thanks man", "thnaks man", "thanks a lot", "many thanks",
            "awesome", "great", "nice", "cool", "perfect", "sounds good", "looks good", "all good", "cheers",
            "danke", "super", "passt", "alles klar", "top", "👍", "🙏", "👌", "✅", "🎉"
        ]
        return ackSet.contains(normalized)
    }

    public static func classifyAutomatedEmail(senderName: String, senderEmail: String, subject: String, preview: String = "") -> String? {
        let email = senderEmail.lowercased()
        let name = senderName.lowercased()
        let subj = subject.lowercased()

        if email.contains("azuredevops@") || name.contains("azure devops")
            || subj.hasPrefix("[pr build") || subj.hasPrefix("[build ") || subj.hasPrefix("[release") || subj.hasPrefix("pr - ") {
            return "CI / DevOps"
        }
        if email.contains(".agent@") || email.contains("bot@") || email.contains("notifications@github.com")
            || email.contains("gitlab") || email.contains("jira@") || email.contains("confluence@")
            || email.contains("linear.app") || email.contains("vercel.com") || email.contains("airtable.com")
            || email.contains("figma.com") || email.contains("notion.so") {
            return "Automated tool notice"
        }
        if email.contains("noreply") || email.contains("no-reply") || email.contains("donotreply") || email.contains("mailer-daemon") {
            return "No-reply automated mail"
        }
        let rsvpPrefixes = [
            "accepted:", "declined:", "tentative:", "canceled:", "cancelled:",
            "angenommen:", "abgelehnt:", "mit vorbehalt:", "abgesagt:"
        ]
        if rsvpPrefixes.contains(where: { subj.hasPrefix($0) }) {
            return "Calendar RSVP"
        }
        let alertTokens = [
            "angebot@", "alert@", "alerts@", "newsletter@", "digest@",
            "marketing@", "updates@", "suchen.", "receipts@", "invoice@"
        ]
        if alertTokens.contains(where: { email.contains($0) }) {
            return "Newsletter / Alert"
        }
        // Small companies answer customers from these addresses, so the address alone proves nothing.
        let sharedMailboxes = ["info@", "billing@", "service@"]
        if sharedMailboxes.contains(where: { email.contains($0) }), looksLikeBulkMail(subject: subj, preview: preview.lowercased()) {
            return "Newsletter / Alert"
        }
        return nil
    }

    private static func looksLikeBulkMail(subject: String, preview: String) -> Bool {
        let replyPrefixes = ["re:", "aw:", "fw:", "fwd:", "wg:"]
        guard !replyPrefixes.contains(where: { subject.hasPrefix($0) }) else { return false }
        let bulkPhrases = [
            "newsletter", "unsubscribe", "in your browser", "in browser",
            "abmelden", "abbestellen", "im browser"
        ]
        return bulkPhrases.contains { subject.contains($0) || preview.contains($0) }
    }

    // MARK: - Streamable HTTP MCP Transport + Dynamic Tool Routing

    private func callM365(
        op: String,
        args: [String: Any],
        retriedStrategy: Bool = false,
        suppressStrategyReset: Bool = false
    ) async throws -> [String: Any] {
        try await ensureInitialized()

        // Capture per-call whether we dispatched using a persisted ToolStrategy BEFORE suspending on sendRPC
        // so concurrent callers still self-heal if the server upgraded its tool names!
        let wasCachedStrategy = usedCachedToolStrategy
        let rpcParams: [String: Any]
        switch toolStrategy {
        case .dispatcher(let toolName, let area):
            rpcParams = [
                "name": toolName,
                "arguments": [
                    "area": area,
                    "op": op,
                    "args": args
                ]
            ]
        case .direct(let map):
            let shortOp = op.replacingOccurrences(of: "graphs__", with: "")
            let resolved = map[op] ?? map["microsoft_365__\(op)"] ?? map[shortOp] ?? "microsoft_365__\(op)"
            rpcParams = [
                "name": resolved,
                "arguments": args
            ]
        case .none:
            rpcParams = [
                "name": "microsoft_365__\(op)",
                "arguments": args
            ]
        }

        let isReadOnlyOp = op.contains("__list_")
            || op.contains("__get_")
            || op.contains("__search_")
            || op.contains("__resolve_")
        let rpcResult: [String: Any]
        do {
            rpcResult = try await sendRPC(
                method: "tools/call",
                params: rpcParams,
                allowTransientRetry: isReadOnlyOp
            )
        } catch {
            let lower = error.localizedDescription.lowercased()
            let strategyMismatch = lower.contains("unknown tool")
                || lower.contains("tool not found")
                || lower.contains("method not found")
                || lower.contains("no such tool")
            if !suppressStrategyReset && wasCachedStrategy && !retriedStrategy && strategyMismatch {
                try await refreshToolsList()
                return try await callM365(op: op, args: args, retriedStrategy: true, suppressStrategyReset: suppressStrategyReset)
            }
            throw error
        }

        if (rpcResult["isError"] as? Bool) == true {
            let msg = Self.extractContentText(from: rpcResult) ?? "Microsoft 365 tool error"
            let lower = msg.lowercased()
            if !suppressStrategyReset && wasCachedStrategy && !retriedStrategy
                && (lower.contains("unknown tool") || lower.contains("tool not found") || lower.contains("no such tool")) {
                try await refreshToolsList()
                return try await callM365(op: op, args: args, retriedStrategy: true, suppressStrategyReset: suppressStrategyReset)
            }
            throw M365MCPError.serverToolError(msg)
        }

        // Prefer full Graph JSON in `content[0].text` (some MCP gateways put a slimmed summary in `structuredContent`
        // that omits `from.emailAddress`, `bodyPreview`, or `webLink`). Fall back to `structuredContent` if text isn't JSON.
        if let text = Self.extractContentText(from: rpcResult),
           let data = text.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return parsed
        }
        if let structured = rpcResult["structuredContent"] as? [String: Any] {
            return structured
        }
        return rpcResult
    }

    /// Coalesced live `tools/list` refresh on the ALREADY-initialized MCP session (never illegally re-sends
    /// `initialize` with an existing `Mcp-Session-Id` and never self-deadlocks with `ensureInitialized`).
    private func refreshToolsList() async throws {
        if isInitialized && toolStrategy != nil && !usedCachedToolStrategy {
            return
        }
        if let existing = refreshToolsTask {
            try await existing.value
            return
        }
        let gen = sessionGeneration
        UserDefaults.standard.removeObject(forKey: Self.cachedToolStrategyDefaultsKey)
        let task = Task { [self] in
            if !self.isInitialized {
                // Never pass `forceToolsList: true` here — finish `initialize` then run `tools/list` directly below!
                try await self.ensureInitialized(forceToolsList: false)
                if self.isInitialized && self.toolStrategy != nil && !self.usedCachedToolStrategy {
                    return
                }
            }
            let toolsRes = try await self.sendRPC(method: "tools/list", params: [:], allowTransientRetry: true)
            guard let tools = toolsRes["tools"] as? [[String: Any]] else {
                throw M365MCPError.rpcFailed("MCP server returned invalid tools/list payload")
            }
            try Task.checkCancellation()
            if self.isSessionActive(gen: gen) {
                let detected = Self.detectToolStrategy(from: tools)
                self.setToolStrategy(detected, fromCache: false)
                self.savePersistedToolStrategy(detected)
            }
        }
        refreshToolsTask = task
        defer {
            if refreshToolsTask == task { refreshToolsTask = nil }
        }
        try await task.value
    }

    private func ensureInitialized(forceToolsList: Bool = false) async throws {
        if isInitialized && toolStrategy != nil && !forceToolsList { return }
        if let existing = initTask {
            try await existing.value
            if !forceToolsList || !usedCachedToolStrategy { return }
            try await refreshToolsList()
            return
        }
        let gen = sessionGeneration
        let persistedStrategy = forceToolsList ? nil : loadPersistedToolStrategy()
        let task = Task { [self] in
            _ = try await self.sendRPC(
                method: "initialize",
                params: [
                    "protocolVersion": "2025-06-18",
                    "capabilities": [:],
                    "clientInfo": ["name": "Copycat", "version": "0.4.5"]
                ],
                allowTransientRetry: true
            )
            _ = try? await self.sendNotification(method: "notifications/initialized", params: [:])

            if let persistedStrategy {
                try Task.checkCancellation()
                if self.isSessionActive(gen: gen) {
                    self.setToolStrategy(persistedStrategy, fromCache: true)
                    self.markInitialized()
                }
                return
            }

            let toolsRes = try await self.sendRPC(method: "tools/list", params: [:], allowTransientRetry: true)
            guard let tools = toolsRes["tools"] as? [[String: Any]] else {
                throw M365MCPError.rpcFailed("MCP server returned invalid tools/list payload")
            }
            try Task.checkCancellation()
            if self.isSessionActive(gen: gen) {
                let detected = Self.detectToolStrategy(from: tools)
                self.setToolStrategy(detected, fromCache: false)
                self.savePersistedToolStrategy(detected)
                self.markInitialized()
            }
        }
        initTask = task
        defer {
            if initTask == task { initTask = nil }
        }
        try await task.value
    }

    private func markInitialized() {
        self.isInitialized = true
    }

    private func setToolStrategy(_ strategy: ToolStrategy, fromCache: Bool = false) {
        self.toolStrategy = strategy
        self.usedCachedToolStrategy = fromCache
    }

    private func loadPersistedToolStrategy() -> ToolStrategy? {
        guard !endpointURLString.isEmpty,
              let data = UserDefaults.standard.data(forKey: Self.cachedToolStrategyDefaultsKey),
              let rec = try? JSONDecoder().decode(CachedToolStrategyRecord.self, from: data),
              rec.endpointURL == endpointURLString,
              Date().timeIntervalSince(rec.savedAt) < 86_400 else { return nil }
        return rec.strategy
    }

    private func savePersistedToolStrategy(_ strategy: ToolStrategy) {
        guard !endpointURLString.isEmpty else { return }
        let rec: CachedToolStrategyRecord
        switch strategy {
        case .dispatcher(let toolName, let area):
            rec = CachedToolStrategyRecord(
                endpointURL: endpointURLString,
                savedAt: Date(),
                dispatcherToolName: toolName,
                dispatcherArea: area,
                directMap: nil
            )
        case .direct(let map):
            rec = CachedToolStrategyRecord(
                endpointURL: endpointURLString,
                savedAt: Date(),
                dispatcherToolName: nil,
                dispatcherArea: nil,
                directMap: map
            )
        }
        if let data = try? JSONEncoder().encode(rec) {
            UserDefaults.standard.set(data, forKey: Self.cachedToolStrategyDefaultsKey)
        }
    }

    private static func detectToolStrategy(from tools: [[String: Any]]) -> ToolStrategy {
        // 1. Detect multi-area dispatcher tool (`inputSchema.properties` has `area` + `op` + `args`)
        for tool in tools {
            guard let name = tool["name"] as? String,
                  let schema = tool["inputSchema"] as? [String: Any],
                  let props = schema["properties"] as? [String: Any] else { continue }
            if props["area"] != nil && props["op"] != nil && props["args"] != nil {
                return .dispatcher(toolName: name, area: "microsoft_365")
            }
        }
        // 2. Otherwise map direct Graph tools by suffix
        var map: [String: String] = [:]
        for tool in tools {
            guard let name = tool["name"] as? String else { continue }
            map[name] = name
            if let range = name.range(of: "graphs__") {
                map[String(name[range.lowerBound...])] = name
                map[String(name[range.upperBound...])] = name
            }
        }
        return .direct(nameByOp: map)
    }

    /// Actor-level HTTP concurrency gate capping total simultaneous HTTP/2 RPC streams to `maxInFlightRPCs`
    /// across Outlook + Teams chats + Teams channels + Calendar + Hydration combined, protecting shared company MCP servers.
    private func drainRPCWaiters(throwing error: Error) {
        let pending = rpcWaiters
        rpcWaiters.removeAll()
        for entry in pending {
            entry.cont.resume(throwing: error)
        }
    }

    private func cancelRPCWaiter(id: UUID) {
        if let idx = rpcWaiters.firstIndex(where: { $0.id == id }) {
            let entry = rpcWaiters.remove(at: idx)
            entry.cont.resume(throwing: CancellationError())
        }
    }

    private func acquireRPCSlot() async throws {
        while inFlightRPCs >= Self.maxInFlightRPCs {
            try Task.checkCancellation()
            let waiterId = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    if Task.isCancelled {
                        cont.resume(throwing: CancellationError())
                    } else if inFlightRPCs < Self.maxInFlightRPCs {
                        cont.resume()
                    } else {
                        rpcWaiters.append((id: waiterId, cont: cont))
                    }
                }
            } onCancel: {
                Task { await self.cancelRPCWaiter(id: waiterId) }
            }
            if Task.isCancelled {
                // If popped right as cancellation fired, pass our wakeup along so no waiter stalls.
                if !rpcWaiters.isEmpty && inFlightRPCs < Self.maxInFlightRPCs {
                    let next = rpcWaiters.removeFirst()
                    next.cont.resume()
                }
                throw CancellationError()
            }
        }
        inFlightRPCs += 1
    }

    private func releaseRPCSlot() {
        inFlightRPCs = max(0, inFlightRPCs - 1)
        if !rpcWaiters.isEmpty {
            let next = rpcWaiters.removeFirst()
            next.cont.resume()
        }
    }

    private func sendRPC(
        method: String,
        params: [String: Any],
        retriedAuth: Bool = false,
        retriedSession: Bool = false,
        allowTransientRetry: Bool = false,
        transientRetryCount: Int = 0
    ) async throws -> [String: Any] {
        // Control RPCs (`initialize`, `tools/list`) bypass the data slot gate so a session recovery can never deadlock.
        let usesSlot = (method == "tools/call")
        if usesSlot {
            try await acquireRPCSlot()
        }
        let data: Data
        let response: URLResponse
        let token: String
        let sentSessionId: String?
        let reqId: Int
        let gen: UInt64
        do {
            // Resolve endpoint, fresh token, and current Mcp-Session-Id AFTER acquiring the slot so a queued
            // request NEVER fires with a stale Bearer token, stale session ID, or previous endpoint URL!
            guard let mcpEndpoint = Self.validateEndpointURL(endpointURLString) else {
                throw M365MCPError.endpointNotConfigured
            }
            token = try await validAccessToken()
            gen = sessionGeneration
            reqId = rpcCounter
            rpcCounter += 1
            sentSessionId = mcpSessionId

            var req = URLRequest(url: mcpEndpoint)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("2025-06-18", forHTTPHeaderField: "Mcp-Protocol-Version")
            if let sentSessionId {
                req.setValue(sentSessionId, forHTTPHeaderField: "Mcp-Session-Id")
            }

            let payload: [String: Any] = [
                "jsonrpc": "2.0",
                "id": reqId,
                "method": method,
                "params": params
            ]
            req.httpBody = try JSONSerialization.data(withJSONObject: payload)
            (data, response) = try await session.data(for: req)
            if usesSlot { releaseRPCSlot() }
        } catch {
            if usesSlot { releaseRPCSlot() }
            throw error
        }

        // If user signed out or switched endpoints while the HTTP request was in flight, never mutate new session state.
        guard sessionGeneration == gen else {
            throw M365MCPError.notSignedIn
        }
        guard let http = response as? HTTPURLResponse else {
            throw M365MCPError.rpcFailed("Invalid HTTP response")
        }

        if let newSession = http.value(forHTTPHeaderField: "Mcp-Session-Id"), !newSession.isEmpty {
            self.mcpSessionId = newSession
        }

        if http.statusCode == 401 && !retriedAuth {
            try await refreshAccessToken(ifStillMatching: token)
            if method == "tools/list", mcpSessionId == nil {
                _ = try await sendRPC(
                    method: "initialize",
                    params: [
                        "protocolVersion": "2025-06-18",
                        "capabilities": [:],
                        "clientInfo": ["name": "Copycat", "version": "0.4.5"]
                    ],
                    retriedAuth: true,
                    allowTransientRetry: true
                )
                _ = try? await sendNotification(method: "notifications/initialized", params: [:])
            } else if method != "initialize" && method != "tools/list" {
                try await ensureInitialized()
            }
            return try await sendRPC(
                method: method,
                params: params,
                retriedAuth: true,
                retriedSession: retriedSession,
                allowTransientRetry: allowTransientRetry,
                transientRetryCount: transientRetryCount
            )
        }

        // MCP Streamable HTTP 2025-06-18: HTTP 404 with an existing Mcp-Session-Id means the server expired/restarted the session.
        // Only clear session state if it STILL matches `sentSessionId` so concurrent sibling requests don't wipe a freshly recovered session!
        if http.statusCode == 404 && !retriedSession && sentSessionId != nil && method != "initialize" {
            if self.mcpSessionId == sentSessionId {
                self.mcpSessionId = nil
                self.isInitialized = false
                self.toolStrategy = nil
                self.usedCachedToolStrategy = false
            }
            if method == "tools/list" {
                if self.mcpSessionId == nil {
                    _ = try await sendRPC(
                        method: "initialize",
                        params: [
                            "protocolVersion": "2025-06-18",
                            "capabilities": [:],
                            "clientInfo": ["name": "Copycat", "version": "0.4.5"]
                        ],
                        retriedAuth: retriedAuth,
                        retriedSession: true,
                        allowTransientRetry: true
                    )
                    _ = try? await sendNotification(method: "notifications/initialized", params: [:])
                }
            } else {
                try await ensureInitialized()
            }
            return try await sendRPC(
                method: method,
                params: params,
                retriedAuth: retriedAuth,
                retriedSession: true,
                allowTransientRetry: allowTransientRetry,
                transientRetryCount: transientRetryCount
            )
        }

        if http.statusCode == 429 {
            consecutiveRateLimits = min(consecutiveRateLimits + 1, 5)
            let headerRetry = Self.parseRetryAfterHeader(from: http) ?? 0
            let expCooldown = min(300.0, pow(2.0, Double(consecutiveRateLimits)) * 30.0)
            let candidateUntil = Date().addingTimeInterval(max(headerRetry, expCooldown))
            if let existing = rateLimitBackoffUntil {
                rateLimitBackoffUntil = max(existing, candidateUntil)
            } else {
                rateLimitBackoffUntil = candidateUntil
            }
        }

        // Bounded jittered retry on transient gateway errors (and at most 1 polite retry on 429 when server Retry-After <= 10s).
        let canRetryStatus = (http.statusCode == 502 || http.statusCode == 503 || http.statusCode == 504)
            || (http.statusCode == 429 && transientRetryCount == 0 && (Self.parseRetryAfterHeader(from: http) ?? 5.0) <= 10.0)
        if allowTransientRetry,
           transientRetryCount < 2,
           canRetryStatus {
            let baseDelay = Self.retryDelaySeconds(from: http, attempt: transientRetryCount)
            let jitter = Double.random(in: 0.15...0.65)
            try await Task.sleep(nanoseconds: UInt64((baseDelay + jitter) * 1_000_000_000))
            return try await sendRPC(
                method: method,
                params: params,
                retriedAuth: retriedAuth,
                retriedSession: retriedSession,
                allowTransientRetry: allowTransientRetry,
                transientRetryCount: transientRetryCount + 1
            )
        }

        guard (200..<300).contains(http.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw M365MCPError.rpcFailed("HTTP \(http.statusCode): \(bodyText.prefix(240))")
        }
        // Only clear backoff once the active cooldown window has actually elapsed — never let a sibling 200 erase a live 429 cooldown!
        if let until = rateLimitBackoffUntil, Date() >= until {
            consecutiveRateLimits = 0
            rateLimitBackoffUntil = nil
        }

        guard let envelope = Self.parseMCPResponseEnvelope(data: data, expectedId: reqId) else {
            throw M365MCPError.rpcFailed("Empty or malformed MCP response")
        }

        if let err = envelope["error"] as? [String: Any] {
            let msg = (err["message"] as? String) ?? "Unknown MCP RPC error"
            throw M365MCPError.rpcFailed(msg)
        }
        return (envelope["result"] as? [String: Any]) ?? [:]
    }

    private static func parseRetryAfterHeader(from http: HTTPURLResponse) -> Double? {
        guard let raw = http.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespacesAndNewlines),
              let secs = Double(raw), secs.isFinite, secs > 0 else { return nil }
        return secs
    }

    private static func retryDelaySeconds(from http: HTTPURLResponse, attempt: Int) -> Double {
        if let secs = parseRetryAfterHeader(from: http) {
            return min(max(secs, 0.5), 10.0)
        }
        return attempt == 0 ? 1.0 : 2.5
    }

    private func sendNotification(method: String, params: [String: Any]) async throws {
        guard let mcpEndpoint = Self.validateEndpointURL(endpointURLString) else { return }
        let token = try await validAccessToken()
        var req = URLRequest(url: mcpEndpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("2025-06-18", forHTTPHeaderField: "Mcp-Protocol-Version")
        if let mcpSessionId {
            req.setValue(mcpSessionId, forHTTPHeaderField: "Mcp-Session-Id")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0",
            "method": method,
            "params": params
        ])
        _ = try await session.data(for: req)
    }

    public static func parseMCPResponseEnvelope(data: Data, expectedId: Int) -> [String: Any]? {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return obj
        }
        guard let raw = String(data: data, encoding: .utf8) else { return nil }
        var lastObj: [String: Any]?
        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("data:") else { continue }
            let jsonStr = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            guard let jsonData = jsonStr.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else { continue }
            lastObj = obj
            if let id = obj["id"] as? Int, id == expectedId {
                return obj
            }
        }
        return lastObj
    }

    private static func extractContentText(from result: [String: Any]) -> String? {
        guard let content = result["content"] as? [[String: Any]] else { return nil }
        let texts = content.compactMap { $0["text"] as? String }
        return texts.isEmpty ? nil : texts.joined(separator: "\n")
    }

    // MARK: - OAuth Helpers

    private func validAccessToken() async throws -> String {
        if tokens == nil && !didLoadStoredTokens {
            await restoreStoredSession()
        }
        guard let current = tokens, current.endpointURL == endpointURLString else {
            throw M365MCPError.notSignedIn
        }
        if let exp = current.expiresAt, exp.timeIntervalSinceNow < 60 {
            try await refreshAccessToken()
            guard let refreshed = tokens else { throw M365MCPError.notSignedIn }
            return refreshed.accessToken
        }
        return current.accessToken
    }

    private func registerDynamicClient(registrationEndpoint: URL, redirectURI: String) async throws -> String {
        var req = URLRequest(url: registrationEndpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "client_name": "Copycat (macOS)",
            "redirect_uris": [redirectURI],
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"],
            "token_endpoint_auth_method": "none"
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let clientId = json["client_id"] as? String else {
            let text = String(data: data, encoding: .utf8) ?? "registration rejected"
            throw M365MCPError.oauthRegistrationFailed(String(text.prefix(200)))
        }
        return clientId
    }

    private func exchangeCode(
        tokenEndpoint: URL,
        mcpEndpoint: URL,
        code: String,
        clientId: String,
        redirectURI: String,
        codeVerifier: String
    ) async throws -> StoredOAuthTokens {
        var req = URLRequest(url: tokenEndpoint)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Self.formEncoded([
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": redirectURI,
            "client_id": clientId,
            "code_verifier": codeVerifier,
            "resource": mcpEndpoint.absoluteString
        ])

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = json["access_token"] as? String else {
            let text = String(data: data, encoding: .utf8) ?? "token error"
            throw M365MCPError.tokenExchangeFailed(String(text.prefix(200)))
        }
        let refresh = json["refresh_token"] as? String
        let expiresIn = json["expires_in"] as? Double
        return StoredOAuthTokens(
            endpointURL: mcpEndpoint.absoluteString,
            clientId: clientId,
            accessToken: access,
            refreshToken: refresh,
            expiresAt: expiresIn.map { Date().addingTimeInterval($0) },
            tokenEndpointURL: tokenEndpoint.absoluteString
        )
    }

    private func refreshAccessToken(ifStillMatching failedAccessToken: String? = nil) async throws {
        if let existing = refreshTask {
            try await existing.value
            return
        }
        // If a concurrent request already rotated the token while we waited, skip duplicate refresh.
        if let failedAccessToken, let current = tokens, current.accessToken != failedAccessToken {
            return
        }
        guard let current = tokens,
              let refresh = current.refreshToken, !refresh.isEmpty,
              let tokenURL = Self.validateEndpointURL(current.tokenEndpointURL) else {
            signOut()
            throw M365MCPError.notSignedIn
        }
        let task = Task { [self] in
            var req = URLRequest(url: tokenURL)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.httpBody = Self.formEncoded([
                "grant_type": "refresh_token",
                "refresh_token": refresh,
                "client_id": current.clientId,
                "resource": current.endpointURL
            ])
            let (data, response) = try await self.session.data(for: req)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let access = json["access_token"] as? String else {
                // Tokens are deleted only when the server rejects them (RFC 6749 §5.2). An outage must not force a new sign-in.
                if Self.isRefreshRejected(statusCode: (response as? HTTPURLResponse)?.statusCode, body: data) {
                    self.signOutIfRefreshMatches(refresh)
                    throw M365MCPError.notSignedIn
                }
                throw M365MCPError.sessionRefreshUnavailable
            }
            let nextRefresh = (json["refresh_token"] as? String) ?? refresh
            let expiresIn = json["expires_in"] as? Double
            let updated = StoredOAuthTokens(
                endpointURL: current.endpointURL,
                clientId: current.clientId,
                accessToken: access,
                refreshToken: nextRefresh,
                expiresAt: expiresIn.map { Date().addingTimeInterval($0) },
                tokenEndpointURL: current.tokenEndpointURL
            )
            self.applyRefreshedTokens(updated)
        }
        refreshTask = task
        defer {
            if refreshTask == task { refreshTask = nil }
        }
        try await task.value
    }

    private func signOutIfRefreshMatches(_ rejectedRefreshToken: String) {
        guard !Task.isCancelled, self.tokens?.refreshToken == rejectedRefreshToken else { return }
        signOut()
    }

    /// Whether a failed refresh means the session is over (RFC 6749 §5.2) rather than the server being unavailable.
    static func isRefreshRejected(statusCode: Int?, body: Data) -> Bool {
        guard statusCode == 400 || statusCode == 401 else { return false }
        let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        guard let code = (json?["error"] as? String)?.lowercased() else { return true }
        return !["temporarily_unavailable", "server_error", "slow_down"].contains(code)
    }

    private func applyRefreshedTokens(_ updated: StoredOAuthTokens) {
        guard !Task.isCancelled, self.tokens?.endpointURL == updated.endpointURL else { return }
        self.didLoadStoredTokens = true
        self.tokens = updated
        self.mcpSessionId = nil
        self.isInitialized = false
        self.toolStrategy = nil
        saveTokens(updated)
    }

    private func saveTokens(_ tokens: StoredOAuthTokens) {
        if let data = try? JSONEncoder().encode(tokens),
           let str = String(data: data, encoding: .utf8) {
            try? keychain.save(secret: str, account: Self.tokenKeychainAccount)
        }
    }

    private static func loadTokens(from keychain: KeychainStore) -> StoredOAuthTokens? {
        guard let raw = keychain.read(account: tokenKeychainAccount),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(StoredOAuthTokens.self, from: data)
    }

    private static func randomBase64URL(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        if status != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            for i in 0..<byteCount { bytes[i] = UInt8.random(in: 0...255, using: &rng) }
        }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func sha256Base64URL(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func formEncoded(_ pairs: [String: String]) -> Data {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?")
        let str = pairs
            .map { key, value in
                let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
                let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
                return "\(k)=\(v)"
            }
            .joined(separator: "&")
        return Data(str.utf8)
    }

    private static func parseISO8601(_ str: String?) -> Date? {
        guard let str, !str.isEmpty else { return nil }
        if let d = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(str) {
            return d
        }
        return try? Date.ISO8601FormatStyle().parse(str)
    }

    private static let windowsTimeZoneToIANA: [String: String] = [
        "UTC": "UTC",
        "GMT": "GMT",
        "COORDINATED UNIVERSAL TIME": "UTC",
        "W. EUROPE STANDARD TIME": "Europe/Berlin",
        "CENTRAL EUROPEAN STANDARD TIME": "Europe/Warsaw",
        "ROMANCE STANDARD TIME": "Europe/Paris",
        "CENTRAL EUROPE STANDARD TIME": "Europe/Budapest",
        "GMT STANDARD TIME": "Europe/London",
        "GREENWICH STANDARD TIME": "Atlantic/Reykjavik",
        "FLE STANDARD TIME": "Europe/Helsinki",
        "GTB STANDARD TIME": "Europe/Athens",
        "E. EUROPE STANDARD TIME": "Europe/Chisinau",
        "EASTERN STANDARD TIME": "America/New_York",
        "CENTRAL STANDARD TIME": "America/Chicago",
        "MOUNTAIN STANDARD TIME": "America/Denver",
        "PACIFIC STANDARD TIME": "America/Los_Angeles",
        "ALASKAN STANDARD TIME": "America/Anchorage",
        "HAWAIIAN STANDARD TIME": "Pacific/Honolulu",
        "INDIA STANDARD TIME": "Asia/Kolkata",
        "SINGAPORE STANDARD TIME": "Asia/Singapore",
        "TOKYO STANDARD TIME": "Asia/Tokyo",
        "CHINA STANDARD TIME": "Asia/Shanghai",
        "AUS EASTERN STANDARD TIME": "Australia/Sydney",
        "ARABIAN STANDARD TIME": "Asia/Dubai",
        "E. SOUTH AMERICA STANDARD TIME": "America/Sao_Paulo"
    ]

    public static func parseGraphEventDate(_ str: String, timeZone: String?) -> Date? {
        if let iso = parseISO8601(str) { return iso }
        // Graph calendar events often return `"2026-12-18T14:00:00.0000000"` without trailing Z
        let base = str.split(separator: ".", maxSplits: 1).first.map(String.init) ?? str
        let resolvedZone: TimeZone = {
            if let tz = timeZone?.trimmingCharacters(in: .whitespacesAndNewlines), !tz.isEmpty {
                if let direct = TimeZone(identifier: tz) { return direct }
                if let iana = windowsTimeZoneToIANA[tz.uppercased()], let mapped = TimeZone(identifier: iana) {
                    return mapped
                }
            }
            return TimeZone.current
        }()
        if resolvedZone.secondsFromGMT() == 0 && (timeZone?.uppercased().contains("UTC") == true || timeZone?.uppercased() == "GMT") {
            if let utc = parseISO8601(base + "Z") { return utc }
        }
        // Pure value-type parsing (zero DateFormatter / regex allocations)
        let parts = base.split(separator: "T")
        guard parts.count == 2 else { return nil }
        let dParts = parts[0].split(separator: "-")
        let tParts = parts[1].split(separator: ":")
        guard dParts.count == 3, tParts.count >= 2,
              let year = Int(dParts[0]), let month = Int(dParts[1]), let day = Int(dParts[2]),
              let hour = Int(tParts[0]), let minute = Int(tParts[1]) else {
            return nil
        }
        let second = tParts.count >= 3 ? (Int(tParts[2]) ?? 0) : 0
        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = resolvedZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        return comps.date
    }

    private enum HTMLStripRegex {
        static let blocks: [NSRegularExpression] = [
            "(?is)<head[^>]*>.*?</head>",
            "(?is)<style[^>]*>.*?</style>",
            "(?is)<script[^>]*>.*?</script>",
            "(?is)<title[^>]*>.*?</title>",
            "(?s)<!--.*?-->"
        ].compactMap { try? NSRegularExpression(pattern: $0) }
        static let anchor = try? NSRegularExpression(pattern: "(?is)<a[^>]+href\\s*=\\s*[\"'](https?://[^\"'\\s]+)[\"'][^>]*>(.*?)</a>")
        static let anyTag = try? NSRegularExpression(pattern: "<[^>]+>")
        static let br = try? NSRegularExpression(pattern: "(?i)<br\\s*/?>")
        static let liOpen = try? NSRegularExpression(pattern: "(?i)<li[^>]*>")
        static let doubleBreakClose = try? NSRegularExpression(pattern: "(?i)</(p|h[1-6]|blockquote|tr)>")
        static let singleBreakClose = try? NSRegularExpression(pattern: "(?i)</(div|li|section|article|table)>")
        static let numericEntity = try? NSRegularExpression(pattern: "&#([xX][0-9a-fA-F]+|[0-9]+);")
        static let multiSpace = try? NSRegularExpression(pattern: "[ \\t]{2,}")

        static func replace(_ regex: NSRegularExpression?, in text: String, with template: String) -> String {
            guard let regex else { return text }
            let range = NSRange(location: 0, length: (text as NSString).length)
            return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
        }
    }

    /// Converts raw Microsoft Graph HTML email bodies into clean, readable prose with clickable Markdown links:
    /// strips `<head>`, `<style>`, `<script>`, HTML comments, and enterprise external-sender `CAUTION:` banners,
    /// preserves `<a href="https://...">` links as `[label](url)`, decodes HTML entities, and normalizes spacing.
    public static func stripHTML(_ html: String) -> String {
        var text = html
        // Remove non-content blocks & HTML comments (case-insensitive, matching across newlines)
        for regex in HTMLStripRegex.blocks {
            text = HTMLStripRegex.replace(regex, in: text, with: "")
        }

        // Preserve meaningful HTTP(S) anchor links as Markdown `[label](url)` before stripping tags
        if let anchorRegex = HTMLStripRegex.anchor {
            let nsText = text as NSString
            let matches = anchorRegex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
            if !matches.isEmpty {
                var mutable = text
                for match in matches.reversed() {
                    let urlStr = nsText.substring(with: match.range(at: 1))
                        .replacingOccurrences(of: "&amp;", with: "&")
                    let rawInner = HTMLStripRegex.replace(HTMLStripRegex.anyTag, in: nsText.substring(with: match.range(at: 2)), with: "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if let swiftRange = Range(match.range, in: mutable) {
                        if rawInner.isEmpty {
                            mutable.replaceSubrange(swiftRange, with: "")
                        } else {
                            mutable.replaceSubrange(swiftRange, with: "[\(rawInner)](\(urlStr))")
                        }
                    }
                }
                text = mutable
            }
        }

        // Convert structural tags to clean line breaks / bullets
        text = HTMLStripRegex.replace(HTMLStripRegex.br, in: text, with: "\n")
        text = HTMLStripRegex.replace(HTMLStripRegex.liOpen, in: text, with: "\n• ")
        text = HTMLStripRegex.replace(HTMLStripRegex.doubleBreakClose, in: text, with: "\n\n")
        text = HTMLStripRegex.replace(HTMLStripRegex.singleBreakClose, in: text, with: "\n")
        text = HTMLStripRegex.replace(HTMLStripRegex.anyTag, in: text, with: "")

        // Decode decimal (`&#8217;`) and hex (`&#x2019;` / `&#X2019;`) numeric HTML entities BEFORE `&amp;`
        if let regex = HTMLStripRegex.numericEntity {
            let nsText = text as NSString
            let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
            if !matches.isEmpty {
                var mutable = text
                for match in matches.reversed() {
                    let fullRange = match.range
                    let codeStr = nsText.substring(with: match.range(at: 1))
                    let scalarValue: UInt32? = (codeStr.hasPrefix("x") || codeStr.hasPrefix("X"))
                        ? UInt32(codeStr.dropFirst(), radix: 16)
                        : UInt32(codeStr, radix: 10)
                    if let scalarValue, let scalar = UnicodeScalar(scalarValue),
                       let swiftRange = Range(fullRange, in: mutable) {
                        mutable.replaceSubrange(swiftRange, with: String(scalar))
                    }
                }
                text = mutable
            }
        }

        // Decode common named entities (`&amp;` LAST so `&amp;lt;` decodes once to `&lt;`, never `<`)
        let namedEntities: [(String, String)] = [
            ("&nbsp;", " "), ("&#160;", " "), ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&apos;", "'"), ("&#39;", "'"),
            ("&rsquo;", "’"), ("&lsquo;", "‘"), ("&rdquo;", "”"), ("&ldquo;", "“"),
            ("&mdash;", "—"), ("&ndash;", "–"), ("&hellip;", "…"),
            ("&copy;", "©"), ("&reg;", "®"), ("&trade;", "™"), ("&euro;", "€"),
            ("&auml;", "ä"), ("&ouml;", "ö"), ("&uuml;", "ü"),
            ("&Auml;", "Ä"), ("&Ouml;", "Ö"), ("&Uuml;", "Ü"), ("&szlig;", "ß"),
            ("&amp;", "&")
        ]
        for (entity, replacement) in namedEntities {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }

        // Normalize lines, drop zero-width chars, and strip repetitive enterprise external-mail CAUTION banners
        let rawLines = text
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .components(separatedBy: .newlines)

        var cleanedLines: [String] = []
        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = trimmed.lowercased()
            if lower.hasPrefix("caution: do not click links or open attachments")
                || lower.hasPrefix("caution: this email originated from outside")
                || lower == "external email"
                || lower == "[external]" {
                continue
            }
            // Collapse multiple spaces inside a line using cached static regex
            let squashed = HTMLStripRegex.replace(HTMLStripRegex.multiSpace, in: trimmed, with: " ")
            if squashed.isEmpty {
                if cleanedLines.last != "" {
                    cleanedLines.append("")
                }
            } else {
                cleanedLines.append(squashed)
            }
        }

        return cleanedLines
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Ephemeral localhost OAuth callback listener — active ONLY during sign-in (0 MB RAM when idle).
/// Ignores non-`/callback` browser requests (e.g. `/favicon.ico`) and mismatched CSRF states without aborting sign-in.
private final class LoopbackOAuthServer: @unchecked Sendable {
    private let expectedState: String
    private let listener: NWListener
    private let queue = DispatchQueue(label: "ai.singleworkspace.oauth.loopback")
    private let lock = NSLock()
    private var codeContinuation: CheckedContinuation<(code: String, state: String), Error>?
    private var receivedResult: Result<(code: String, state: String), Error>?

    init(expectedState: String) throws {
        self.expectedState = expectedState
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        self.listener = try NWListener(using: params)
    }

    func startAndGetPort() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { cont in
            let resumed = LockedFlag()
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if resumed.setOnce(), let port = self?.listener.port?.rawValue {
                        cont.resume(returning: port)
                    }
                case .failed(let error):
                    if resumed.setOnce() {
                        cont.resume(throwing: error)
                    }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] conn in
                self?.handle(connection: conn)
            }
            listener.start(queue: queue)
        }
    }

    func waitForCode(expectedState: String, timeoutSeconds: Double) async throws -> (code: String, state: String) {
        let result: (code: String, state: String) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                lock.lock()
                if let already = receivedResult {
                    lock.unlock()
                    cont.resume(with: already)
                    return
                }
                codeContinuation = cont
                lock.unlock()

                queue.asyncAfter(deadline: .now() + timeoutSeconds) { [weak self] in
                    self?.complete(.failure(M365MCPError.oauthCancelledOrTimedOut("Timed out waiting for browser callback")))
                }
            }
        } onCancel: { [weak self] in
            self?.complete(.failure(CancellationError()))
            self?.stop()
        }
        guard result.state == expectedState else {
            throw M365MCPError.oauthCancelledOrTimedOut("State mismatch on OAuth callback")
        }
        return result
    }

    func stop() {
        listener.cancel()
    }

    private func handle(connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self, let data, let requestLine = String(data: data, encoding: .utf8)?.components(separatedBy: "\r\n").first else {
                connection.cancel()
                return
            }
            let parts = requestLine.split(separator: " ")
            let method = parts.first.map(String.init) ?? ""
            let rawPath = parts.count >= 2 ? String(parts[1]) : "/"
            let comps = URLComponents(string: "http://127.0.0.1\(rawPath)")

            // Ignore non-callback requests such as browser `/favicon.ico` fetches without failing sign-in
            guard method == "GET", comps?.path == "/callback" else {
                let notFound = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(notFound.utf8), completion: .contentProcessed { _ in
                    connection.cancel()
                })
                return
            }

            let code = comps?.queryItems?.first(where: { $0.name == "code" })?.value
            let state = comps?.queryItems?.first(where: { $0.name == "state" })?.value
            let oauthErr = comps?.queryItems?.first(where: { $0.name == "error_description" || $0.name == "error" })?.value

            let html: String
            var statusLine = "HTTP/1.1 200 OK"
            if let code, let state {
                if state == self.expectedState {
                    html = """
                    <!doctype html><html><body style="font-family:-apple-system,sans-serif;display:flex;align-items:center;justify-content:center;height:100vh;background:#F8F8FA;color:#12182A;margin:0;"><div style="text-align:center;max-width:380px;"><h2 style="font-weight:500;margin-bottom:8px;">Signed in to Copycat</h2><p style="color:#4A5266;font-size:14px;">Your Microsoft Teams &amp; Outlook connection is ready. You can close this tab.</p></div></body></html>
                    """
                    self.complete(.success((code, state)))
                } else {
                    // Reject stray/CSRF request without poisoning the pending handshake
                    statusLine = "HTTP/1.1 400 Bad Request"
                    html = "<!doctype html><html><body style='font-family:-apple-system,sans-serif;padding:40px;'>Invalid OAuth state.</body></html>"
                }
            } else {
                let errMsg = oauthErr ?? "Missing authorization code"
                let safeErr = errMsg
                    .replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: ">", with: "&gt;")
                html = "<!doctype html><html><body style='font-family:-apple-system,sans-serif;padding:40px;'>Sign-in failed: \(safeErr)</body></html>"
                if state == nil || state == self.expectedState {
                    self.complete(.failure(M365MCPError.oauthCancelledOrTimedOut(errMsg)))
                } else {
                    statusLine = "HTTP/1.1 400 Bad Request"
                }
            }

            let response = "\(statusLine)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }

    private func complete(_ result: Result<(code: String, state: String), Error>) {
        lock.lock()
        let cont = codeContinuation
        codeContinuation = nil
        if receivedResult == nil {
            receivedResult = result
        }
        lock.unlock()
        cont?.resume(with: result)
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func setOnce() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if flag { return false }
        flag = true
        return true
    }
}
