import SwiftUI

// MARK: - Shared Tools-surface vocabulary

extension ToolCategory {
    /// A monochrome glyph, drawn `.secondary` with no tile wherever a
    /// category shows: color on a row is kept for state (Asks First,
    /// Destructive), never for a category.
    var iconSystemImage: String {
        switch self {
        case .reminders: "checklist"
        case .notes: "note.text"
        case .mail: "envelope"
        case .habits: "figure.mind.and.body"
        case .podcasts: "music.microphone"
        case .music: "music.note"
        case .readLater: "bookmark"
        case .filesystem: "folder"
        case .utilities: "wrench.adjustable"
        case .imageProcessing: "photo"
        case .text: "text.alignleft"
        case .developer: "chevron.left.forwardslash.chevron.right"
        case .ai: "brain"
        case .iphone: "iphone"
        }
    }
}

extension ToolAdapterMode {
    /// D7 — the model's raw titles ("CLI Adapter"/"Command Template") are banned as visible copy.
    var displayTitle: String {
        switch self {
        case .cliAdapter: "Flexible Command"
        case .commandTemplate: "Fixed Command"
        }
    }
}

extension ToolDefinition {
    /// Visible copy for built-in tools that run in-process (no subprocess).
    static let nativeExecutionSummary = "Runs natively in MacRemote — no command is launched."

    var isNativeExecution: Bool { backend == .native }

    var modeDisplayTitle: String {
        if isMCPBridge { return "Imported" }
        if isNativeExecution { return "Native" }
        return isGenericCLIAdapter ? ToolAdapterMode.cliAdapter.displayTitle : ToolAdapterMode.commandTemplate.displayTitle
    }
}

/// The one risk chip a Tools row shows. Chips mark exceptions, so a tool
/// that runs without asking shows none. Asks First follows
/// `asksBeforeRunning`, never `capability` alone: a Read-only Flexible
/// Command still asks before it runs.
enum ToolRowRisk: Equatable {
    case asksFirst
    case destructive

    init?(_ tool: ToolDefinition) {
        if tool.capability == .destructive {
            self = .destructive
        } else if tool.asksBeforeRunning {
            self = .asksFirst
        } else {
            return nil
        }
    }

    @MainActor var chip: StateChip {
        switch self {
        case .asksFirst: StateChip.asksFirst
        case .destructive: StateChip(capability: .destructive)
        }
    }
}

// MARK: - Grouping and filtering

private enum ToolsGroupBy: String, CaseIterable, Identifiable {
    case category
    case source
    case capability

    var id: String { rawValue }

    var title: String {
        switch self {
        case .category: "Category"
        case .source: "Source"
        case .capability: "Capability"
        }
    }
}

private enum ToolsFilter: String, CaseIterable, Identifiable {
    case all
    case shared
    case asksFirst
    case readOnly
    case needsAccess
    case notShared
    case flexibleCommand

    var id: String { rawValue }

    /// The five click-to-filter chips; the long tail lives in the Filter menu.
    static let chipCases: [ToolsFilter] = [.all, .shared, .asksFirst, .readOnly, .needsAccess]

    var title: String {
        switch self {
        case .all: "All"
        case .shared: "Shared"
        case .asksFirst: "Asks First"
        case .readOnly: "Read-only"
        case .needsAccess: "Needs Access"
        case .notShared: "Not Shared"
        case .flexibleCommand: "Flexible Command"
        }
    }
}

// MARK: - Several selected tools (D92)

/// Several selected tools that the Tools page acts on together: only the
/// selected tools drawn on the page, in list order. It holds the counts and
/// every visible string for the bulk verbs, the inspector, and the Remove
/// confirmation, built from plain values so it can be tested without a view.
/// A Remove confirmation keeps the value it opened with and removes exactly
/// its `removableIDs`.
struct ToolMultiSelection: Equatable {
    /// One selected tool, as the page shows it.
    struct Member: Equatable {
        let id: String
        /// Only a tool the owner added can be removed (`isUserDefined`).
        let isRemovable: Bool
        let isShared: Bool
    }

    /// The selected tools in view, in list order.
    let members: [Member]

    var count: Int { members.count }
    /// The tools Remove takes, in list order. Built-in tools stay.
    var removableIDs: [String] { members.filter(\.isRemovable).map(\.id) }
    var builtInCount: Int { members.count(where: { !$0.isRemovable }) }
    var sharedCount: Int { members.count(where: \.isShared) }
    var notSharedCount: Int { count - sharedCount }

    /// The inspector's title: "3 tools selected".
    var title: String { "\(counted(count, "tool")) selected" }

    /// The inspector's second line, when built-in tools are selected too.
    var builtInNote: String? {
        builtInCount == 0 ? nil : "\(counted(builtInCount, "built-in tool")) can't be removed."
    }

    /// Menu and inspector verbs; nil hides a verb with nothing to act on.
    var shareTitle: String? {
        notSharedCount == 0 ? nil : "Share \(Self.tools(notSharedCount))"
    }

    var stopSharingTitle: String? {
        sharedCount == 0 ? nil : "Stop Sharing \(Self.tools(sharedCount))"
    }

    var removeTitle: String? {
        removableIDs.isEmpty ? nil : "Remove \(Self.tools(removableIDs.count))…"
    }

    /// The Remove confirmation. One removable tool uses the single-tool
    /// dialog instead, so these always count two or more.
    var removalTitle: String { "Remove \(counted(removableIDs.count, "tool"))?" }

    var removalMessage: String {
        let message = "Apps lose access immediately; their Always Allow settings are cleared."
        switch builtInCount {
        case 0: return message
        case 1: return message + " 1 built-in tool you selected stays."
        default: return message + " \(builtInCount) built-in tools you selected stay."
        }
    }

    var removalConfirmTitle: String { "Remove \(Self.tools(removableIDs.count))" }

    /// Title case for buttons and menu items: "1 Tool", "3 Tools".
    private static func tools(_ count: Int) -> String {
        count == 1 ? "1 Tool" : "\(count) Tools"
    }

    /// The selected tools drawn on the page, in list order: the tools of
    /// every section that is flat or not collapsed. `sections` holds only
    /// tools that pass the filter and search, so a selected tool that is
    /// filtered out or folded away is left out. One pass over the page.
    static func inView<Tool>(
        selected: Set<String>,
        sections: [(id: String, isFlat: Bool, tools: [Tool])],
        collapsedSectionIDs: Set<String>,
        id: (Tool) -> String
    ) -> [Tool] {
        var seen = Set<String>()
        var result: [Tool] = []
        for section in sections where section.isFlat || !collapsedSectionIDs.contains(section.id) {
            for tool in section.tools where selected.contains(id(tool)) && seen.insert(id(tool)).inserted {
                result.append(tool)
            }
        }
        return result
    }
}

/// What the Tools selection acts on (D92): only the selected tools drawn on
/// the page. One of those is a single tool, and two or more are `several`.
/// A selected tool out of view is never part of it.
private enum ToolSelectionTarget {
    case none
    case one(ToolDefinition)
    case several([ToolDefinition])

    var tool: ToolDefinition? {
        if case .one(let tool) = self { tool } else { nil }
    }

    var several: [ToolDefinition]? {
        if case .several(let tools) = self { tools } else { nil }
    }
}

// MARK: - List model

private struct ToolsSection: Identifiable {
    let id: String
    let title: String
    let tools: [ToolDefinition]
    let sharedCount: Int
    let server: ServerHeaderModel?
    /// A single-server page lists its tools without a section header.
    var isFlat: Bool = false
}

/// One imported MCP server family: its tools plus the header model the
/// source column and the server page share.
private struct ServerFamily: Identifiable {
    let header: ServerHeaderModel
    let tools: [ToolDefinition]

    var id: String { header.identity }
}

/// What one render of the page reads about the selected source. Grouping the
/// imported tools into server families sorts every bridged tool, and the
/// column, header, chips, and list all need the result, so `content` builds
/// this once and hands it down.
private struct ToolsPageState {
    let families: [ServerFamily]
    /// The stored source, or All Tools when its server or candidate is gone.
    let source: ToolsSource
    /// Every tool on the selected source's page, before the filter and search.
    let tools: [ToolDefinition]
    /// `tools` after the filter and search.
    let visibleTools: [ToolDefinition]
}

private struct ServerRefreshRequest: Identifiable {
    let candidateID: String
    let serverName: String
    let toolCount: Int

    var id: String { candidateID }
}

/// Remove Server… on a server MacRemote's own list declares (D94, §5.7).
private struct ServerRemovalRequest: Identifiable {
    let candidateID: String
    let serverName: String
    /// Its imported tools, 0 when it was never imported.
    let toolCount: Int
    /// A server on another computer, which only MacRemote's list has (D103).
    let isRemote: Bool

    var id: String { candidateID }

    var message: String {
        let leaves = "It leaves MacRemote's server list."
        if isRemote {
            let tools = switch toolCount {
            case 0: ""
            case 1: " Its tool and that tool's Always Allow settings are removed."
            default: " Its \(toolCount) tools and their Always Allow settings are removed."
            }
            return leaves + tools + " MacRemote signs out, and deletes the API key or app you saved for it."
        }
        switch toolCount {
        case 0: return leaves
        case 1: return leaves + " Unless another app lists it too, its tool and that tool's Always Allow settings are removed."
        default: return leaves + " Unless another app lists it too, its \(toolCount) tools and their Always Allow settings are removed."
        }
    }
}

// MARK: - ToolsView

/// The Tools page (D63): a source column on the left — command-line groups,
/// then every MCP server — and one page per source on the right, so an MCP
/// server is one click away instead of a scroll to the bottom.
struct ToolsView: View {
    @Environment(AppModel.self) private var appModel

    /// Standard Mac multi-selection (D92); `selectionTarget` says what it acts on.
    @State private var selectedToolIDs: Set<String> = []
    @State private var compactSharing = false
    @State private var sharingSelection: [ToolDefinition] = []
    @AppStorage("MacRemote.tools.source") private var storedSource = ToolsSource.all.rawValue
    @AppStorage("MacRemote.tools.groupBy.v2") private var groupBy: ToolsGroupBy = .category
    @State private var filter: ToolsFilter = .all
    @State private var searchText = ""
    @FocusState private var isSearchFocused: Bool
    @State private var collapsedSectionIDs: Set<String> = []
    @State private var rowErrors: [String: String] = [:]
    @State private var isLibraryPresented = false
    @State private var libraryInitialTab: ToolLibraryTab = .bundles
    @State private var isCreatingNewTool = false
    @State private var testingTool: ToolDefinition?
    @State private var toolPendingRemoval: ToolDefinition?
    /// Several tools to remove, captured when the confirmation opens (D92).
    @State private var selectionPendingRemoval: ToolMultiSelection?
    @State private var serverPendingRefresh: ServerRefreshRequest?
    @State private var serverPendingRemoval: ServerRemovalRequest?
    @State private var isAddingMCPServer = false
    @State private var lastImportServerID: String?
    @State private var lastImportServerIdentity: String?
    @State private var lastSignInServerID: String?
    @State private var signInOptionsRequest: MCPServerSignInOptionsSheet.Request?
    /// The page the owner last signed in from or changed the sign-in options
    /// on, and its server. Either can give an imported server a new identity,
    /// and the page follows it there.
    @State private var signInPage: (source: ToolsSource, candidateID: String)?
    @State private var expandAll = DetailsExpandAll()
    @State private var inspectorTabRequest: ToolInspectorTab?
    @State private var missingExecutableToolIDs: Set<String> = []

    var body: some View {
        toolsLifecycle
    }

    private var toolsChrome: some View {
        content
            .navigationTitle("Tools")
            .navigationSubtitle("\(sharedCount) of \(appModel.allTools.count) shared")
            .searchable(text: $searchText, prompt: "Search tools")
            .searchFocused($isSearchFocused)
            .toolbar { toolbarContent }
    }

    private var toolsPresentations: some View {
        @Bindable var appModel = appModel

        return toolsChrome
            .inspector(isPresented: $appModel.isToolInspectorPresented) {
                let target = selectionTarget
                ToolInspector(
                    tool: inspectedTool(for: target),
                    selection: target.several.map(multiSelection(of:)),
                    isCreatingNewTool: $isCreatingNewTool,
                    onCreated: { newToolID in selectedToolIDs = [newToolID] },
                    onTest: { testingTool = $0 },
                    onDuplicate: { duplicate($0) },
                    onRemove: { toolPendingRemoval = $0 },
                    onShareSelection: { sharingSelection = target.several ?? [] },
                    onRemoveSelection: { removeSelection() },
                    requestedTab: $inspectorTabRequest
                )
                .inspectorColumnWidth(min: 300, ideal: 340, max: 480)
            }
            .sheet(isPresented: Binding(get: { !sharingSelection.isEmpty }, set: { if !$0 { sharingSelection = [] } })) {
                let tools = sharingSelection
                SharingPicker(name: tools.count == 1 ? tools[0].name : "\(tools.count) Tools",
                              audience: appModel.audience(for: tools), tools: tools) { choice in
                    recordSharingResult(appModel.share(tools, with: choice), tools: tools)
                    sharingSelection = []
                }
            }
            .sheet(isPresented: $isLibraryPresented) {
                ToolLibrarySheet(initialTab: libraryInitialTab)
            }
            .sheet(item: $testingTool) { tool in
                ToolTestSheet(tool: tool)
            }
            .sheet(isPresented: $isAddingMCPServer) {
                AddMCPServerSheet(startsWithAddress: effectiveSource == .mcpLocation(.remote))
            }
            .sheet(item: $signInOptionsRequest) { request in
                MCPServerSignInOptionsSheet(request: request) {
                    signInPage = (source, request.candidateID)
                }
            }
    }

    /// Quiet checks list the tools of a server on another computer again, so
    /// removing one there doesn't last (D103).
    private static func returnNote(for removed: [ToolDefinition]) -> String {
        removed.contains { $0.mcpBridgeRemoteHost != nil }
            ? " MacRemote adds a tool back, Not Shared, when a later check of its server finds it."
            : ""
    }

    private var toolsDialogs: some View {
        toolsPresentations
            .confirmationDialog(
                "Remove “\(toolPendingRemoval?.name ?? "")”?",
                isPresented: removalDialogPresented,
                titleVisibility: .visible,
                presenting: toolPendingRemoval
            ) { tool in
                Button("Remove Tool", role: .destructive) { performRemoval(of: tool) }
            } message: { tool in
                Text("Apps lose access immediately; its Always Allow settings are cleared.\(Self.returnNote(for: [tool]))")
            }
            .confirmationDialog(
                selectionPendingRemoval?.removalTitle ?? "",
                isPresented: selectionRemovalDialogPresented,
                titleVisibility: .visible,
                presenting: selectionPendingRemoval
            ) { batch in
                Button(batch.removalConfirmTitle, role: .destructive) { performRemoval(of: batch) }
            } message: { batch in
                Text(batch.removalMessage + Self.returnNote(for: appModel.tools.filter { batch.removableIDs.contains($0.id) }))
            }
            .confirmationDialog(
                "Refresh “\(serverPendingRefresh?.serverName ?? "")”?",
                isPresented: refreshDialogPresented,
                titleVisibility: .visible,
                presenting: serverPendingRefresh
            ) { request in
                Button("Refresh Tools") { performRefresh(request) }
            } message: { request in
                Text("Refreshing updates this server's \(counted(request.toolCount, "tool")) and removes any it no longer lists. Unchanged tools keep Always Allow; changed tools ask again.")
            }
            .confirmationDialog(
                "Remove “\(serverPendingRemoval?.serverName ?? "")”?",
                isPresented: serverRemovalDialogPresented,
                titleVisibility: .visible,
                presenting: serverPendingRemoval
            ) { request in
                Button("Remove Server", role: .destructive) { performServerRemoval(request) }
            } message: { request in
                Text(request.message)
            }
    }

    private var toolsLifecycle: some View {
        toolsDialogs
            .onChange(of: appModel.pendingToolsCommand) {
                consumePendingToolsCommand()
            }
            .onChange(of: appModel.searchFocusToken) {
                isSearchFocused = true
            }
            .onChange(of: familyIdentities) {
                followImportedFamily()
            }
            .onChange(of: appModel.addedMCPServerCandidateID) {
                followAddedServer()
            }
            .task {
                consumePendingToolsCommand()
            }
            .task(id: missingFileCheckKey) {
                await refreshMissingExecutables()
            }
            .task(id: storedSource) {
                checkOpenedServerIfNeeded()
            }
            .pageContainerShape()
    }

    // MARK: Source selection

    private var source: ToolsSource {
        get { ToolsSource(rawValue: storedSource) ?? .all }
        nonmutating set { storedSource = newValue.rawValue }
    }

    /// The stored source, or All Tools when its server or candidate is gone.
    /// A server is looked up by the key `serverFamilies` groups by, so this
    /// stays cheap for the selection binding, which reads it live.
    private var effectiveSource: ToolsSource {
        switch source {
        case .all, .allMCP, .commandLine:
            return source
        case .mcpLocation:
            // The groups exist only while there are servers in both places.
            return hasServers(.remote) && hasServers(.thisMac) ? source : .allMCP
        case .server(let identity):
            let imported = appModel.tools.contains { $0.isMCPBridge && ToolFamily.bridgeIdentity(of: $0) == identity }
            return imported ? source : .all
        case .candidate(let id):
            return unimportedCandidates.contains { $0.id == id } ? source : .all
        }
    }

    private func hasServers(_ location: MCPServerLocation) -> Bool {
        bridgeTools.contains { MCPServerLocation(serverURL: $0.mcpBridge?.serverURL) == location }
            || unimportedCandidates.contains { $0.location == location }
    }

    private var pageState: ToolsPageState {
        let families = serverFamilies
        let selected = effectiveSource
        let tools = toolsInSelection(selected, families: families)
        return ToolsPageState(
            families: families,
            source: selected,
            tools: tools,
            visibleTools: tools.filter { matchesFilter($0) && matchesSearch($0) }
        )
    }

    private var sourceBinding: Binding<ToolsSource> {
        Binding(
            get: { effectiveSource },
            set: { newValue in
                source = newValue
                selectedToolIDs = []
            }
        )
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if showsPageEmptyState {
            pageEmptyState
        } else {
            let page = pageState
            // A fixed-width column and a Divider, like the Library sheet. The
            // GeometryReader keeps this page's reported minimum size at zero:
            // when the column plus a page header made the detail column's
            // minimum grow past the space left beside the inspector, AppKit's
            // split view re-entered layout during its constraint pass and the
            // app aborted (an `HSplitView` did the same).
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    sourceColumn(page)
                        .frame(width: 232)
                    Divider()
                    detail(page)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
    }

    private func sourceColumn(_ page: ToolsPageState) -> some View {
        ToolsSourceColumn(
            allCount: countForColumn(toolsInSelection(.all, families: page.families)),
            commandLineRows: commandLineRows,
            mcpCount: countForColumn(toolsInSelection(.allMCP, families: page.families)),
            serverRows: serverRows(page.families) + candidateRows,
            isScanning: appModel.localMCPScanState.isScanning,
            selection: sourceBinding,
            scanAction: { appModel.scanLocalMCPServers() }
        )
    }

    private func detail(_ page: ToolsPageState) -> some View {
        VStack(spacing: 0) {
            detailHeader(page)
            chipsBar(page)
            if isSearchResultEmpty(page) {
                EmptyState(searchText: searchText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                toolsList(page)
            }
        }
    }

    // MARK: Page headers

    @ViewBuilder
    private func detailHeader(_ page: ToolsPageState) -> some View {
        switch page.source {
        case .all:
            ToolsPageHeader(
                systemImage: "square.grid.2x2",
                tint: .secondary,
                title: "All Tools",
                subtitle: "\(processTools.count) command-line · \(bridgeTools.count) from MCP servers"
            ) {
                EmptyView()
            } detail: {
                EmptyView()
            } actions: {
                EmptyView()
            } notes: {
                if let groupError = rowErrors["catalog"] {
                    ErrorRow(message: groupError)
                }
            }

        case .commandLine(let group):
            let tools = commandLineTools(in: group)
            ToolsPageHeader(
                systemImage: group.systemImage,
                tint: .secondary,
                title: group.title,
                subtitle: "\(tools.count(where: { appModel.isToolExposed($0) })) of \(tools.count) shared"
            ) {
                EmptyView()
            } detail: {
                EmptyView()
            } actions: {
                if group == .found {
                    Button("Scan for Command-Line Tools…", systemImage: "magnifyingglass") { openCommandLineToolsTab() }
                }
                if group == .added {
                    Button("New Tool…", systemImage: "plus") { beginNewTool() }
                }
                ToolSharingButton(name: group.title, tools: tools) { failures in
                    recordSharingResult(failures, tools: tools, key: "group.\(group.rawValue)")
                }
            } notes: {
                if let groupError = rowErrors["group.\(group.rawValue)"] {
                    ErrorRow(message: groupError)
                }
            }

        case .allMCP:
            ToolsPageHeader(
                systemImage: "point.3.connected.trianglepath.dotted",
                tint: .teal,
                title: "MCP Servers",
                subtitle: scanSummaryLine(importedCount: page.families.count)
            ) {
                EmptyView()
            } detail: {
                Text("Find the MCP servers your Mac's AI apps already use, or add one, such as Notion's or GitHub's, and share their tools through MacRemote.")
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } actions: {
                Button("Add MCP Server…", systemImage: "plus") { isAddingMCPServer = true }
                    .help("Add a server by its address, or by the command that starts it on this Mac")
                // The scan progress row below the header spins while this
                // is off.
                Button(
                    appModel.localMCPScanState.isScanning ? "Scanning…" : "Scan This Mac",
                    systemImage: "magnifyingglass"
                ) {
                    appModel.scanLocalMCPServers()
                }
                .disabled(appModel.localMCPScanState.isScanning)
            } notes: {
                EmptyView()
            }

        case .mcpLocation(let location):
            let servers = page.families.count { $0.header.location == location }
            let shared = page.tools.count { appModel.isToolExposed($0) }
            ToolsPageHeader(
                systemImage: location.systemImage,
                tint: .teal,
                title: location.pageTitle,
                subtitle: servers == 0
                    ? "None imported yet"
                    : "\(counted(servers, "server")) · \(shared) of \(page.tools.count) shared"
            ) {
                EmptyView()
            } detail: {
                Text(Self.locationDetail(location))
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } actions: {
                Button("Add MCP Server…", systemImage: "plus") { isAddingMCPServer = true }
                    .help(location == .remote ? "Add a server by its address" : "Add a server by its address, or by the command that starts it on this Mac")
            } notes: {
                EmptyView()
            }

        case .server(let identity):
            if let family = page.families.first(where: { $0.id == identity }) {
                ImportedServerHeader(
                    server: family.header,
                    tools: family.tools,
                    status: status(for: family.header),
                    errors: ([rowErrors["server.\(identity)"]] + serverErrors(for: family.header.candidate)).compactMap(\.self),
                    onSharingResult: { failures in
                        recordSharingResult(failures, tools: family.tools, key: "server.\(identity)")
                    },
                    signInAction: {
                        if let candidate = family.header.candidate {
                            signIn(candidateID: candidate.id)
                        }
                    },
                    refreshAction: {
                        if let candidate = family.header.candidate {
                            serverPendingRefresh = ServerRefreshRequest(
                                candidateID: candidate.id,
                                serverName: family.header.name,
                                toolCount: family.header.totalCount
                            )
                        }
                    },
                    optionsAction: family.header.candidate.flatMap { candidate in
                        optionsAction(for: candidate, serverName: family.header.name)
                    },
                    removeAction: family.header.candidate.flatMap { candidate in
                        removeAction(for: candidate, serverName: family.header.name, toolCount: family.header.totalCount)
                    }
                )
            }

        case .candidate(let id):
            if let candidate = unimportedCandidates.first(where: { $0.id == id }) {
                CandidateServerHeader(
                    candidate: candidate,
                    status: status(for: candidate),
                    errors: serverErrors(for: candidate).compactMap(\.self),
                    signInAction: { signIn(candidateID: candidate.id) },
                    importAction: { importServer(candidate) },
                    optionsAction: optionsAction(for: candidate, serverName: candidate.displayName),
                    removeAction: removeAction(for: candidate, serverName: candidate.displayName, toolCount: 0)
                )
            }
        }
    }

    private static func locationDetail(_ location: MCPServerLocation) -> String {
        switch location {
        case .remote: "These servers run on other computers. Your Mac connects to them for the apps you allow."
        case .thisMac: "These servers run on this Mac."
        }
    }

    /// Sign-In Options… for an address MacRemote's own list declares (D103);
    /// nil for a command, and for a server only other apps list.
    private func optionsAction(for candidate: LocalMCPServerCandidate, serverName: String) -> (() -> Void)? {
        guard candidate.isInAddedServerList, candidate.transport == .http else { return nil }
        return {
            signInOptionsRequest = MCPServerSignInOptionsSheet.Request(
                candidateID: candidate.id,
                serverName: serverName,
                address: candidate.displayEndpoint,
                saved: appModel.mcpServerSignInOptions(candidateID: candidate.id)
            )
        }
    }

    /// Remove Server… for a server MacRemote's own list declares (D94);
    /// nil for a server only other apps list.
    private func removeAction(
        for candidate: LocalMCPServerCandidate,
        serverName: String,
        toolCount: Int
    ) -> (() -> Void)? {
        guard candidate.isInAddedServerList else { return nil }
        return {
            serverPendingRemoval = ServerRemovalRequest(
                candidateID: candidate.id,
                serverName: serverName,
                toolCount: toolCount,
                isRemote: candidate.remoteHost != nil
            )
        }
    }

    // MARK: Server status

    private func status(for server: ServerHeaderModel) -> MCPServerStatus {
        let candidate = server.candidate
        if let candidate, appModel.mcpSignInServerID == candidate.id {
            return MCPServerStatus(kind: .signingIn, detail: nil)
        }
        if appModel.isImportingLocalMCPServer(candidateID: candidate?.id) {
            return MCPServerStatus(kind: .importing, detail: nil)
        }
        if let candidate, appModel.localMCPCheckingServerID == candidate.id {
            return MCPServerStatus(kind: .checking, detail: nil)
        }
        let signedIn = appModel.isMCPServerSignedIn(serverURL: server.serverURL)
        if candidate?.needsSignIn == true || (server.usesUpstreamOAuth && !signedIn) {
            return MCPServerStatus(kind: .needsSignIn, detail: Self.signInDetail)
        }
        if let error = candidate?.probeError {
            return MCPServerStatus(kind: .checkFailed, detail: "Check failed: \(error)")
        }
        if signedIn {
            return MCPServerStatus(kind: .signedIn, detail: nil)
        }
        return MCPServerStatus(kind: .unknown, detail: nil)
    }

    private func status(for candidate: LocalMCPServerCandidate) -> MCPServerStatus {
        if appModel.mcpSignInServerID == candidate.id {
            return MCPServerStatus(kind: .signingIn, detail: nil)
        }
        if appModel.isImportingLocalMCPServer(candidateID: candidate.id) {
            return MCPServerStatus(kind: .importing, detail: nil)
        }
        if appModel.localMCPCheckingServerID == candidate.id {
            return MCPServerStatus(kind: .checking, detail: nil)
        }
        if candidate.needsSignIn {
            return MCPServerStatus(kind: .needsSignIn, detail: Self.signInDetail)
        }
        if let error = candidate.probeError {
            return MCPServerStatus(kind: .checkFailed, detail: "Check failed: \(error)")
        }
        if !candidate.bridgeable {
            return MCPServerStatus(kind: .viewOnly, detail: candidate.reason)
        }
        return MCPServerStatus(kind: .ready, detail: nil)
    }

    private static let signInDetail = "Sign in to use these tools."

    // MARK: Source column rows

    private var commandLineRows: [ToolsSourceRow] {
        ToolsSource.CommandLineGroup.allCases.compactMap { group in
            let tools = commandLineTools(in: group)
            // Federico Viticci also shows for an installed CLI not added yet.
            guard !tools.isEmpty || (group == .federico && !appModel.firstPartyProvidersNotAdded.isEmpty) else {
                return nil
            }
            return ToolsSourceRow(
                source: .commandLine(group),
                title: group.title,
                systemImage: group.systemImage,
                tint: .secondary,
                trailing: .count(countForColumn(tools))
            )
        }
    }

    private func serverRows(_ families: [ServerFamily]) -> [ToolsServerRow] {
        families.map { family in
            ToolsServerRow(location: family.header.location, row: ToolsSourceRow(
                source: .server(family.id),
                title: family.header.name,
                systemImage: "point.3.connected.trianglepath.dotted",
                tint: .teal,
                trailing: .count(countForColumn(family.tools)),
                attention: status(for: family.header).kind
            ))
        }
    }

    private var candidateRows: [ToolsServerRow] {
        unimportedCandidates.map { candidate in
            ToolsServerRow(location: candidate.location, row: ToolsSourceRow(
                source: .candidate(candidate.id),
                title: candidate.displayName,
                systemImage: candidate.bridgeable ? "tray.and.arrow.down" : "eye",
                tint: .secondary,
                trailing: candidate.isNewSinceLastScan ? .new : .none,
                attention: status(for: candidate).kind
            ))
        }
    }

    /// Column counts follow the search and filter, so a query shows where its
    /// matches live before you click.
    private func countForColumn(_ tools: [ToolDefinition]) -> Int {
        tools.count(where: { matchesFilter($0) && matchesSearch($0) })
    }

    private func toolsList(_ page: ToolsPageState) -> some View {
        let pageSections = sections(page)
        // Built once for every row's context menu, never per row (D92).
        let menuSelection = selectedToolIDs.count > 1
            ? Self.target(of: selectedToolsInView(pageSections)).several.map(multiSelection(of:))
            : nil

        return List(selection: $selectedToolIDs) {
            ForEach(pageSections) { section in
                if section.isFlat {
                    ForEach(section.tools) { tool in
                        toolRow(for: tool, menuSelection: menuSelection)
                            .tag(tool.id)
                    }
                } else {
                    Section {
                        if !collapsedSectionIDs.contains(section.id) {
                            sectionRows(for: section, menuSelection: menuSelection)
                        }
                    } header: {
                        sectionHeader(for: section)
                    }
                }
            }

            if case .candidate(let id) = page.source,
               let candidate = unimportedCandidates.first(where: { $0.id == id }) {
                CandidateToolRows(candidate: candidate, searchText: searchText)
            }

            if case .commandLine(.federico) = page.source, !providersNotAdded.isEmpty {
                // Federico's installed CLIs with their own MCP server and no
                // tools here yet, each with the Library's Add button (D86).
                Section {
                    ForEach(providersNotAdded) { provider in
                        // Not a tool: Command-A must not highlight it (D92).
                        FirstPartyProviderRow(provider: provider)
                            .selectionDisabled()
                    }
                } header: {
                    HStack(spacing: Space.s2) {
                        Text("Not Yet Added")
                            .font(TypeRamp.cardTitle)
                        Text("(\(providersNotAdded.count))")
                            .font(TypeRamp.rowDetail)
                            .foregroundStyle(.secondary)
                            .countText()
                    }
                } footer: {
                    FirstPartyProviderRow.provenanceNote
                }
            }

            if case .allMCP = page.source {
                scanStatusSection
            }

            if case .mcpLocation(let location) = page.source {
                notImportedNote(unimportedCandidates.count { $0.location == location })
            }
        }
        // Rows the list has not drawn yet are estimated at this height; it
        // must match the drawn tool row, or the list jumps (ListMetrics).
        .environment(\.defaultMinListRowHeight, ListMetrics.toolRowHeight)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .onGeometryChange(for: Bool.self) { $0.size.width < 520 } action: {
            compactSharing = $0
        }
        .onDeleteCommand {
            removeSelection()
        }
        .onKeyPress(phases: .down) { press in
            handleKeyPress(press)
        }
    }

    // MARK: Chips row

    private func chipsBar(_ page: ToolsPageState) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            // Wraps: beside an open inspector this column is too narrow for
            // five chips and a menu on one line.
            FlowLayout {
                ForEach(ToolsFilter.chipCases) { chipFilter in
                    StatChip(
                        count: page.tools.count(where: { matches($0, filter: chipFilter) }),
                        label: chipFilter.title,
                        isSelected: filter == chipFilter,
                        action: { filter = chipFilter }
                    )
                }

                Menu {
                    Toggle("Not Shared", isOn: longTailBinding(for: .notShared))
                    Toggle("Flexible Command", isOn: longTailBinding(for: .flexibleCommand))
                } label: {
                    Label("Filter", systemImage: "line.3.horizontal.decrease.circle")
                }
                .fixedSize()
                .help("More filters")
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if sharedCount == 0 && !appModel.allTools.isEmpty {
                Label("Share at least one tool before starting the local server.", systemImage: "exclamationmark.triangle.fill")
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, Space.s5)
        .padding(.vertical, Space.s3)
    }

    private func longTailBinding(for target: ToolsFilter) -> Binding<Bool> {
        Binding(
            get: { filter == target },
            set: { filter = $0 ? target : .all }
        )
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup {
            Menu {
                Picker("Group By", selection: $groupBy) {
                    ForEach(ToolsGroupBy.allCases) { grouping in
                        Text(grouping.title).tag(grouping)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Group By", systemImage: "rectangle.3.group")
            }
            .help("Group tools by category, source, or capability")

            // CLI-1: two scan objects, one kept-verbatim menu label. The
            // command-line item only navigates — it never starts a scan (DL-4).
            Menu {
                Button("Scan for MCP Servers") { appModel.scanLocalMCPServers() }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
                    .disabled(appModel.localMCPScanState.isScanning)
                Button("Scan for Command-Line Tools…") { openCommandLineToolsTab() }
                    .keyboardShortcut("l", modifiers: [.command, .option])
                    .disabled(appModel.cliScanState.isScanning)
            } label: {
                Label(isAnyScanRunning ? "Scanning…" : "Scan This Mac", systemImage: "magnifyingglass")
            }
            .help("Scan this Mac for MCP servers or command-line tools")

            if isAnyScanRunning {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Scanning")
            }
        }

        ToolbarSpacer(.fixed)

        ToolbarItemGroup {
            Button("Update from Catalog", systemImage: "arrow.trianglehead.2.clockwise.rotate.90") {
                rowErrors["catalog"] = appModel.updateUserToolsFromCatalog()
            }
            .disabled(appModel.wholeCatalogUpdateCount == 0)
            .help("Update the catalog tools you added to their newest definitions")

            Menu {
                Button("New Tool…") { beginNewTool() }
                Button("Add from Library…") { openLibrary(at: .bundles) }
                Button("Add MCP Server…") { isAddingMCPServer = true }
            } label: {
                Label("Add", systemImage: "plus")
            }
            .help("Add a tool")
        }
    }

    private var isAnyScanRunning: Bool {
        appModel.localMCPScanState.isScanning || appModel.cliScanState.isScanning
    }

    /// DL-4: entry points navigate to Library ▸ Found on This Mac (cached
    /// results or the invitation) — only the in-tab button starts a scan.
    private func openCommandLineToolsTab() {
        openLibrary(at: .found)
    }

    private func openLibrary(at tab: ToolLibraryTab) {
        libraryInitialTab = tab
        isLibraryPresented = true
    }

    // MARK: Tool pools

    private var processTools: [ToolDefinition] {
        appModel.allTools.filter { !$0.isMCPBridge }
    }

    private var bridgeTools: [ToolDefinition] {
        appModel.tools.filter(\.isMCPBridge)
    }

    /// CLI-26/DV-5: provenance is the source key — scan-added tools group
    /// under Found on This Mac, hand-added ones under Added by You. Federico
    /// Viticci holds every tool of his CLIs, including the ones bridged from
    /// their own MCP servers (D86); those also stay on their server's page.
    private func commandLineTools(in group: ToolsSource.CommandLineGroup) -> [ToolDefinition] {
        if group == .federico {
            return appModel.allTools.filter(DefaultToolPresetPublisher.isFedericoTool)
        }
        return processTools.filter { tool in
            switch group {
            case .builtIn:
                return !tool.isUserDefined
            case .federico:
                return false
            case .otherCatalog:
                return DefaultToolPresetCatalog.preset(toolID: tool.id)?.publisher == .other
            case .added:
                return tool.isUserDefined && tool.provenance == nil && !isCatalogTool(tool)
            case .found:
                return tool.isUserDefined && tool.provenance != nil && !isCatalogTool(tool)
            }
        }
    }

    private func isCatalogTool(_ tool: ToolDefinition) -> Bool {
        DefaultToolPresetCatalog.preset(toolID: tool.id) != nil || FirstPartyMCPProviderCatalog.isLegacyProcessTool(tool)
    }

    /// Federico's installed CLIs with no tools added yet, matching the search.
    private var providersNotAdded: [FirstPartyMCPProvider] {
        appModel.firstPartyProvidersNotAdded.filter { provider in
            searchText.isEmpty || provider.name.localizedCaseInsensitiveContains(searchText)
        }
    }

    private var serverFamilies: [ServerFamily] {
        let grouped = Dictionary(grouping: bridgeTools, by: ToolFamily.bridgeIdentity(of:))
        let candidatesByIdentity = appModel.localMCPScanState.candidates.reduce(
            into: [String: LocalMCPServerCandidate]()
        ) { result, candidate in
            result[candidate.persistedServerIdentity] = result[candidate.persistedServerIdentity] ?? candidate
            if let bridgeIdentity = candidate.bridgeIdentity {
                result[bridgeIdentity] = result[bridgeIdentity] ?? candidate
            }
        }
        // A server whose runtime identity changed (a sign-out, an edited
        // config row) still belongs to its family through its config row,
        // so its page keeps Refresh and Sign In.
        let imported = ImportedMCPFamilies(tools: bridgeTools)
        let candidatesByFamily = appModel.localMCPScanState.candidates.reduce(
            into: [String: LocalMCPServerCandidate]()
        ) { result, candidate in
            if let family = imported.family(of: candidate), result[family] == nil {
                result[family] = candidate
            }
        }

        return grouped
            .map { identity, tools -> ServerFamily in
                let sorted = tools.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                let header = ServerHeaderModel(
                    identity: identity,
                    name: tools.first.map { ToolFamily($0).name } ?? ToolFamily.unnamedServerName,
                    totalCount: tools.count,
                    sharedCount: tools.count(where: { appModel.isToolExposed($0) }),
                    candidate: candidatesByIdentity[identity]
                        ?? candidatesByFamily[identity]
                        ?? tools.first?.mcpBridgeIdentity.flatMap { candidatesByIdentity[$0] },
                    serverURL: tools.first?.mcpBridge?.serverURL,
                    usesUpstreamOAuth: tools.contains { tool in
                        tool.mcpBridge?.headers.contains(where: \.isUpstreamOAuth) == true
                    }
                )
                return ServerFamily(header: header, tools: sorted)
            }
            .sorted { $0.header.name.localizedCaseInsensitiveCompare($1.header.name) == .orderedAscending }
    }

    /// The imported families, for `onChange`. It runs on every render, so it
    /// skips the headers, candidates, and sorting that `serverFamilies` builds.
    private var familyIdentities: [String] {
        Set(bridgeTools.map(ToolFamily.bridgeIdentity(of:))).sorted()
    }

    private var unimportedCandidates: [LocalMCPServerCandidate] {
        // Built once, outside the filter: building it per candidate read
        // every tool again for each server on every render.
        let imported = ImportedMCPFamilies(tools: bridgeTools)
        return appModel.localMCPScanState.candidates
            .filter { imported.family(of: $0) == nil }
            .sorted { lhs, rhs in
                if lhs.isNewSinceLastScan != rhs.isNewSinceLastScan {
                    return lhs.isNewSinceLastScan
                }
                return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
            }
    }

    private func toolsInSelection(_ source: ToolsSource, families: [ServerFamily]) -> [ToolDefinition] {
        switch source {
        case .all: appModel.allTools
        case .commandLine(let group): commandLineTools(in: group)
        case .allMCP: bridgeTools
        case .mcpLocation(let location): families.filter { $0.header.location == location }.flatMap(\.tools)
        case .server(let identity): families.first { $0.id == identity }?.tools ?? []
        case .candidate: []
        }
    }

    // MARK: Section building

    private func sections(_ page: ToolsPageState) -> [ToolsSection] {
        let visible = page.visibleTools
        switch page.source {
        case .all:
            let process = visible.filter { !$0.isMCPBridge }
            switch groupBy {
            case .category: return categorySections(process) + serverSections(visible, families: page.families)
            case .source: return sourceSections(process) + serverSections(visible, families: page.families)
            case .capability: return capabilitySections(visible)
            }
        case .commandLine(let group):
            switch groupBy {
            case .category: return categorySections(visible)
            case .capability: return capabilitySections(visible)
            case .source: return [makeSection(id: "source.\(group.rawValue)", title: group.title, tools: visible)]
            }
        case .allMCP:
            return serverSections(visible, families: page.families)
        case .mcpLocation(let location):
            return serverSections(visible, families: page.families.filter { $0.header.location == location })
        case .server(let identity):
            if groupBy == .capability {
                return capabilitySections(visible)
            }
            var flat = makeSection(id: "server.\(identity)", title: "Tools", tools: visible)
            flat.isFlat = true
            return [flat]
        case .candidate:
            return []
        }
    }

    private func categorySections(_ tools: [ToolDefinition]) -> [ToolsSection] {
        let grouped = Dictionary(grouping: tools, by: \.category)
        return grouped.keys
            .sorted { $0.title < $1.title }
            .compactMap { category in
                guard let tools = grouped[category], !tools.isEmpty else { return nil }
                return makeSection(id: "category.\(category.rawValue)", title: category.title, tools: tools)
            }
    }

    private func sourceSections(_ tools: [ToolDefinition]) -> [ToolsSection] {
        let ids = Set(tools.map(\.id))
        return ToolsSource.CommandLineGroup.allCases.compactMap { group in
            let groupTools = commandLineTools(in: group).filter { ids.contains($0.id) }
            guard !groupTools.isEmpty else { return nil }
            return makeSection(id: "source.\(group.rawValue)", title: group.title, tools: groupTools)
        }
    }

    private func capabilitySections(_ tools: [ToolDefinition]) -> [ToolsSection] {
        let order: [ToolCapability] = [.readOnly, .write, .destructive]
        let grouped = Dictionary(grouping: tools, by: \.capability)
        return order.compactMap { capability in
            guard let tools = grouped[capability], !tools.isEmpty else { return nil }
            return makeSection(id: "capability.\(capability.rawValue)", title: capability.title, tools: tools)
        }
    }

    private func serverSections(_ visible: [ToolDefinition], families: [ServerFamily]) -> [ToolsSection] {
        let visibleIDs = Set(visible.map(\.id))
        return families.compactMap { family in
            let tools = family.tools.filter { visibleIDs.contains($0.id) }
            guard !tools.isEmpty || searchText.isEmpty else { return nil }
            return ToolsSection(
                id: "server.\(family.id)",
                title: family.header.name,
                tools: tools,
                sharedCount: tools.count(where: { appModel.isToolExposed($0) }),
                server: family.header
            )
        }
    }

    private func makeSection(id: String, title: String, tools: [ToolDefinition]) -> ToolsSection {
        let sorted = tools.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return ToolsSection(
            id: id,
            title: title,
            tools: sorted,
            sharedCount: sorted.count(where: { appModel.isToolExposed($0) }),
            server: nil
        )
    }

    // MARK: Section headers and rows

    /// The section's name comes first: beside an open inspector the header
    /// drops its shared count before it shortens the name.
    private func sectionHeader(for section: ToolsSection) -> some View {
        ViewThatFits(in: .horizontal) {
            sectionHeader(for: section, showsCounts: true)
            sectionHeader(for: section, showsCounts: false)
        }
    }

    private func sectionHeader(for section: ToolsSection, showsCounts: Bool) -> some View {
        HStack(spacing: Space.s2) {
            Button {
                toggleCollapsed(section.id)
            } label: {
                HStack(spacing: Space.s2) {
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(collapsedSectionIDs.contains(section.id) ? -90 : 0))
                    if section.server != nil {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                            .foregroundStyle(.teal)
                            .accessibilityHidden(true)
                    }
                    Text(section.title)
                        .font(TypeRamp.cardTitle)
                        .lineLimit(1)
                        // Unshrinkable with the counts, so a header that
                        // would shorten the name gives way to the plain one.
                        .fixedSize(horizontal: showsCounts, vertical: false)
                    Text("(\(section.tools.count))")
                        .font(TypeRamp.rowDetail)
                        .foregroundStyle(.secondary)
                        .countText()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(section.title), \(counted(section.tools.count, "tool"))")
            .accessibilityValue(collapsedSectionIDs.contains(section.id) ? "Collapsed" : "Expanded")

            if let server = section.server {
                if let glyph = status(for: server).kind.columnGlyph {
                    Image(systemName: glyph.systemImage)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(glyph.tint)
                        .symbolRenderingMode(.hierarchical)
                        .help(glyph.help)
                        .accessibilityLabel(glyph.help)
                }
            }

            Spacer(minLength: 0)

            if let server = section.server {
                if showsCounts {
                    Text("\(server.sharedCount) of \(server.totalCount) shared")
                        .font(TypeRamp.rowDetail)
                        .foregroundStyle(.secondary)
                        .countText()
                        .lineLimit(1)
                        .fixedSize()
                }
                Button("Open", systemImage: "chevron.right") {
                    sourceBinding.wrappedValue = .server(server.identity)
                }
                .labelStyle(.titleAndIcon)
                .controlSize(.small)
                .help("Open \(server.name): status, sign-in, refresh, and sharing")
            } else {
                if showsCounts {
                    Text("\(section.sharedCount) shared")
                        .font(TypeRamp.rowDetail)
                        .foregroundStyle(.secondary)
                        .countText()
                        .lineLimit(1)
                        .fixedSize()
                }

                ToolSharingButton(name: section.title, tools: section.tools, compact: true) { failures in
                    recordSharingResult(failures, tools: section.tools, key: section.id)
                }
            }
        }
    }

    @ViewBuilder
    private func sectionRows(for section: ToolsSection, menuSelection: ToolMultiSelection?) -> some View {
        if let groupError = rowErrors[section.id] {
            ErrorRow(message: groupError)
                .selectionDisabled()
        }

        ForEach(section.tools) { tool in
            toolRow(for: tool, menuSelection: menuSelection)
                .tag(tool.id)
        }
    }

    /// `menuSelection` is set while several tools in view are selected; a
    /// row in that selection gets the bulk menu, any other row its own.
    private func toolRow(for tool: ToolDefinition, menuSelection: ToolMultiSelection?) -> some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            ToolRowView(
                tool: tool,
                isShared: appModel.isToolExposed(tool),
                error: rowErrors[tool.id],
                compactSharing: compactSharing,
                onSharingResult: { rowErrors[tool.id] = $0[tool.id] }
            )

            if missingExecutableToolIDs.contains(tool.id) {
                missingExecutableRow(for: tool)
            }

            if appModel.provenanceIdentityChanges[tool.id] != nil {
                identityChangedRow(for: tool)
            }

            if appModel.isCatalogUpdateAvailable(for: tool) {
                catalogUpdateRow(for: tool)
            }
        }
        .contextMenu {
            if let menuSelection, selectedToolIDs.contains(tool.id) {
                selectionMenu(menuSelection)
            } else {
                Button("Share With…") { sharingSelection = [tool] }
                Button("Test Tool…") { testingTool = tool }
                if appModel.isCatalogUpdateAvailable(for: tool) {
                    Button("Update from Catalog") {
                        rowErrors[tool.id] = appModel.updateUserToolFromCatalog(id: tool.id)
                    }
                }
                if !tool.isMCPBridge {
                    Button("Duplicate") { duplicate(tool) }
                }
                if tool.isUserDefined {
                    Divider()
                    Button("Remove…", role: .destructive) { toolPendingRemoval = tool }
                }
            }
        }
    }

    @ViewBuilder
    private func selectionMenu(_ selection: ToolMultiSelection) -> some View {
        if let tools = selectionTarget.several {
            Button("Share With…") { sharingSelection = tools }
        }
        if let title = selection.removeTitle {
            Divider()
            Button(title, role: .destructive) { removeSelection() }
        }
    }

    /// Quiet unless the update changes what the tool may do or what it
    /// needs from macOS; then it is orange and says so.
    private func catalogUpdateRow(for tool: ToolDefinition) -> some View {
        let changesPermissions = Self.catalogUpdateChangesPermissions(tool)
        return HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
            Text(changesPermissions
                ? "A newer version in the catalog changes this tool's permissions."
                : "A newer version is in the catalog.")
                .font(TypeRamp.rowDetail)
                .foregroundStyle(changesPermissions ? Color.orange : .secondary)

            Spacer()

            Button("Update from Catalog") {
                rowErrors[tool.id] = appModel.updateUserToolFromCatalog(id: tool.id)
            }
            .controlSize(.small)
        }
    }

    /// Whether updating `tool` from its catalog preset changes its
    /// capability, whether it asks, or the macOS permissions it needs.
    private static func catalogUpdateChangesPermissions(_ tool: ToolDefinition) -> Bool {
        guard let preset = DefaultToolPresetCatalog.preset(toolID: tool.id),
              let updated = try? preset.draft.makeTool(id: tool.id, permissionEpoch: tool.permissionEpoch) else {
            return false
        }
        return updated.capability != tool.capability
            || updated.asksBeforeRunning != tool.asksBeforeRunning
            || Set(updated.permissionRequirements) != Set(tool.permissionRequirements)
    }

    /// CLI-27 — never auto-removed, never auto-unshared for a missing file.
    private func missingExecutableRow(for tool: ToolDefinition) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
            Label(
                "This tool's file is missing — it was at \(tool.executablePath). Edit the tool to point at a new file, or remove it.",
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(TypeRamp.rowDetail)
            .foregroundStyle(.red)
            .textSelection(.enabled)

            Spacer()

            Button("Edit") { openInspector(for: tool, at: .definition) }
                .controlSize(.small)
            Button("Remove…", role: .destructive) { toolPendingRemoval = tool }
                .controlSize(.small)
        }
    }

    /// CLI-30 (R16) — identity change already flipped sharing off in the model;
    /// this row says so and routes to the provenance record.
    private func identityChangedRow(for tool: ToolDefinition) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
            Label(
                "\(tool.name) changed publisher since you added it — review before sharing again.",
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(TypeRamp.rowDetail)
            .foregroundStyle(.orange)
            .textSelection(.enabled)

            Spacer()

            Button("Review…") { openInspector(for: tool, at: .overview) }
                .controlSize(.small)
        }
    }

    private func openInspector(for tool: ToolDefinition, at tab: ToolInspectorTab) {
        selectedToolIDs = [tool.id]
        inspectorTabRequest = tab
        appModel.isToolInspectorPresented = true
    }

    // MARK: Scan status section (All MCP Servers page)

    private var scanStatusSection: some View {
        Section {
            if appModel.localMCPScanState.isScanning {
                HStack(spacing: Space.s2) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Scanning this Mac for MCP servers…")
                        .font(TypeRamp.rowDetail)
                        .foregroundStyle(.secondary)
                }
                .selectionDisabled()
            }

            if case .failed(let message) = appModel.localMCPScanState {
                HStack(spacing: Space.s2) {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(TypeRamp.rowDetail)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                    Button("Retry") { appModel.scanLocalMCPServers() }
                }
                .selectionDisabled()
            }

            if let message = appModel.localMCPErrorMessage, lastImportServerID == nil {
                ErrorRow(message: message)
                    .selectionDisabled()
            }

            if showsScanEmptyState {
                EmptyState(
                    "No MCP servers yet",
                    systemImage: "point.3.connected.trianglepath.dotted",
                    message: "Scan this Mac to find MCP servers from Claude, Codex, Cursor, VS Code, Zed, Gemini, and other AI apps' configs.",
                    actionTitle: "Scan This Mac",
                    action: { appModel.scanLocalMCPServers() }
                )
                .selectionDisabled()
            }

            notImportedNote(unimportedCandidates.count)

            if case .stale(let lastScan, _) = appModel.localMCPFreshness {
                HStack(spacing: Space.s2) {
                    Text("Scan results may be out of date — MCP configs changed since \(lastScan.formatted(date: .omitted, time: .shortened)).")
                        .font(TypeRamp.truthNote)
                        .foregroundStyle(.secondary)
                    Button("Scan This Mac") { appModel.scanLocalMCPServers() }
                        .font(TypeRamp.truthNote)
                }
                .selectionDisabled()
            } else if let lastScanDate = appModel.localMCPScanState.lastScanDate {
                Text("Last scan: \(lastScanDate.formatted(date: .omitted, time: .shortened))")
                    .font(TypeRamp.truthNote)
                    .foregroundStyle(.secondary)
                    .selectionDisabled()
            }
        }
    }

    /// The servers a page knows about but has no tools of.
    @ViewBuilder
    private func notImportedNote(_ count: Int) -> some View {
        if count > 0 {
            Text("\(counted(count, "server")) not imported yet. Select one in the column on the left to see its tools.")
                .font(TypeRamp.truthNote)
                .foregroundStyle(.secondary)
                .countText()
                .selectionDisabled()
        }
    }

    private var showsScanEmptyState: Bool {
        !appModel.localMCPScanState.isScanning &&
            unimportedCandidates.isEmpty &&
            bridgeTools.isEmpty &&
            !isScanFailed
    }

    /// LM-3 — the old overview pills survive as one status line. The
    /// servers not imported yet are counted once, in the scan status
    /// section, and each one is a row in the source column.
    private func scanSummaryLine(importedCount: Int) -> String {
        let candidates = appModel.localMCPScanState.candidates
        guard !candidates.isEmpty || !bridgeTools.isEmpty else {
            return "None found yet"
        }
        let newCount = candidates.count(where: \.isNewSinceLastScan)
        let imported = "\(importedCount) imported"
        return newCount > 0 ? "\(newCount) new · \(imported)" : imported
    }

    private var isScanFailed: Bool {
        if case .failed = appModel.localMCPScanState { return true }
        return false
    }

    // MARK: Empty states

    private var showsPageEmptyState: Bool {
        appModel.allTools.isEmpty &&
            appModel.localMCPScanState.candidates.isEmpty &&
            !appModel.localMCPScanState.isScanning &&
            searchText.isEmpty
    }

    private var pageEmptyState: some View {
        ContentUnavailableView {
            Label("No tools yet", systemImage: "wrench.and.screwdriver")
        } description: {
            Text("Add tools from the library, make your own, or scan this Mac for the MCP servers your AI apps already use.")
        } actions: {
            Button("Add from Library…") { openLibrary(at: .bundles) }
            Button("New Tool…") { beginNewTool() }
            Button("Scan This Mac") { appModel.scanLocalMCPServers() }
        }
    }

    private func isSearchResultEmpty(_ page: ToolsPageState) -> Bool {
        guard !searchText.isEmpty, page.visibleTools.isEmpty else { return false }
        if case .commandLine(.federico) = page.source, !providersNotAdded.isEmpty {
            return false
        }
        if case .candidate(let id) = page.source,
           let candidate = unimportedCandidates.first(where: { $0.id == id }) {
            return !(candidate.probe?.tools ?? []).contains { CandidateToolRows.matches($0, searchText) }
        }
        return true
    }

    // MARK: Counts and filtering

    private var sharedCount: Int {
        appModel.allTools.count(where: { appModel.isToolExposed($0) })
    }

    private func matchesFilter(_ tool: ToolDefinition) -> Bool {
        matches(tool, filter: filter)
    }

    private func matches(_ tool: ToolDefinition, filter: ToolsFilter) -> Bool {
        switch filter {
        case .all:
            true
        case .shared:
            appModel.isToolExposed(tool)
        case .asksFirst:
            appModel.isToolExposed(tool) && tool.asksBeforeRunning
        case .readOnly:
            appModel.isToolExposed(tool) && !tool.asksBeforeRunning
        case .needsAccess:
            appModel.isToolExposed(tool) && tool.permissionRequirements.contains(.fullDiskAccess)
        case .notShared:
            !appModel.isToolExposed(tool)
        case .flexibleCommand:
            tool.isGenericCLIAdapter
        }
    }

    private func matchesSearch(_ tool: ToolDefinition) -> Bool {
        guard !searchText.isEmpty else { return true }
        let haystacks = [
            tool.name,
            tool.summary,
            tool.id,
            tool.executablePath,
            tool.mcpBridgeServerName ?? "",
            tool.mcpBridgeToolName ?? ""
        ]
        return haystacks.contains { $0.localizedCaseInsensitiveContains(searchText) }
    }

    // MARK: Actions

    /// The one tool the single-tool keys act on: the only selected tool in
    /// view. Nil while several are selected in view, or none is.
    private var selectedTool: ToolDefinition? {
        selectionTarget.tool
    }

    /// What the keys and the bulk verbs act on (D92): only the selected
    /// tools drawn on the page, whether one id is selected or many. It looks
    /// at the page once, so call this once per use, never per row.
    private var selectionTarget: ToolSelectionTarget {
        guard !selectedToolIDs.isEmpty else { return .none }
        return Self.target(of: selectedToolsInView(sections(pageState)))
    }

    /// The tool the inspector shows: the one selected tool in view, or a
    /// lone selected tool whose row is out of view (a tool just made or
    /// duplicated under a filter stays open). The keys never act on that one.
    private func inspectedTool(for target: ToolSelectionTarget) -> ToolDefinition? {
        if let tool = target.tool { return tool }
        guard case .none = target, selectedToolIDs.count == 1, let id = selectedToolIDs.first else {
            return nil
        }
        return appModel.allTools.first { $0.id == id }
    }

    private static func target(of tools: [ToolDefinition]) -> ToolSelectionTarget {
        switch tools.count {
        case 0: .none
        case 1: .one(tools[0])
        default: .several(tools)
        }
    }

    /// The selected tools drawn on the page, in list order
    /// (`ToolMultiSelection.inView`).
    private func selectedToolsInView(_ sections: [ToolsSection]) -> [ToolDefinition] {
        ToolMultiSelection.inView(
            selected: selectedToolIDs,
            sections: sections.map { (id: $0.id, isFlat: $0.isFlat, tools: $0.tools) },
            collapsedSectionIDs: collapsedSectionIDs,
            id: \.id
        )
    }

    private func multiSelection(of tools: [ToolDefinition]) -> ToolMultiSelection {
        ToolMultiSelection(members: tools.map { tool in
            ToolMultiSelection.Member(
                id: tool.id,
                isRemovable: tool.isUserDefined,
                isShared: appModel.isToolExposed(tool)
            )
        })
    }

    /// ⌫, the bulk menu, and the inspector's Remove: confirms the tools the
    /// owner added. One of them gets the single-tool dialog; built-in tools
    /// stay, and with none to remove nothing opens.
    private func removeSelection() {
        switch selectionTarget {
        case .none:
            break
        case .one(let tool):
            if tool.isUserDefined {
                toolPendingRemoval = tool
            }
        case .several(let tools):
            let batch = multiSelection(of: tools)
            if batch.removableIDs.count > 1 {
                selectionPendingRemoval = batch
            } else if let tool = tools.first(where: \.isUserDefined) {
                toolPendingRemoval = tool
            }
        }
    }

    private func recordSharingResult(_ failures: [String: String], tools: [ToolDefinition], key: String? = nil) {
        var errors = rowErrors
        if let key { errors[key] = failures.values.first }
        for tool in tools { errors[tool.id] = failures[tool.id] }
        rowErrors = errors
    }

    private func duplicate(_ tool: ToolDefinition) {
        guard !tool.isMCPBridge else {
            rowErrors[tool.id] = "Imported tools can't be duplicated. Refresh their MCP server instead."
            return
        }
        var draft = ToolDefinitionDraft(tool: tool)
        draft.name += " Copy"
        if let error = appModel.addUserTool(from: draft) {
            rowErrors[tool.id] = error
        } else if let newTool = appModel.tools.last(where: \.isUserDefined) {
            selectedToolIDs = [newTool.id]
            appModel.isToolInspectorPresented = true
        }
    }

    private func performRemoval(of tool: ToolDefinition) {
        rowErrors[tool.id] = appModel.deleteUserTool(id: tool.id)
        if rowErrors[tool.id] == nil {
            selectedToolIDs.remove(tool.id)
        }
    }

    /// Removes exactly the tools the confirmation opened with, in one
    /// transaction. An error shows on the batch's first row.
    private func performRemoval(of batch: ToolMultiSelection) {
        let ids = batch.removableIDs
        if let error = appModel.deleteUserTools(ids: Set(ids)) {
            if let first = ids.first {
                rowErrors[first] = error
            }
        } else {
            for id in ids {
                rowErrors[id] = nil
            }
            selectedToolIDs = []
        }
    }

    private func performRefresh(_ request: ServerRefreshRequest) {
        lastImportServerID = request.candidateID
        appModel.importLocalMCPServer(candidateID: request.candidateID, intent: .update)
    }

    /// Importing a detected server turns its column row into a server row;
    /// remember the identity so the page follows it there.
    private func importServer(_ candidate: LocalMCPServerCandidate) {
        lastImportServerID = candidate.id
        lastImportServerIdentity = candidate.persistedServerIdentity
        appModel.importLocalMCPServer(candidateID: candidate.id, intent: .add)
    }

    private func followImportedFamily() {
        if case .server(let identity) = source, !familyIdentities.contains(identity),
           let signInPage, signInPage.source == source,
           let candidate = appModel.localMCPScanState.candidate(id: signInPage.candidateID),
           let family = ImportedMCPFamilies(tools: bridgeTools).family(of: candidate) {
            source = .server(family)
            return
        }
        guard case .candidate = source,
              let identity = lastImportServerIdentity,
              familyIdentities.contains(identity) else {
            return
        }
        lastImportServerIdentity = nil
        source = .server(identity)
    }

    /// After Add MCP Server…, opens the new server's page and follows its
    /// import there, as Import does (D94). A server whose tools are already
    /// here (another app listed it first) opens its imported page.
    private func followAddedServer() {
        guard let id = appModel.addedMCPServerCandidateID else { return }
        appModel.addedMCPServerCandidateID = nil
        guard let candidate = appModel.localMCPScanState.candidate(id: id) else { return }
        lastImportServerID = id
        selectedToolIDs = []
        if let family = ImportedMCPFamilies(tools: bridgeTools).family(of: candidate) {
            source = .server(family)
        } else {
            lastImportServerIdentity = candidate.persistedServerIdentity
            source = .candidate(id)
        }
    }

    /// Removes the server from MacRemote's list; the rescan that follows
    /// removes its tools unless another app lists it. Errors stay on its page.
    private func performServerRemoval(_ request: ServerRemovalRequest) {
        if let error = appModel.removeAddedMCPServer(candidateID: request.candidateID) {
            rowErrors["remove.\(request.candidateID)"] = error
        } else {
            rowErrors["remove.\(request.candidateID)"] = nil
            source = .allMCP
        }
    }

    /// Opening an HTTP server's page checks it, so the page reports a live
    /// state instead of waiting for Refresh. AppModel decides whether a check
    /// is due.
    private func checkOpenedServerIfNeeded() {
        let candidate: LocalMCPServerCandidate?
        switch effectiveSource {
        case .server(let identity):
            candidate = serverFamilies.first { $0.id == identity }?.header.candidate
        case .candidate(let id):
            candidate = unimportedCandidates.first { $0.id == id }
        case .all, .allMCP, .mcpLocation, .commandLine:
            candidate = nil
        }
        if let candidate {
            appModel.checkMCPServer(candidateID: candidate.id)
        }
    }

    private func signIn(candidateID: String) {
        lastSignInServerID = candidateID
        signInPage = (source, candidateID)
        appModel.signInToMCPServer(candidateID: candidateID)
    }

    /// Why the last removal, import, or sign-in on this server's page failed.
    private func serverErrors(for candidate: LocalMCPServerCandidate?) -> [String?] {
        guard let candidate else { return [] }
        return [
            rowErrors["remove.\(candidate.id)"],
            candidate.id == lastImportServerID ? appModel.localMCPErrorMessage : nil,
            candidate.id == lastSignInServerID ? appModel.mcpSignInErrorMessage : nil
        ]
    }

    private func beginNewTool() {
        appModel.isToolInspectorPresented = true
        isCreatingNewTool = true
    }

    private func consumePendingToolsCommand() {
        guard let command = appModel.pendingToolsCommand else { return }
        switch command {
        case .newTool:
            beginNewTool()
        case .addFromLibrary:
            openLibrary(at: .bundles)
        case .scanCommandLineTools:
            openCommandLineToolsTab()
        case .showReadOnly:
            // Connection's count covers every tool, so show them all, filtered.
            storedSource = ToolsSource.all.rawValue
            filter = .readOnly
        }
        appModel.clearPendingToolsCommand()
    }

    // MARK: Missing-executable check (§5.6 — cheap stat, refreshed on tool
    // changes and after each CLI scan; missing files are flagged, never acted on)

    private struct MissingFileCheckKey: Equatable {
        let paths: [String]
        let lastCLIScanDate: Date?
    }

    private var missingFileCheckKey: MissingFileCheckKey {
        MissingFileCheckKey(
            paths: appModel.tools.filter { $0.isUserDefined && !$0.isMCPBridge }.map(\.executablePath),
            lastCLIScanDate: appModel.cliScanState.lastScanDate
        )
    }

    private func refreshMissingExecutables() async {
        let checkable = appModel.tools
            .filter { $0.isUserDefined && !$0.isMCPBridge }
            .map { (id: $0.id, path: $0.executablePath) }
        let missing = await Task.detached(priority: .utility) {
            Set(checkable.filter { !FileManager.default.fileExists(atPath: $0.path) }.map(\.id))
        }.value
        missingExecutableToolIDs = missing
    }

    private func toggleCollapsed(_ id: String) {
        withAnimation(.snappy) {
            if collapsedSectionIDs.contains(id) {
                collapsedSectionIDs.remove(id)
            } else {
                collapsedSectionIDs.insert(id)
            }
        }
    }

    private func handleKeyPress(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.contains(.command), let tool = selectedTool else { return .ignored }
        if press.key == KeyEquivalent("s"), press.modifiers.contains(.control) {
            sharingSelection = [tool]
            return .handled
        }
        if press.key == KeyEquivalent("d") {
            duplicate(tool)
            return .handled
        }
        if press.key == .return {
            // D4: while a request pends, ⌘⏎ belongs to Requests ▸ Approve —
            // never let a misdirected Return open anything else, let alone approve.
            guard appModel.frontmostPendingInterrupt == nil else { return .ignored }
            testingTool = tool
            return .handled
        }
        return .ignored
    }

    // MARK: Dialog bindings

    private var removalDialogPresented: Binding<Bool> {
        Binding(
            get: { toolPendingRemoval != nil },
            set: { if !$0 { toolPendingRemoval = nil } }
        )
    }

    private var selectionRemovalDialogPresented: Binding<Bool> {
        Binding(
            get: { selectionPendingRemoval != nil },
            set: { if !$0 { selectionPendingRemoval = nil } }
        )
    }

    private var refreshDialogPresented: Binding<Bool> {
        Binding(
            get: { serverPendingRefresh != nil },
            set: { if !$0 { serverPendingRefresh = nil } }
        )
    }

    private var serverRemovalDialogPresented: Binding<Bool> {
        Binding(
            get: { serverPendingRemoval != nil },
            set: { if !$0 { serverPendingRemoval = nil } }
        )
    }

    static func sourceTitle(_ source: String) -> String {
        switch source {
        case FirstPartyMCPProviderCatalog.discoverySource: "Federico Viticci"
        case AddedMCPServers.source: "Added by You"
        case "claude_extension": "Claude Extension"
        case "claude_runtime": "Claude Runtime"
        case "claude_desktop": "Claude Desktop"
        case "claude_code": "Claude Code"
        case "codex": "Codex"
        case "grok": "Grok"
        case "opencode": "OpenCode"
        case "cursor": "Cursor"
        case "lmstudio": "LM Studio"
        case "xcode_coding_assistant": "Xcode"
        case "vscode": "VS Code"
        case "windsurf": "Windsurf"
        case "zed": "Zed"
        case "gemini": "Gemini CLI"
        case "antigravity": "Antigravity"
        case "copilot_cli": "Copilot CLI"
        case "cline": "Cline"
        default: source
        }
    }
}

// MARK: - Tool row

private struct ToolRowView: View {
    @Environment(AppModel.self) private var appModel

    let tool: ToolDefinition
    let isShared: Bool
    let error: String?
    let compactSharing: Bool
    let onSharingResult: ([String: String]) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            // The name matters most. As the column narrows the row first drops
            // the chips that repeat what the picker and the inspector say,
            // then shows the capability as its symbol, and only then shortens
            // the name.
            ViewThatFits(in: .horizontal) {
                line(chips: .all, fullName: true)
                line(chips: .capability, fullName: true)
                line(chips: .symbol, fullName: true)
                line(chips: .symbol, fullName: false)
            }

            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(TypeRamp.rowDetail)
                    .rowTint(.red)
                    .textSelection(.enabled)
            }
        }
        .help(tool.summary)
    }

    private var iconView: some View {
        Image(systemName: tool.isMCPBridge ? "point.3.connected.trianglepath.dotted" : tool.category.iconSystemImage)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(width: 24, height: 24)
            .accessibilityHidden(true)
    }

    /// How much a row's chips say; see `body`.
    private enum ChipDetail {
        case all, capability, symbol
    }

    private func line(chips detail: ChipDetail, fullName: Bool) -> some View {
        HStack(spacing: compactSharing ? Space.s1 : Space.s3) {
            iconView
                .opacity(isShared ? 1 : 0.62)

            Text(tool.name)
                .lineLimit(fullName ? 1 : 2)
                // At its full width the name cannot be squeezed, so a line
                // that would shorten it does not fit and the next one is tried.
                .fixedSize(horizontal: fullName, vertical: !fullName)

            Spacer(minLength: 0)

            chips(detail)

            ToolSharingButton(name: tool.name, tools: [tool], compact: compactSharing, onResult: onSharingResult)
        }
    }

    private func chips(_ detail: ChipDetail) -> some View {
        HStack(spacing: Space.s1) {
            if detail == .all {
                if tool.isGenericCLIAdapter {
                    StateChip("Flexible Command", role: .off)
                }
            }
            if let risk = ToolRowRisk(tool) {
                if detail == .symbol {
                    risk.chip.symbolOnly()
                } else {
                    risk.chip
                }
            }
            permissionDots
        }
    }

    @ViewBuilder
    private var permissionDots: some View {
        if !tool.permissionRequirements.isEmpty {
            HStack(spacing: Space.s1) {
                ForEach(tool.permissionRequirements, id: \.self) { requirement in
                    Image(systemName: requirement.systemImage)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .help(requirement.title)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Needs \(tool.permissionRequirements.map(\.title).joined(separator: ", "))")
        }
    }
}

// MARK: - Detected (unimported) server tool preview

/// The upstream tool list of a server that is not imported yet: read-only
/// rows, so you can see what Import would bring in.
private struct CandidateToolRows: View {
    let candidate: LocalMCPServerCandidate
    let searchText: String

    var body: some View {
        if let tools = candidate.probe?.tools, !tools.isEmpty {
            let visible = tools.filter { Self.matches($0, searchText) }
            Section {
                ForEach(visible) { tool in
                    CandidateToolInfoRow(tool: tool)
                        .selectionDisabled()
                }
            } header: {
                Text("\(visible.count) of \(counted(tools.count, "tool"))")
                    .font(TypeRamp.cardTitle)
                    .countText()
            }
        } else {
            Text(candidate.needsSignIn
                ? "Sign in to see this server's tools."
                : "No tool list is available — check this server again.")
                .font(TypeRamp.rowDetail)
                .foregroundStyle(.secondary)
                .selectionDisabled()
        }
    }

    static func matches(_ tool: LocalMCPToolSummary, _ searchText: String) -> Bool {
        guard !searchText.isEmpty else { return true }
        return [tool.displayTitle, tool.name, tool.description ?? ""].contains {
            $0.localizedCaseInsensitiveContains(searchText)
        }
    }
}

private struct CandidateToolInfoRow: View {
    let tool: LocalMCPToolSummary

    var body: some View {
        HStack(spacing: Space.s3) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: Space.s1) {
                HStack(spacing: Space.s2) {
                    Text(tool.displayTitle)
                        .lineLimit(1)
                    Text(tool.name)
                        .font(TypeRamp.machineCaption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                if let description = tool.description, !description.isEmpty {
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer()

            // Like a tool row, only a tool that will ask gets a chip.
            if tool.capability != .readOnly {
                StateChip(capability: tool.capability)
            }
        }
    }
}

// MARK: - Shared error row

private struct ErrorRow: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(TypeRamp.rowDetail)
            .foregroundStyle(.red)
            .textSelection(.enabled)
    }
}
