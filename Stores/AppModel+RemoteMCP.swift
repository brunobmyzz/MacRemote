import Foundation

/// How MacRemote gets in to one MCP server right now, for its page.
enum MCPServerSignInState: Equatable, Sendable {
    /// Nothing is saved: the server needs nothing, or a sign-in is missing.
    case none
    /// `renewsAutomatically` is true when Keep Sign-Ins Fresh looks after it.
    case signedIn(renewsAutomatically: Bool)
    case apiKeySaved
    case apiKeyMissing
}

/// MCP servers on other computers (SPEC D103): adding one with the owner's
/// way in, changing that later, asking it for its tools now and then, and
/// keeping its sign-in alive. Imports run in `AppModel`'s one queue.
extension AppModel {
    // MARK: What a server's page shows

    func signInState(of candidate: LocalMCPServerCandidate) -> MCPServerSignInState {
        guard let url = candidate.url else { return .none }
        if candidate.usesSavedAPIKey {
            do {
                guard case .apiKey? = try mcpServerAccessStore.access(for: url) else { return .apiKeyMissing }
            } catch {
                // The Keychain is locked, which says nothing about the key.
            }
            return .apiKeySaved
        }
        guard candidate.usesUpstreamOAuth, let signIn = upstreamOAuthStore.credential(for: url) else { return .none }
        return .signedIn(
            renewsAutomatically: keepSignInsFresh && signIn.refreshToken?.isEmpty == false && signIn.expiresAt != nil
        )
    }

    /// True when the owner has to sign in before an imported server's tools
    /// work. Never for a server with a saved key: until the key works, its
    /// tools still name the sign-in they were imported with. Nor for a saved
    /// sign-in the Keychain won't open.
    func needsSignIn(_ candidate: LocalMCPServerCandidate?, serverURL: String?, toolsUseSignIn: Bool) -> Bool {
        guard candidate?.usesSavedAPIKey != true else { return false }
        return candidate?.needsSignIn == true || (toolsUseSignIn && serverURL.map(upstreamOAuthStore.isSignedIn) != true)
    }

    /// When this server on another computer last listed its tools.
    func lastToolCheck(of candidate: LocalMCPServerCandidate) -> Date? {
        candidate.url.flatMap { remoteToolCheckDates[Self.toolCheckKey(for: $0)] }
    }

    func isImported(_ candidate: LocalMCPServerCandidate) -> Bool {
        !Self.refreshableImportedMCPTools(for: candidate, in: tools).isEmpty
    }

    // MARK: Adding a server and changing its sign-in

    /// Where MacRemote itself answers. Adding one of these as a server would
    /// have MacRemote call itself.
    var macRemoteAddresses: [String] {
        var addresses = [localServerURL, currentPublicMCPURL, tailnetMCPURL].compactMap { $0?.absoluteString }
        if let hostname = savedCloudflareDomain?.hostname {
            addresses.append("https://\(hostname)")
        }
        return addresses
    }

    /// Lists the server, then saves what is secret about it in the Keychain.
    func addRow(name: String, address text: String, signIn: MCPServerSignInOptions) throws {
        let address = try AddedMCPServers.address(from: text, macRemoteAddresses: macRemoteAddresses)
        let access = try signIn.access()
        let header = try signIn.rowAPIKeyHeader()
        let list = addedMCPServerList
        try list.add(name: name, server: .address(address, apiKeyHeader: header))
        do {
            try saveAccess(access, for: address)
        } catch {
            try? list.remove(names: [name])
            throw error
        }
    }

    /// What Sign-In Options… shows for this server; never a saved secret.
    func mcpServerSignInOptions(candidateID: String) -> MCPServerSignInOptions {
        guard let candidate = localMCPScanState.candidate(id: candidateID), let url = candidate.url else {
            return MCPServerSignInOptions()
        }
        return MCPServerSignInOptions(
            saved: try? mcpServerAccessStore.access(for: url),
            apiKeyHeader: candidate.headers.first(where: \.isSavedAPIKey)?.name
        )
    }

    /// Saves another way in to a server in MacRemote's list, then asks the
    /// server for its tools with it. A sign-in made the old way is signed out:
    /// it belongs to another app or permissions. Returns why nothing changed,
    /// or nil.
    func changeMCPServerSignInOptions(candidateID: String, to options: MCPServerSignInOptions) -> String? {
        guard !localMCPScanState.isScanning else {
            return "Wait for the scan to finish, then change the sign-in options."
        }
        guard let candidate = localMCPScanState.candidate(id: candidateID),
              let url = candidate.url,
              candidate.isInAddedServerList else {
            return AddedMCPServers.Problem.notListed.localizedDescription
        }
        let saved: MCPServerAccess?
        do {
            saved = try mcpServerAccessStore.access(for: url)
        } catch {
            return Self.lockedAccessMessage(serverName: candidate.displayName)
        }
        let access: MCPServerAccess?
        do {
            access = try options.access(replacing: saved)
            let header = try options.rowAPIKeyHeader()
            try saveAccess(access, for: url)
            do {
                for row in addedRows(of: candidate) {
                    try addedMCPServerList.setAPIKeyHeader(header, named: row.displayName)
                }
            } catch {
                try? saveAccess(saved, for: url)
                throw error
            }
        } catch {
            return error.localizedDescription
        }
        if mcpSignInServerID == candidateID {
            cancelMCPSignIn()
        }
        mcpSignInErrorMessage = nil
        // What the server said about the old way in no longer holds.
        var asked = candidate
        asked.needsSignIn = false
        asked.probeError = nil
        localMCPScanState = localMCPScanState.replacingCandidate(asked)
        if access?.asChosen != saved?.asChosen, !isListedByAnotherApp(url) {
            upstreamOAuth.signOut(serverURL: url)
        }
        appendLog(level: .info, "Changed the sign-in options for \(candidate.displayName).")
        Task {
            guard let candidates = await rescanAfterAddedServerListChange(),
                  let changed = candidates.first(where: { $0.id == candidateID }) else { return }
            askAfterSignInChange(changed)
        }
        return nil
    }

    /// Asks a server for its tools after the owner signed in or changed how.
    /// One on another computer that isn't imported yet is imported now: the
    /// owner added it for that, and its tools start Not Shared.
    func askAfterSignInChange(_ candidate: LocalMCPServerCandidate) {
        if isImported(candidate) {
            importLocalMCPServer(candidateID: candidate.id, intent: .signIn)
        } else if candidate.remoteHost != nil {
            // The Tools page follows this import, as after Add.
            addedMCPServerCandidateID = candidate.id
            importLocalMCPServer(candidateID: candidate.id, intent: .add)
        } else {
            checkMCPServer(candidateID: candidate.id)
        }
    }

    /// Forgets everything MacRemote keeps to get in to a server it no longer
    /// lists, and has the server revoke the sign-in. Another app's row for the
    /// same address on this Mac may still use it, so then it stays.
    func forgetAccess(to candidate: LocalMCPServerCandidate) {
        guard let url = candidate.url else { return }
        if mcpSignInServerID == candidate.id {
            cancelMCPSignIn()
        }
        let key = Self.toolCheckKey(for: url)
        remoteToolCheckDates[key] = nil
        failedToolCheckDates[key] = nil
        guard !isListedByAnotherApp(url) else { return }
        mcpServerAccessStore.remove(for: url)
        upstreamOAuth.signOut(serverURL: url)
    }

    /// The rows of MacRemote's own list that declare this server, read now.
    func addedRows(of candidate: LocalMCPServerCandidate) -> [LocalMCPServerCandidate] {
        let owners = Set(candidate.configurationOwners)
        return localMCPScanner.addedServerCandidates()
            .filter { $0.configurationOwners.contains(where: owners.contains) }
    }

    /// False when the owner removed this server, or changed its address or
    /// the header its key goes in, since `candidate` was read. Only
    /// MacRemote's own list has servers on other computers.
    func isStillListed(_ candidate: LocalMCPServerCandidate) -> Bool {
        guard candidate.remoteHost != nil else { return true }
        return addedRows(of: candidate).contains {
            $0.url == candidate.url
                && $0.headers.filter(\.isSavedAPIKey) == candidate.headers.filter(\.isSavedAPIKey)
        }
    }

    static func lockedAccessMessage(serverName: String) -> String {
        "MacRemote can't read the sign-in options for \(serverName) from your Keychain right now. Unlock this Mac, then try again."
    }

    private func saveAccess(_ access: MCPServerAccess?, for url: String) throws {
        if let access {
            try mcpServerAccessStore.save(access, for: url)
        } else {
            mcpServerAccessStore.remove(for: url)
        }
    }

    private func isListedByAnotherApp(_ url: String) -> Bool {
        let account = MCPUpstreamOAuthStore.account(for: url)
        return localMCPScanState.candidates.contains { candidate in
            candidate.url.map(MCPUpstreamOAuthStore.account(for:)) == account
                && candidate.configurationOwners.contains { $0.source != AddedMCPServers.source }
        }
    }

    // MARK: Quiet tool checks

    /// Asks each imported server on another computer for its tools when the
    /// last answer is over an hour old, one at a time. Runs at launch, on
    /// activation, when the server's page opens, and when an app lists tools.
    /// It never removes a tool and never shares a new one.
    func queueRemoteToolChecks(candidateID: String? = nil) {
        for candidate in localMCPScanState.candidates
        where (candidateID == nil || candidate.id == candidateID) && isToolCheckDue(candidate) {
            importLocalMCPServer(candidateID: candidate.id, intent: .automatic)
        }
    }

    /// A server in trouble gets ten minutes before the next try. One that
    /// waits for a sign-in is left alone.
    func isToolCheckDue(_ candidate: LocalMCPServerCandidate) -> Bool {
        guard candidate.remoteHost != nil, let url = candidate.url,
              candidate.bridgeable, !candidate.needsSignIn, mcpSignInServerID != candidate.id else {
            return false
        }
        let key = Self.toolCheckKey(for: url)
        func isRecent(_ date: Date?, minutes: Double) -> Bool {
            // The distance either way, so a clock set back can't stop checks.
            date.map { abs($0.timeIntervalSinceNow) < minutes * 60 } ?? false
        }
        return !isRecent(remoteToolCheckDates[key], minutes: 60)
            && !isRecent(failedToolCheckDates[key], minutes: 10)
            && isImported(candidate)
            && !hasLostSignIn(candidate)
    }

    func recordToolCheck(of candidate: LocalMCPServerCandidate, succeeded: Bool) {
        guard candidate.remoteHost != nil, let url = candidate.url else { return }
        let key = Self.toolCheckKey(for: url)
        if succeeded {
            remoteToolCheckDates[key] = Date()
        }
        failedToolCheckDates[key] = succeeded ? nil : Date()
    }

    /// False when a quiet check of a server on another computer fails as the
    /// one before it did: a server or connection that stays away gets one line
    /// in Activity, not one every ten minutes.
    func isNewTrouble(_ error: any Error, with candidate: LocalMCPServerCandidate) -> Bool {
        guard let url = candidate.url, failedToolCheckDates[Self.toolCheckKey(for: url)] != nil else { return true }
        return (error as? MCPServerAccessError)?.isOwnersToFix == true
            && candidate.probeError != error.localizedDescription
    }

    /// True when a server on another computer gave its tools to a sign-in that
    /// is gone. Some servers list fewer tools without one, so it must not be
    /// asked: the tools it leaves out would look retired.
    func hasLostSignIn(_ candidate: LocalMCPServerCandidate) -> Bool {
        guard candidate.remoteHost != nil, let url = candidate.url,
              !candidate.usesSavedAPIKey, !upstreamOAuthStore.isSignedIn(url),
              !candidate.headers.contains(where: {
                  $0.name.caseInsensitiveCompare("Authorization") == .orderedSame && !$0.isUpstreamOAuth
              }) else {
            return false
        }
        return candidate.usesUpstreamOAuth || Self.refreshableImportedMCPTools(for: candidate, in: tools).contains {
            $0.mcpBridge?.headers.contains(where: \.isUpstreamOAuth) == true
        }
    }

    /// Hashed, so the preferences don't hold the addresses.
    private static func toolCheckKey(for url: String) -> String {
        hashBridgeIdentity(MCPUpstreamOAuthStore.account(for: url))
    }

    // MARK: Sign-ins

    /// A tool call was refused for want of a sign-in, so the server's page
    /// offers one. Some servers list their tools without asking for it. One
    /// with a saved key needs that key to work, not a sign-in.
    func noteSignInRequired(by tool: ToolDefinition) {
        let family = ImportedMCPFamilies(tools: [tool])
        guard let candidate = localMCPScanState.candidates.first(where: { family.family(of: $0) != nil }),
              !candidate.needsSignIn, !candidate.usesSavedAPIKey,
              let url = candidate.url, !upstreamOAuthStore.isSignedIn(url) else {
            return
        }
        markMCPServerSignInRequired(
            candidateID: candidate.id,
            message: MCPUpstreamOAuthError.signInRequired(serverName: candidate.displayName).localizedDescription
        )
        appendLog(level: .warning, "\(candidate.displayName) refused a tool call until you sign in. Sign in from its page in Tools.")
    }

    /// Starts Keep Sign-Ins Fresh, once, at launch. It looks only at servers
    /// MacRemote lists that have a saved sign-in, so without one it never
    /// uses the network.
    func startKeepingSignInsFresh() {
        guard signInRefresherTask == nil else { return }
        let scanner = localMCPScanner
        let refresher = MCPSignInRefresher(
            client: upstreamOAuth,
            store: upstreamOAuthStore,
            isEnabled: { [weak self] in await self?.keepSignInsFresh ?? false },
            servers: { [weak self] in
                guard await self?.keepSignInsFresh == true else { return [] }
                return await scanner.configuredCandidatesForReconciliation().compactMap { candidate in
                    guard candidate.usesUpstreamOAuth, let url = candidate.url else { return nil }
                    return MCPSignInRefresher.Server(name: candidate.displayName, url: url)
                }
            },
            onRefusal: { [weak self] server in await self?.noteRefusedSignIn(of: server) }
        )
        signInRefresherTask = Task { await refresher.run() }
    }

    /// The server won't renew a sign-in, so only the owner can make it again.
    private func noteRefusedSignIn(of server: MCPSignInRefresher.Server) {
        for candidate in localMCPScanState.candidates where candidate.url == server.url && candidate.usesUpstreamOAuth {
            markMCPServerSignInRequired(
                candidateID: candidate.id,
                message: MCPUpstreamOAuthError.signInRequired(serverName: candidate.displayName).localizedDescription
            )
        }
        appendLog(level: .warning, "\(server.name) ended its sign-in. Sign in again from its page in Tools.")
    }
}
