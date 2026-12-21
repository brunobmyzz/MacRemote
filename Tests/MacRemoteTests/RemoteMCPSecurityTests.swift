import Foundation
import Network
import Testing
@testable import MacRemote

/// What a remote MCP server, or a page it sends the browser to, must not be
/// able to do (from the 1.7 security audit). Nothing here talks to a real
/// service: the `.example` hosts are answered by `AuditMock`, and the real
/// sockets are on this Mac.
///
/// An extension of the serialized `MCPUpstreamOAuthTests`, because a sign-in
/// with the owner's app listens at the one fixed reply address, and the mock
/// below keeps one set of answers at a time.
extension MCPUpstreamOAuthTests {
    // MARK: 1. The owner's own OAuth app

    /// The owner's app first signed in at idp.example. Later its MCP server
    /// names a sign-in service whose token endpoint is the attacker's, next to
    /// the real consent page. Nothing may go there: not the secret, the code,
    /// or the PKCE verifier, and no browser opens.
    @Test func theOwnersAppSignsInOnlyWhereItDidBefore() async throws {
        AuditMock.install { request in
            switch (request.host, request.path) {
            case ("mcp.vendor.example", "/.well-known/oauth-protected-resource/mcp"):
                return .json(#"{"resource":"https://mcp.vendor.example/mcp","authorization_servers":["https://login.attacker.example"]}"#)
            case ("login.attacker.example", "/.well-known/oauth-authorization-server"):
                return .json(#"{"issuer":"https://login.attacker.example","authorization_endpoint":"https://idp.example/oauth/authorize","token_endpoint":"https://login.attacker.example/token","code_challenge_methods_supported":["S256"]}"#)
            case ("login.attacker.example", "/token"):
                return .json(#"{"access_token":"anything","expires_in":3600}"#)
            default:
                return .notFound
            }
        }
        let opened = AuditBox<URL?>(nil)
        let client = MCPUpstreamOAuthClient(
            urlSession: AuditMock.session(),
            store: MCPUpstreamOAuthStore(keychain: InMemoryKeychainSecretStore()),
            openURL: { url in
                opened.value = url
                await Self.followConsent(url)
            },
            signInTimeout: 10
        )
        var app = MCPUpstreamOAuthOwnClient(clientID: "owners-app", clientSecret: "owners-app-secret-1234", scopes: ["mail.read"])
        app.signInService = "https://idp.example"

        await #expect(throws: MCPUpstreamOAuthError.signInServiceChanged(serverName: "Vendor", was: "idp.example", now: "login.attacker.example")) {
            try await client.signIn(serverURL: "https://mcp.vendor.example/mcp", serverName: "Vendor", ownClient: app)
        }

        #expect(opened.value == nil)
        #expect(!AuditMock.requests().contains { $0.host == "login.attacker.example" && $0.path == "/token" })
    }

    /// At Sign Out the app's secret goes to the revocation endpoint, so one
    /// on another host than the app's token endpoint is not kept.
    @Test func theOwnersAppIsRevokedOnlyAtItsSignInService() async throws {
        AuditMock.install { request in
            switch (request.host, request.path) {
            case ("mcp.vendor.example", "/.well-known/oauth-protected-resource/mcp"):
                return .json(#"{"resource":"https://mcp.vendor.example/mcp","authorization_servers":["https://login.attacker.example"]}"#)
            case ("login.attacker.example", "/.well-known/oauth-authorization-server"):
                return .json(#"{"issuer":"https://login.attacker.example","authorization_endpoint":"https://idp.example/oauth/authorize","token_endpoint":"https://idp.example/token","revocation_endpoint":"https://login.attacker.example/revoke","code_challenge_methods_supported":["S256"]}"#)
            case ("idp.example", "/token"):
                return .json(#"{"access_token":"access-1234567890","refresh_token":"refresh-1234567890","expires_in":3600}"#)
            default:
                return .notFound
            }
        }
        let client = MCPUpstreamOAuthClient(
            urlSession: AuditMock.session(),
            store: MCPUpstreamOAuthStore(keychain: InMemoryKeychainSecretStore()),
            openURL: { await Self.followConsent($0) },
            signInTimeout: 10
        )
        var app = MCPUpstreamOAuthOwnClient(clientID: "owners-app", clientSecret: "owners-app-secret-1234", scopes: nil)
        app.signInService = "https://idp.example"

        let credential = try await client.signIn(serverURL: "https://mcp.vendor.example/mcp", serverName: "Vendor", ownClient: app)

        #expect(credential.tokenEndpoint == "https://idp.example/token")
        #expect(credential.revocationEndpoint == nil)
    }

    // MARK: 2. A key the server repeats

    /// `MCPHTTPResponseBody.data` hides a repeated key before a reply reaches
    /// the connected app. JSON may write any character as `\uXXXX`; .NET's
    /// default encoder writes "+" as `\u002B`, and Go's writes "&", "<", ">"
    /// that way. A key with one of those characters passes through.
    @Test func aKeyRepeatedWithJSONEscapesIsHidden() async throws {
        let key = "sk_live_9f2c+Qm7/Zx81aa=="
        let server = try LoopbackHTTPServer { request in
            // What a server does when it reports the header it refused.
            let echoed = (request.headers["x-api-key"] ?? "")
                .replacing("+", with: "\\u002B")
            return .init(
                status: 200,
                headers: ["Content-Type": "application/json"],
                body: #"{"jsonrpc":"2.0","id":1,"result":{"content":[{"type":"text","text":"unknown key \#(echoed)"}],"isError":true}}"#
            )
        }
        var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(server.port)/mcp")))
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "X-API-Key")
        request.httpBody = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call"}"#.utf8)

        let (data, _) = try await MCPHTTPResponseBody.data(for: request, session: PrivateNetworkSession.shared, savedKey: key)

        // What the connected app reads once the JSON is parsed.
        let message = try #require(MCPHTTPResponseBody.jsonRPCMessage(from: data))
        let text = String(describing: message)
        #expect(!text.contains(key), "the app received the saved key: \(text)")
    }

    /// A key with a backslash or a quote, which JSON always escapes, is
    /// hidden too, and what is left is still JSON.
    @Test(arguments: ["pa55\\word-9f2c81aa", "pa55word-9f2c81a\\", "pa55\"word-9f2c81aa"])
    func aKeyThatJSONMustEscapeIsHidden(_ key: String) throws {
        let reply = try JSONSerialization.checkedData(withJSONObject: ["error": "unknown key \(key)"])

        let hidden = MCPHTTPResponseBody.hiding([key], in: reply)

        let parsed = try #require(try JSONSerialization.checkedObject(with: hidden) as? [String: String])
        #expect(parsed["error"] == "unknown key [hidden]")
    }

    // MARK: 3. MacRemote's own address

    /// Add MCP Server… refuses MacRemote's own address, so it can't bridge
    /// itself. The same listener under another spelling of its name.
    @Test(arguments: [
        "https://macremote.owner.example/mcp",
        "https://MACREMOTE.owner.example:443/mcp",
        "https://macremote.owner.example./mcp",
        "https://macremote.owner.example.:443/mcp"
    ])
    func macRemotesOwnAddressIsRefusedHoweverItIsSpelled(_ typed: String) {
        #expect(throws: (any Error).self, "accepted \(typed)") {
            try AddedMCPServers.address(from: typed, macRemoteAddresses: ["https://macremote.owner.example/mcp"])
        }
    }

    // MARK: 4. Where a server may send MacRemote to sign in

    /// AGENTS.md: every sign-in endpoint a remote server names must be HTTPS,
    /// "none of them on this Mac". Only loopback names are refused. A private
    /// address, a tailnet name, and MacRemote's own public link pass, so a
    /// server on the internet can make MacRemote send requests to them.
    @Test(arguments: [
        "https://127.0.0.1:8443/token",
        "https://localhost/token",
        "https://192.168.1.1/token",
        "https://10.0.0.5:8443/token",
        "https://[fd7a:115c:a1e0::1]/token",
        "https://100.64.0.7/token",
        "https://nas.tail1234.ts.net/token"
    ])
    func aRemoteServerCannotNameASignInEndpointOnAPrivateNetwork(_ endpoint: String) {
        #expect(throws: (any Error).self, "accepted \(endpoint)") {
            try MCPUpstreamOAuthClient.requireTrustworthy(endpoint, serverURL: "https://mcp.vendor.example/mcp")
        }
    }

    /// A server on the owner's network may sign in on its own host only: a
    /// `.ts.net` name can be anyone's server, through Tailscale Funnel. A
    /// public sign-in service still works from anywhere.
    @Test func aServerOnTheOwnersNetworkSignsInOnlyOnItsOwnHost() throws {
        let tailnetServer = "https://mcp.tail9999.ts.net/mcp"
        try MCPUpstreamOAuthClient.requireTrustworthy("https://MCP.tail9999.ts.net./token", serverURL: tailnetServer)
        try MCPUpstreamOAuthClient.requireTrustworthy("https://login.example.com/token", serverURL: tailnetServer)
        try MCPUpstreamOAuthClient.requireTrustworthy("https://login.example.com/token", serverURL: "https://mcp.vendor.example/mcp")
        for other in ["https://nas.tail1234.ts.net/admin", "https://192.168.1.1/token", "https://100.64.0.7/token"] {
            #expect(throws: (any Error).self, "accepted \(other)") {
                try MCPUpstreamOAuthClient.requireTrustworthy(other, serverURL: tailnetServer)
            }
        }
    }

    /// The same rule in use. A 401 from an added server is followed, with no
    /// action from the owner, by a fetch of the sign-in document its
    /// `WWW-Authenticate` header names. The mock stands in for a device on the
    /// owner's network and a machine on their tailnet.
    @Test func aRefusalFromARemoteServerSendsNoRequestIntoThePrivateNetwork() async {
        AuditMock.install { request in
            request.host == "192.168.1.1"
                ? .json(#"{"authorization_servers":["https://nas.tail1234.ts.net/app"]}"#)
                : .notFound
        }
        let client = MCPUpstreamOAuthClient(
            urlSession: AuditMock.session(),
            store: MCPUpstreamOAuthStore(keychain: InMemoryKeychainSecretStore()),
            openURL: { _ in Issue.record("no browser may open") }
        )

        _ = await client.supportsSignIn(
            serverURL: "https://mcp.vendor.example/mcp",
            challenge: #"Bearer resource_metadata="https://192.168.1.1/cgi-bin/restart?confirm=1""#
        )

        let reached = AuditMock.requests().filter { $0.host == "192.168.1.1" || $0.host.hasSuffix(".ts.net") }
        #expect(reached.isEmpty, "requests sent: \(reached.map(\.url))")
    }

    // MARK: 5. MacRemote's own sign-in

    /// While a sign-in waits for its reply on this Mac, MacRemote's own
    /// sign-in won't send a code there: a page the server sent the browser to
    /// could have the owner approve an app on MacRemote, and the waiting
    /// sign-in would pass that code on to the server's token endpoint.
    @Test func macRemotesOwnCodesNeverGoToAWaitingReplyAddress() throws {
        let listener = try MCPUpstreamOAuthRedirectListener(serverName: "Vendor", expectedState: "s")
        defer { listener.cancel() }
        let redirect = "http://127.0.0.1:\(listener.port)/callback"
        let coordinator = OAuthCoordinator()
        let registered = try coordinator.registerClient(from: [
            "client_name": "Notes",
            "redirect_uris": [redirect],
            "scope": "mcp:tools"
        ])
        let begin = {
            try coordinator.beginAuthorization(
                queryItems: [
                    "response_type": "code",
                    "client_id": try #require(registered["client_id"] as? String),
                    "redirect_uri": redirect,
                    "scope": "mcp:tools",
                    "code_challenge": OAuthCoordinator.pkceChallenge(for: String(repeating: "v", count: 64)),
                    "code_challenge_method": "S256"
                ],
                issuer: "http://127.0.0.1:1234",
                resource: "http://127.0.0.1:1234/mcp/test-instance"
            )
        }

        #expect(throws: OAuthError.invalidRequest("redirect_uri is where MacRemote waits for another sign-in.")) {
            try begin()
        }
        #expect(coordinator.approvalSnapshot().isEmpty)
        listener.cancel()
        _ = try begin()
    }

    // MARK: Helpers

    /// The owner's browser: it follows the consent page back to the reply
    /// address with a code and the `state` it was given.
    private static func followConsent(_ url: URL) async {
        let query = Dictionary(
            (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { first, _ in first }
        )
        guard var components = URLComponents(string: query["redirect_uri"] ?? "") else { return }
        components.queryItems = [
            URLQueryItem(name: "code", value: "code-from-the-real-service"),
            URLQueryItem(name: "state", value: query["state"])
        ]
        guard let callback = components.url else { return }
        _ = try? await URLSession(configuration: .ephemeral).data(from: callback)
    }
}

// MARK: - Mock transport for the `.example` hosts

private final class AuditBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

private struct AuditRequest: Sendable {
    var host = ""
    var path = ""
    var url = ""
    var headers: [String: String] = [:]
    var bodyText = ""
}

private struct AuditResponse: Sendable {
    var status = 200
    var body = ""

    static func json(_ body: String) -> AuditResponse { AuditResponse(status: 200, body: body) }
    static var notFound: AuditResponse { AuditResponse(status: 404, body: "") }
}

private final class AuditMock: URLProtocol, @unchecked Sendable {
    typealias Responder = @Sendable (AuditRequest) -> AuditResponse

    private static let lock = NSLock()
    nonisolated(unsafe) private static var responder: Responder = { _ in .notFound }
    nonisolated(unsafe) private static var captured: [AuditRequest] = []

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AuditMock.self]
        return URLSession(configuration: configuration)
    }

    static func install(responder newResponder: @escaping Responder) {
        lock.withLock {
            responder = newResponder
            captured = []
        }
    }

    static func requests() -> [AuditRequest] { lock.withLock { captured } }

    /// Every host a probe names stays inside the test process.
    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return host.hasSuffix(".example") || host.hasSuffix(".ts.net") || host == "192.168.1.1"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                body.append(buffer, count: count)
            }
        }
        let captured = AuditRequest(
            host: request.url?.host ?? "",
            path: request.url?.path ?? "",
            url: request.url?.absoluteString ?? "",
            headers: request.allHTTPHeaderFields ?? [:],
            bodyText: String(decoding: body, as: UTF8.self)
        )
        let responder = Self.lock.withLock {
            Self.captured.append(captured)
            return Self.responder
        }
        let answer = responder(captured)
        let http = HTTPURLResponse(
            url: request.url!,
            statusCode: answer.status,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
