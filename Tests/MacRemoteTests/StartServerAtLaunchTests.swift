import Foundation
import Testing
@testable import MacRemote

/// D100: Start Server at Launch brings the local server, and with it the
/// tailnet address, back after a relaunch, and says so when it can't.
@MainActor
struct StartServerAtLaunchTests {
    private let suite = "MacRemoteTests.StartServerAtLaunch.\(UUID().uuidString)"
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("start-at-launch-\(UUID().uuidString)")

    private func makeModel() throws -> AppModel {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return makeTestAppModel(
            userDefaults: try #require(TestDefaults.suite(suite)),
            toolStore: ToolRegistryStore(fileURL: folder.appendingPathComponent("tools.json"))
        )
    }

    @Test func aRelaunchStartsTheServerWhenTheSettingIsOn() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try makeModel()
        first.hasCompletedWelcome = true
        let tool = try #require(SkillToolCatalog.builtInTools.first)
        #expect(first.setToolEnabled(id: tool.id, enabled: true) == nil)
        first.setStartServerAtLaunch(true)

        let relaunched = try makeModel()
        #expect(relaunched.startServerAtLaunch)
        await relaunched.startServerAtLaunchIfEnabled()
        defer { relaunched.stopLocalServer() }

        #expect(relaunched.serverStatus.isRunning)
        #expect(!relaunched.logs.contains { $0.message.contains("didn't run") })
    }

    /// An app on this Mac was given the local address, port included.
    @Test func aRelaunchKeepsTheLocalAddress() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var addresses: [URL?] = []
        for _ in 0..<2 {
            let model = try makeModel()
            model.hasCompletedWelcome = true
            let tool = try #require(SkillToolCatalog.builtInTools.first)
            #expect(model.setToolEnabled(id: tool.id, enabled: true) == nil)
            model.setStartServerAtLaunch(true)
            await model.startServerAtLaunchIfEnabled()
            addresses.append(model.localServerURL)
            model.stopLocalServer()
        }

        #expect(addresses[0] != nil)
        #expect(addresses[0] == addresses[1])
    }

    @Test func nothingStartsBeforeWelcomeIsFinishedOrWithTheSettingOff() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try makeModel()
        let tool = try #require(SkillToolCatalog.builtInTools.first)
        #expect(model.setToolEnabled(id: tool.id, enabled: true) == nil)

        await model.startServerAtLaunchIfEnabled()
        #expect(model.serverStatus == .stopped)

        model.setStartServerAtLaunch(true)
        await model.startServerAtLaunchIfEnabled()
        #expect(model.serverStatus == .stopped)
    }

    /// Nobody may be at the Mac, so a start that fails is reported once.
    @Test func aServerThatCannotStartIsReported() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try makeModel()
        model.hasCompletedWelcome = true
        model.setStartServerAtLaunch(true)

        await model.startServerAtLaunchIfEnabled()

        #expect(!model.serverStatus.isRunning)
        #expect(model.logs.filter { $0.message.hasPrefix("Start Server at Launch didn't run.") }.count == 1)
    }
}
