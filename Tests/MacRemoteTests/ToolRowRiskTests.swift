import Testing
@testable import MacRemote

/// The Tools row's one risk chip follows the asks-before-running rule.
struct ToolRowRiskTests {
    private func tool(pattern: [String], capability: ToolCapability) -> ToolDefinition {
        ToolDefinition(
            id: "test.tool",
            name: "Tool",
            summary: "Test.",
            executablePath: "/usr/bin/jq",
            argumentPattern: pattern,
            parameters: [],
            capability: capability,
            timeoutSeconds: 5,
            outputByteLimit: 1024
        )
    }

    @Test func readOnlyFlexibleCommandShowsAsksFirst() {
        #expect(ToolRowRisk(tool(pattern: ["{args}"], capability: .readOnly)) == .asksFirst)
    }

    @Test func onlyToolsThatAskGetAChip() {
        #expect(ToolRowRisk(tool(pattern: ["--version"], capability: .readOnly)) == nil)
        #expect(ToolRowRisk(tool(pattern: ["--version"], capability: .write)) == .asksFirst)
        #expect(ToolRowRisk(tool(pattern: ["--version"], capability: .destructive)) == .destructive)
    }
}
