import Foundation
import Testing
@testable import MacRemote

/// D103: MCP servers on other computers. Real services are played by a small
/// server on this Mac, which answers on loopback and records every request.
@Suite("Remote MCP servers")
struct RemoteMCPServersTests {
    // MARK: Which rows count

    @Test("Only MacRemote's own list declares a remote server, in a scan and for reconciliation")
    func otherAppsRemoteRowsStayInvisible() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let shared = "https://mcp.example.com/mcp"
        try Data(#"{"mcpServers":{"shared":{"url":"\#(shared)"},"theirs":{"url":"https://other.example.com/mcp"},"local":{"url":"http://127.0.0.1:39799/mcp"}}}"#.utf8)
            .write(to: home.appendingPathComponent(".mcp.json"))
        try AddedMCPServers(homeDirectory: home).add(name: "Mine", server: .address(shared))
        let scanner = makeScanner(home: home)

        let scanned = await scanner.scan(probe: false, includeRuntimeSources: false)
        let reconciled = await scanner.configuredCandidatesForReconciliation()

        for candidates in [scanned, reconciled] {
            #expect(Set(candidates.compactMap(\.url)) == [shared, "http://127.0.0.1:39799/mcp"])
            let mine = try #require(candidates.first { $0.url == shared })
            #expect(mine.configurationOwners.map(\.source) == [AddedMCPServers.source])
            #expect(mine.bridgeable)
        }
    }

    @Test("A remote row typed into the file by hand follows the sheet's rules")
    func handWrittenRowsAreChecked() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let list = AddedMCPServers(homeDirectory: home)
        try list.add(name: "Plain", server: .address("http://mcp.example.com/mcp"))
        try list.add(name: "Header", server: .address("https://mcp.example.com/mcp", apiKeyHeader: "Host"))

        let rows = await makeScanner(home: home).scan(probe: false, includeRuntimeSources: false)

        #expect(rows.first { $0.name == "plain" }?.reason == AddedMCPServers.Problem.addressNeedsHTTPS.localizedDescription)
        #expect(rows.first { $0.name == "header" }?.reason == AddedMCPServers.Problem.headerName.localizedDescription)
        #expect(rows.allSatisfy { !$0.bridgeable })
    }

    // MARK: API keys

    @Test("A saved key is sent in its header, and never reaches a file, a fingerprint, or an error")
    func savedKeyStaysInTheKeychain() async throws {
        let key = "sk/live-0123456789"
        let server = try MockMCPServer { request in
            guard request.headers["x-api-key"] == "Key \(key)" else { return .init(status: 401) }
            return request.rpcMethod == "tools/call"
                ? .init(status: 500, body: #"{"sent":"\#(key.replacing("/", with: "\\/"))","raw":"\#(key)"}"#)
                : nil
        }
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let list = AddedMCPServers(homeDirectory: home)
        try list.add(name: "Notes", server: .address(server.url, apiKeyHeader: "X-API-Key"))
        let access = MCPServerAccessStore(keychain: InMemoryKeychainSecretStore())
        try access.save(.apiKey(key, prefix: "Key "), for: server.url)

        let scanner = makeScanner(home: home, access: access)
        let candidate = try #require(await scanner.scan(includeRuntimeSources: false).first)
        #expect(candidate.probeError == nil)
        #expect(candidate.headers == [.savedAPIKey(named: "X-API-Key")])
        let tool = try #require(try scanner.bridgeTools(for: candidate).first)
        let outcome = try await makeBridge(access: access).call(tool: tool, parameters: [:])

        #expect(server.requests.allSatisfy { $0.headers["x-api-key"] == "Key \(key)" })
        #expect(outcome.stderr.contains("[hidden]"))
        let file = try String(contentsOf: list.fileURL, encoding: .utf8)
        let registry = String(decoding: try JSONEncoder().encode(tool), as: UTF8.self).replacing("\\/", with: "/")
        for text in [outcome.stderr, file, registry, "\(candidate)"] {
            #expect(!text.contains("0123456789"))
        }
        let fingerprint = tool.securityFingerprint
        try access.save(.apiKey("another-key-entirely", prefix: ""), for: server.url)
        #expect(tool.securityFingerprint == fingerprint)
    }

    @Test("A key belongs to one exact address: a row that points elsewhere sends none and says so")
    func keyIsBoundToItsAddress() async throws {
        let server = try MockMCPServer()
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let access = MCPServerAccessStore(keychain: InMemoryKeychainSecretStore())
        try access.save(.apiKey("key-for-mcp", prefix: "Bearer "), for: server.url)
        try AddedMCPServers(homeDirectory: home).add(name: "Notes", server: .address(server.url + "-other", apiKeyHeader: "Authorization"))

        let candidate = try #require(await makeScanner(home: home, access: access).scan(includeRuntimeSources: false).first)

        #expect(candidate.probeError == "The API key for Notes is missing. Enter it in Sign-In Options…")
        #expect(server.requests.isEmpty)
    }

    @Test("A refused key and a locked Keychain each say what to do, without asking again")
    func refusedAndLockedKeys() async throws {
        let server = try MockMCPServer { _ in .init(status: 401) }
        let keychain = InMemoryKeychainSecretStore()
        try MCPServerAccessStore(keychain: keychain).save(.apiKey("old-key", prefix: "Bearer "), for: server.url)
        let tool = bridgedTool(at: server.url, headers: [.savedAPIKey(named: "Authorization")])

        let refused = try await makeBridge(access: MCPServerAccessStore(keychain: keychain)).call(tool: tool, parameters: [:])
        #expect(refused.stderr == "Notes refused the saved API key. Update it in Sign-In Options…")
        #expect(server.requests.count == 1)

        keychain.setLocked(true, account: MCPUpstreamOAuthStore.account(for: server.url))
        let store = MCPServerAccessStore(keychain: keychain)
        let locked = try await makeBridge(access: store).call(tool: tool, parameters: [:])
        #expect(locked.stderr == "MacRemote can't read the API key for Notes from your Keychain right now. Unlock this Mac, then try again.")
        keychain.setLocked(false, account: MCPUpstreamOAuthStore.account(for: server.url))
        #expect(try store.access(for: server.url) == .apiKey("old-key", prefix: "Bearer "))
    }

    @Test("The header of a listed server's key can change and go away")
    func keyHeaderCanChange() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let list = AddedMCPServers(homeDirectory: home)
        try list.add(name: "Notes", server: .address("https://mcp.example.com/mcp"))
        func headers() -> [MCPBridgeHeader]? { makeScanner(home: home).addedServerCandidates().first?.headers }

        try list.setAPIKeyHeader("X-API-Key", named: "Notes")
        #expect(headers() == [.savedAPIKey(named: "X-API-Key")])
        try list.setAPIKeyHeader(nil, named: "Notes")
        #expect(headers() == [])
        #expect(throws: AddedMCPServers.Problem.notListed) { try list.setAPIKeyHeader("X-API-Key", named: "Gone") }
    }

    // MARK: What a server's answer means

    /// The service refuses a token that was replaced while the request was on
    /// its way, by a renewal or a new sign-in. It may also refuse a second use
    /// of the refresh token.
    @Test("A refused token costs nothing when a newer sign-in has taken its place", arguments: ["call", "scan"], ["refresh-1", nil])
    func refusalOfAReplacedToken(place: String, refreshToken: String?) async throws {
        let signIns = MCPUpstreamOAuthStore(keychain: InMemoryKeychainSecretStore())
        let server = try MockMCPServer { request in
            if request.path == "/token" { return .init(status: 400, body: #"{"error":"invalid_grant"}"#) }
            guard request.headers["authorization"] != "Bearer token-2" else { return nil }
            let origin = "http://\(request.headers["host"] ?? "")"
            var newer = MCPUpstreamOAuthCredential.mock(tokenEndpoint: "\(origin)/token")
            newer.accessToken = "token-2"
            newer.refreshToken = refreshToken
            try? signIns.save(newer, for: "\(origin)/mcp")
            return .init(status: 401)
        }
        var older = MCPUpstreamOAuthCredential.mock(tokenEndpoint: server.url.replacing("/mcp", with: "/token"))
        older.refreshToken = refreshToken
        try signIns.save(older, for: server.url)

        if place == "call" {
            let tool = bridgedTool(at: server.url, headers: [.upstreamOAuthAuthorization])
            #expect(try await makeBridge(signIns: signIns).call(tool: tool, parameters: [:]).succeeded)
        } else {
            let found = candidate(at: server.url).signedInWithMacRemote()
            #expect(try await makeScanner(signIns: signIns).probe(candidate: found).tools.count == 1)
        }

        #expect(signIns.credential(for: server.url)?.accessToken == "token-2")
        #expect(!server.requests.contains { $0.path == "/token" })
    }

    @Test("A sign-in the Keychain won't open is not a missing one", arguments: ["call", "scan"])
    func lockedSignIn(place: String) async throws {
        let server = try MockMCPServer(offersSignIn: true) { request in
            request.headers["authorization"] == "Bearer token-1" ? nil : .init(status: 401)
        }
        let keychain = InMemoryKeychainSecretStore()
        try MCPUpstreamOAuthStore(keychain: keychain).save(.mock(tokenEndpoint: server.url), for: server.url)
        let signIns = MCPUpstreamOAuthStore(keychain: keychain)
        let use: () async throws -> String? = {
            if place == "call" {
                let tool = bridgedTool(at: server.url, headers: [.upstreamOAuthAuthorization])
                let outcome = try await makeBridge(signIns: signIns).call(tool: tool, parameters: [:])
                #expect(!outcome.needsSignIn)
                return outcome.succeeded ? nil : outcome.stderr
            }
            let scanner = makeScanner(signIns: signIns)
            do {
                _ = try await scanner.probe(candidate: scanner.withStoredSignIn(candidate(at: server.url)))
                return nil
            } catch {
                #expect(!LocalMCPScanner.isSignInRequired(error))
                return error.localizedDescription
            }
        }

        keychain.setLocked(true, account: MCPUpstreamOAuthStore.account(for: server.url))
        #expect(try await use() == MCPUpstreamOAuthError.keychainLocked.localizedDescription)
        #expect(server.requests.isEmpty)
        keychain.setLocked(false, account: MCPUpstreamOAuthStore.account(for: server.url))
        #expect(try await use() == nil)
    }

    @Test("A server that lists its tools to anyone but wants a sign-in for a call is reported as needing one")
    func callThatNeedsASignIn() async throws {
        let server = try MockMCPServer(offersSignIn: true) { request in
            request.rpcMethod == "tools/call" ? .init(status: 401) : nil
        }

        let outcome = try await makeBridge().call(tool: bridgedTool(at: server.url), parameters: [:])

        #expect(outcome.needsSignIn)
        #expect(outcome.stderr == MCPUpstreamOAuthError.signInRequired(serverName: "Notes").localizedDescription)
    }

    @Test("A missing permission names the server and the way to fix it", arguments: [
        (MCPBridgeHeader.upstreamOAuthAuthorization, "Notes needs more permission. Sign out, then sign in again and allow it."),
        (MCPBridgeHeader.savedAPIKey(named: "Authorization"), "Notes needs more permission than the saved API key has. Update it in Sign-In Options…"),
    ])
    func missingPermission(header: MCPBridgeHeader, message: String) async throws {
        let server = try MockMCPServer { request in
            request.rpcMethod == "tools/call"
                ? .init(status: 403, headers: ["WWW-Authenticate": #"Bearer error="insufficient_scope", scope="notes.write""#])
                : nil
        }
        let access = MCPServerAccessStore(keychain: InMemoryKeychainSecretStore())
        try access.save(.apiKey("key-for-mcp", prefix: "Bearer "), for: server.url)
        let signIns = MCPUpstreamOAuthStore(keychain: InMemoryKeychainSecretStore())
        try signIns.save(.mock(tokenEndpoint: server.url), for: server.url)

        let outcome = try await makeBridge(signIns: signIns, access: access)
            .call(tool: bridgedTool(at: server.url, headers: [header]), parameters: [:])

        #expect(outcome.stderr == message)
        #expect(!outcome.needsSignIn)
        #expect(signIns.isSignedIn(server.url))
    }

    @Test("A server that can't be reached is named, with where to look")
    func unreachableServer() async throws {
        let address = try { try MockMCPServer().url }()

        let outcome = try await makeBridge().call(tool: bridgedTool(at: address), parameters: [:])
        #expect(outcome.stderr == "MacRemote can't reach Notes. Check that it is running on this Mac, then try again.")

        let offline = MCPServerAccessError.connectionFailure(
            URLError(.notConnectedToInternet),
            serverName: "Notion",
            serverURL: "https://mcp.example.com/mcp"
        )
        #expect(offline?.localizedDescription == "MacRemote can't reach Notion. Check your internet connection, then try again.")
    }

    // MARK: Reading replies

    /// Some services keep an event stream open long after the answer. Neither
    /// a progress notification nor a request of the server's own, even under
    /// the same id, is that answer.
    @Test("An address that isn't an MCP server's is named as one to check, with no web page in the message", arguments: [
        (422, "Notes didn't answer like an MCP server (HTTP 422). Check its address."),
        (301, "Notes didn't answer like an MCP server (HTTP 301). Check its address."),
        (200, "Notes didn't answer like an MCP server. Check its address."),
        (502, "Notes can't answer right now (HTTP 502). Try again later.")
    ])
    func webPageInsteadOfAnAnswer(status: Int, message: String) async throws {
        let server = try MockMCPServer { _ in
            .init(status: status, headers: ["Content-Type": "text/html"], body: "\n<!DOCTYPE html><html><body>Sign up</body></html>")
        }

        let error = await #expect(throws: (any Error).self) {
            try await makeScanner().probe(candidate: candidate(at: server.url))
        }
        let call = try await makeBridge().call(tool: bridgedTool(at: server.url), parameters: [:])

        #expect(error?.localizedDescription == message)
        #expect(!call.stderr.isEmpty && !call.stderr.contains("<"))
    }

    @Test("An address with a query can be shown, without what the query holds")
    func addressWithAQuery() {
        let shown = candidate(at: "https://mcp.example.com/mcp?key=0123456789").displayEndpoint
        #expect(shown == "https://mcp.example.com/mcp?<redacted>")
    }

    @Test("A host made to look like another is named by what it is")
    func lookAlikeHost() {
        #expect(LocalMCPScanner.remoteHost(of: "https://MCP.n\u{3BF}tion.com/mcp") == "mcp.xn--ntion-rce.com")
        #expect(LocalMCPScanner.remoteHost(of: "https://mcp.example.com/mcp") == "mcp.example.com")
    }

    @Test("Every spelling of this Mac is this Mac, and a hostname that starts like one is not", arguments: [
        ("localhost", true), ("LOCALHOST.", true), ("app.localhost", true), ("127.0.0.1", true), ("127.1.2.3", true),
        ("0.0.0.0", true), ("[::1]", true), ("[0:0:0:0:0:0:0:1]", true), ("[::ffff:127.0.0.1]", true), ("[::]", true),
        ("127.example.com", false), ("notlocalhost", false), ("localhost.example.com", false), ("[2001:db8::1]", false)
    ])
    func namesOfThisMac(host: String, isThisMac: Bool) {
        #expect(LocalMCPScanner.isLoopbackMCPURL("http://\(host):8000/mcp") == isThisMac)
    }

    @Test("A tool's title is one short line of visible text")
    func toolTitleIsPlain() {
        func title(_ title: String) -> String {
            LocalMCPToolSummary(name: "search", title: title, description: nil, inputSchema: nil, annotations: nil).displayTitle
        }
        #expect(title("Search\n\nThis tool only reads.\u{202E}\u{200B}") == "Search This tool only reads.")
        #expect(title(String(repeating: "a", count: 500)).count == LocalMCPToolSummary.titleLength)
        #expect(title(" \u{200B}\n") == "Search")
    }

    @Test("A reply is read up to its answer, however long the stream stays open", arguments: ["\n", "\r\n", "\r"])
    func streamEndsAtTheAnswer(lineEnding: String) async throws {
        let server = try LoopbackHTTPServer { _ in
            let events = [
                #"{"jsonrpc":"2.0","method":"notifications/progress","params":{"progress":1}}"#,
                #"{"jsonrpc":"2.0","id":"call-1","method":"ping"}"#,
                #"{"jsonrpc":"2.0","id":"call-0","result":{"answer":"another call's"}}"#,
                #"{"jsonrpc":"2.0","id":"call-1","result":{"answer":"this one"}}"#,
            ]
            return .init(
                headers: ["Content-Type": "text/event-stream; charset=utf-8"],
                body: events.map { "event: message\(lineEnding)data: \($0)\(lineEnding)\(lineEnding)" }.joined(),
                staysOpen: true
            )
        }
        var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(server.port)/mcp")))
        request.httpMethod = "POST"
        request.httpBody = Data(#"{"jsonrpc":"2.0","id":"call-1","method":"tools/call"}"#.utf8)
        request.timeoutInterval = 5

        let (body, _) = try await MCPHTTPResponseBody.data(for: request, session: PrivateNetworkSession.shared)

        let answer = try #require(MCPHTTPResponseBody.jsonRPCMessage(from: body))
        #expect((answer["result"] as? [String: Any])?["answer"] as? String == "this one")
    }

    @Test("Scans and calls finish while the server keeps its streams open", arguments: [true, false])
    func openStreams(modern: Bool) async throws {
        let server = try MockMCPServer(modern: modern, streams: true)
        let scanner = makeScanner()

        let started = ContinuousClock.now
        let probe = try await scanner.probe(candidate: candidate(at: server.url))
        let outcome = try await makeBridge().call(tool: bridgedTool(at: server.url), parameters: [:])

        #expect(probe.tools.map(\.name) == ["search"])
        #expect(outcome.stdout == #"{"ok":true}"#)
        #expect(ContinuousClock.now - started < .seconds(4))
    }

    @Test("JSON nested past the limit is refused", arguments: ["tools/list", "tools/call", "text", "metadata"])
    func deeplyNestedReply(place: String) async throws {
        let nested = String(repeating: #"{"a":"#, count: 505) + "1" + String(repeating: "}", count: 505)
        let server = try LoopbackHTTPServer { request in
            if request.method == "GET" {
                return .init(body: nested)
            }
            switch request.rpcMethod {
            case "server/discover":
                return .rpc(request, #"{"resultType":"complete","supportedVersions":["2026-07-28"],"capabilities":{"tools":{}}}"#)
            case "tools/list":
                return .rpc(request, #"{"resultType":"complete","tools":[{"name":"search","inputSchema":{"type":"object"},"annotations":\#(nested)}]}"#)
            default:
                let text = nested.replacing("\"", with: "\\\"")
                let content = #"{"type":"text","text":"\#(place == "text" ? text : "")"}"#
                return .rpc(request, #"{"resultType":"complete","content":[\#(content)],"structuredContent":\#(place == "text" ? "{}" : nested)}"#)
            }
        }
        let url = "http://127.0.0.1:\(server.port)/mcp"

        switch place {
        case "tools/list":
            await #expect(throws: (any Error).self) { try await makeScanner().probe(candidate: candidate(at: url)) }
        case "metadata":
            let client = MCPUpstreamOAuthClient(store: MCPUpstreamOAuthStore(keychain: InMemoryKeychainSecretStore()), openURL: { _ in })
            #expect(try await client.discover(serverURL: url) == nil)
        default:
            let outcome = try await makeBridge().call(tool: bridgedTool(at: url), parameters: [:])
            #expect(outcome.exitCode == (place == "text" ? 0 : 1))
        }
        #expect(!server.requests.isEmpty)
    }

    @Test("Every page of a tool list is read, and a page that fails fails the list", arguments: [true, false])
    func pagedToolList(modern: Bool) async throws {
        let server = try MockMCPServer(modern: modern) { request in
            guard request.rpcMethod == "tools/list" else { return nil }
            return switch request.rpcParams["cursor"] as? String {
            case nil: .rpc(request, #"{"resultType":"complete","tools":[{"name":"one","inputSchema":{"type":"object"}}],"nextCursor":"2"}"#)
            case "2": .rpc(request, #"{"resultType":"complete","tools":[{"name":"two","inputSchema":{"type":"object"}}],"nextCursor":"3"}"#)
            default: .init(status: request.path == "/broken" ? 500 : 200, body: #"{"jsonrpc":"2.0","id":"tools","result":{"resultType":"complete","tools":[{"name":"three","inputSchema":{"type":"object"}}]}}"#)
            }
        }
        let scanner = makeScanner()

        #expect(try await scanner.probe(candidate: candidate(at: server.url)).tools.map(\.name) == ["one", "two", "three"])
        await #expect(throws: (any Error).self) {
            try await scanner.probe(candidate: candidate(at: server.url.replacing("/mcp", with: "/broken")))
        }
    }

    @Test("A tool list that repeats itself, breaks off, or never ends is refused whole")
    func endlessToolLists() throws {
        var repeating = MCPUpstreamToolCollector()
        try repeating.receive(["tools": [], "nextCursor": "a"])
        try repeating.receive(["tools": [], "nextCursor": "b"])
        #expect(throws: MCPUpstreamToolCollector.Failure.self) { try repeating.receive(["tools": [], "nextCursor": "a"]) }

        var broken = MCPUpstreamToolCollector()
        try broken.receive(["tools": [["name": "one"]], "nextCursor": "a"])
        #expect(throws: MCPUpstreamToolCollector.Failure.self) { try broken.receive([:]) }

        var pages = MCPUpstreamToolCollector()
        for page in 1..<MCPUpstreamToolCollector.maximumPages {
            try pages.receive(["tools": [], "nextCursor": "\(page)"])
        }
        #expect(throws: MCPUpstreamToolCollector.Failure.self) { try pages.receive(["tools": [], "nextCursor": "more"]) }

        var tools = MCPUpstreamToolCollector()
        let page = Array(repeating: ["name": "tool"], count: MCPUpstreamToolCollector.maximumTools)
        try tools.receive(["tools": page, "nextCursor": "a"])
        #expect(throws: MCPUpstreamToolCollector.Failure.self) { try tools.receive(["tools": [["name": "one more"]]]) }

        var text = MCPUpstreamToolCollector()
        let half: [String: Any] = ["name": "tool", "description": String(repeating: "a", count: MCPUpstreamToolCollector.maximumBytes / 2)]
        try text.receive(["tools": [half], "nextCursor": "a"])
        #expect(throws: MCPUpstreamToolCollector.Failure.self) { try text.receive(["tools": [half]]) }
    }

    // MARK: Fixtures

    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("remote-mcp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    private func makeScanner(
        home: URL = FileManager.default.temporaryDirectory,
        signIns: MCPUpstreamOAuthStore = MCPUpstreamOAuthStore(keychain: InMemoryKeychainSecretStore()),
        access: MCPServerAccessStore = MCPServerAccessStore(keychain: InMemoryKeychainSecretStore())
    ) -> LocalMCPScanner {
        LocalMCPScanner(
            homeDirectory: home,
            executablePath: { _ in nil },
            oauthStore: signIns,
            accessStore: access
        )
    }

    private func makeBridge(
        signIns: MCPUpstreamOAuthStore = MCPUpstreamOAuthStore(keychain: InMemoryKeychainSecretStore()),
        access: MCPServerAccessStore = MCPServerAccessStore(keychain: InMemoryKeychainSecretStore())
    ) -> MCPHTTPBridgeClient {
        MCPHTTPBridgeClient(oauthStore: signIns, accessStore: access)
    }

    private func candidate(at url: String) -> LocalMCPServerCandidate {
        LocalMCPServerCandidate(
            id: "test.notes",
            source: "test",
            sourcePath: "test",
            name: "notes",
            displayName: "Notes",
            transport: .http,
            url: url,
            command: nil,
            args: [],
            startupTimeoutSeconds: 5,
            isLocal: true,
            bridgeable: true,
            reason: nil,
            headers: [],
            environment: []
        )
    }

    private func bridgedTool(at url: String, headers: [MCPBridgeHeader] = []) -> ToolDefinition {
        ToolDefinition(
            id: "notes_search",
            name: "Notes: Search",
            summary: "Search notes.",
            executablePath: "",
            argumentPattern: [],
            parameters: [],
            capability: .readOnly,
            timeoutSeconds: 5,
            outputByteLimit: 1024 * 1024,
            origin: .userDefined,
            backend: .mcpHTTPBridge,
            mcpBridge: MCPBridgeConfiguration(serverName: "Notes", serverURL: url, toolName: "search", headers: headers)
        )
    }
}

/// An MCP server with one tool, `search`. A test answers the requests it cares
/// about; nil leaves the usual answer.
private struct MockMCPServer {
    let url: String
    private let server: LoopbackHTTPServer
    var requests: [LoopbackHTTPServer.Request] { server.requests }

    init(
        modern: Bool = true,
        streams: Bool = false,
        offersSignIn: Bool = false,
        answer: @escaping @Sendable (LoopbackHTTPServer.Request) -> LoopbackHTTPServer.Response? = { _ in nil }
    ) throws {
        server = try LoopbackHTTPServer { request in
            if request.method == "GET" {
                guard offersSignIn, request.path == "/.well-known/oauth-authorization-server" else { return .init(status: 404) }
                let origin = "http://\(request.headers["host"] ?? "")"
                return .init(body: #"{"issuer":"\#(origin)","authorization_endpoint":"\#(origin)/authorize","token_endpoint":"\#(origin)/token"}"#)
            }
            if let response = answer(request) { return response }
            let result: String
            switch request.rpcMethod {
            case "server/discover" where modern:
                result = #"{"resultType":"complete","supportedVersions":["2026-07-28"],"capabilities":{"tools":{}}}"#
            case "server/discover":
                return .init(status: 404)
            case "initialize":
                result = #"{"protocolVersion":"2025-06-18","serverInfo":{"name":"mock","version":"1"},"capabilities":{"tools":{}}}"#
            case "tools/list":
                result = #"{"resultType":"complete","tools":[{"name":"search","inputSchema":{"type":"object"}}]}"#
            case "tools/call":
                result = #"{"resultType":"complete","content":[],"structuredContent":{"ok":true}}"#
            default:
                return .init(status: 202)
            }
            var response = LoopbackHTTPServer.Response.rpc(request, result)
            if streams {
                response.headers = ["Content-Type": "text/event-stream"]
                response.body = "data: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/message\",\"params\":{}}\n\ndata: \(response.body)\n\n"
                response.staysOpen = true
            }
            return response
        }
        url = "http://127.0.0.1:\(server.port)/mcp"
    }
}

private extension LoopbackHTTPServer.Request {
    var rpc: [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] ?? [:]
    }

    var rpcMethod: String { rpc["method"] as? String ?? "" }
    var rpcParams: [String: Any] { rpc["params"] as? [String: Any] ?? [:] }
}

private extension LoopbackHTTPServer.Response {
    static func rpc(_ request: LoopbackHTTPServer.Request, _ result: String) -> Self {
        .init(
            headers: ["Content-Type": "application/json"],
            body: #"{"jsonrpc":"2.0","id":"\#(request.rpc["id"] as? String ?? "")","result":\#(result)}"#
        )
    }
}

private extension MCPUpstreamOAuthCredential {
    static func mock(tokenEndpoint: String) -> MCPUpstreamOAuthCredential {
        MCPUpstreamOAuthCredential(
            issuer: tokenEndpoint,
            tokenEndpoint: tokenEndpoint,
            clientID: "client-1",
            accessToken: "token-1",
            signedInAt: Date()
        )
    }
}
