import Foundation
import Testing
@testable import MacRemote

@Suite("Welcome tool choices")
struct WelcomeToolChoicesTests {
    @Test("Clean Mac can explicitly add Current Date")
    func cleanMacCurrentDatePath() throws {
        let currentDate = try #require(
            DefaultToolPresetCatalog.preset(id: WelcomeToolChoices.currentDatePresetID)
        )
        let detected = DefaultToolPresetSet(
            id: "set.detected_clis",
            name: "Installed Command-Line Tools",
            summary: "Tools already installed on this Mac.",
            presets: []
        )

        let choices = WelcomeToolChoices.bundles(
            catalogBundles: [detected],
            currentDatePreset: currentDate
        )
        let starter = try #require(
            choices.first { $0.id == WelcomeToolChoices.currentDateBundleID }
        )

        #expect(starter.name == "Current Date")
        #expect(starter.presets.count == 1)
        #expect(starter.presets[0].capability == .readOnly)
        #expect(starter.presets[0].executablePath == "/bin/date")
        #expect(WelcomeToolChoices.addButtonTitle(selectedCount: 0, newCount: 0) == "Add Tools")

        let selected = WelcomeToolChoices.selectedPresets(
            in: choices,
            selectedBundleIDs: [WelcomeToolChoices.currentDateBundleID]
        )
        #expect(selected == [currentDate])
        #expect(WelcomeToolChoices.addButtonTitle(selectedCount: selected.count, newCount: 1) == "Add 1 Tool")
        #expect(WelcomeToolChoices.canStartConnection(sharedToolCount: selected.count))

        let tool = try selected[0].draft.makeTool(id: selected[0].toolID)
        #expect(tool.name == "Current Date")
        #expect(tool.capability == .readOnly)
    }

    /// D107: accepting the setup window's own choice has to leave a tool
    /// shared, or the connection can't start.
    @MainActor
    @Test("The default choice can start the connection")
    func defaultChoiceSharesATool() throws {
        let choices = WelcomeToolChoices.bundles(
            catalogBundles: DefaultToolPresetCatalog.presetSets,
            currentDatePreset: DefaultToolPresetCatalog.preset(id: WelcomeToolChoices.currentDatePresetID)
        )
        let selected = WelcomeToolChoices.selectedPresets(
            in: choices,
            selectedBundleIDs: WelcomeToolChoices.initialSelection(in: choices)
        )
        let defaults = try #require(TestDefaults.suite("welcome-\(UUID().uuidString)"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("macremote-welcome-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = makeTestAppModel(
            userDefaults: defaults,
            toolStore: ToolRegistryStore(fileURL: folder.appendingPathComponent("tools.json"))
        )

        #expect(model.addUserTools(from: selected, sourceName: "Setup") == nil)

        #expect(WelcomeToolChoices.canStartConnection(sharedToolCount: model.toolExposureSummary.total))
        #expect(WelcomeToolChoices.notSharedCount(selected) == model.tools.count { !model.isToolExposed($0) })
    }

    @Test("Current Date stays an explicit choice beside existing bundles")
    func currentDateStaysExplicit() throws {
        let currentDate = try #require(
            DefaultToolPresetCatalog.preset(id: WelcomeToolChoices.currentDatePresetID)
        )
        let existing = DefaultToolPresetSet(
            id: "set.utilities",
            name: "Utilities",
            summary: "Utilities",
            presets: [currentDate]
        )

        let choices = WelcomeToolChoices.bundles(
            catalogBundles: [existing],
            currentDatePreset: currentDate
        )

        #expect(choices.count == 2)
        #expect(choices[0] == existing)
        #expect(choices[1].id == WelcomeToolChoices.currentDateBundleID)
        #expect(choices[1].presets == [currentDate])
    }

    @Test("A read-only Flexible Command counts as asking first, like the tool it adds")
    func readOnlyFlexibleCommandAsksFirst() throws {
        let fixed = DefaultToolPreset(
            id: "preset.test.fixed", name: "Fixed", summary: "", executablePath: "/bin/date",
            argumentPattern: [], capability: .readOnly, category: .utilities,
            timeoutSeconds: 5, outputLimitKB: 64
        )
        let flexible = DefaultToolPreset(
            id: "preset.test.flexible", name: "Flexible", summary: "", executablePath: "/bin/ls",
            argumentPattern: ["{args}"], capability: .readOnly, category: .utilities,
            timeoutSeconds: 5, outputLimitKB: 64, mode: .cliAdapter
        )

        #expect(WelcomeToolChoices.asksFirstCount([fixed, flexible]) == 1)
        let tools = try [fixed, flexible].map { try $0.draft.makeTool(id: $0.toolID) }
        #expect(tools.map(\.asksBeforeRunning) == [false, true])
    }
}
