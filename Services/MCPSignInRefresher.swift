import Foundation

/// Renews the sign-ins of MacRemote's MCP servers before they expire (D103),
/// so a server nobody used for a while still works. It never opens a browser:
/// a sign-in the server won't renew is the owner's to make again.
///
/// AppModel runs it, and says whether the owner wants this, which servers to
/// look at, and what to do when one refuses. Every renewal goes through the
/// store's `refreshOnce`, so one that a tool call started is joined, not
/// repeated.
struct MCPSignInRefresher: Sendable {
    struct Server: Hashable, Sendable {
        let name: String
        let url: String
    }

    static let interval: Duration = .seconds(30 * 60)
    /// Longer than the interval, so no token expires between two looks.
    static let renewalWindow: TimeInterval = 35 * 60

    let client: MCPUpstreamOAuthClient
    let store: MCPUpstreamOAuthStore
    let isEnabled: @Sendable () async -> Bool
    let servers: @Sendable () async -> [Server]
    /// The server refused to renew this sign-in, which is gone now.
    let onRefusal: @Sendable (Server) async -> Void
    var now: @Sendable () -> Date = { Date() }
    /// The continuous clock also runs while the Mac sleeps, so a look that
    /// came due meanwhile happens on wake.
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0, clock: .continuous) }

    /// Looks now, then once per `interval`, until its task is cancelled.
    func run() async {
        while !Task.isCancelled {
            await renewDueSignIns()
            do {
                try await sleep(Self.interval)
            } catch {
                return
            }
        }
    }

    /// Renews each sign-in that is due, one server at a time and each at most
    /// once, however short its tokens last.
    func renewDueSignIns() async {
        var looked = Set<String>()
        for server in await servers() where looked.insert(MCPUpstreamOAuthStore.account(for: server.url)).inserted {
            guard !Task.isCancelled, await isEnabled() else { return }
            await renewIfDue(server)
        }
    }

    private func renewIfDue(_ server: Server) async {
        guard let signIn = store.credential(for: server.url),
              signIn.refreshToken?.isEmpty == false,
              let expiresAt = signIn.expiresAt,
              expiresAt.timeIntervalSince(now()) < Self.renewalWindow,
              store.isUnlocked(for: server.url) else {
            return
        }
        do {
            _ = try await client.refresh(serverURL: server.url)
        } catch MCPUpstreamOAuthError.tokenExchangeFailed, MCPUpstreamOAuthError.insecureEndpoint {
            if store.remove(signIn, for: server.url) {
                await onRefusal(server)
            }
        } catch {
            // Offline, or the server is in trouble. The sign-in is still good,
            // and the next look tries again.
        }
    }
}
