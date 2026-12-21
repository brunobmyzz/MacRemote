import Foundation
import Testing
@testable import MacRemote

/// D103 in AppModel: what MacRemote does with a server on another computer
/// from the moment the owner adds it until they remove it. `RemoteService`
/// plays the service; no test leaves this Mac.
@MainActor
@Suite("Remote MCP servers in the app")
struct RemoteMCPAppModelTests {
    // MARK: Adding

    @Test("A server added with an API key imports its tools Not Shared, and the key stays in the Keychain")
    func addingWithAKey() async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        context.service.update { $0.key = (header: "x-api-key", value: "Token key-0123456789") }
        var signIn = MCPServerSignInOptions()
        signIn.method = .apiKey
        signIn.apiKey = " key-0123456789\n"
        signIn.apiKeyHeader = "X-API-Key"
        signIn.apiKeyPrefix = "Token "

        let candidate = try await context.add(signIn: signIn)

        let model = context.model
        #expect(context.toolIDs == ["notes_create", "notes_search"])
        #expect(model.tools.allSatisfy { !model.isToolExposed($0) })
        #expect(model.signInState(of: candidate) == .apiKeySaved)
        #expect(candidate.remoteHost == context.service.host)
        #expect(model.lastToolCheck(of: candidate).map { abs($0.timeIntervalSinceNow) < 60 } == true)
        let list = try String(contentsOf: model.addedMCPServerList.fileURL, encoding: .utf8)
        let tools = try String(contentsOf: context.toolsURL, encoding: .utf8)
        let defaults = context.defaults.dictionaryRepresentation().description
        for text in [list, tools, defaults, model.logs.map(\.message).joined()] {
            #expect(!text.contains("0123456789"))
        }
    }

    @Test("MacRemote's own addresses, an address already listed, and a key that can't be saved add nothing")
    func refusedAdditions() async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        let model = context.model
        _ = try await context.add()
        model.localServerURL = URL(string: "http://127.0.0.1:39901")
        model.tunnelStatus = .running(URL(string: "https://mine.trycloudflare.com")!)
        func add(_ address: String) -> String? { model.addMCPServer(name: "Again", server: .address(address)) }

        let own = AddedMCPServers.Problem.addressIsMacRemote.localizedDescription
        #expect(add("http://localhost:39901/mcp") == own)
        #expect(add("https://mine.trycloudflare.com/mcp") == own)
        #expect(add(context.service.url + "/") == "MacRemote's server list already has this address: it's Notes.")
        #expect(try model.addedMCPServerList.names() == ["Notes"])

        let locked = try RemoteContext(accessKeychain: InMemoryKeychainSecretStore(writeError: .keychain(-25308)))
        defer { locked.tearDown() }
        var signIn = MCPServerSignInOptions()
        signIn.method = .apiKey
        signIn.apiKey = "key"
        #expect(locked.model.addMCPServer(name: "Notes", server: .address(locked.service.url), signIn: signIn) != nil)
        #expect(try locked.model.addedMCPServerList.names().isEmpty)
    }

    // MARK: Asking for the tools again

    @Test("A quiet check adds and updates, never removes or shares; the owner's Refresh removes")
    func quietCheckKeepsTools() async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        let model = context.model
        let candidate = try await context.add()
        #expect(model.setToolEnabled(id: "notes_search", enabled: true) == nil)
        context.service.update { $0.tools = ["create": "Creates a note, now with tags.", "delete": "Deletes a note."] }

        context.makeChecksDue()
        model.refreshLocalMCPDiscovery(trigger: .activation)
        #expect(await eventually { model.tool(id: "notes_delete") != nil })

        #expect(context.toolIDs == ["notes_create", "notes_delete", "notes_search"])
        #expect(model.tool(id: "notes_search").map(model.isToolExposed) == true)
        #expect(model.tool(id: "notes_delete").map(model.isToolExposed) == false)
        #expect(model.tool(id: "notes_create")?.summary == "Creates a note, now with tags.")
        #expect(ToolFamily.families(of: model.tools).count == 1)

        // Refresh asks again although the last answer is a moment old.
        model.importLocalMCPServer(candidateID: candidate.id, intent: .update)
        #expect(await eventually { context.toolIDs == ["notes_create", "notes_delete"] })
    }

    @Test("Tools the owner shared from this Mac are Not Shared once their row points at another computer")
    func rowMovedToAnotherComputer() async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        let model = context.model
        let service = context.service
        let local = try service.onLoopback()
        _ = try await context.add(url: "http://127.0.0.1:\(local.port)/mcp")
        #expect(model.setToolEnabled(id: "notes_search", enabled: true) == nil)

        let list = model.addedMCPServerList.fileURL
        let moved = try String(contentsOf: list, encoding: .utf8)
            .replacing("\\/", with: "/")
            .replacing("http://127.0.0.1:\(local.port)/mcp", with: service.url)
        try Data(moved.utf8).write(to: list)
        await model.rescanAfterAddedServerListChange()
        model.queueRemoteToolChecks()
        await context.settle()

        let tool = try #require(model.tool(id: "notes_search"))
        #expect(tool.mcpBridgeRemoteHost == service.host)
        #expect(!model.isToolExposed(tool))
    }

    @Test("A server is asked once an hour at most, and not for ten minutes after a failure")
    func checksWaitTheirTurn() async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        let model = context.model
        let candidate = try await context.add()
        let service = context.service
        func openPageAndActivate() async {
            model.checkMCPServer(candidateID: candidate.id)
            model.refreshLocalMCPDiscovery(trigger: .activation)
            await context.settle()
        }

        await openPageAndActivate()
        #expect(service.count(of: "tools/list") == 1)
        #expect(makeTestAppModel(
            userDefaults: context.defaults,
            toolStore: ToolRegistryStore(fileURL: context.toolsURL)
        ).lastToolCheck(of: candidate) == model.lastToolCheck(of: candidate))

        service.update { $0.isOffline = true }
        context.makeChecksDue()
        await openPageAndActivate()
        let tried = service.requests.count
        await openPageAndActivate()
        #expect(service.requests.count == tried)
        #expect(context.toolIDs == ["notes_create", "notes_search"])
        #expect(model.localMCPScanState.candidate(id: candidate.id)?.probeError == nil)
        #expect(model.localMCPErrorMessage == nil)

        // Still away ten minutes later: that is no news for Activity. The
        // owner's Refresh says so on the page, until a check succeeds.
        func waitTenMinutes() {
            model.failedToolCheckDates = model.failedToolCheckDates.mapValues { $0.addingTimeInterval(-11 * 60) }
        }
        waitTenMinutes()
        await openPageAndActivate()
        #expect(service.requests.count > tried)
        #expect(model.logs.count { $0.message.hasPrefix("Could not update Notes") } == 1)
        model.importLocalMCPServer(candidateID: candidate.id, intent: .update)
        await context.settle()
        #expect(model.localMCPErrorMessage?.hasPrefix("MacRemote can't reach Notes.") == true)

        service.update { $0.isOffline = false }
        waitTenMinutes()
        await openPageAndActivate()
        #expect(service.count(of: "tools/list") == 2)
        #expect(model.localMCPErrorMessage == nil)
    }

    @Test("A quiet check that takes long doesn't hold up servers and CLIs on this Mac")
    func slowCheckBlocksNothingHere() async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        let model = context.model
        let remote = try await context.add()
        let local = try context.service.onLoopback()
        let here = try await context.add(url: "http://127.0.0.1:\(local.port)/mcp", name: "Here")
        context.service.update { $0.holdsToolList = true }
        context.makeChecksDue()

        model.checkMCPServer(candidateID: remote.id)

        #expect(model.hasPendingImport(candidateID: remote.id))
        #expect(model.canRemoveAddedMCPServer(here))
        #expect(!model.hasPendingFirstPartyImports)
        context.service.release()
        await context.settle()
    }

    @Test("An app's tool list starts a check and never waits for it")
    func toolListStartsACheck() async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        let model = context.model
        _ = try await context.add()
        #expect(model.setToolEnabled(id: "notes_search", enabled: true) == nil)
        #expect(model.setConnectorAuthMode(.singleHeaderToken) == nil)
        model.startLocalServer()
        defer { model.stopLocalServer() }
        #expect(await eventually { model.localServerURL != nil })
        let client = MCPTestClient(
            baseURL: try #require(model.localServerURL).appendingPathComponent("mcp"),
            bearerToken: try #require(model.connectorHeaderToken?.clientSecret)
        )
        context.service.update {
            $0.holdsToolList = true
            $0.tools["delete"] = "Deletes a note."
        }
        context.makeChecksDue()

        let names = try await client.send(method: "tools/list").result?["tools"] as? [[String: Any]]

        #expect(names?.contains { $0["name"] as? String == "notes_search" } == true)
        #expect(await eventually { context.service.count(of: "tools/list") == 2 })
        #expect(model.tool(id: "notes_delete") == nil)
        context.service.release()
        #expect(await eventually { model.tool(id: "notes_delete") != nil })
    }

    @Test("With no server on another computer, launch, activation, and the refresher use no network")
    func nothingToAsk() async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        // Another app's server is not MacRemote's to ask, even with a saved sign-in.
        try context.signIns.save(context.service.signIn(expiresIn: 60), for: context.service.url)
        try Data(#"{"mcpServers":{"theirs":{"url":"\#(context.service.url)"}}}"#.utf8)
            .write(to: context.home.appendingPathComponent(".mcp.json"))

        context.model.refreshLocalMCPDiscovery(trigger: .launch)
        context.model.startKeepingSignInsFresh()
        #expect(await eventually { context.model.localMCPFreshness != .neverScanned })
        context.model.refreshLocalMCPDiscovery(trigger: .activation)
        await context.settle()
        try await Task.sleep(for: .milliseconds(200))

        #expect(context.service.requests.isEmpty)
        #expect(context.model.localMCPScanState.candidates.isEmpty)
    }

    @Test("Skills that can't be read stay as they were saved")
    func failedSkillsReadKeepsThem() async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        let model = context.model
        let candidate = try await context.add()
        let text = "---\nname: planning\ndescription: Plans a day.\n---\n"
        model.recordBridgedSkills([MCPUpstreamSkill(
            uri: "skill://notes/planning/SKILL.md",
            name: "planning",
            frontmatter: ["name": .string("planning"), "description": .string("Plans a day.")],
            files: [Skill.File(path: "SKILL.md", data: Data(text.utf8), mediaType: "text/markdown")],
            refusal: nil
        )], importedTools: model.tools)
        // It says it has skills, and fails to list them.
        context.service.update { $0.declaresSkills = true }

        model.importLocalMCPServer(candidateID: candidate.id, intent: .update)
        await context.settle()

        #expect(context.service.count(of: "skills/list") == 1)
        #expect(model.knownSkills.contains { $0.name == "planning" })
    }

    // MARK: Removing

    @Test("An import that ends after the server was removed brings nothing back")
    func lateAnswerAfterRemoval() async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        let model = context.model
        context.service.update { $0.signIn = .required }
        let candidate = try await context.add()
        context.service.update { $0.holdsToolList = true }
        model.signInToMCPServer(candidateID: candidate.id)
        #expect(await eventually { context.service.count(of: "tools/list") == 1 })
        let signIn = try #require(context.signIns.credential(for: context.service.url))

        #expect(model.removeAddedMCPServer(candidateID: candidate.id) == nil)
        #expect(context.signIns.credential(for: context.service.url) == nil)
        #expect(await eventually { model.localMCPScanState.candidates.isEmpty })
        #expect(model.localMCPWorkingServerID != nil)
        context.service.release()
        await context.settle()

        #expect(model.tools.isEmpty)
        #expect(model.localMCPScanState.candidates.isEmpty)
        #expect(model.remoteToolCheckDates.isEmpty)
        #expect(await eventually { context.service.revoked == [signIn.refreshToken, signIn.accessToken] })
    }

    @Test("Removing a server deletes its key and its owner's app, also offline", arguments: [true, false])
    func removalForgetsAccess(usesKey: Bool) async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        var signIn = MCPServerSignInOptions()
        signIn.method = usesKey ? .apiKey : .ownApp
        signIn.apiKey = "key"
        signIn.clientID = "own-app"
        let candidate = try await context.add(signIn: signIn)
        #expect(try context.access.access(for: context.service.url) != nil)
        context.service.update { $0.isOffline = true }

        #expect(context.model.removeAddedMCPServer(candidateID: candidate.id) == nil)

        #expect(try context.access.access(for: context.service.url) == nil)
        #expect(await eventually { context.model.tools.isEmpty })
    }

    @Test("A sign-in for an address on this Mac that another app also lists outlives its removal here")
    func anotherAppKeepsTheSignIn() async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        let address = "http://127.0.0.1:39902/mcp"
        try Data(#"{"mcpServers":{"theirs":{"url":"\#(address)"}}}"#.utf8)
            .write(to: context.home.appendingPathComponent(".mcp.json"))
        try context.signIns.save(context.service.signIn(expiresIn: 3600), for: address)
        try context.model.addedMCPServerList.add(name: "Mine", server: .address(address))
        await context.model.rescanAfterAddedServerListChange()
        let mine = try #require(context.model.localMCPScanState.candidates.first { $0.isInAddedServerList })

        #expect(context.model.removeAddedMCPServer(candidateID: mine.id) == nil)

        #expect(context.signIns.isSignedIn(address))
    }

    // MARK: Signing in and out

    @Test("A server that wants a sign-in says so, and its tools arrive Not Shared once the owner signs in")
    func signingIn() async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        let model = context.model
        context.service.update { $0.signIn = .required }
        let added = try await context.add()
        #expect(added.needsSignIn)
        #expect(model.tools.isEmpty)
        #expect(model.signInState(of: added) == .none)

        try await context.signIn(to: added)

        let candidate = try #require(model.localMCPScanState.candidate(id: added.id))
        #expect(!candidate.needsSignIn)
        #expect(context.toolIDs == ["notes_create", "notes_search"])
        #expect(model.tools.allSatisfy { !model.isToolExposed($0) })
        #expect(model.signInState(of: candidate) == .signedIn(renewsAutomatically: true))
        model.keepSignInsFresh = false
        #expect(model.signInState(of: candidate) == .signedIn(renewsAutomatically: false))
    }

    @Test("A service that won't register MacRemote sends the owner to Sign-In Options…")
    func needsTheOwnersApp() async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        context.service.update {
            $0.signIn = .required
            $0.registers = false
        }
        let candidate = try await context.add()

        context.model.signInToMCPServer(candidateID: candidate.id)
        #expect(await eventually { context.model.mcpSignInServerID == nil })

        // The server's page puts the Sign-In Options… button beside a message
        // that names it.
        let message = try #require(context.model.mcpSignInErrorMessage)
        #expect(message == MCPUpstreamOAuthError.needsOwnClient.localizedDescription)
        #expect(ServerProblemNote.namesSignInOptions(message))
    }

    @Test("What a server said about its sign-in stays on its page when the configs are read again")
    func rescanKeepsWhatTheServerSaid() async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        let model = context.model
        context.service.update { $0.key = (header: "authorization", value: "Bearer first-key") }
        var options = MCPServerSignInOptions()
        options.method = .apiKey
        options.apiKey = "first-key"
        let candidate = try await context.add(signIn: options)
        func shown() -> LocalMCPServerCandidate? { model.localMCPScanState.candidate(id: candidate.id) }

        context.service.update { $0.key?.value = "Bearer second-key" }
        context.makeChecksDue()
        model.queueRemoteToolChecks()
        await context.settle()
        let refused = "Notes refused the saved API key. Update it in Sign-In Options…"
        #expect(shown()?.probeError == refused)
        // Another app saved its config, so activation reads them all again.
        await model.rescanAfterAddedServerListChange()
        model.checkMCPServer(candidateID: candidate.id)
        await context.settle()
        #expect(shown()?.probeError == refused)

        // The owner's new way in is another matter, also while it can't be tried.
        context.service.update { $0.isOffline = true }
        options.apiKey = "second-key"
        #expect(model.changeMCPServerSignInOptions(candidateID: candidate.id, to: options) == nil)
        #expect(shown()?.probeError == nil)
        #expect(await eventually { shown()?.probeError?.hasPrefix("MacRemote can't reach Notes.") == true })

        let open = try RemoteContext()
        defer { open.tearDown() }
        let free = try await open.add()
        open.model.noteSignInRequired(by: try #require(open.model.tool(id: "notes_search")))
        await open.model.rescanAfterAddedServerListChange()
        #expect(open.model.localMCPScanState.candidate(id: free.id)?.needsSignIn == true)
    }

    @Test("A sign-in the last scan missed is used, so the tools it opened stay")
    func importLooksUpTheSignIn() async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        let model = context.model
        context.service.update { $0.signIn = .optional }
        let candidate = try await context.add()
        #expect(!candidate.usesUpstreamOAuth)
        // The reply arrived while that scan was running.
        try context.signIns.save(context.service.signIn(expiresIn: 3600), for: context.service.url)

        model.importLocalMCPServer(candidateID: candidate.id, intent: .update)
        await context.settle()

        #expect(context.toolIDs == ["notes_create", "notes_search"])
        #expect(model.localMCPScanState.candidate(id: candidate.id)?.usesUpstreamOAuth == true)
    }

    @Test("Signing out works offline and keeps the tools, and Refresh then asks for a sign-in, not the server")
    func signingOutOffline() async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        let model = context.model
        // Like Hugging Face: without a sign-in it lists other, fewer tools.
        context.service.update { $0.signIn = .optional }
        let candidate = try await context.add()
        #expect(context.toolIDs == ["notes_search"])
        try await context.signIn(to: candidate)
        #expect(context.toolIDs == ["notes_create", "notes_search"])
        context.service.update { $0.isOffline = true }

        model.signOutOfMCPServer(candidateID: candidate.id)

        #expect(!context.signIns.isSignedIn(context.service.url))
        #expect(model.localMCPScanState.candidate(id: candidate.id)?.needsSignIn == true)
        context.service.update { $0.isOffline = false }
        // A relaunch knows it too: nothing but the tools remembers the sign-in.
        await model.rescanAfterAddedServerListChange()
        context.makeChecksDue()
        model.queueRemoteToolChecks()
        model.importLocalMCPServer(candidateID: candidate.id, intent: .update)
        await context.settle()
        #expect(context.service.count(of: "tools/list") == 2)
        #expect(context.toolIDs == ["notes_create", "notes_search"])
        #expect(model.localMCPScanState.candidate(id: candidate.id)?.needsSignIn == true)
    }

    @Test("Sign-In Options… never shows a secret, keeps one left empty, and signs out the old way in")
    func changingSignInOptions() async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        let model = context.model
        let url = context.service.url
        context.service.update { $0.signIn = .required }
        let candidate = try await context.add()
        try await context.signIn(to: candidate)
        #expect(model.setToolEnabled(id: "notes_search", enabled: true) == nil)

        // From a sign-in to a key.
        var options = model.mcpServerSignInOptions(candidateID: candidate.id)
        #expect(options == MCPServerSignInOptions())
        options.method = .apiKey
        #expect(options.problem == .apiKeyMissing)
        #expect(model.changeMCPServerSignInOptions(candidateID: candidate.id, to: options) == "Enter the API key.")
        #expect(context.signIns.isSignedIn(url))
        options.apiKey = "key-1"
        context.service.update { $0.key = (header: "authorization", value: "Bearer key-1") }
        #expect(model.changeMCPServerSignInOptions(candidateID: candidate.id, to: options) == nil)
        #expect(!context.signIns.isSignedIn(url))
        #expect(await eventually { model.tools.allSatisfy { $0.mcpBridge?.headers == [.savedAPIKey(named: "Authorization")] } })
        #expect(await eventually { context.service.revoked.count == 2 })
        #expect(model.tool(id: "notes_search").map(model.isToolExposed) == true)

        // Another header, with the key left empty.
        await context.settle()
        options = model.mcpServerSignInOptions(candidateID: candidate.id)
        #expect(options.method == .apiKey && options.hasSavedAPIKey && options.apiKey.isEmpty)
        #expect(options.problem == nil)
        options.apiKeyHeader = "X-API-Key"
        options.apiKeyPrefix = ""
        context.service.update { $0.key = (header: "x-api-key", value: "key-1") }
        #expect(model.changeMCPServerSignInOptions(candidateID: candidate.id, to: options) == nil)
        #expect(await eventually { model.tools.allSatisfy { $0.mcpBridge?.headers == [.savedAPIKey(named: "X-API-Key")] } })
        await context.settle()
        #expect(model.localMCPScanState.candidate(id: candidate.id)?.probeError == nil)

        // Back to Automatic: the key is gone, and its tools wait for a sign-in.
        context.service.update { $0.key = nil }
        #expect(model.changeMCPServerSignInOptions(candidateID: candidate.id, to: MCPServerSignInOptions()) == nil)
        #expect(try context.access.access(for: url) == nil)
        #expect(await eventually { model.localMCPScanState.candidate(id: candidate.id)?.needsSignIn == true })
        #expect(context.toolIDs == ["notes_create", "notes_search"])
    }

    @Test("A server switched to a key it refuses shows that, and never asks for the old sign-in")
    func refusedKeyAfterASignIn() async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        let model = context.model
        context.service.update { $0.signIn = .required }
        let candidate = try await context.add()
        try await context.signIn(to: candidate)
        var options = MCPServerSignInOptions()
        options.method = .apiKey
        options.apiKey = "wrong"
        context.service.update { $0.key = (header: "authorization", value: "Bearer right") }

        #expect(model.changeMCPServerSignInOptions(candidateID: candidate.id, to: options) == nil)
        func shown() -> LocalMCPServerCandidate? { model.localMCPScanState.candidate(id: candidate.id) }
        #expect(await eventually { shown()?.probeError != nil })
        // An app calls a tool that was imported with the sign-in.
        let tool = try #require(model.tool(id: "notes_search"))
        model.noteSignInRequired(by: tool)

        #expect(tool.mcpBridge?.headers == [.upstreamOAuthAuthorization])
        #expect(!model.needsSignIn(shown(), serverURL: context.service.url, toolsUseSignIn: true))
        #expect(shown()?.probeError == "Notes refused the saved API key. Update it in Sign-In Options…")
        #expect(shown().map(model.signInState(of:)) == .apiKeySaved)
    }

    @Test("A server whose sign-in the Keychain won't open shows neither Signed In nor Sign-in Required")
    func lockedSignInOnThePage() async throws {
        let keychain = InMemoryKeychainSecretStore()
        let context = try RemoteContext(signInKeychain: keychain)
        defer { context.tearDown() }
        let (model, url) = (context.model, context.service.url)
        context.service.update { $0.signIn = .required }
        try MCPUpstreamOAuthStore(keychain: keychain).save(context.service.signIn(expiresIn: 3600), for: url)
        keychain.setLocked(true, account: MCPUpstreamOAuthStore.account(for: url))

        let candidate = try await context.add()

        #expect(!model.isMCPServerSignedIn(serverURL: url))
        #expect(!model.needsSignIn(candidate, serverURL: url, toolsUseSignIn: true))
        keychain.setLocked(false, account: MCPUpstreamOAuthStore.account(for: url))
        #expect(model.isMCPServerSignedIn(serverURL: url))
    }

    @Test("An empty secret keeps the saved one only for the same app")
    func savedSecretBelongsToItsApp() throws {
        let saved = MCPServerAccess.ownClient(.init(clientID: "app-1", clientSecret: "secret-1", scopes: ["read", "write"]))
        var options = MCPServerSignInOptions(saved: saved, apiKeyHeader: nil)
        #expect(options.method == .ownApp && options.hasSavedClientSecret && options.clientSecret.isEmpty)
        #expect(options.permissions == "read write")
        #expect(try options.access(replacing: saved) == saved)

        options.clientID = "app-2"
        options.permissions = " "
        #expect(try options.access(replacing: saved) == .ownClient(.init(clientID: "app-2", clientSecret: nil, scopes: nil)))
        options.clientID = " "
        #expect(throws: AddedMCPServers.Problem.clientIDMissing) { try options.access(replacing: saved) }
    }

    @Test("A tool call refused for want of a sign-in marks its server Sign-in Required")
    func refusedCallMarksTheServer() async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        let model = context.model
        let service = context.service
        // Tool calls use the app's own network session, so this one is on
        // loopback. Like Google, it lists its tools to anyone.
        service.update { $0.signIn = .forCalls }
        let local = try service.onLoopback()
        let candidate = try await context.add(url: "http://127.0.0.1:\(local.port)/mcp")
        #expect(!candidate.needsSignIn)

        _ = try await model.toolSurfaceRuntime.execute(toolID: "notes_search")
        _ = try await model.toolSurfaceRuntime.execute(toolID: "notes_search")

        #expect(await eventually { model.localMCPScanState.candidate(id: candidate.id)?.needsSignIn == true })
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.logs.count { $0.message.contains("refused a tool call") } == 1)
    }

    @Test("A tool call that finds the sign-in ended shows Sign-in Required, not Signed in", arguments: [true, false])
    func endedSignInShowsOnThePage(hasRefreshToken: Bool) async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        let model = context.model
        let service = context.service
        service.update { $0.signIn = .required }
        let local = try service.onLoopback()
        let origin = "http://127.0.0.1:\(local.port)"
        var signIn = service.signIn(expiresIn: 3600)
        signIn.tokenEndpoint = "\(origin)/token"
        if !hasRefreshToken {
            signIn.refreshToken = nil
        }
        try context.signIns.save(signIn, for: "\(origin)/mcp")
        let candidate = try await context.add(url: "\(origin)/mcp")
        #expect(context.toolIDs == ["notes_create", "notes_search"])
        signIn.expiresAt = Date()
        try context.signIns.save(signIn, for: "\(origin)/mcp")
        service.update { $0.renews = false }

        _ = try await model.toolSurfaceRuntime.execute(toolID: "notes_search")
        _ = try await model.toolSurfaceRuntime.execute(toolID: "notes_search")

        #expect(await eventually { model.localMCPScanState.candidate(id: candidate.id)?.needsSignIn == true })
        #expect(model.signInState(of: candidate) == .none)
        #expect(local.requests.count { $0.path == "/token" } == (hasRefreshToken ? 1 : 0))
    }

    // MARK: Keep Sign-Ins Fresh

    @Test("Keep Sign-Ins Fresh is on until the owner turns it off, and renews only while it is on", arguments: [true, false])
    func renewing(isOn: Bool) async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        context.service.update { $0.signIn = .required }
        try context.signIns.save(context.service.signIn(expiresIn: 60), for: context.service.url)
        _ = try await context.add()
        #expect(context.model.keepSignInsFresh)
        if !isOn {
            context.model.keepSignInsFresh = false
        }
        #expect(makeTestAppModel(
            userDefaults: context.defaults,
            toolStore: ToolRegistryStore(fileURL: context.toolsURL)
        ).keepSignInsFresh == isOn)

        context.model.startKeepingSignInsFresh()

        let renewed = { context.signIns.credential(for: context.service.url)?.refreshToken == "refresh-2" }
        if isOn {
            #expect(await eventually(renewed))
        } else {
            try await Task.sleep(for: .milliseconds(300))
            #expect(!renewed())
        }
    }

    /// The service has ended the old tokens by the time it answers.
    @Test("Quitting waits for a renewal on its way, so its new tokens are saved")
    func quittingDuringARenewal() async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        context.service.update { $0.signIn = .required }
        try context.signIns.save(context.service.signIn(expiresIn: 60), for: context.service.url)
        _ = try await context.add()
        context.service.update { $0.tokenDelay = 0.5 }
        context.model.startKeepingSignInsFresh()
        #expect(await eventually { context.service.requests.contains { $0.path == "/token" } })
        #expect(context.signIns.credential(for: context.service.url)?.refreshToken == "refresh-1")

        context.model.prepareForConfirmedQuit()

        #expect(context.signIns.credential(for: context.service.url)?.refreshToken == "refresh-2")
        #expect(context.model.signInRefresherTask?.isCancelled == true)
    }

    @Test("A refused renewal shows Sign-in Required and logs one line")
    func refusedRenewal() async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        let model = context.model
        context.service.update { $0.signIn = .required }
        try context.signIns.save(context.service.signIn(expiresIn: 60), for: context.service.url)
        let candidate = try await context.add()
        #expect(!model.tools.isEmpty)
        context.service.update { $0.renews = false }

        model.startKeepingSignInsFresh()

        #expect(await eventually { model.localMCPScanState.candidate(id: candidate.id)?.needsSignIn == true })
        #expect(model.logs.count { $0.level != .info } == 1)
        #expect(context.toolIDs == ["notes_create", "notes_search"])
    }
}

/// Here because this suite is serialized and also listens at the one fixed
/// reply address an owner's app uses.
extension MCPUpstreamOAuthTests {
    @MainActor
    @Test func signInUsesTheOwnersAppSavedForTheServer() async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        context.service.update {
            $0.signIn = .required
            $0.registers = false
        }
        var signIn = MCPServerSignInOptions()
        signIn.method = .ownApp
        signIn.clientID = "own-app"
        signIn.clientSecret = "own-secret"
        signIn.permissions = "notes.read"
        let candidate = try await context.add(signIn: signIn)

        try await context.signIn(to: candidate)

        #expect(context.signIns.credential(for: context.service.url)?.clientID == "own-app")
        #expect(context.service.approvals.first?.contains("scope=notes.read") == true)
        // The app now keeps to the service it signed in at.
        guard case .ownClient(let kept)? = try context.access.access(for: context.service.url) else {
            Issue.record("the owner's app is gone")
            return
        }
        #expect(kept.signInService == MCPUpstreamOAuthOwnClient.signInService(of: context.service.url))
        #expect(context.toolIDs == ["notes_create", "notes_search"])
    }

    /// Saving Sign-In Options without a change keeps the sign-in. It clears
    /// where the app first signed in, which is how the owner moves an app.
    @MainActor
    @Test func savingUnchangedSignInOptionsKeepsTheSignIn() async throws {
        let context = try RemoteContext()
        defer { context.tearDown() }
        context.service.update {
            $0.signIn = .required
            $0.registers = false
        }
        var signIn = MCPServerSignInOptions()
        signIn.method = .ownApp
        signIn.clientID = "own-app"
        signIn.clientSecret = "own-secret"
        let candidate = try await context.add(signIn: signIn)
        try await context.signIn(to: candidate)

        let unchanged = context.model.mcpServerSignInOptions(candidateID: candidate.id)
        #expect(unchanged.canReplace(unchanged))
        #expect(context.model.changeMCPServerSignInOptions(candidateID: candidate.id, to: unchanged) == nil)

        #expect(context.signIns.isSignedIn(context.service.url))
        await context.settle()
        #expect(context.signIns.isSignedIn(context.service.url))
        guard case .ownClient(let saved)? = try context.access.access(for: context.service.url) else {
            Issue.record("the owner's app is gone")
            return
        }
        #expect(saved.clientSecret == "own-secret" && saved.signInService == nil)
    }
}

// MARK: - Helpers

/// A model over a temporary home, tool store, and Keychain, whose network is
/// one made-up service.
@MainActor
private struct RemoteContext {
    let service = RemoteService()
    let root: URL
    let home: URL
    let toolsURL: URL
    let suiteName: String
    let defaults: UserDefaults
    let signIns: MCPUpstreamOAuthStore
    let access: MCPServerAccessStore
    let model: AppModel

    init(
        accessKeychain: InMemoryKeychainSecretStore = InMemoryKeychainSecretStore(),
        signInKeychain: InMemoryKeychainSecretStore = InMemoryKeychainSecretStore()
    ) throws {
        signIns = MCPUpstreamOAuthStore(keychain: signInKeychain)
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        toolsURL = root.appendingPathComponent("tools.json")
        suiteName = "MacRemoteRemoteMCPTests.\(UUID().uuidString)"
        defaults = try #require(TestDefaults.suite(suiteName))
        access = MCPServerAccessStore(keychain: accessKeychain)
        let session = PrivateNetworkSession.make(protocolClasses: [RemoteServiceProtocol.self])
        model = makeTestAppModel(
            userDefaults: defaults,
            toolStore: ToolRegistryStore(fileURL: toolsURL),
            localMCPScanner: LocalMCPScanner(
                homeDirectory: home,
                urlSession: session,
                executablePath: { _ in nil },
                oauthStore: signIns,
                accessStore: access
            ),
            upstreamOAuthStore: signIns,
            upstreamOAuthClient: MCPUpstreamOAuthClient(
                urlSession: session,
                store: signIns,
                openURL: { [service] in await service.approve($0) },
                signInTimeout: 10
            ),
            mcpServerAccessStore: access
        )
    }

    func tearDown() {
        model.signInRefresherTask?.cancel()
        service.release()
        TestDefaults.suite(suiteName)?.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
    }

    var toolIDs: [String] { model.tools.map(\.id).sorted() }

    /// Adds the service and waits for the import to end.
    func add(
        url: String? = nil,
        name: String = "Notes",
        signIn: MCPServerSignInOptions = .init()
    ) async throws -> LocalMCPServerCandidate {
        model.addedMCPServerCandidateID = nil
        #expect(model.addMCPServer(name: name, server: .address(url ?? service.url), signIn: signIn) == nil)
        #expect(await eventually { model.addedMCPServerCandidateID != nil })
        await settle()
        let id = try #require(model.addedMCPServerCandidateID)
        return try #require(model.localMCPScanState.candidate(id: id))
    }

    func signIn(to candidate: LocalMCPServerCandidate) async throws {
        model.signInToMCPServer(candidateID: candidate.id)
        #expect(await eventually { model.mcpSignInServerID == nil })
        #expect(model.mcpSignInErrorMessage == nil)
        await settle()
    }

    func settle() async {
        #expect(await eventually {
            !model.localMCPScanState.candidates.contains { model.hasPendingImport(candidateID: $0.id) }
                && model.localMCPCheckingServerID == nil
        })
    }

    func makeChecksDue() {
        model.remoteToolCheckDates = model.remoteToolCheckDates.mapValues { $0.addingTimeInterval(-61 * 60) }
    }
}

/// Polls until `condition` holds, for up to about ten seconds.
@MainActor
private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<1_000 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

/// One service on another computer: an MCP server with its own sign-in, at a
/// host no other test uses.
private final class RemoteService: @unchecked Sendable {
    enum SignIn {
        case none
        case required
        /// Lists only `search` without one.
        case optional
        /// Lists its tools to anyone, and refuses their calls.
        case forCalls
    }

    struct State {
        /// Name and description.
        var tools = ["search": "Searches notes.", "create": "Creates a note."]
        var signIn = SignIn.none
        /// Accepted instead of a sign-in; with neither, anyone gets in.
        var key: (header: String, value: String)?
        var registers = true
        var renews = true
        var declaresSkills = false
        var holdsToolList = false
        var isOffline = false
        var tokenDelay: TimeInterval = 0
        /// The newest tokens end in this number.
        var issued = 0
    }

    struct Request: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data

        var rpc: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] }
        var form: [String: String] {
            var components = URLComponents()
            components.percentEncodedQuery = String(decoding: body, as: UTF8.self)
            return Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
        }
    }

    let host = "\(UUID().uuidString.lowercased()).remote.test"
    var url: String { "https://\(host)/mcp" }

    private let lock = NSLock()
    private var state = State()
    private var received: [Request] = []
    private var openedPages: [String] = []
    private var held: [@Sendable () -> Void] = []

    init() { RemoteServiceProtocol.register(self) }

    func update(_ change: (inout State) -> Void) { lock.withLock { change(&state) } }
    var requests: [Request] { lock.withLock { received } }
    var approvals: [String] { lock.withLock { openedPages } }
    var revoked: [String?] { requests.filter { $0.path == "/revoke" }.map { $0.form["token"] } }
    func count(of rpcMethod: String) -> Int { requests.count { $0.rpc["method"] as? String == rpcMethod } }

    /// Lets every held tool list answer, and holds no more.
    func release() {
        let waiting = lock.withLock {
            state.holdsToolList = false
            defer { held = [] }
            return held
        }
        waiting.forEach { $0() }
    }

    /// A sign-in this service accepts, made earlier.
    func signIn(expiresIn seconds: TimeInterval) -> MCPUpstreamOAuthCredential {
        update { $0.issued = 1 }
        return MCPUpstreamOAuthCredential(
            issuer: "https://\(host)",
            tokenEndpoint: "https://\(host)/token",
            clientID: "registered",
            accessToken: "token-1",
            refreshToken: "refresh-1",
            expiresAt: Date().addingTimeInterval(seconds),
            signedInAt: Date()
        )
    }

    /// The owner approves the page MacRemote opened in the browser.
    func approve(_ page: URL) async {
        lock.withLock { openedPages.append(page.absoluteString) }
        let query = URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let redirect = query.first(where: { $0.name == "redirect_uri" })?.value,
              var reply = URLComponents(string: redirect) else { return }
        reply.queryItems = [URLQueryItem(name: "code", value: "code")] + query.filter { $0.name == "state" }
        _ = try? await PrivateNetworkSession.make().data(from: reply.url!)
    }

    /// Records the request, then answers it, or nil while offline.
    func receive(_ request: Request, reply: @escaping @Sendable ((status: Int, body: String)?) -> Void) {
        let answer: @Sendable () -> Void = { [self] in reply(answer(to: request, origin: "https://\(host)")) }
        let action: (@Sendable () -> Void)? = lock.withLock {
            received.append(request)
            if state.isOffline { return { reply(nil) } }
            if request.path == "/token", state.tokenDelay > 0 {
                let delay = state.tokenDelay
                return { DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: answer) }
            }
            guard state.holdsToolList, request.rpc["method"] as? String == "tools/list" else { return answer }
            held.append(answer)
            return nil
        }
        action?()
    }

    /// The same service on this Mac. Tool calls use the app's own network
    /// session, which a test can't replace.
    func onLoopback() throws -> LoopbackHTTPServer {
        try LoopbackHTTPServer { [self] request in
            let reply = answer(
                to: .init(method: request.method, path: request.path, headers: request.headers, body: Data(request.body.utf8)),
                origin: "http://\(request.headers["host"] ?? "")"
            )
            return .init(status: reply.status, headers: ["Content-Type": "application/json"], body: reply.body)
        }
    }

    func answer(to request: Request, origin: String) -> (status: Int, body: String) {
        lock.withLock {
            switch request.path {
            case "/.well-known/oauth-authorization-server" where state.signIn != .none:
                let registration = state.registers ? #""registration_endpoint":"\#(origin)/register","# : ""
                return (200, #"{"issuer":"\#(origin)","authorization_endpoint":"\#(origin)/authorize","token_endpoint":"\#(origin)/token","revocation_endpoint":"\#(origin)/revoke",\#(registration)"code_challenge_methods_supported":["S256"],"grant_types_supported":["authorization_code","refresh_token"]}"#)
            case "/register":
                return (201, #"{"client_id":"registered"}"#)
            case "/token":
                if request.form["grant_type"] == "refresh_token", !state.renews {
                    return (400, #"{"error":"invalid_grant"}"#)
                }
                state.issued += 1
                return (200, #"{"access_token":"token-\#(state.issued)","refresh_token":"refresh-\#(state.issued)","expires_in":3600,"token_type":"Bearer"}"#)
            case "/revoke":
                return (200, "{}")
            case "/mcp" where request.method == "POST":
                return rpcAnswer(to: request)
            default:
                return (404, "")
            }
        }
    }

    private func rpcAnswer(to request: Request) -> (status: Int, body: String) {
        let headers = Dictionary(request.headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { $1 })
        let method = request.rpc["method"] as? String ?? ""
        let hasSignIn = state.issued > 0 && headers["authorization"] == "Bearer token-\(state.issued)"
        let isIn = state.key.map { headers[$0.header] == $0.value }
            ?? (hasSignIn || state.signIn == .none || state.signIn == .optional || (state.signIn == .forCalls && method != "tools/call"))
        guard isIn else { return (401, "") }
        let result: String
        switch method {
        case "server/discover":
            let extensions = state.declaresSkills ? #","resources":{},"extensions":{"io.modelcontextprotocol/skills":{}}"# : ""
            result = #"{"resultType":"complete","supportedVersions":["2026-07-28"],"capabilities":{"tools":{}\#(extensions)}}"#
        case "tools/list":
            let listed = state.tools.filter { $0.key == "search" || hasSignIn || state.signIn != .optional }
            let tools = listed.sorted { $0.key < $1.key }.map {
                #"{"name":"\#($0.key)","description":"\#($0.value)","inputSchema":{"type":"object"}}"#
            }
            result = #"{"resultType":"complete","tools":[\#(tools.joined(separator: ","))]}"#
        case "skills/list":
            return (500, "")
        default:
            result = #"{"resultType":"complete","content":[]}"#
        }
        return (200, #"{"jsonrpc":"2.0","id":"\#(request.rpc["id"] as? String ?? "")","result":\#(result)}"#)
    }
}

/// Answers for every `RemoteService` host, so nothing reaches the network.
private final class RemoteServiceProtocol: URLProtocol, @unchecked Sendable {
    private struct WeakService { weak var service: RemoteService? }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var services: [String: WeakService] = [:]

    static func register(_ service: RemoteService) {
        lock.withLock { services[service.host] = WeakService(service: service) }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host?.hasSuffix(".remote.test") == true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host,
              let service = Self.lock.withLock({ Self.services[host]?.service }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        service.receive(RemoteService.Request(
            method: request.httpMethod ?? "GET",
            path: url.path,
            headers: request.allHTTPHeaderFields ?? [:],
            body: request.httpBody ?? request.httpBodyStream.map(Self.read) ?? Data()
        )) { [self] reply in
            guard let reply else {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            let response = HTTPURLResponse(
                url: url,
                statusCode: reply.status,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
            data.append(buffer, count: count)
        }
        return data
    }
}
