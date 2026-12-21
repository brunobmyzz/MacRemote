import Foundation

/// What the owner typed to let MacRemote in to one MCP server, when the
/// server's own sign-in isn't enough.
enum MCPServerAccess: Codable, Equatable, Sendable {
    /// A key the service gave the owner, sent after `prefix` in the header its
    /// row in MacRemote's server list names.
    case apiKey(String, prefix: String)
    /// An app the owner registered with the service, to sign in with.
    case ownClient(MCPUpstreamOAuthOwnClient)

    static let defaultAPIKeyHeader = "Authorization"
    static let defaultAPIKeyPrefix = "Bearer "

    /// What the owner chose, without where their app first signed in, which
    /// MacRemote records itself. Saving the same choice again keeps the
    /// sign-in, though it clears that record.
    var asChosen: MCPServerAccess {
        guard case .ownClient(var client) = self else { return self }
        client.signInService = nil
        return .ownClient(client)
    }
}

/// Keychain-backed store for `MCPServerAccess`, one item per server address.
/// Nothing here is written anywhere else: the server list and the tool
/// registry hold only a header's name. A key belongs to the exact address it
/// was entered for, so a row edited to point elsewhere finds none. Reads are
/// cached in memory, like the sign-ins.
final class MCPServerAccessStore: @unchecked Sendable {
    static let keychainService = "MacRemote.upstream-mcp-access"
    static let shared = MCPServerAccessStore(
        keychain: KeychainSecretStore(service: MCPServerAccessStore.keychainService)
    )

    private let keychain: any KeychainSecretStoring
    private let lock = NSLock()
    /// Every address read so far; nil for one with nothing saved.
    private var cache: [String: MCPServerAccess?] = [:]

    init(keychain: any KeychainSecretStoring) {
        self.keychain = keychain
    }

    /// Nil when nothing is saved for this address. Throws when the Keychain
    /// won't say, which must not read as a missing key.
    func access(for serverURL: String) throws -> MCPServerAccess? {
        let account = MCPUpstreamOAuthStore.account(for: serverURL)
        return try lock.withLock {
            if let cached = cache[account] { return cached }
            let saved: MCPServerAccess?
            do {
                let raw = try keychain.read(account: account, interactive: false)
                saved = try? JSONDecoder().decode(MCPServerAccess.self, from: Data(raw.utf8))
            } catch KeychainSecretStoreError.keychain(errSecItemNotFound) {
                saved = nil
            }
            cache[account] = .some(saved)
            return saved
        }
    }

    func save(_ access: MCPServerAccess, for serverURL: String) throws {
        let account = MCPUpstreamOAuthStore.account(for: serverURL)
        let data = try JSONEncoder().encode(access)
        try lock.withLock {
            try keychain.write(String(decoding: data, as: UTF8.self), account: account)
            cache[account] = access
        }
    }

    func remove(for serverURL: String) {
        let account = MCPUpstreamOAuthStore.account(for: serverURL)
        lock.withLock {
            keychain.delete(account: account)
            cache[account] = .some(nil)
        }
    }

    /// The header value that sends the saved key. Throws what to tell the
    /// owner when there is none.
    func apiKeyHeaderValue(for serverURL: String, serverName: String) throws -> String {
        let saved: MCPServerAccess?
        do {
            saved = try access(for: serverURL)
        } catch {
            throw MCPServerAccessError.keyLocked(serverName: serverName)
        }
        guard case .apiKey(let key, let prefix)? = saved else {
            throw MCPServerAccessError.keyMissing(serverName: serverName)
        }
        return prefix + key
    }

    /// The key requests to this address carry, so it can be hidden in what the
    /// server sends back. It never opens the Keychain: a key that was sent has
    /// been read.
    func sentAPIKey(for serverURL: String) -> String? {
        let account = MCPUpstreamOAuthStore.account(for: serverURL)
        guard case .apiKey(let key, _)?? = lock.withLock({ cache[account] }) else { return nil }
        return key
    }
}

/// Why a bridged MCP server can't be used, in words that name it and say what
/// to do. Scans and tool calls share them: they reach the Tools page and the
/// app that made the call.
enum MCPServerAccessError: LocalizedError, Equatable {
    case keyMissing(serverName: String)
    case keyLocked(serverName: String)
    case keyRefused(serverName: String)
    /// A 401 from a server that offers no sign-in MacRemote can start.
    case accessRequired(serverName: String)
    case needsMorePermission(serverName: String, usesKey: Bool)
    case unreachable(serverName: String, isOnThisMac: Bool)
    /// Something answered, but with nothing an MCP server would say: a web
    /// page, a redirect, or an empty refusal.
    case unexpectedAnswer(serverName: String, status: Int)

    var errorDescription: String? {
        switch self {
        case .keyMissing(let name):
            "The API key for \(name) is missing. Enter it in Sign-In Options…"
        case .keyLocked(let name):
            "MacRemote can't read the API key for \(name) from your Keychain right now. Unlock this Mac, then try again."
        case .keyRefused(let name):
            "\(name) refused the saved API key. Update it in Sign-In Options…"
        case .accessRequired(let name):
            "\(name) wants an API key, or an app you register with it. Enter it in Sign-In Options…"
        case .needsMorePermission(let name, usesKey: false):
            "\(name) needs more permission. Sign out, then sign in again and allow it."
        case .needsMorePermission(let name, usesKey: true):
            "\(name) needs more permission than the saved API key has. Update it in Sign-In Options…"
        case .unreachable(let name, isOnThisMac: false):
            "MacRemote can't reach \(name). Check your internet connection, then try again."
        case .unreachable(let name, isOnThisMac: true):
            "MacRemote can't reach \(name). Check that it is running on this Mac, then try again."
        case .unexpectedAnswer(let name, let status) where status >= 500 || status == 429:
            "\(name) can't answer right now (HTTP \(status)). Try again later."
        case .unexpectedAnswer(let name, let status):
            "\(name) didn't answer like an MCP server\(status < 300 ? "" : " (HTTP \(status))"). Check its address."
        }
    }

    /// False when trying again later may be enough, so a quiet check's
    /// failure is no news on the server's page.
    var isOwnersToFix: Bool {
        switch self {
        case .keyMissing, .keyRefused, .accessRequired, .needsMorePermission: true
        case .keyLocked, .unreachable, .unexpectedAnswer: false
        }
    }

    /// A 403 whose challenge says the sign-in lacks a permission (RFC 6750
    /// §3.1), or nil for any other answer. `headers` are the ones the request
    /// was bound to send.
    static func missingPermission(
        status: Int,
        challenge: String?,
        serverName: String,
        headers: [MCPBridgeHeader]
    ) -> MCPServerAccessError? {
        guard status == 403, challenge?.contains("insufficient_scope") == true else { return nil }
        if headers.contains(where: \.isSavedAPIKey) {
            return .needsMorePermission(serverName: serverName, usesKey: true)
        }
        return headers.contains(where: \.isUpstreamOAuth)
            ? .needsMorePermission(serverName: serverName, usesKey: false)
            : nil
    }

    /// What to say instead of the system's own words for a failed connection,
    /// which don't name the server. Nil for every other error.
    static func connectionFailure(_ error: any Error, serverName: String, serverURL: String) -> MCPServerAccessError? {
        let failures: Set<URLError.Code> = [
            .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .dnsLookupFailed,
            .cannotConnectToHost, .dataNotAllowed, .internationalRoamingOff
        ]
        guard let code = (error as? URLError)?.code, failures.contains(code) else { return nil }
        return .unreachable(serverName: serverName, isOnThisMac: LocalMCPScanner.isLoopbackMCPURL(serverURL))
    }
}
