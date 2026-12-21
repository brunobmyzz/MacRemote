import CryptoKit
import Foundation
import Network
import os

// MARK: - Errors

/// Failures of MacRemote's own sign-in to an upstream MCP server. Every
/// description is a complete sentence that says what to do next, because these
/// strings reach the Tools page and the stderr of a bridged tool call.
enum MCPUpstreamOAuthError: LocalizedError, Equatable {
    case signInRequired(serverName: String)
    case notSupported(serverName: String)
    case insecureEndpoint(String)
    case invalidMetadata(String)
    case registrationFailed(String)
    /// The service takes only apps registered with it beforehand.
    case needsOwnClient
    case authorizationDenied(String)
    case stateMismatch
    case tokenExchangeFailed(String)
    case serverUnavailable(String)
    /// The Keychain won't open the saved sign-in. Nothing was asked of the
    /// server: a token it renewed could not be saved.
    case keychainLocked
    case timedOut(serverName: String)
    case cancelled
    case listenerFailed(String)
    /// The server now names another sign-in service than the one the
    /// owner's app signed in at. Nothing was sent to it.
    case signInServiceChanged(serverName: String, was: String, now: String)

    var errorDescription: String? {
        switch self {
        case .signInRequired(let name):
            "Sign in to \(name) in MacRemote › Tools to use its tools."
        case .notSupported(let name):
            "\(name) doesn't offer a sign-in MacRemote can use."
        case .insecureEndpoint(let endpoint):
            if LocalMCPScanner.isLoopbackMCPURL(endpoint) {
                "Sign-in refused: the server sent MacRemote to \(endpoint), an address on this Mac."
            } else if LocalMCPScanner.isPrivateNetworkURL(endpoint) {
                "Sign-in refused: the server sent MacRemote to \(endpoint), an address on your own network."
            } else {
                "Sign-in refused: \(endpoint) isn't an HTTPS address."
            }
        case .signInServiceChanged(let name, let was, let now):
            "\(name) now sends your app to sign in at \(now), not at \(was) as before, so MacRemote sent it nothing. If you moved your app there, save it again in Sign-In Options…, then sign in."
        case .invalidMetadata(let detail):
            "MacRemote can't use this server's sign-in. Technical detail: \(detail)"
        case .registrationFailed(let detail):
            "This service doesn't accept MacRemote as an app. Enter an API key, or an app you register with it, in Sign-In Options… Technical detail: \(detail)"
        case .needsOwnClient:
            "This service accepts only apps registered with it. Enter an API key, or an app you register with it, in Sign-In Options…"
        case .authorizationDenied(let detail):
            "The sign-in was not approved: \(detail)"
        case .stateMismatch:
            "The sign-in reply didn't match MacRemote's request, so it was ignored."
        case .tokenExchangeFailed(let detail):
            "The server didn't finish the sign-in: \(detail)"
        case .serverUnavailable(let detail):
            "The server couldn't answer the sign-in right now: \(detail) Try again later."
        case .keychainLocked:
            "MacRemote can't use this server's sign-in in your Keychain right now. Unlock this Mac, then try again. If that doesn't help, sign in again in MacRemote › Tools."
        case .timedOut(let name):
            "The sign-in timed out. Try again and approve the request in \(name)."
        case .cancelled:
            "The sign-in was cancelled."
        case .listenerFailed(let detail):
            "MacRemote couldn't open its sign-in reply address: \(detail)"
        }
    }
}

// MARK: - Credential and store

/// How a client proves itself at the token endpoint (RFC 7591 names).
enum MCPUpstreamOAuthClientAuthMethod: String, Codable, Hashable, Sendable {
    case none
    case post = "client_secret_post"
    case basic = "client_secret_basic"

    /// The method for a client with a secret: what the server lists first,
    /// of the two MacRemote speaks. RFC 8414 §2: no list means Basic.
    static func withSecret(supported: [String]) -> Self {
        supported.compactMap(Self.init(rawValue:)).first { $0 != .none } ?? .basic
    }
}

/// An app the owner registered with a service that doesn't let apps register
/// themselves.
struct MCPUpstreamOAuthOwnClient: Codable, Equatable, Sendable {
    /// Such services compare the reply address exactly, so it can't use a
    /// port the system chose.
    static let redirectPort: UInt16 = 43117
    static let redirectURI = "http://localhost:\(redirectPort)/callback"

    var clientID: String
    var clientSecret: String?
    /// The permissions to ask for. Nil asks for what the server lists.
    var scopes: [String]?
    /// Where this app first signed in: the origin of that token endpoint.
    /// Set after the first sign-in and cleared whenever the owner saves
    /// Sign-In Options. The MCP server names the sign-in service each time,
    /// so without it a server could send the app's secret and codes to a
    /// host of its choosing.
    var signInService: String? = nil

    /// The origin `signInService` compares: scheme, host, and a port that
    /// isn't the default, in one spelling.
    static func signInService(of endpoint: String) -> String? {
        guard let components = URLComponents(string: endpoint),
              let scheme = components.scheme?.lowercased(),
              var host = components.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        if host.hasSuffix(".") { host.removeLast() }
        let defaultPort = scheme == "https" ? 443 : 80
        let port = components.port.flatMap { $0 == defaultPort ? nil : $0 }
        return "\(scheme)://\(host)\(port.map { ":\($0)" } ?? "")"
    }
}

/// What MacRemote keeps after signing in to one upstream server: the client it
/// registered and the tokens that client was issued. Stored as one Keychain
/// item per server URL; never persisted in the tool registry.
struct MCPUpstreamOAuthCredential: Codable, Hashable, Sendable {
    var issuer: String
    var tokenEndpoint: String
    var revocationEndpoint: String?
    var clientID: String
    /// Set when the server issued a secret with the client ID, or the owner
    /// entered one for an app they registered themselves.
    var clientSecret: String?
    var clientAuthMethod: MCPUpstreamOAuthClientAuthMethod?
    var resource: String?
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date?
    var signedInAt: Date

    func isExpired(at now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now
    }
}

/// Keychain-backed credential store for upstream sign-ins, keyed by the
/// normalized MCP server URL. Reads are cached in memory so a bridged tool
/// call never touches the Keychain twice for the same server.
final class MCPUpstreamOAuthStore: @unchecked Sendable {
    static let keychainService = "MacRemote.upstream-mcp-oauth"
    static let shared = MCPUpstreamOAuthStore(
        keychain: KeychainSecretStore(service: MCPUpstreamOAuthStore.keychainService)
    )

    private let keychain: any KeychainSecretStoring
    private let lock = NSLock()
    private var cache: [String: MCPUpstreamOAuthCredential] = [:]
    private var knownAbsent: Set<String> = []
    private var refreshes: [Refresh: Task<MCPUpstreamOAuthCredential?, any Error>] = [:]
    /// Entered once for each of `refreshes`, so a quit can wait for them.
    private let refreshesInProgress = DispatchGroup()

    /// The sign-in is part of it: a new one made while the old one is being
    /// renewed must not share what happens to the old one.
    private struct Refresh: Hashable {
        let account: String
        let signIn: MCPUpstreamOAuthCredential
    }

    init(keychain: any KeychainSecretStoring) {
        self.keychain = keychain
    }

    /// Scheme and host are case-insensitive, and a trailing slash or fragment
    /// never changes which server a token belongs to, so "https://host/" is
    /// "https://host". A query does: services use it to choose the project or
    /// the access a sign-in covers.
    static func account(for serverURL: String) -> String {
        account(for: serverURL, rootPath: "")
    }

    /// The name versions up to 1.6 gave this address: they kept a "/" that
    /// was the whole path. Nil when it has the same name now. They also left
    /// out the query, but that name belongs to the address without one, whose
    /// sign-in another server must not use or end.
    private static func formerAccount(for serverURL: String) -> String? {
        let former = account(for: serverURL, rootPath: "/")
        return former == account(for: serverURL) ? nil : former
    }

    private static func account(for serverURL: String, rootPath: String) -> String {
        let trimmed = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed) else {
            return trimmed
        }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        components.fragment = nil
        var path = components.path
        while path.hasSuffix("/") {
            path.removeLast()
        }
        components.path = path.isEmpty ? rootPath : path
        return components.string ?? trimmed
    }

    /// Reads the saved item, under its former name when it has no other.
    private func savedItem(for serverURL: String) throws -> String {
        do {
            return try keychain.read(account: Self.account(for: serverURL), interactive: false)
        } catch KeychainSecretStoreError.keychain(errSecItemNotFound) {
            guard let former = Self.formerAccount(for: serverURL) else {
                throw KeychainSecretStoreError.keychain(errSecItemNotFound)
            }
            return try keychain.read(account: former, interactive: false)
        }
    }

    private func write(_ credential: MCPUpstreamOAuthCredential, for serverURL: String) throws {
        let data = try JSONEncoder().encode(credential)
        try keychain.write(String(decoding: data, as: UTF8.self), account: Self.account(for: serverURL))
        if let former = Self.formerAccount(for: serverURL) {
            keychain.delete(account: former)
        }
    }

    private func delete(for serverURL: String) {
        keychain.delete(account: Self.account(for: serverURL))
        if let former = Self.formerAccount(for: serverURL) {
            keychain.delete(account: former)
        }
    }

    func credential(for serverURL: String) -> MCPUpstreamOAuthCredential? {
        let account = Self.account(for: serverURL)
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[account] {
            return cached
        }
        if knownAbsent.contains(account) {
            return nil
        }
        let raw: String
        do {
            raw = try savedItem(for: serverURL)
        } catch {
            // A locked Keychain says nothing about the sign-in; look again
            // next time.
            if case KeychainSecretStoreError.keychain(errSecItemNotFound) = error {
                knownAbsent.insert(account)
            }
            return nil
        }
        guard let credential = try? JSONDecoder().decode(MCPUpstreamOAuthCredential.self, from: Data(raw.utf8)) else {
            knownAbsent.insert(account)
            return nil
        }
        cache[account] = credential
        return credential
    }

    /// Also true while the Keychain won't open the saved sign-in: the owner
    /// has signed in, and must not be told to do it again.
    func isSignedIn(_ serverURL: String) -> Bool {
        credential(for: serverURL) != nil
            || !lock.withLock { knownAbsent.contains(Self.account(for: serverURL)) }
    }

    /// False while the Keychain is locked. A token renewed then could not be
    /// saved, and the server may already have ended the old one.
    func canSaveRenewal(for serverURL: String) -> Bool {
        [Self.account(for: serverURL), Self.formerAccount(for: serverURL)]
            .compactMap(\.self)
            .allSatisfy(keychain.canUpdate)
    }

    func save(_ credential: MCPUpstreamOAuthCredential, for serverURL: String) throws {
        let account = Self.account(for: serverURL)
        // One step, so a refused old sign-in is never removed in between.
        try lock.withLock {
            try write(credential, for: serverURL)
            cache[account] = credential
            knownAbsent.remove(account)
        }
    }

    func remove(for serverURL: String) {
        let account = Self.account(for: serverURL)
        // One step, so a renewal that ends meanwhile doesn't save its token
        // after the old one was deleted.
        lock.withLock {
            delete(for: serverURL)
            cache[account] = nil
            knownAbsent.insert(account)
        }
    }

    /// Removes a sign-in the server refused, unless the owner has signed in
    /// again since. Returns whether it was still the stored one.
    func remove(_ refused: MCPUpstreamOAuthCredential, for serverURL: String) -> Bool {
        let account = Self.account(for: serverURL)
        return lock.withLock {
            guard cache[account] == refused else { return false }
            delete(for: serverURL)
            cache[account] = nil
            knownAbsent.insert(account)
            return true
        }
    }

    /// Saves a refreshed credential only if `previous` is still the stored
    /// one. A refresh that finishes after the owner signed out, or signed in
    /// again, must not put its token back.
    func replace(
        _ previous: MCPUpstreamOAuthCredential,
        with credential: MCPUpstreamOAuthCredential,
        for serverURL: String
    ) throws -> Bool {
        let account = Self.account(for: serverURL)
        return try lock.withLock {
            guard cache[account] == previous else { return false }
            // Kept even when the Keychain refuses it: the server may already
            // have ended the sign-in it replaces.
            cache[account] = credential
            try write(credential, for: serverURL)
            return true
        }
    }

    /// Runs `refresh` for `signIn`, or joins the one already running for it.
    ///
    /// Many servers replace the refresh token each time it is used. Two tool
    /// calls that both find an expired token would otherwise both present the
    /// same one, and the server would refuse the second and may end the
    /// sign-in. Every client shares one store, so the refresh in progress is
    /// kept here. It is not tied to the caller that started it: a caller that
    /// gives up must not stop a refresh whose new token still has to be saved.
    func refreshOnce(
        _ signIn: MCPUpstreamOAuthCredential,
        for serverURL: String,
        _ refresh: @escaping @Sendable () async throws -> MCPUpstreamOAuthCredential?
    ) async throws -> MCPUpstreamOAuthCredential? {
        let key = Refresh(account: Self.account(for: serverURL), signIn: signIn)
        let running = lock.withLock {
            if let running = refreshes[key] {
                return running
            }
            refreshesInProgress.enter()
            let started = Task {
                defer {
                    self.lock.withLock { self.refreshes[key] = nil }
                    self.refreshesInProgress.leave()
                }
                return try await refresh()
            }
            refreshes[key] = started
            return started
        }
        return try await running.value
    }

    /// Blocks until every refresh in progress has saved its result, for at
    /// most `seconds`. For a quit: the server may already have replaced the
    /// refresh token, and the new one would be lost with the app.
    func waitForRefreshes(atMost seconds: TimeInterval) {
        _ = refreshesInProgress.wait(timeout: .now() + seconds)
    }
}

/// In-memory Keychain stand-in for tests.
final class InMemoryKeychainSecretStore: KeychainSecretStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var secrets: [String: String] = [:]

    init() {}

    func read(account: String, interactive: Bool) throws -> String {
        lock.lock()
        defer { lock.unlock() }
        guard let secret = secrets[account] else {
            throw KeychainSecretStoreError.keychain(errSecItemNotFound)
        }
        return secret
    }

    func write(_ secret: String, account: String) throws {
        lock.lock()
        secrets[account] = secret
        lock.unlock()
    }

    func canUpdate(account: String) -> Bool { true }

    func delete(account: String) {
        lock.lock()
        secrets[account] = nil
        lock.unlock()
    }
}

// MARK: - Server metadata

/// The subset of RFC 9728 (protected resource) and RFC 8414 (authorization
/// server) metadata MacRemote needs to sign in.
struct MCPUpstreamOAuthServerMetadata: Equatable, Sendable {
    var resource: String
    var issuer: String
    var authorizationEndpoint: String
    var tokenEndpoint: String
    var registrationEndpoint: String?
    var revocationEndpoint: String?
    var scopesSupported: [String]
    var grantTypesSupported: [String]
    var codeChallengeMethodsSupported: [String]
    var tokenEndpointAuthMethodsSupported: [String] = []
    /// RFC 9207: the reply names the server that sent it.
    var sendsIssuerWithReply = false
    var acceptsClientIDMetadataDocument = false

    var supportsRefreshTokens: Bool {
        grantTypesSupported.contains("refresh_token")
    }
}

// MARK: - Client

/// MacRemote as an OAuth client of an upstream MCP server: discovery, dynamic
/// client registration, the authorization-code flow with PKCE through the
/// user's browser and a one-shot reply address on this Mac, refresh, and
/// revocation. Codex and Claude Code sign in to servers like Paste the same way.
struct MCPUpstreamOAuthClient: Sendable {
    typealias URLOpener = @Sendable (URL) async -> Void

    static let clientName = MacRemoteProductInfo.name
    static let defaultSignInTimeout: TimeInterval = 300
    /// One sign-in request, start to finish. The request's own timeout only
    /// limits the gap between bytes.
    static let requestDeadlineSeconds: TimeInterval = 30
    /// Metadata, registration, and token replies are small JSON documents.
    static let maximumResponseBytes = 1024 * 1024

    private let urlSession: URLSession
    private let store: MCPUpstreamOAuthStore
    private let openURL: URLOpener
    private let signInTimeout: TimeInterval
    /// Where MacRemote's public description of itself lives (a client ID
    /// metadata document), for services that identify apps that way.
    private let clientDocumentURL: String?

    init(
        urlSession: URLSession = PrivateNetworkSession.shared,
        store: MCPUpstreamOAuthStore = .shared,
        openURL: @escaping URLOpener,
        signInTimeout: TimeInterval = MCPUpstreamOAuthClient.defaultSignInTimeout,
        clientDocumentURL: String? = nil
    ) {
        self.urlSession = urlSession
        self.store = store
        self.openURL = openURL
        self.signInTimeout = signInTimeout
        self.clientDocumentURL = clientDocumentURL
    }

    // MARK: Discovery

    /// Finds the server's OAuth metadata, or nil when it publishes none.
    /// `resourceMetadataURL` comes from a `WWW-Authenticate` challenge when the
    /// server sent one (RFC 9728 §5.1); otherwise the well-known paths are tried
    /// with and without the MCP endpoint's path component.
    func discover(
        serverURL: String,
        resourceMetadataURL: String? = nil
    ) async throws -> MCPUpstreamOAuthServerMetadata? {
        guard let server = URL(string: serverURL), let origin = Self.origin(of: server) else {
            return nil
        }

        var resourceCandidates = [String]()
        if let resourceMetadataURL {
            resourceCandidates.append(resourceMetadataURL)
        }
        let path = server.path.hasPrefix("/") ? server.path : "/" + server.path
        if path != "/", !path.isEmpty {
            resourceCandidates.append("\(origin)/.well-known/oauth-protected-resource\(path)")
        }
        resourceCandidates.append("\(origin)/.well-known/oauth-protected-resource")

        var authorizationServers = [origin]
        // False while the list above is only this app's guess: an older server
        // publishes its sign-in metadata at its own address without saying
        // which authorization server it uses.
        var serverNamedItsIssuers = false
        var resource = serverURL
        var scopes = [String]()
        for candidate in resourceCandidates {
            guard let object = try await fetchJSON(candidate, serverURL: serverURL) else { continue }
            if let declared = object["resource"] as? String, !declared.isEmpty {
                // RFC 9728 §3.3: a document that describes some other
                // resource must not be used. Otherwise a server could have
                // MacRemote ask for a token meant for a different service.
                guard Self.resource(declared, covers: serverURL) else { continue }
                resource = declared
            }
            if let servers = object["authorization_servers"] as? [String], !servers.isEmpty {
                // Each one costs up to four fetches; a real server names one.
                authorizationServers = Array(servers.prefix(4))
                serverNamedItsIssuers = true
            }
            scopes = object["scopes_supported"] as? [String] ?? []
            break
        }

        for issuer in authorizationServers {
            guard let metadata = try await authorizationServerMetadata(
                issuer: issuer,
                mustNameThisIssuer: serverNamedItsIssuers,
                serverURL: serverURL
            ) else { continue }
            return MCPUpstreamOAuthServerMetadata(
                resource: resource,
                issuer: metadata.issuer,
                authorizationEndpoint: metadata.authorizationEndpoint,
                tokenEndpoint: metadata.tokenEndpoint,
                registrationEndpoint: metadata.registrationEndpoint,
                revocationEndpoint: metadata.revocationEndpoint,
                scopesSupported: Self.scopes(named: scopes, offered: metadata.scopesSupported),
                grantTypesSupported: metadata.grantTypesSupported,
                codeChallengeMethodsSupported: metadata.codeChallengeMethodsSupported,
                tokenEndpointAuthMethodsSupported: metadata.tokenEndpointAuthMethodsSupported,
                sendsIssuerWithReply: metadata.sendsIssuerWithReply,
                acceptsClientIDMetadataDocument: metadata.acceptsClientIDMetadataDocument
            )
        }
        return nil
    }

    /// The scopes to ask for: what the server names for this resource, else
    /// what its sign-in service offers. `offline_access` is added when it is
    /// offered, because some services issue a refresh token only then, and
    /// without one the owner would sign in again every hour.
    private static func scopes(named: [String], offered: [String]) -> [String] {
        let scopes = named.isEmpty ? offered : named
        return offered.contains("offline_access") && !scopes.contains("offline_access")
            ? scopes + ["offline_access"]
            : scopes
    }

    /// The metadata address in the `WWW-Authenticate` header a server sends
    /// with a 401 (RFC 9728 §5.1). It is asked for first because some servers
    /// describe a different sign-in for each address query.
    private func challengedMetadataURL(serverURL: String) async -> String? {
        guard let url = URL(string: serverURL),
              (try? Self.requireTrustworthy(serverURL, serverURL: serverURL)) != nil else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        for (name, value) in MCPUpstreamProtocol.modernHTTPHeaders(method: "server/discover", params: [:]) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.httpBody = try? JSONSerialization.checkedData(
            withJSONObject: MCPUpstreamProtocol.modernRequest(id: "challenge", method: "server/discover", params: [:])
        )
        guard let (_, response) = try? await send(request),
              let http = response as? HTTPURLResponse, http.statusCode == 401 else {
            return nil
        }
        return Self.metadataURL(in: http.value(forHTTPHeaderField: "WWW-Authenticate"))
    }

    private static func metadataURL(in challenge: String?) -> String? {
        challenge?.firstMatch(of: /resource_metadata\s*=\s*"([^"]+)"/.ignoresCase()).map { String($0.1) }
    }

    /// True when a 401 from this server can be fixed by signing in.
    /// `challenge` is the `WWW-Authenticate` header that came with it.
    func supportsSignIn(serverURL: String, challenge: String? = nil) async -> Bool {
        (try? await discover(serverURL: serverURL, resourceMetadataURL: Self.metadataURL(in: challenge))) != nil
    }

    /// Fetches the metadata of one authorization server. Nothing it returns
    /// needs checking again: the document names the issuer that was asked
    /// for, and every endpoint that will receive a code, a token, or the
    /// registration passed `requireTrustworthy`.
    private func authorizationServerMetadata(
        issuer: String,
        mustNameThisIssuer: Bool,
        serverURL: String
    ) async throws -> MCPUpstreamOAuthServerMetadata? {
        guard let issuerURL = URL(string: issuer), let origin = Self.origin(of: issuerURL) else {
            return nil
        }
        let path = issuerURL.path
        var candidates = [String]()
        if !path.isEmpty, path != "/" {
            candidates.append("\(origin)/.well-known/oauth-authorization-server\(path)")
            candidates.append("\(origin)\(path)/.well-known/openid-configuration")
        }
        candidates.append("\(origin)/.well-known/oauth-authorization-server")
        candidates.append("\(origin)/.well-known/openid-configuration")

        var otherIssuer: String?
        for candidate in candidates {
            guard let object = try await fetchJSON(candidate, serverURL: serverURL) else { continue }
            // RFC 8414 §3.3: the document must name the issuer it was fetched
            // for. One that names another describes a different authorization
            // server, for example another tenant on the same host. The rule
            // applies when the server named its issuer. When the issuer is
            // only this app's guess, the document found at the server's own
            // address is the server's answer, whatever issuer it names.
            let declared = object["issuer"] as? String ?? ""
            let namesThisIssuer = MCPUpstreamOAuthStore.account(for: declared)
                == MCPUpstreamOAuthStore.account(for: issuer)
            guard namesThisIssuer || (!mustNameThisIssuer && !declared.isEmpty) else {
                otherIssuer = declared
                continue
            }
            guard let authorizationEndpoint = object["authorization_endpoint"] as? String,
                  let tokenEndpoint = object["token_endpoint"] as? String else {
                throw MCPUpstreamOAuthError.invalidMetadata("authorization_endpoint and token_endpoint are required.")
            }
            let registrationEndpoint = object["registration_endpoint"] as? String
            for endpoint in [authorizationEndpoint, tokenEndpoint, registrationEndpoint].compactMap({ $0 }) {
                try Self.requireTrustworthy(endpoint, serverURL: serverURL)
            }
            return MCPUpstreamOAuthServerMetadata(
                resource: "",
                issuer: declared,
                authorizationEndpoint: authorizationEndpoint,
                tokenEndpoint: tokenEndpoint,
                registrationEndpoint: registrationEndpoint,
                revocationEndpoint: object["revocation_endpoint"] as? String,
                scopesSupported: object["scopes_supported"] as? [String] ?? [],
                grantTypesSupported: object["grant_types_supported"] as? [String] ?? ["authorization_code"],
                codeChallengeMethodsSupported: object["code_challenge_methods_supported"] as? [String] ?? [],
                tokenEndpointAuthMethodsSupported: object["token_endpoint_auth_methods_supported"] as? [String] ?? [],
                sendsIssuerWithReply: object["authorization_response_iss_parameter_supported"] as? Bool ?? false,
                acceptsClientIDMetadataDocument: object["client_id_metadata_document_supported"] as? Bool ?? false
            )
        }
        if let otherIssuer {
            throw MCPUpstreamOAuthError.invalidMetadata(
                "it describes \(otherIssuer.isEmpty ? "no issuer" : otherIssuer), not \(issuer)."
            )
        }
        return nil
    }

    // MARK: Sign-in

    /// Runs the whole sign-in and stores the result. The browser opens the
    /// server's approval page; the server sends the user back to a one-shot
    /// address on 127.0.0.1 that MacRemote opened just for this attempt.
    ///
    /// `ownClient` is an app the owner registered with the service; without
    /// one, MacRemote registers itself.
    func signIn(
        serverURL: String,
        serverName: String,
        ownClient: MCPUpstreamOAuthOwnClient? = nil
    ) async throws -> MCPUpstreamOAuthCredential {
        let hint = await challengedMetadataURL(serverURL: serverURL)
        guard var metadata = try await discover(serverURL: serverURL, resourceMetadataURL: hint) else {
            throw MCPUpstreamOAuthError.notSupported(serverName: serverName)
        }
        guard metadata.codeChallengeMethodsSupported.contains("S256") else {
            throw MCPUpstreamOAuthError.invalidMetadata("the server does not support PKCE S256.")
        }
        if let ownClient {
            // The owner's app belongs to one sign-in service. Its code,
            // verifier, and secret go to that service's token endpoint, and
            // its secret to the revocation endpoint at Sign Out, so both must
            // stay where the app first signed in.
            let service = MCPUpstreamOAuthOwnClient.signInService(of: metadata.tokenEndpoint)
            if let pinned = ownClient.signInService, service != pinned {
                throw MCPUpstreamOAuthError.signInServiceChanged(
                    serverName: serverName,
                    was: URLComponents(string: pinned)?.host ?? pinned,
                    now: URLComponents(string: metadata.tokenEndpoint)?.host ?? metadata.tokenEndpoint
                )
            }
            if let revocation = metadata.revocationEndpoint,
               MCPUpstreamOAuthOwnClient.signInService(of: revocation) != service {
                metadata.revocationEndpoint = nil
            }
        }

        let state = Self.randomToken(byteCount: 16)
        let listener = try MCPUpstreamOAuthRedirectListener(
            serverName: serverName,
            expectedState: state,
            fixedPort: ownClient == nil ? nil : MCPUpstreamOAuthOwnClient.redirectPort
        )
        defer { listener.cancel() }
        let redirectURI = ownClient == nil
            ? "http://127.0.0.1:\(listener.port)/callback"
            : MCPUpstreamOAuthOwnClient.redirectURI

        let registration = if let ownClient {
            Registration(
                clientID: ownClient.clientID,
                clientSecret: ownClient.clientSecret,
                authMethod: ownClient.clientSecret == nil
                    ? .none
                    : .withSecret(supported: metadata.tokenEndpointAuthMethodsSupported)
            )
        } else if let clientDocumentURL, metadata.acceptsClientIDMetadataDocument {
            Registration(clientID: clientDocumentURL, clientSecret: nil, authMethod: .none)
        } else {
            try await registerClient(metadata: metadata, redirectURI: redirectURI)
        }

        let verifier = Self.randomToken(byteCount: 32)
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))

        var authorize = URLComponents(string: metadata.authorizationEndpoint)
        var items = authorize?.queryItems ?? []
        items += [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: registration.clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "resource", value: metadata.resource)
        ]
        let scopes = ownClient?.scopes ?? metadata.scopesSupported
        if !scopes.isEmpty {
            items.append(URLQueryItem(name: "scope", value: scopes.joined(separator: " ")))
        }
        if authorize?.host?.lowercased() == "accounts.google.com" {
            // Google issues a refresh token only when it is asked this way.
            items += [
                URLQueryItem(name: "access_type", value: "offline"),
                URLQueryItem(name: "prompt", value: "consent")
            ]
        }
        authorize?.queryItems = items
        guard let authorizeURL = authorize?.url else {
            throw MCPUpstreamOAuthError.invalidMetadata("the authorization endpoint is not a valid URL.")
        }

        await openURL(authorizeURL)

        let reply = try await listener.awaitReply(timeout: signInTimeout)
        guard reply.state == state else {
            throw MCPUpstreamOAuthError.stateMismatch
        }
        // RFC 9207: a reply from another sign-in service must not have its
        // code redeemed here.
        let issuerMatches = reply.issuer.map {
            MCPUpstreamOAuthStore.account(for: $0) == MCPUpstreamOAuthStore.account(for: metadata.issuer)
        }
        guard issuerMatches ?? !metadata.sendsIssuerWithReply else {
            throw MCPUpstreamOAuthError.stateMismatch
        }
        if let error = reply.error {
            throw MCPUpstreamOAuthError.authorizationDenied(
                [error, reply.errorDescription].compactMap { $0 }.joined(separator: ": ")
            )
        }
        guard let code = reply.code, !code.isEmpty else {
            throw MCPUpstreamOAuthError.authorizationDenied("no authorization code was returned.")
        }

        let token = try await postForm(
            metadata.tokenEndpoint,
            fields: [
                "grant_type": "authorization_code",
                "code": code,
                "redirect_uri": redirectURI,
                "code_verifier": verifier,
                "resource": metadata.resource
            ],
            as: registration,
            serverURL: serverURL
        )
        let credential = try Self.credential(
            from: token,
            metadata: metadata,
            registration: registration,
            previous: nil
        )
        try store.save(credential, for: serverURL)
        return credential
    }

    /// Renews `current`, the sign-in the caller found expired, refused, or due,
    /// when the server issued a refresh token. Returns the sign-in to use now:
    /// the stored one when another has taken its place since, and nil when
    /// there is nothing to renew with. Throws when the server refused. Callers
    /// that overlap for one sign-in share a single exchange.
    func refresh(
        _ current: MCPUpstreamOAuthCredential,
        serverURL: String
    ) async throws -> MCPUpstreamOAuthCredential? {
        try await store.refreshOnce(current, for: serverURL) {
            try await exchangeRefreshToken(of: current, serverURL: serverURL)
        }
    }

    private func exchangeRefreshToken(
        of current: MCPUpstreamOAuthCredential,
        serverURL: String
    ) async throws -> MCPUpstreamOAuthCredential? {
        // Read here, where no other refresh of this sign-in can be running: a
        // caller may have looked just before one ended.
        let stored = store.credential(for: serverURL)
        guard stored == current else { return stored }
        guard let refreshToken = current.refreshToken, !refreshToken.isEmpty else {
            return nil
        }
        guard store.canSaveRenewal(for: serverURL) else {
            throw MCPUpstreamOAuthError.keychainLocked
        }
        let registration = Registration(current)
        var fields = [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken
        ]
        if let resource = current.resource {
            fields["resource"] = resource
        }
        let token = try await postForm(current.tokenEndpoint, fields: fields, as: registration, serverURL: serverURL)
        let metadata = MCPUpstreamOAuthServerMetadata(
            resource: current.resource ?? serverURL,
            issuer: current.issuer,
            authorizationEndpoint: "",
            tokenEndpoint: current.tokenEndpoint,
            registrationEndpoint: nil,
            revocationEndpoint: current.revocationEndpoint,
            scopesSupported: [],
            grantTypesSupported: ["refresh_token"],
            codeChallengeMethodsSupported: ["S256"]
        )
        let refreshed = try Self.credential(
            from: token,
            metadata: metadata,
            registration: registration,
            previous: current
        )
        guard try store.replace(current, with: refreshed, for: serverURL) else {
            // The owner signed out, or signed in again, while the server was
            // answering. Whatever is stored now is the sign-in to use. Signing
            // out revoked only the old tokens, so these go now.
            let stored = store.credential(for: serverURL)
            if stored == nil {
                await revoke(refreshed, serverURL: serverURL)
            }
            return stored
        }
        return refreshed
    }

    /// A usable access token for this server, refreshing an expired one when
    /// the server allows it. Nil means the owner has to sign in; an expired
    /// sign-in that can't be renewed is forgotten, so the Tools page asks for
    /// a new one. Throws when the Keychain is locked, or the token expired and
    /// the server or the network couldn't answer: the sign-in is still good, so
    /// the owner must not be told to repeat it.
    func accessToken(for serverURL: String) async throws -> String? {
        guard let credential = store.credential(for: serverURL) else {
            if store.isSignedIn(serverURL) {
                throw MCPUpstreamOAuthError.keychainLocked
            }
            return nil
        }
        guard credential.isExpired() else { return credential.accessToken }
        do {
            if let renewed = try await refresh(credential, serverURL: serverURL) {
                return renewed.accessToken
            }
        } catch MCPUpstreamOAuthError.tokenExchangeFailed, MCPUpstreamOAuthError.insecureEndpoint {
            // Fall through: this sign-in cannot be renewed.
        }
        if !store.remove(credential, for: serverURL) {
            // The owner signed in again, or out, meanwhile: that is what counts.
            return try await accessToken(for: serverURL)
        }
        return nil
    }

    /// True when MacRemote holds its own sign-in for this server.
    func isSignedIn(serverURL: String) -> Bool {
        store.isSignedIn(serverURL)
    }

    /// The server refused a request that carried `authorization`: one refresh
    /// attempt, shared by tool calls and scans. Returns when a fresh token is
    /// stored, so the caller tries once more. The sign-in is forgotten, so the
    /// Tools page asks for a new one instead of every call failing with a bare
    /// 401, only when a refresh cannot work later either: there is no refresh
    /// token, or the server refused it. A refresh that failed because the
    /// network or the server did throws and leaves the sign-in alone.
    ///
    /// The refusal says nothing about a sign-in that was renewed or made again
    /// while that request was on its way. That one is not touched.
    func refreshRejectedSignIn(
        sentAs authorization: String?,
        serverURL: String,
        serverName: String
    ) async throws {
        guard let refused = store.credential(for: serverURL) else {
            throw MCPUpstreamOAuthError.signInRequired(serverName: serverName)
        }
        guard authorization == MCPBridgeHeader.upstreamOAuthPrefix + refused.accessToken else { return }
        do {
            if try await refresh(refused, serverURL: serverURL) != nil {
                return
            }
        } catch MCPUpstreamOAuthError.tokenExchangeFailed, MCPUpstreamOAuthError.insecureEndpoint {
            // Fall through: this sign-in cannot be refreshed.
        }
        if !store.remove(refused, for: serverURL), store.isSignedIn(serverURL) {
            // The owner signed in again meanwhile: that is the one to use.
            return
        }
        throw MCPUpstreamOAuthError.signInRequired(serverName: serverName)
    }

    /// Forgets the sign-in at once, so signing out never waits for the server
    /// and works offline. The returned task then tells the server to revoke
    /// the tokens.
    @discardableResult
    func signOut(serverURL: String) -> Task<Void, Never> {
        let credential = store.credential(for: serverURL)
        store.remove(for: serverURL)
        return Task {
            if let credential {
                await revoke(credential, serverURL: serverURL)
            }
        }
    }

    /// Tells the server to end these tokens, if it offers that. The refresh
    /// token goes first: it is the one that lasts.
    private func revoke(_ credential: MCPUpstreamOAuthCredential, serverURL: String) async {
        guard let revocation = credential.revocationEndpoint else { return }
        for (kind, token) in [("refresh_token", credential.refreshToken), ("access_token", credential.accessToken)] {
            guard let token, !token.isEmpty else { continue }
            _ = try? await postForm(
                revocation,
                fields: ["token": token, "token_type_hint": kind],
                as: Registration(credential),
                serverURL: serverURL
            )
        }
    }

    // MARK: Registration and tokens

    /// MacRemote as one server knows it.
    private struct Registration: Sendable {
        var clientID: String
        var clientSecret: String?
        var authMethod: MCPUpstreamOAuthClientAuthMethod

        init(clientID: String, clientSecret: String?, authMethod: MCPUpstreamOAuthClientAuthMethod) {
            self.clientID = clientID
            self.clientSecret = clientSecret
            self.authMethod = authMethod
        }

        init(_ credential: MCPUpstreamOAuthCredential) {
            clientID = credential.clientID
            clientSecret = credential.clientSecret
            authMethod = credential.clientAuthMethod ?? .none
        }
    }

    private func registerClient(
        metadata: MCPUpstreamOAuthServerMetadata,
        redirectURI: String
    ) async throws -> Registration {
        guard let registration = metadata.registrationEndpoint, let url = URL(string: registration) else {
            throw MCPUpstreamOAuthError.needsOwnClient
        }
        // No secret when the server allows that: one issued to an app on the
        // owner's Mac proves little. Some servers insist on it.
        let supported = metadata.tokenEndpointAuthMethodsSupported
        let method: MCPUpstreamOAuthClientAuthMethod = supported.isEmpty || supported.contains("none")
            ? .none
            : .withSecret(supported: supported)
        var grantTypes = ["authorization_code"]
        if metadata.supportsRefreshTokens {
            grantTypes.append("refresh_token")
        }
        let body: [String: Any] = [
            "client_name": Self.clientName,
            "redirect_uris": [redirectURI],
            "grant_types": grantTypes,
            "response_types": ["code"],
            "token_endpoint_auth_method": method.rawValue,
            "application_type": "native"
        ]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.checkedData(withJSONObject: body)
        let (data, response) = try await send(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status),
              let object = try? JSONSerialization.checkedObject(with: data) as? [String: Any],
              let clientID = object["client_id"] as? String, !clientID.isEmpty else {
            throw MCPUpstreamOAuthError.registrationFailed(
                "HTTP \(status)\(Self.detail(from: data))"
            )
        }
        // The server has the last word on the method (RFC 7591 §3.2.1).
        let secret = (object["client_secret"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let granted = (object["token_endpoint_auth_method"] as? String)
            .flatMap(MCPUpstreamOAuthClientAuthMethod.init(rawValue:)) ?? method
        return Registration(
            clientID: clientID,
            clientSecret: granted == .none ? nil : secret,
            authMethod: secret == nil ? .none : granted
        )
    }

    /// Posts a code or a token. The endpoint is checked here as well as at
    /// discovery, because a refresh or a sign-out uses an address that was
    /// stored with the sign-in, possibly by an earlier version of the app.
    private func postForm(
        _ endpoint: String,
        fields: [String: String],
        as registration: Registration,
        serverURL: String
    ) async throws -> [String: Any] {
        try Self.requireTrustworthy(endpoint, serverURL: serverURL)
        guard let url = URL(string: endpoint) else {
            throw MCPUpstreamOAuthError.invalidMetadata("\(endpoint) is not a valid URL.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        var fields = fields
        switch registration.authMethod {
        case .none:
            fields["client_id"] = registration.clientID
        case .post:
            fields["client_id"] = registration.clientID
            fields["client_secret"] = registration.clientSecret
        case .basic:
            // RFC 6749 §2.3.1: each half is form-encoded before they are joined.
            let pair = "\(Self.formValue(registration.clientID)):\(Self.formValue(registration.clientSecret ?? ""))"
            request.setValue("Basic \(Data(pair.utf8).base64EncodedString())", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = Data(Self.formEncoded(fields).utf8)
        var (data, response) = try await send(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        func parsed() -> [String: Any] { (try? JSONSerialization.checkedObject(with: data) as? [String: Any]) ?? [:] }
        var object = parsed()
        if !(200..<300).contains(status) || (object["access_token"] as? String ?? "").isEmpty {
            // Not a new token, so what it says may reach the Tools page,
            // Activity, and the app that made the call. Some services refuse
            // with status 200, and some repeat the form they were sent.
            let secrets = ["code", "code_verifier", "refresh_token", "token"].compactMap { fields[$0] }
                + [registration.clientSecret].compactMap { $0 }
            data = MCPHTTPResponseBody.hiding(secrets + secrets.map(Self.formValue), in: data)
            object = parsed()
        }
        guard (200..<300).contains(status) else {
            let error = object["error"] as? String
            guard Self.isRefusal(status: status, error: error, hasAnswer: data.isEmpty || !MCPHTTPResponseBody.snippet(of: data).isEmpty) else {
                throw MCPUpstreamOAuthError.serverUnavailable("HTTP \(status).")
            }
            let description = object["error_description"] as? String
            throw MCPUpstreamOAuthError.tokenExchangeFailed(
                [error, description].compactMap { $0 }.joined(separator: ": ").isEmpty
                    ? "HTTP \(status)\(Self.detail(from: data))"
                    : [error, description].compactMap { $0 }.joined(separator: ": ")
            )
        }
        return object
    }

    /// RFC 6749 §5.2 refuses a token with 400 or 401 and the error's name.
    /// Some services use another status with the same name. Any other failure
    /// (a server in trouble, a firewall's page, "slow down") says nothing
    /// about the token, so it must not read as the server refusing it.
    /// `hasAnswer` is false for a web page, which a proxy answers with.
    private static func isRefusal(status: Int, error: String?, hasAnswer: Bool) -> Bool {
        guard status < 500, status != 429, !temporaryErrors.contains(error ?? "") else { return false }
        return ["invalid_grant", "invalid_client", "unauthorized_client"].contains(error ?? "")
            || (status == 400 || status == 401) && hasAnswer
    }

    /// The standard's names, then Slack's and other common ones.
    private static let temporaryErrors: Set = [
        "temporarily_unavailable", "server_error", "slow_down",
        "ratelimited", "rate_limited", "too_many_requests", "request_timeout",
        "service_unavailable", "internal_error", "fatal_error"
    ]

    private static func credential(
        from token: [String: Any],
        metadata: MCPUpstreamOAuthServerMetadata,
        registration: Registration,
        previous: MCPUpstreamOAuthCredential?
    ) throws -> MCPUpstreamOAuthCredential {
        guard let accessToken = token["access_token"] as? String, !accessToken.isEmpty else {
            // Some services, GitHub and Slack among them, refuse with status
            // 200 and an error. Any other reply says nothing about the sign-in,
            // so it must not read as a refusal.
            if let error = token["error"] as? String, !temporaryErrors.contains(error) {
                throw MCPUpstreamOAuthError.tokenExchangeFailed(
                    [error, token["error_description"] as? String].compactMap { $0 }.joined(separator: ": ")
                )
            }
            throw MCPUpstreamOAuthError.serverUnavailable("its reply had no access token.")
        }
        if let type = token["token_type"] as? String, type.caseInsensitiveCompare("Bearer") != .orderedSame {
            throw MCPUpstreamOAuthError.tokenExchangeFailed("unsupported token type \(type).")
        }
        let expiresIn = (token["expires_in"] as? NSNumber)?.doubleValue
            ?? (token["expires_in"] as? String).flatMap(Double.init)
        let now = Date()
        return MCPUpstreamOAuthCredential(
            issuer: metadata.issuer,
            tokenEndpoint: metadata.tokenEndpoint,
            revocationEndpoint: metadata.revocationEndpoint ?? previous?.revocationEndpoint,
            clientID: registration.clientID,
            clientSecret: registration.clientSecret,
            clientAuthMethod: registration.authMethod,
            resource: metadata.resource.isEmpty ? previous?.resource : metadata.resource,
            accessToken: accessToken,
            refreshToken: (token["refresh_token"] as? String) ?? previous?.refreshToken,
            expiresAt: expiresIn.map { now.addingTimeInterval(max(0, $0)) },
            signedInAt: previous?.signedInAt ?? now
        )
    }

    // MARK: Helpers

    private func fetchJSON(_ urlString: String, serverURL: String) async throws -> [String: Any]? {
        guard let url = URL(string: urlString) else { return nil }
        try Self.requireTrustworthy(urlString, serverURL: serverURL)
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await send(request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            return nil
        }
        return try? JSONSerialization.checkedObject(with: data) as? [String: Any]
    }

    /// Sends one sign-in request under a deadline and a size limit. A server
    /// that answers slowly without end would otherwise keep a sign-in, or the
    /// one shared token refresh, waiting for ever.
    private func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let session = urlSession
        do {
            return try await withDeadline(seconds: Self.requestDeadlineSeconds) {
                try await MCPHTTPResponseBody.data(
                    for: request,
                    session: session,
                    maximumBytes: Self.maximumResponseBytes
                )
            }
        } catch is DeadlineExceeded {
            throw URLError(.timedOut)
        }
    }

    /// A sign-in endpoint must be HTTPS, or plain HTTP only on this Mac, so
    /// tokens never travel in the clear to another machine. A server that is
    /// not on this Mac has no business sending MacRemote to an address here:
    /// it could reach a service meant only for this Mac. Likewise a server may
    /// not send MacRemote to another computer on the owner's own network or
    /// tailnet, where devices often trust any caller. Only its own host is
    /// allowed there: a `.ts.net` name can be anyone's server, through Funnel.
    static func requireTrustworthy(_ endpoint: String, serverURL: String) throws {
        guard let url = URL(string: endpoint), url.host != nil else {
            throw MCPUpstreamOAuthError.insecureEndpoint(endpoint)
        }
        let isOnThisMac = LocalMCPScanner.isLoopbackMCPURL(endpoint)
        let serverIsOnThisMac = LocalMCPScanner.isLoopbackMCPURL(serverURL)
        func host(_ address: String) -> String? {
            URLComponents(string: address)?.host.map { $0.lowercased().trimmingCharacters(in: ["."]) }
        }
        let staysOutOfTheNetwork = !LocalMCPScanner.isPrivateNetworkURL(endpoint)
            || serverIsOnThisMac
            || (host(endpoint) != nil && host(endpoint) == host(serverURL))
        let isTrustworthy = switch url.scheme?.lowercased() {
        case "https": (!isOnThisMac || serverIsOnThisMac) && staysOutOfTheNetwork
        case "http": isOnThisMac && serverIsOnThisMac
        default: false
        }
        guard isTrustworthy else {
            throw MCPUpstreamOAuthError.insecureEndpoint(endpoint)
        }
    }

    /// True when a declared resource is this server or a parent path on the
    /// same origin, which is how servers commonly name themselves.
    static func resource(_ declared: String, covers serverURL: String) -> Bool {
        guard let resource = URL(string: MCPUpstreamOAuthStore.account(for: declared)),
              let server = URL(string: MCPUpstreamOAuthStore.account(for: serverURL)),
              let resourceOrigin = origin(of: resource),
              resourceOrigin == origin(of: server) else {
            return false
        }
        let resourcePath = resource.path.hasSuffix("/") ? resource.path : resource.path + "/"
        let serverPath = server.path.hasSuffix("/") ? server.path : server.path + "/"
        return serverPath.hasPrefix(resourcePath)
    }

    private static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme, let host = url.host else { return nil }
        var origin = "\(scheme)://\(host)"
        if let port = url.port {
            origin += ":\(port)"
        }
        return origin
    }

    static func randomToken(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return base64URL(Data(bytes))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func formEncoded(_ fields: [String: String]) -> String {
        fields
            .sorted { $0.key < $1.key }
            .map { "\(formValue($0.key))=\(formValue($0.value))" }
            .joined(separator: "&")
    }

    private static func formValue(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private static func detail(from data: Data) -> String {
        let text = String(decoding: data.prefix(300), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "." : ": \(text)"
    }
}

// MARK: - Loopback reply listener

/// A one-shot HTTP listener on 127.0.0.1 with a system-chosen port (RFC 8252
/// §7.3). It takes the first `GET /callback` that carries this attempt's
/// `state`, hands the query back, and closes. Any other request, including a
/// callback with another `state` from some other process on this Mac, gets a
/// waiting page and leaves the sign-in running.
final class MCPUpstreamOAuthRedirectListener: @unchecked Sendable {
    struct Reply: Equatable, Sendable {
        var code: String?
        var state: String?
        var error: String?
        var errorDescription: String?
        var issuer: String?
    }

    let port: UInt16
    private let listener: NWListener
    private let queue = DispatchQueue(label: "MacRemote.upstream-oauth-redirect")
    private let lock = NSLock()
    private var reply: Reply?
    private var waiters: [CheckedContinuation<Reply, Error>] = []
    private var holdsPort = true
    private let serverName: String
    private let expectedState: String

    init(serverName: String, expectedState: String, fixedPort: UInt16? = nil) throws {
        self.serverName = serverName
        self.expectedState = expectedState
        // Network.framework rejects a required local endpoint on port 0, so
        // ask the kernel for a free port first and retry if another process
        // grabs it in between.
        var lastError: MCPUpstreamOAuthError = .listenerFailed("no free port on 127.0.0.1.")
        var started: (NWListener, UInt16)?
        for _ in 0..<8 {
            let port = try fixedPort ?? Self.freeLoopbackPort()
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
            guard let listener = try? NWListener(using: parameters) else { continue }
            let relay = self.relay
            listener.newConnectionHandler = { connection in
                relay.handler?(connection)
            }
            do {
                let readyPort = try Self.start(listener, on: queue)
                started = (listener, readyPort)
                break
            } catch let error as MCPUpstreamOAuthError {
                lastError = error
            }
        }
        guard let (listener, port) = started else {
            throw lastError
        }
        self.listener = listener
        self.port = port
        relay.handler = { [weak self] connection in
            self?.handle(connection)
        }
        Self.waitingPorts.withLock { _ = $0.insert(port) }
    }

    /// The ports a sign-in is waiting on right now. MacRemote's own sign-in
    /// never sends its codes there (`OAuthCoordinator.beginAuthorization`): a
    /// page the server sends the browser to could otherwise have the owner
    /// approve an app on MacRemote itself and land that code here, and this
    /// sign-in would post it to the server's token endpoint.
    private static let waitingPorts = OSAllocatedUnfairLock(initialState: Set<UInt16>())

    static func isWaiting(onPort port: Int) -> Bool {
        waitingPorts.withLock { set in UInt16(exactly: port).map(set.contains) ?? false }
    }

    /// NWListener refuses to start without a connection handler, and `self`
    /// is not available until every stored property exists, so the handler
    /// installed before `start` forwards to the one set at the end of `init`.
    private let relay = ConnectionRelay()

    private final class ConnectionRelay: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: ((NWConnection) -> Void)?

        var handler: ((NWConnection) -> Void)? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    /// Binds a throwaway socket to 127.0.0.1:0 and reports the port the kernel
    /// chose. The socket closes before the real listener binds.
    private static func freeLoopbackPort() throws -> UInt16 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            throw MCPUpstreamOAuthError.listenerFailed("socket() failed.")
        }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        guard bound else {
            throw MCPUpstreamOAuthError.listenerFailed("bind() to 127.0.0.1 failed.")
        }
        var assigned = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &assigned) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(descriptor, $0, &length) == 0
            }
        }
        guard named, assigned.sin_port != 0 else {
            throw MCPUpstreamOAuthError.listenerFailed("getsockname() failed.")
        }
        return UInt16(bigEndian: assigned.sin_port)
    }

    /// Starts the listener and blocks until the system assigned a port, so a
    /// caller never registers a reply address nobody is listening on.
    private static func start(_ listener: NWListener, on queue: DispatchQueue) throws -> UInt16 {
        let gate = DispatchSemaphore(value: 0)
        let outcome = OutcomeBox()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                outcome.resolve(.success(listener.port?.rawValue ?? 0))
                gate.signal()
            case .failed(let error):
                outcome.resolve(.failure(error))
                gate.signal()
            case .cancelled:
                outcome.resolve(.failure(NWError.posix(.ECANCELED)))
                gate.signal()
            default:
                break
            }
        }
        listener.start(queue: queue)
        guard gate.wait(timeout: .now() + 5) == .success else {
            listener.cancel()
            throw MCPUpstreamOAuthError.listenerFailed("the listener never became ready.")
        }
        switch outcome.value {
        case .success(let port) where port != 0:
            return port
        case .success:
            listener.cancel()
            throw MCPUpstreamOAuthError.listenerFailed("no port was assigned.")
        case .failure(let error):
            listener.cancel()
            throw MCPUpstreamOAuthError.listenerFailed(error.localizedDescription)
        case nil:
            listener.cancel()
            throw MCPUpstreamOAuthError.listenerFailed("the listener reported no state.")
        }
    }

    func cancel() {
        lock.lock()
        let pending = waiters
        waiters.removeAll()
        // Once, and before the port closes: a later listener may be waiting
        // on the same fixed port.
        let heldPort = holdsPort
        holdsPort = false
        lock.unlock()
        if heldPort {
            Self.waitingPorts.withLock { _ = $0.remove(port) }
        }
        listener.cancel()
        for waiter in pending {
            waiter.resume(throwing: MCPUpstreamOAuthError.cancelled)
        }
    }

    /// Waits for the browser's reply, for at most `timeout`, and stops
    /// waiting at once when the sign-in is cancelled. The wait itself cannot
    /// be interrupted, so it is raced rather than awaited directly; the
    /// caller's `cancel()` then releases it.
    func awaitReply(timeout: TimeInterval) async throws -> Reply {
        do {
            return try await withDeadline(seconds: timeout) {
                try await self.nextReply()
            }
        } catch is DeadlineExceeded {
            throw MCPUpstreamOAuthError.timedOut(serverName: serverName)
        } catch is CancellationError {
            throw MCPUpstreamOAuthError.cancelled
        }
    }

    private func nextReply() async throws -> Reply {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if let reply {
                lock.unlock()
                continuation.resume(returning: reply)
                return
            }
            waiters.append(continuation)
            lock.unlock()
        }
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self else {
                connection.cancel()
                return
            }
            let request = String(decoding: data ?? Data(), as: UTF8.self)
            let parsed = Self.parseReply(fromRequest: request)
            let reply = parsed?.state == self.expectedState ? parsed : nil
            let body = Self.responsePage(serverName: self.serverName, reply: reply)
            let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n\(body)"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                connection.cancel()
            })
            guard let reply else { return }
            self.lock.lock()
            let isFirst = self.reply == nil
            if isFirst { self.reply = reply }
            let pending = self.waiters
            self.waiters.removeAll()
            self.lock.unlock()
            for waiter in pending {
                waiter.resume(returning: reply)
            }
        }
    }

    /// Only `GET /callback?…` counts as a reply; anything else (a favicon
    /// request, a probe) gets the page but never resolves the sign-in.
    static func parseReply(fromRequest request: String) -> Reply? {
        guard let requestLine = request.split(separator: "\r\n", maxSplits: 1).first
            .map(String.init) ?? request.split(separator: "\n", maxSplits: 1).first.map(String.init) else {
            return nil
        }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET",
              let components = URLComponents(string: "http://127.0.0.1\(parts[1])"),
              components.path == "/callback" else {
            return nil
        }
        var reply = Reply()
        for item in components.queryItems ?? [] {
            switch item.name {
            case "code": reply.code = item.value
            case "state": reply.state = item.value
            case "error": reply.error = item.value
            case "error_description": reply.errorDescription = item.value
            case "iss": reply.issuer = item.value
            default: break
            }
        }
        guard reply.code != nil || reply.error != nil else { return nil }
        return reply
    }

    private static func responsePage(serverName: String, reply: Reply?) -> String {
        let name = escapeHTML(serverName)
        let headline: String
        let detail: String
        if let reply, reply.error == nil {
            headline = "MacRemote is signed in to \(name)."
            detail = "You can close this tab and go back to MacRemote."
        } else if let reply, let error = reply.error {
            headline = "The sign-in to \(name) didn't finish."
            detail = "The server answered: \(escapeHTML(error)). Go back to MacRemote and try again."
        } else {
            headline = "Waiting for \(name)."
            detail = "This address only exists while MacRemote is signing in. Go back to MacRemote."
        }
        return """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><title>MacRemote</title>
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>body{font-family:-apple-system,system-ui,sans-serif;margin:0;display:grid;place-items:center;min-height:100vh;background:#f5f5f7;color:#1d1d1f}
        main{max-width:32rem;padding:2rem;text-align:center}h1{font-size:1.4rem;font-weight:600;margin:0 0 .5rem}p{margin:0;color:#6e6e73}
        @media(prefers-color-scheme:dark){body{background:#1c1c1e;color:#f5f5f7}p{color:#98989d}}</style></head>
        <body><main><h1>\(headline)</h1><p>\(detail)</p></main></body></html>
        """
    }

    private static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private final class OutcomeBox: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var value: Result<UInt16, Error>?

        func resolve(_ result: Result<UInt16, Error>) {
            lock.lock()
            if value == nil { value = result }
            lock.unlock()
        }
    }
}
