import Foundation
import Testing
@testable import MacRemote

/// SPEC D96: per-app access and nicknames.
struct AppAccessTests {
    /// Switching between "gets new tools" and "only what I pick" changes
    /// nothing the app sees today, only what happens to tools shared later.
    @Test func switchingModesKeepsTodaysViewAndChangesOnlyNewTools() {
        var access = AppAccess.everything
        access.setTool("setapp", visible: false)
        #expect(!access.seesTool("setapp") && access.seesTool("notes"))

        access.setSeesNewItems(false, toolIDs: ["setapp", "notes"], skillIDs: ["deploy"])
        #expect(!access.seesTool("setapp") && access.seesTool("notes"))
        #expect(access.seesSkill("deploy"))
        #expect(!access.seesTool("shared-later"))

        access.setSeesNewItems(true, toolIDs: ["setapp", "notes"], skillIDs: ["deploy"])
        #expect(!access.seesTool("setapp") && access.seesTool("notes"))
        #expect(access.seesTool("shared-later"))
    }

    /// Turning "Gets ones you share later" off freezes only what is shared
    /// now. A tool shared afterwards stays hidden from that app.
    @MainActor
    @Test func aToolSharedAfterTurningOffNewItemsStaysHidden() throws {
        let suite = "AppAccessTests.\(UUID().uuidString)"
        let defaults = try #require(TestDefaults.suite(suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("app-access-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = makeTestAppModel(
            userDefaults: defaults,
            toolStore: ToolRegistryStore(fileURL: folder.appendingPathComponent("tools.json"))
        )
        let tools = SkillToolCatalog.builtInTools.filter { !$0.refusesAlwaysAllow }
        let (sharedNow, sharedLater) = (try #require(tools.first), try #require(tools.last))
        #expect(sharedNow.id != sharedLater.id)
        #expect(model.setToolEnabled(id: sharedNow.id, enabled: true) == nil)
        let app = ConnectedClient(
            id: "client-1", trustID: "trust-1", name: "Claude Code", redirectURIs: [],
            issuer: nil, resource: nil, scopes: ["mcp"],
            createdAt: Date(timeIntervalSince1970: 1), lastAuthorizedAt: Date(timeIntervalSince1970: 2),
            activeAccessTokens: 1, activeRefreshTokens: 1
        )

        model.setSeesNewItems(false, for: app)
        #expect(model.setToolEnabled(id: sharedLater.id, enabled: true) == nil)

        #expect(model.access(for: app).seesTool(sharedNow.id))
        #expect(!model.access(for: app).seesTool(sharedLater.id))
    }

    @Test func storeKeepsOnlyAppsThatDifferFromTheDefaultAndSurvivesRelaunch() throws {
        let suite = "MacRemoteTests.\(UUID().uuidString)"
        let defaults = try #require(TestDefaults.suite(suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = AppAccessStore(userDefaults: defaults)
        store.update("worker") { $0.setTool("setapp", visible: false) }
        store.update("admin") { $0.nickname = "  Claude Admin  " }
        store.update("plain") { $0.nickname = "   " }
        #expect(Set(store.snapshot().keys) == ["worker", "admin"])

        let reloaded = AppAccessStore(userDefaults: defaults)
        #expect(reloaded.access(for: "admin").nickname == "Claude Admin")
        #expect(!reloaded.access(for: "worker").seesTool("setapp"))
        #expect(reloaded.access(for: "stranger") == .everything)

        reloaded.update("worker") { $0.setTool("setapp", visible: true) }
        #expect(reloaded.snapshot()["worker"] == nil)
    }

    /// Unnamed apps that sent the same name are numbered by first
    /// connection; a nickname replaces the number for that app alone.
    @Test func duplicateNamesAreNumberedUntilRenamed() {
        func client(_ id: String, _ name: String, minutes: Double) -> ConnectedClient {
            ConnectedClient(
                id: id, trustID: "trust-\(id)", name: name, redirectURIs: [], issuer: nil, resource: nil,
                scopes: [], createdAt: Date(timeIntervalSince1970: minutes * 60), lastAuthorizedAt: .now,
                activeAccessTokens: 1, activeRefreshTokens: 1
            )
        }
        let clients = [
            client("c", "Claude Code", minutes: 3),
            client("a", "Claude Code", minutes: 1),
            client("g", "ChatGPT", minutes: 2),
            client("b", "Claude Code", minutes: 2)
        ]
        var access = AppAccess.everything
        access.nickname = "Claude Admin"

        let named = AppModel.namingClients(clients, access: ["trust-a": access])
        #expect(named.map(\.displayName) == ["Claude Code 3", "Claude Admin", "ChatGPT", "Claude Code 2"])
        #expect(named.map(\.name) == clients.map(\.name))
    }
}

extension AppAccessTests {
    @MainActor
    @Test func selectiveFirstShareAndSplitServer() throws {
        let suite = "MacRemoteSharingTests.\(UUID().uuidString)"
        let defaults = try #require(TestDefaults.suite(suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = makeTestAppModel(userDefaults: defaults,
            toolStore: ToolRegistryStore(fileURL: folder.appendingPathComponent("tools.json")))
        func client(_ name: String) -> ConnectedClient {
            ConnectedClient(id: name, trustID: "trust-" + name, name: name, redirectURIs: [],
                issuer: nil, resource: nil, scopes: ["mcp"], createdAt: .now, lastAuthorizedAt: .now,
                activeAccessTokens: 1, activeRefreshTokens: 1)
        }
        let a = client("Cobots"), b = client("Claude")
        model.connectedClients = [a, b]
        let tools = SkillToolCatalog.builtInTools.filter { !$0.asksBeforeRunning }
        let first = try #require(tools.first), last = try #require(tools.last)
        #expect(first.id != last.id)
        #expect(model.setToolsEnabled(ids: [first.id, last.id], enabled: false).isEmpty)
        #expect(model.share([first], with: .selected([a.trustID])).isEmpty)
        #expect(model.appSharing(first, with: a))
        #expect(!model.appSharing(first, with: b))
        let later = AppAccessStore(userDefaults: defaults).access(for: "later")
        #expect(!later.seesTool(first.id))
        #expect(model.audience(for: [first, last]) == nil)
        #expect(model.share([last], with: .selected([b.trustID])).isEmpty)
        #expect(model.audience(for: [first, last]) == nil)
        #expect(model.appSharing(last, with: b))
        #expect(!model.appSharing(last, with: a))
        #expect(model.share([first, last], with: .all).isEmpty)
        #expect(model.audience(for: [first, last]) == .all)

        // A restricted sign-in leaves one current recipient on both rows.
        // Only a hand-picked list excludes the next connection.
        model.applyNewAppSetup(NewAppSetup(start: .onlyChosen), trustID: b.trustID)
        #expect(model.share([last], with: .selected([a.trustID])).isEmpty)
        #expect(model.audience(for: first) != model.audience(for: last))
        #expect(model.audience(for: [first, last]) == nil)
        #expect(model.appAccessStore.access(for: "later").seesTool(first.id))
        #expect(!model.appAccessStore.access(for: "later").seesTool(last.id))
        model.applyNewAppSetup(NewAppSetup(start: .onlyChosen), trustID: a.trustID)
        #expect(model.audience(for: first) == .selected([], includesNew: true))
        #expect(model.share([first, last], with: .off).isEmpty)
        #expect(model.audience(for: [first, last]) == .off)

        let editing = try #require(FileTransferToolCatalog.builtInTools.first { $0.asksBeforeRunning && !$0.refusesAlwaysAllow })
        #expect(model.share([editing], with: .all).isEmpty)
        model.setToolAlwaysAllowed(true, toolID: editing.id, clientID: b.id, clientTrustID: b.trustID)
        #expect(model.clientToolPermissionSnapshot[b.trustID]?.contains(editing.id) == true)
        #expect(model.share([editing], with: .selected([a.trustID])).isEmpty)
        #expect(model.clientToolPermissionSnapshot[b.trustID]?.contains(editing.id) != true)
        #expect(model.share([editing], with: .all).isEmpty)
        #expect(model.clientToolPermissionSnapshot[b.trustID]?.contains(editing.id) != true)

        let skill = try #require(Skill.builtIn)
        #expect(model.setSkillShared(skill, isShared: false) == nil)
        #expect(model.setSkillShared(skill, isShared: true, audience: .selected([b.trustID])) == nil)
        #expect(model.appSharing(skill, with: b))
        #expect(!model.appSharing(skill, with: a))
        #expect(!model.appAccessStore.access(for: "later").seesSkill(skill.id))
    }
}
