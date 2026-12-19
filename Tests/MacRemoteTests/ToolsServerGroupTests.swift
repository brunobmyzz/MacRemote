import SwiftUI
import Testing
@testable import MacRemote

/// The Remote and On This Mac groups of the Tools column (D104).
@Suite struct ToolsServerGroupTests {
    private func server(_ id: String, url: String?, tools: Int) -> ToolsServerRow {
        ToolsServerRow(location: MCPServerLocation(serverURL: url), row: ToolsSourceRow(
            source: .server(id), title: id, systemImage: "server.rack", tint: .secondary, trailing: .count(tools)
        ))
    }

    @Test func serversSplitByTheComputerTheyRunOn() throws {
        let groups = try #require(ToolsServerGroup.groups([
            server("remctl", url: nil, tools: 21),
            server("github", url: "https://api.githubcopilot.com/mcp/", tools: 48),
            server("paste", url: "http://localhost:39725/mcp", tools: 6),
            server("nas", url: "https://nas.local/mcp", tools: 3)
        ]))
        #expect(groups.map(\.location) == [.remote, .thisMac])
        #expect(groups[0].rows.map(\.title) == ["github", "nas"])
        #expect(groups[0].count == 51)
        #expect(groups[1].rows.map(\.title) == ["remctl", "paste"])
        #expect(groups[1].count == 27)
        #expect(groups[1].contains(.server("paste")))
        #expect(!groups[1].contains(.server("nas")))
    }

    @Test func oneKindOfServerGetsNoGroups() {
        #expect(ToolsServerGroup.groups([server("remctl", url: nil, tools: 21)]) == nil)
        #expect(ToolsServerGroup.groups([server("github", url: "https://example.com/mcp", tools: 48)]) == nil)
        #expect(ToolsServerGroup.groups([]) == nil)
    }

    @Test(arguments: [
        ToolsSource.all, .commandLine(.federico), .allMCP, .mcpLocation(.remote), .mcpLocation(.thisMac),
        .server("remote"), .candidate("all")
    ])
    func thePageReopensWhereItWas(source: ToolsSource) {
        #expect(ToolsSource(rawValue: source.rawValue) == source)
    }
}
