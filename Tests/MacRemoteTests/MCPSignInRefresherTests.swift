import Foundation
import Testing
@testable import MacRemote

/// Keep Sign-Ins Fresh (D103). The sign-in service is a small server on this
/// Mac that replaces the refresh token each time, as Notion's does, and
/// refuses one it has already seen.
@Suite("Keeping MCP sign-ins fresh")
struct MCPSignInRefresherTests {
    @Test("A sign-in is renewed when its token has expired or will before the next look", arguments: [
        (-60.0, true),
        (34 * 60.0, true),
        (36 * 60.0, false),
        (nil, false),
    ] as [(Double?, Bool)])
    func dueRule(expiresInSeconds: Double?, isRenewed: Bool) async throws {
        let service = try SignInService()
        try service.signIn("/notes", expiresIn: expiresInSeconds)

        await service.refresher(servers: ["/notes"]).renewDueSignIns()

        #expect(service.renewals == (isRenewed ? 1 : 0))
        #expect(service.credential("/notes")?.refreshToken == (isRenewed ? "refresh-notes-2" : "refresh-notes-1"))
    }

    @Test("A sign-in with no refresh token, and a server with no sign-in, are left alone")
    func nothingToRenewWith() async throws {
        let service = try SignInService()
        try service.signIn("/notes", expiresIn: -60, refreshToken: nil)

        await service.refresher(servers: ["/notes", "/other"]).renewDueSignIns()

        #expect(service.renewals == 0)
        #expect(service.credential("/notes") != nil)
    }

    @Test("A refusal ends the sign-in and is told once; a server in trouble changes nothing", arguments: [
        (400, true), (401, true), (429, false), (503, false),
    ])
    func refusal(status: Int, isRefusal: Bool) async throws {
        let service = try SignInService(status: status)
        try service.signIn("/notes", expiresIn: -60)
        let refresher = service.refresher(servers: ["/notes"])

        await refresher.renewDueSignIns()
        await refresher.renewDueSignIns()

        #expect(service.renewals == (isRefusal ? 1 : 2))
        #expect(service.refused.value == (isRefusal ? ["/notes"] : []))
        #expect((service.credential("/notes") == nil) == isRefusal)
    }

    @Test("Off means off, and a locked Keychain waits, for a tool call too: a new token could not be saved")
    func sendsNothing() async throws {
        let service = try SignInService()
        try service.signIn("/notes", expiresIn: -60)

        await service.refresher(servers: ["/notes"], isEnabled: false).renewDueSignIns()
        service.keychain.setLocked(true, account: MCPUpstreamOAuthStore.account(for: service.url("/notes")))
        await service.refresher(servers: ["/notes"]).renewDueSignIns()
        await #expect(throws: MCPUpstreamOAuthError.keychainLocked) {
            try await service.client.accessToken(for: service.url("/notes"))
        }
        // As after a relaunch, when the sign-in was never read.
        let relaunched = MCPUpstreamOAuthClient(store: MCPUpstreamOAuthStore(keychain: service.keychain), openURL: { _ in })
        #expect(relaunched.isSignedIn(serverURL: service.url("/notes")))
        await #expect(throws: MCPUpstreamOAuthError.keychainLocked) {
            try await relaunched.accessToken(for: service.url("/notes"))
        }

        #expect(service.renewals == 0)
        #expect(service.refused.value.isEmpty)
        service.keychain.setLocked(false, account: MCPUpstreamOAuthStore.account(for: service.url("/notes")))
        #expect(try await service.client.accessToken(for: service.url("/notes")) == "token-notes-2")
    }

    /// The owner signed in again over an item that another copy of MacRemote
    /// had saved. This copy can save to it but never read it.
    @Test("A sign-in that can be saved but not read back is renewed")
    func savedByAnotherCopy() async throws {
        let service = try SignInService()
        service.keychain.setSavedByAnotherCopy(account: MCPUpstreamOAuthStore.account(for: service.url("/notes")))
        try service.signIn("/notes", expiresIn: -60)

        #expect(try await service.client.accessToken(for: service.url("/notes")) == "token-notes-2")
    }

    /// A call that looked at the sign-in just before a renewal ended would
    /// otherwise spend the refresh token that renewal got.
    @Test("A sign-in that was renewed meanwhile is used, not renewed again")
    func renewedMeanwhile() async throws {
        let service = try SignInService()
        try service.signIn("/notes", expiresIn: -60)
        let expired = try #require(service.credential("/notes"))
        await service.refresher(servers: ["/notes"]).renewDueSignIns()

        let used = try await service.client.refresh(expired, serverURL: service.url("/notes"))

        #expect(used?.accessToken == "token-notes-2")
        #expect(service.renewals == 1)
    }

    @Test("A new sign-in is renewed and kept while the renewal of the old one is still being refused")
    func newSignInDuringAnOldRenewal() async throws {
        let service = try SignInService(delay: 0.3)
        let client = service.client
        try service.signIn("/notes", expiresIn: -60, refreshToken: "ended")
        async let old = client.accessToken(for: service.url("/notes"))
        while service.renewals == 0 { try await Task.sleep(for: .milliseconds(10)) }

        try service.signIn("/notes", expiresIn: -60)
        async let new = client.accessToken(for: service.url("/notes"))

        #expect(try await [old, new] == ["token-notes-2", "token-notes-2"])
        #expect(service.credential("/notes")?.refreshToken == "refresh-notes-2")
        #expect(service.renewals == 2)
    }

    /// The service would refuse the second use of a refresh token and end the
    /// sign-in, so the refresher and the tool calls that find the same
    /// expired token have to share one renewal.
    @Test("A renewal and the tool calls that need it send one request")
    func sharesOneRenewal() async throws {
        let service = try SignInService(delay: 0.2)
        try service.signIn("/notes", expiresIn: -60)
        let refresher = service.refresher(servers: ["/notes", "/notes/"])
        let client = service.client

        async let looked: Void = refresher.renewDueSignIns()
        async let first = client.accessToken(for: service.url("/notes"))
        async let second = client.accessToken(for: service.url("/notes"))

        #expect(try await [first, second] == ["token-notes-2", "token-notes-2"])
        await looked
        #expect(service.renewals == 1)
        #expect(service.refused.value.isEmpty)
    }

    @Test("It looks at launch and then every 30 minutes, once each, one server at a time")
    func loop() async throws {
        // Tokens that last 10 minutes are always due.
        let service = try SignInService(lifetime: 600)
        try service.signIn("/notes", expiresIn: 600)
        try service.signIn("/mail", expiresIn: 600)
        let naps = Recorded<Duration>()
        let renewalsBeforeEachNap = Recorded<Int>()
        var refresher = service.refresher(servers: ["/notes", "/mail"])
        refresher.sleep = { duration in
            renewalsBeforeEachNap.append(service.renewals)
            naps.append(duration)
            if naps.value.count == 3 { throw CancellationError() }
        }

        await refresher.run()

        #expect(naps.value == Array(repeating: .seconds(1_800), count: 3))
        #expect(renewalsBeforeEachNap.value == [2, 4, 6])
        #expect(service.credential("/notes")?.refreshToken == "refresh-notes-4")
        #expect(service.credential("/mail")?.refreshToken == "refresh-mail-4")
    }
}

/// The sign-in service, its saved sign-ins, and what the refresher reported.
private final class SignInService: Sendable {
    let keychain = InMemoryKeychainSecretStore()
    let store: MCPUpstreamOAuthStore
    let client: MCPUpstreamOAuthClient
    let refused = Recorded<String>()
    private let server: LoopbackHTTPServer

    init(status: Int = 200, delay: TimeInterval = 0, lifetime: Int = 28_800) throws {
        let spent = Recorded<String>()
        store = MCPUpstreamOAuthStore(keychain: keychain)
        client = MCPUpstreamOAuthClient(store: store, openURL: { _ in Issue.record("a renewal must never open the browser") })
        server = try LoopbackHTTPServer { request in
            Thread.sleep(forTimeInterval: delay)
            // "refresh-<server>-<use>", answered with the next one.
            let form = URLComponents(string: "?" + request.body)?.queryItems ?? []
            let token = form.first { $0.name == "refresh_token" }?.value ?? ""
            let parts = token.split(separator: "-")
            guard status == 200, parts.count == 3, let use = Int(parts[2]), !spent.value.contains(token) else {
                return .init(status: status == 200 ? 400 : status, body: #"{"error":"invalid_grant"}"#)
            }
            spent.append(token)
            let next = "\(parts[1])-\(use + 1)"
            return .init(body: #"{"access_token":"token-\#(next)","refresh_token":"refresh-\#(next)","expires_in":\#(lifetime)}"#)
        }
    }

    var renewals: Int { server.requests.count }

    func url(_ path: String) -> String { "http://127.0.0.1:\(server.port)\(path)" }

    func credential(_ path: String) -> MCPUpstreamOAuthCredential? { store.credential(for: url(path)) }

    func signIn(_ path: String, expiresIn: Double?) throws {
        try signIn(path, expiresIn: expiresIn, refreshToken: "refresh-\(path.dropFirst())-1")
    }

    func signIn(_ path: String, expiresIn: Double?, refreshToken: String?) throws {
        try store.save(
            MCPUpstreamOAuthCredential(
                issuer: url(""),
                tokenEndpoint: url("/token"),
                clientID: "client-1",
                accessToken: "token-\(path.dropFirst())-1",
                refreshToken: refreshToken,
                expiresAt: expiresIn.map { Date().addingTimeInterval($0) },
                signedInAt: Date()
            ),
            for: url(path)
        )
    }

    func refresher(servers paths: [String], isEnabled: Bool = true) -> MCPSignInRefresher {
        let servers = paths.map { MCPSignInRefresher.Server(name: $0, url: url($0)) }
        return MCPSignInRefresher(
            client: client,
            store: store,
            isEnabled: { isEnabled },
            servers: { servers },
            onRefusal: { [refused] in refused.append($0.name) }
        )
    }
}

private final class Recorded<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Value] = []

    var value: [Value] { lock.withLock { values } }
    func append(_ value: Value) { lock.withLock { values.append(value) } }
}
