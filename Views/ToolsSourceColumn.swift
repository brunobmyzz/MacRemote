import SwiftUI

/// Where an MCP server runs (D104): this Mac, or another computer that
/// MacRemote reaches by its address.
enum MCPServerLocation: String, CaseIterable, Identifiable {
    case remote
    case thisMac

    var id: String { rawValue }

    /// The location of a server at `url`, or of a command when there is none.
    init(serverURL url: String?) {
        self = url.flatMap(LocalMCPScanner.remoteHost(of:)) == nil ? .thisMac : .remote
    }

    /// The group's name in the column, under the MCP Servers heading.
    var title: String {
        switch self {
        case .remote: "Remote"
        case .thisMac: "On This Mac"
        }
    }

    var pageTitle: String {
        switch self {
        case .remote: "Remote MCP Servers"
        case .thisMac: "MCP Servers on This Mac"
        }
    }

    var systemImage: String {
        switch self {
        case .remote: "globe"
        case .thisMac: "desktopcomputer"
        }
    }
}

/// What the Tools page is showing: everything, one command-line group, every
/// MCP server, the remote or the local ones, one imported server, or one
/// server found on this Mac that is not imported yet. Persisted by raw value
/// so the page reopens where it was.
enum ToolsSource: Hashable, RawRepresentable {
    enum CommandLineGroup: String, CaseIterable, Identifiable {
        case builtIn
        case federico
        case otherCatalog
        case added
        case found

        var id: String { rawValue }

        var title: String {
            switch self {
            case .builtIn: "Built-in"
            case .federico: DefaultToolPresetPublisher.federicoViticci.title
            case .otherCatalog: DefaultToolPresetPublisher.other.title
            case .added: "Added by You"
            case .found: "Found on This Mac"
            }
        }

        var systemImage: String {
            switch self {
            case .builtIn: "shippingbox"
            case .federico: "person.crop.circle"
            case .otherCatalog: "square.stack.3d.up"
            case .added: "pencil.and.list.clipboard"
            case .found: "magnifyingglass"
            }
        }
    }

    case all
    case commandLine(CommandLineGroup)
    case allMCP
    case mcpLocation(MCPServerLocation)
    case server(String)
    case candidate(String)

    var rawValue: String {
        switch self {
        case .all: "all"
        case .commandLine(let group): "cli.\(group.rawValue)"
        case .allMCP: "mcp.all"
        case .mcpLocation(let location): "mcp.\(location.rawValue)"
        case .server(let identity): "server.\(identity)"
        case .candidate(let id): "candidate.\(id)"
        }
    }

    init?(rawValue: String) {
        if rawValue == "all" {
            self = .all
        } else if rawValue == "mcp.all" {
            self = .allMCP
        } else if rawValue.hasPrefix("mcp."), let location = MCPServerLocation(rawValue: String(rawValue.dropFirst(4))) {
            self = .mcpLocation(location)
        } else if rawValue.hasPrefix("cli."), let group = CommandLineGroup(rawValue: String(rawValue.dropFirst(4))) {
            self = .commandLine(group)
        } else if rawValue.hasPrefix("server.") {
            self = .server(String(rawValue.dropFirst(7)))
        } else if rawValue.hasPrefix("candidate.") {
            self = .candidate(String(rawValue.dropFirst(10)))
        } else {
            return nil
        }
    }
}

/// One row of the source column.
struct ToolsSourceRow: Identifiable {
    enum Trailing: Equatable {
        case count(Int)
        case new
        case none
    }

    let source: ToolsSource
    let title: String
    let systemImage: String
    let tint: Color
    let trailing: Trailing
    /// A glyph after the title for a server that needs something from you.
    var attention: MCPServerStatus.Kind? = nil

    var id: String { source.rawValue }
}

/// One server's row and where the server runs.
struct ToolsServerRow: Identifiable {
    let location: MCPServerLocation
    let row: ToolsSourceRow

    var id: String { row.id }
}

/// The servers of one location: a row that opens all of them as one page,
/// and their own rows folded under it (D104).
struct ToolsServerGroup: Identifiable {
    let location: MCPServerLocation
    let count: Int
    let rows: [ToolsSourceRow]

    var id: String { location.rawValue }

    /// Remote servers first: their list is the short one, so both group rows
    /// stay in view. Nil unless there are servers in both places, because a
    /// single group would only repeat All MCP Servers.
    static func groups(_ servers: [ToolsServerRow]) -> [ToolsServerGroup]? {
        let groups = MCPServerLocation.allCases.compactMap { location -> ToolsServerGroup? in
            let rows = servers.filter { $0.location == location }.map(\.row)
            guard !rows.isEmpty else { return nil }
            let count = rows.reduce(0) { total, row in
                if case .count(let count) = row.trailing { total + count } else { total }
            }
            return ToolsServerGroup(location: location, count: count, rows: rows)
        }
        return groups.count > 1 ? groups : nil
    }

    func contains(_ source: ToolsSource) -> Bool {
        rows.contains { $0.source == source }
    }
}

/// The left column of the Tools page: command-line groups above, MCP servers
/// below, each one click away. Rendered as a source list, never as glass.
struct ToolsSourceColumn: View {
    let allCount: Int
    let commandLineRows: [ToolsSourceRow]
    let mcpCount: Int
    /// Imported servers first, then the ones found but not imported.
    let serverRows: [ToolsServerRow]
    let isScanning: Bool
    @Binding var selection: ToolsSource
    let scanAction: () -> Void

    @AppStorage("MacRemote.tools.showsRemoteServers") private var showsRemoteServers = true
    @AppStorage("MacRemote.tools.showsServersOnThisMac") private var showsServersOnThisMac = true

    var body: some View {
        List(selection: binding) {
            row(ToolsSourceRow(
                source: .all,
                title: "All Tools",
                systemImage: "square.grid.2x2",
                tint: .secondary,
                trailing: .count(allCount)
            ))

            Section("Command Line") {
                ForEach(commandLineRows, content: row)
            }

            Section("MCP Servers") {
                row(ToolsSourceRow(
                    source: .allMCP,
                    title: "All MCP Servers",
                    systemImage: "point.3.connected.trianglepath.dotted",
                    tint: .secondary,
                    trailing: .count(mcpCount)
                ))
                if let groups = ToolsServerGroup.groups(serverRows) {
                    ForEach(groups) { group in
                        DisclosureGroup(isExpanded: isExpanded(group.location)) {
                            ForEach(group.rows, content: row)
                        } label: {
                            row(groupRow(group))
                        }
                    }
                } else {
                    ForEach(serverRows) { row($0.row) }
                }
                if serverRows.isEmpty {
                    Button {
                        scanAction()
                    } label: {
                        Label {
                            Text(isScanning ? "Scanning…" : "Scan This Mac")
                        } icon: {
                            if isScanning {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "magnifyingglass")
                            }
                        }
                    }
                    .disabled(isScanning)
                    .help("Find the MCP servers your Mac's AI apps already use")
                }
            }
        }
        .listStyle(.sidebar)
        .accessibilityLabel("Tool sources")
        .onChange(of: selection, initial: true) { _, newValue in
            // A page opened from elsewhere, such as a server just added,
            // shows its row even in a folded group.
            if let group = ToolsServerGroup.groups(serverRows)?.first(where: { $0.contains(newValue) }) {
                isExpanded(group.location).wrappedValue = true
            }
        }
    }

    private func isExpanded(_ location: MCPServerLocation) -> Binding<Bool> {
        switch location {
        case .remote: $showsRemoteServers
        case .thisMac: $showsServersOnThisMac
        }
    }

    /// A folded group shows the first glyph of the rows it hides, so a server
    /// that needs something is never out of sight.
    private func groupRow(_ group: ToolsServerGroup) -> ToolsSourceRow {
        ToolsSourceRow(
            source: .mcpLocation(group.location),
            title: group.location.title,
            systemImage: group.location.systemImage,
            tint: .secondary,
            trailing: .count(group.count),
            attention: isExpanded(group.location).wrappedValue
                ? nil
                : group.rows.compactMap(\.attention).first { $0.columnGlyph != nil }
        )
    }

    private var binding: Binding<ToolsSource?> {
        Binding(
            get: { selection },
            set: { if let newValue = $0 { selection = newValue } }
        )
    }

    private func row(_ row: ToolsSourceRow) -> some View {
        Label {
            HStack(spacing: Space.s1) {
                Text(row.title)
                    .lineLimit(1)
                if let attention = row.attention, let glyph = attention.columnGlyph {
                    Image(systemName: glyph.systemImage)
                        .font(.caption.weight(.semibold))
                        .rowTint(glyph.tint)
                        .symbolRenderingMode(.hierarchical)
                        .help(glyph.help)
                        .accessibilityLabel(glyph.help)
                }
            }
        } icon: {
            Image(systemName: row.systemImage)
                .foregroundStyle(row.tint)
        }
        .modifier(SourceBadge(trailing: row.trailing))
        .tag(row.source)
    }
}

private struct SourceBadge: ViewModifier {
    let trailing: ToolsSourceRow.Trailing

    @ViewBuilder
    func body(content: Content) -> some View {
        switch trailing {
        case .count(let count):
            content.badge(count)
        case .new:
            content.badge(Text("New"))
        case .none:
            content
        }
    }
}

/// The state of one MCP server as the Tools page reports it.
struct MCPServerStatus: Equatable {
    enum Kind: Equatable {
        case signedIn
        case needsSignIn
        case signingIn
        case importing
        case checking
        case checkFailed
        case ready
        case viewOnly
        case unknown

        /// Only states that need something from you reach the column.
        var columnGlyph: (systemImage: String, tint: Color, help: String)? {
            switch self {
            case .needsSignIn: ("person.crop.circle.badge.exclamationmark", .orange, "Sign-in required")
            case .checkFailed: ("exclamationmark.triangle.fill", .orange, "The last check failed")
            case .signingIn: ("person.crop.circle.badge.clock", .blue, "Signing in")
            case .importing: ("arrow.down.circle.dotted", .blue, "Importing tools")
            case .checking, .signedIn, .ready, .viewOnly, .unknown: nil
            }
        }
    }

    let kind: Kind
    /// The human sentence for the server page (what happened, what to do).
    let detail: String?

    /// A chip only for a state that is an exception. Signed In and Ready to
    /// Import are the normal states (the Sign Out item and the Import button
    /// say them), and Signing In, Importing, and Checking show as a progress
    /// line under the header.
    @MainActor @ViewBuilder
    var chip: some View {
        switch kind {
        case .needsSignIn:
            StateChip("Sign-in Required", systemImage: "person.crop.circle.badge.exclamationmark", role: .attention)
        case .checkFailed:
            StateChip("Check Failed", systemImage: "exclamationmark.triangle.fill", role: .attention)
        case .viewOnly:
            StateChip("View Only", systemImage: "eye", role: .off)
        case .signedIn, .ready, .signingIn, .importing, .checking, .unknown:
            EmptyView()
        }
    }
}
