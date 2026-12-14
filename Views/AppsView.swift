import SwiftUI

/// Apps — one card per connected app (spec §5.2). Absorbs the old Clients
/// surface: identity, token liveness, the Details grid, bulk verbs, and the
/// per-tool Always Allow policy list grouped by category.
struct AppsView: View {
    /// Live token state changes without any UI event, so an open window
    /// re-reads it on a slow beat rather than letting a card claim a session
    /// that has lapsed.
    private static let livenessInterval: Duration = .seconds(30)

    @Environment(AppModel.self) private var appModel
    @State private var searchText = ""
    @State private var expandAll = DetailsExpandAll()
    @State private var signOutSummary: String?
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        Group {
            if appModel.connectedClients.isEmpty {
                EmptyState(
                    "No apps yet",
                    systemImage: "app.badge.checkmark",
                    message: "Go public, paste your link into an app like Claude, then approve its request here.",
                    actionTitle: "Copy Public URL",
                    action: { appModel.copyPublicURL() }
                )
            } else {
                appList
            }
        }
        .pageContainerShape()
        .navigationTitle("Apps")
        .navigationSubtitle(subtitle)
        .searchable(text: $searchText, prompt: "Search apps")
        .searchFocused($isSearchFocused)
        .onChange(of: appModel.searchFocusToken) {
            isSearchFocused = true
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.livenessInterval)
                guard !Task.isCancelled else { return }
                appModel.refreshConnectedClients()
            }
        }
    }

    private var subtitle: String {
        let all = appModel.connectedClients.count
        let active = appModel.connectedClients.count { $0.sessionState == .active }
        return active == all
            ? "\(all) connected"
            : "\(all) connected · \(active) signed in"
    }

    private var matchingClients: [ConnectedClient] {
        guard !searchText.isEmpty else { return appModel.connectedClients }
        return appModel.connectedClients.filter { Self.matches($0, query: searchText) }
    }

    /// What the user typed, matched loosely on purpose — this is a filter over
    /// a list already on screen, not brand inference, which stays exact (see
    /// `Models/ConnectedAppIdentity.swift`). IDs match by prefix so a copied
    /// prefix finds its app without a partial hash matching by accident.
    static func matches(_ client: ConnectedClient, query: String) -> Bool {
        let normalizedQuery = ConnectedAppIdentity.normalize(query)
        let rawQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedQuery.isEmpty || !rawQuery.isEmpty else { return true }

        let identity = ConnectedAppIdentity.resolve(
            name: client.name,
            redirectURIs: client.redirectURIs
        )
        if !normalizedQuery.isEmpty {
            if ConnectedAppIdentity.normalize(client.name).contains(normalizedQuery)
                || ConnectedAppIdentity.normalize(client.displayName).contains(normalizedQuery)
                || ConnectedAppIdentity.normalize(identity.displayName).contains(normalizedQuery) {
                return true
            }
        }
        guard !rawQuery.isEmpty else { return false }
        return client.id.lowercased().hasPrefix(rawQuery)
            || client.trustID.lowercased().hasPrefix(rawQuery)
    }

    @ViewBuilder
    private var appList: some View {
        let clients = matchingClients
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Space.s6) {
                if let signOutSummary {
                    InlineSummaryRow(text: signOutSummary) {
                        self.signOutSummary = nil
                    }
                }
                if clients.isEmpty {
                    Text("No apps match \u{201C}\(searchText)\u{201D}.")
                        .font(TypeRamp.rowDetail)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, Space.s6)
                }
                // Order comes from the coordinator's snapshot (signed in, then
                // mid-sign-in, then lapsed); the view never re-sorts.
                ForEach(clients) { client in
                    AppCard(
                        client: client,
                        expandAll: $expandAll,
                        onSignedOut: { signOutSummary = $0 }
                    )
                }
            }
            .padding(Space.s5)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
    }
}

// MARK: - AppCard

private struct AppCard: View {
    /// Below this a card's tool list is short enough to scan; above it the
    /// per-card filter earns its space (spec §5.2 progressive disclosure).
    private static let toolFilterThreshold = 8

    @Environment(AppModel.self) private var appModel
    let client: ConnectedClient
    let expandAll: Binding<DetailsExpandAll>
    let onSignedOut: (String) -> Void

    @State private var isConfirmingAllowAll = false
    @State private var isConfirmingSignOut = false
    @State private var expandedCategories: Set<ToolCategory> = []
    @State private var actionSummary: String?
    @State private var toolFilter = ""

    var body: some View {
        // Read once per render. Every count on the card comes from these two,
        // so the badge, the bulk verbs, and the dialogs can never disagree.
        let summary = appModel.toolPolicySummary(for: client.id)
        let allowedToolIDs = appModel.alwaysAllowedToolIDs(for: client.id)
        Card {
            VStack(alignment: .leading, spacing: Space.s3) {
                header(summary)
                metaLine
                accessLine

                DetailsDisclosure(id: "apps.details.\(client.id)", expandAll: expandAll) {
                    KeyValueGrid(rows: detailRows) { row in
                        appModel.appendLog(level: .info, "Copied \(row.label) for \(client.displayName).")
                    }
                }

                verbRow(summary, allowedToolIDs: allowedToolIDs)

                if let actionSummary {
                    InlineSummaryRow(text: actionSummary) {
                        self.actionSummary = nil
                    }
                }

                Divider()

                policyList(allowedToolIDs)
                staleAllowancesFooter(allowedToolIDs)
            }
        }
        .opacity(client.sessionState == .expired ? 0.85 : 1)
    }

    // MARK: Identity

    /// A card stays listed while the app holds an approved sign-in. Which of
    /// the three real states it is in comes from the coordinator, not from a
    /// token count the view interprets on its own. Active is the normal state,
    /// so only the other two get a chip; an active card shows its icon at full
    /// strength instead.
    @ViewBuilder
    private var sessionChip: some View {
        switch client.sessionState {
        case .active:
            EmptyView()
        case .awaitingSignIn:
            StateChip("Waiting to finish signing in", systemImage: "hourglass", role: .attention)
                .help("Approved. Waiting for \(client.displayName) to finish signing in.")
        case .expired:
            StateChip("Sign-in expired", systemImage: "clock.badge.xmark", tint: .secondary)
                .help("\(client.displayName) comes back as signed in when it reconnects.")
        }
    }

    private func header(_ summary: AppToolPolicySummary) -> some View {
        HStack(spacing: Space.s3) {
            ConnectedAppIconView(
                clientName: client.name,
                redirectURIs: client.redirectURIs,
                clientSuppliedIcons: appModel.clientSuppliedIcons(forClientID: client.id),
                size: .card,
                isDimmed: client.sessionState != .active
            )

            AppNicknameField(client: client)

            sessionChip

            // Registering itself is the usual way in; only the exception gets
            // a chip. Details names the method either way.
            if client.authenticationMethod.isConfidential {
                StateChip("Signs in with client secret", systemImage: "key", tint: .secondary)
            }

            Spacer()

            StateChip(
                summary.badgeText,
                systemImage: "checkmark.shield",
                tint: summary.allowedSharedCount == 0 ? .secondary : .green
            )
            .help(summary.badgeHelp(clientName: client.displayName))
        }
    }

    private var firstConnected: String {
        client.createdAt.formatted(date: .abbreviated, time: .shortened)
    }

    private var lastConnected: String {
        client.lastAuthorizedAt.formatted(date: .abbreviated, time: .shortened)
    }

    /// The session chip already says which state the app is in; token
    /// counts and First connected live in Details.
    private var metaLine: some View {
        Text("Last connected \(lastConnected)")
            .font(TypeRamp.rowDetail)
            .foregroundStyle(.secondary)
    }

    /// What this app gets (SPEC D96). A tool's or skill's own page chooses
    /// the apps it is shared with.
    private var accessLine: some View {
        HStack(spacing: Space.s3) {
            Text("Gets \(appModel.visibleToolCount(for: client)) of \(counted(appModel.sharedTools.count, "shared tool")) and \(appModel.visibleSkillCount(for: client)) of \(counted(appModel.sharedSkills.count, "skill")).")
                .font(TypeRamp.rowDetail)
                .countText()
            Toggle("Gets tools and skills you add later", isOn: Binding(
                get: { appModel.access(for: client).seesNewItems },
                set: { appModel.setSeesNewItems($0, for: client) }
            ))
            .toggleStyle(.checkbox)
            .font(TypeRamp.rowDetail)
            .help("Covers what is shared without choosing apps: tools you add from the Library or a new MCP server, and skills you create. Choosing apps on a tool's or skill's page always wins.")
            Spacer(minLength: 0)
        }
        .controlSize(.small)
    }

    private var detailRows: [KeyValueRow] {
        var rows = [
            KeyValueRow("Name it sent", client.name, isMachine: false),
            KeyValueRow("Client ID", client.id),
            KeyValueRow("Trust ID", client.trustID)
        ]
        if let issuer = client.issuer {
            rows.append(KeyValueRow("Issuer", issuer))
        }
        if let resource = client.resource {
            rows.append(KeyValueRow("Resource", resource))
        }
        if !client.redirectURIs.isEmpty {
            rows.append(KeyValueRow("Redirect URIs", client.redirectURIs.joined(separator: ", ")))
        }
        rows.append(KeyValueRow("Scopes", client.scopes.joined(separator: ", ")))
        rows.append(KeyValueRow(
            "Sign-in method",
            client.authenticationMethod.isConfidential ? "Client secret" : "Registered itself",
            isMachine: false
        ))
        rows.append(KeyValueRow("First connected", firstConnected, isMachine: false))
        rows.append(KeyValueRow("Last connected", lastConnected, isMachine: false))
        rows.append(KeyValueRow("Access Tokens", String(client.activeAccessTokens), isMachine: false))
        rows.append(KeyValueRow("Refresh Tokens", String(client.activeRefreshTokens), isMachine: false))
        return rows
    }

    // MARK: Bulk verbs

    private func verbRow(_ summary: AppToolPolicySummary, allowedToolIDs: Set<String>) -> some View {
        HStack(spacing: Space.s2) {
            // Once every shared tool already runs without asking, the verb
            // would do nothing, so it disables; the header badge already
            // states the count, and the tooltip says why.
            Button("Allow All Current Tools") {
                isConfirmingAllowAll = true
            }
            .disabled(appModel.tools.isEmpty || summary.allSharedToolsAllowed)
            .help(allowAllHelp(summary))

            Button("Revoke All Always-Allows") {
                revokeAllAllowances()
            }
            .disabled(allowedToolIDs.isEmpty)

            Button("Sign Out…", role: .destructive) {
                isConfirmingSignOut = true
            }
        }
        .confirmationDialog(
            "Allow all current tools?",
            isPresented: $isConfirmingAllowAll,
            titleVisibility: .visible
        ) {
            Button("Allow All") {
                allowAllCurrentTools()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(allowAllConsequence(summary))
        }
        .confirmationDialog(
            "Sign out \u{201C}\(client.displayName)\u{201D}?",
            isPresented: $isConfirmingSignOut,
            titleVisibility: .visible
        ) {
            Button("Sign Out", role: .destructive) {
                signOut()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(client.displayName)'s sign-in, tokens, waiting requests, and Always Allow settings are removed. It can ask to connect again anytime.")
        }
    }

    /// Why Allow All is unavailable once there is nothing left to grant.
    private func allowAllHelp(_ summary: AppToolPolicySummary) -> String {
        guard summary.allSharedToolsAllowed else {
            return "Let \(client.displayName) run every shared tool without asking."
        }
        if summary.allowedSharedCount == 0 {
            return "Every tool shared with \(client.displayName) changes your skills, so each asks every time, for every app."
        }
        return summary.refusingSharedCount == 0
            ? "\(client.displayName) already runs every shared tool without asking. Sharing a new tool turns this back on."
            : "\(client.displayName) already runs every shared tool it can without asking. A tool that changes your skills asks every time, for every app."
    }

    /// The dialog quotes the two numbers that decide whether this is a routine
    /// grant or a loaded one, and never rounds the loaded ones away.
    private func allowAllConsequence(_ summary: AppToolPolicySummary) -> String {
        // The tools that refuse Always Allow (SPEC D90) are not part of the grant.
        let refusing = summary.refusingSharedCount
        // Counted over this app's tools: one it doesn't see is not part of the grant.
        let gated = summary.asksFirstSharedCount - refusing
        var text = "\(client.displayName) will run \(Self.everySharedTool(summary)) without asking — including \(gated) that normally \(gated == 1 ? "asks" : "ask") first"
        if summary.riskySharedCount > 0 {
            text += " and \(summary.riskySharedCount) that \(summary.riskySharedCount == 1 ? "asks" : "ask") every time by default, like the Flexible Commands"
        }
        text += ". You can undo this in Apps."
        if refusing > 0 {
            text += " \(counted(refusing, "tool")) that \(refusing == 1 ? "changes" : "change") your skills still \(refusing == 1 ? "asks" : "ask") every time."
        }
        return text
    }

    /// "all 12 shared tools", or "the 1 shared tool" when there is only one,
    /// leaving out the tools no app may run without asking.
    private static func everySharedTool(_ summary: AppToolPolicySummary) -> String {
        let count = summary.sharedCount - summary.refusingSharedCount
        let tools = count == 1 ? "the 1 shared tool" : "all \(count) shared tools"
        return summary.refusingSharedCount == 0 ? tools : tools + " that can be allowed"
    }

    private func allowAllCurrentTools() {
        appModel.allowAllCurrentTools(for: client.id)
        let summary = appModel.toolPolicySummary(for: client.id)
        actionSummary = "\(client.displayName) now runs \(Self.everySharedTool(summary)) without asking."
    }

    private func revokeAllAllowances() {
        appModel.clearToolAllowances(for: client.id)
        actionSummary = "Removed every Always Allow rule for \(client.displayName)."
    }

    /// The summary comes from the revocation itself. The old version counted
    /// tokens from this card's already-stale copy of the client.
    private func signOut() {
        switch appModel.signOutApp(id: client.id) {
        case .success(let result):
            onSignedOut(result.summary)
        case .failure(let error):
            onSignedOut(error.localizedDescription)
        }
    }

    // MARK: Policy list

    private var sortedTools: [ToolDefinition] {
        appModel.allTools.sorted { lhs, rhs in
            if lhs.category.title != rhs.category.title {
                return lhs.category.title < rhs.category.title
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    @ViewBuilder
    private func policyList(_ allowedToolIDs: Set<String>) -> some View {
        let sortedTools = self.sortedTools
        if sortedTools.isEmpty {
            Text("No tools yet — anything you add in Tools shows up here.")
                .font(TypeRamp.rowDetail)
                .foregroundStyle(.secondary)
        } else {
            policyListHeader(toolCount: sortedTools.count)
            let filteredTools = toolFilter.isEmpty ? sortedTools : sortedTools.filter {
                $0.name.localizedCaseInsensitiveContains(toolFilter)
                    || $0.id.localizedCaseInsensitiveContains(toolFilter)
            }
            if filteredTools.isEmpty {
                Text("No tools match \u{201C}\(toolFilter)\u{201D}.")
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.secondary)
            } else {
                let visibleCategories = orderedCategories(of: filteredTools)
                ForEach(visibleCategories) { category in
                    CategoryPolicySection(
                        client: client,
                        category: category,
                        categoryTools: sortedTools.filter { $0.category == category },
                        visibleTools: filteredTools.filter { $0.category == category },
                        allowedToolIDs: allowedToolIDs,
                        isExpanded: !toolFilter.isEmpty || expandedCategories.contains(category),
                        onToggle: { toggleCategory(category) },
                        onSummary: { actionSummary = $0 }
                    )
                }
            }
        }
    }

    /// Page search now finds apps, so the tool filter lives here — visible on
    /// the card it belongs to, and only once the list is long enough to need it.
    @ViewBuilder
    private func policyListHeader(toolCount: Int) -> some View {
        HStack(spacing: Space.s2) {
            Text("Tool permissions")
                .font(TypeRamp.cardTitle)
            Text("(\(toolCount))")
                .font(TypeRamp.rowDetail)
                .foregroundStyle(.secondary)
                .countText()
            Spacer()
            if toolCount > Self.toolFilterThreshold {
                TextField("Filter tools", text: $toolFilter)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .frame(maxWidth: 200)
                    .accessibilityLabel("Filter \(client.displayName)'s tools")
            }
        }
    }

    private func orderedCategories(of tools: [ToolDefinition]) -> [ToolCategory] {
        var seen = Set<ToolCategory>()
        var ordered: [ToolCategory] = []
        for tool in tools where !seen.contains(tool.category) {
            seen.insert(tool.category)
            ordered.append(tool.category)
        }
        return ordered
    }

    private func toggleCategory(_ category: ToolCategory) {
        withAnimation(.snappy) {
            if expandedCategories.contains(category) {
                expandedCategories.remove(category)
            } else {
                expandedCategories.insert(category)
            }
        }
    }

    // MARK: Stale allowances (rules for tools that no longer exist)

    @ViewBuilder
    private func staleAllowancesFooter(_ allowedToolIDs: Set<String>) -> some View {
        let staleIDs = allowedToolIDs.subtracting(Set(appModel.allTools.map(\.id)))
        if !staleIDs.isEmpty {
            HStack(spacing: Space.s2) {
                Text("\(staleIDs.count) rule\(staleIDs.count == 1 ? "" : "s") reference\(staleIDs.count == 1 ? "s" : "") removed tools")
                    .font(TypeRamp.truthNote)
                    .foregroundStyle(.secondary)
                Button("Clean Up") {
                    cleanUpStaleAllowances(staleIDs)
                }
                .controlSize(.small)
            }
        }
    }

    private func cleanUpStaleAllowances(_ staleIDs: Set<String>) {
        for toolID in staleIDs {
            appModel.setToolAlwaysAllowed(false, toolID: toolID, clientID: client.id, clientTrustID: client.trustID)
        }
        actionSummary = "Removed \(staleIDs.count) rule\(staleIDs.count == 1 ? "" : "s") for tools that no longer exist."
    }
}

// MARK: - Category section

private struct CategoryPolicySection: View {
    @Environment(AppModel.self) private var appModel
    let client: ConnectedClient
    let category: ToolCategory
    /// The full category — bulk verbs act on this set even while a search
    /// narrows the visible rows.
    let categoryTools: [ToolDefinition]
    let visibleTools: [ToolDefinition]
    /// The app's live grants, read once by the card.
    let allowedToolIDs: Set<String>
    let isExpanded: Bool
    let onToggle: () -> Void
    let onSummary: (String) -> Void

    @State private var isConfirmingAllowAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(spacing: Space.s2) {
                Button(action: onToggle) {
                    HStack(spacing: Space.s2) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        Text(category.title)
                            .font(TypeRamp.cardTitle)
                        Text("(\(allowedCount) of \(categoryTools.count) allowed)")
                            .font(TypeRamp.rowDetail)
                            .foregroundStyle(.secondary)
                            .countText()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(category.title), \(allowedCount) of \(categoryTools.count) allowed")
                .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")

                Spacer()

                Menu("Allow") {
                    Button(riskyCount == 0 ? "Allow All in \(category.title)" : "Allow All in \(category.title)…") {
                        if riskyCount == 0 {
                            setCategoryAllowed(true)
                        } else {
                            isConfirmingAllowAll = true
                        }
                    }
                    Button("Revoke All in \(category.title)") {
                        setCategoryAllowed(false)
                    }
                    .disabled(!holdsGrantInCategory)
                }
                .fixedSize()
                .controlSize(.small)
            }
            .confirmationDialog(
                "Allow all \(category.title) tools?",
                isPresented: $isConfirmingAllowAll,
                titleVisibility: .visible
            ) {
                Button("Allow All") {
                    setCategoryAllowed(true)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("\(client.displayName) will run \(grantableTools.count == 1 ? "the 1 \(category.title) tool" : "all \(grantableTools.count) \(category.title) tools") \(refusingCount == 0 ? "" : "that can be allowed ")without asking — including \(riskyCount) that \(riskyCount == 1 ? "asks" : "ask") every time by default. You can undo this in Apps.")
            }

            if isExpanded {
                VStack(spacing: 0) {
                    ForEach(visibleTools) { tool in
                        ToolPolicyRow(client: client, tool: tool, isAllowed: allowedToolIDs.contains(tool.id))
                        if tool.id != visibleTools.last?.id {
                            Divider()
                        }
                    }
                }
            }
        }
    }

    /// Tools in this category the app runs without asking: read-only ones
    /// never ask (D79), the others once granted.
    private var allowedCount: Int {
        categoryTools.count { !$0.asksBeforeRunning || allowedToolIDs.contains($0.id) }
    }

    private var holdsGrantInCategory: Bool {
        categoryTools.contains { allowedToolIDs.contains($0.id) }
    }

    /// The category's tools a grant can apply to: all but the ones that
    /// refuse Always Allow (SPEC D90).
    private var grantableTools: [ToolDefinition] {
        let access = appModel.access(for: client)
        return categoryTools.filter { !$0.refusesAlwaysAllow && access.seesTool($0.id) }
    }

    private var refusingCount: Int {
        categoryTools.count - grantableTools.count
    }

    /// Tools in this category that ask every time by default. A bulk verb that
    /// would sweep one of them up says so before it runs.
    private var riskyCount: Int {
        grantableTools.count { $0.asksBeforeRunning && $0.approvalPolicy == .everyCall }
    }

    private func setCategoryAllowed(_ isAllowed: Bool) {
        let risky = riskyCount
        appModel.setToolsAlwaysAllowed(
            isAllowed,
            toolIDs: grantableTools.filter { allowedToolIDs.contains($0.id) != isAllowed }.map(\.id),
            clientID: client.id,
            clientTrustID: client.trustID
        )
        guard isAllowed else {
            onSummary("Removed every Always Allow rule in \(category.title) for \(client.displayName).")
            return
        }
        let except = refusingCount == 0 ? "" : " The \(counted(refusingCount, "tool")) that \(refusingCount == 1 ? "changes" : "change") your skills still \(refusingCount == 1 ? "asks" : "ask") every time."
        onSummary(
            (risky == 0
                ? "\(client.displayName) now runs every \(category.title) tool without asking."
                : "\(client.displayName) now runs every \(category.title) tool without asking, including \(risky) that ask every time by default.") + except
        )
    }
}

// MARK: - Tool row

private struct ToolPolicyRow: View {
    @Environment(AppModel.self) private var appModel
    let client: ConnectedClient
    let tool: ToolDefinition
    let isAllowed: Bool

    @State private var isConfirmingAlwaysAllow = false
    /// Holds the switch in its new position while the consent dialog is up, so
    /// the control never snaps back under the user's hand.
    @State private var isGrantPending = false

    var body: some View {
        HStack(spacing: Space.s3) {
            VStack(alignment: .leading, spacing: Space.s1) {
                HStack(spacing: Space.s2) {
                    Text(tool.name)
                        .font(.body)
                    // Read-only is the quiet default; "Runs without asking"
                    // on the right already says it.
                    if tool.capability != .readOnly {
                        StateChip(capability: tool.capability)
                    }
                    // The chip states what happens now, not what the catalog
                    // once decided: granting this tool retires it.
                    if tool.asksBeforeRunning, tool.approvalPolicy == .everyCall, !isAllowed {
                        StateChip("Asks Every Time", systemImage: "hand.raised.fill", role: .attention)
                    }
                    if !appModel.isToolExposed(tool) {
                        StateChip("Not Shared", systemImage: "pause.circle", tint: .secondary)
                    } else if !appModel.access(for: client).seesTool(tool.id) {
                        StateChip("Not Shared With It", systemImage: "pause.circle", tint: .secondary)
                            .help("Shared, but not with \(client.displayName). Turn it on for this app on the tool's page in Tools.")
                    }
                }
                MonoValue(tool.id, font: TypeRamp.machineCaption) {
                    appModel.appendLog(level: .info, "Copied tool ID \(tool.id).")
                }
                .foregroundStyle(.secondary)
            }

            Spacer()

            if tool.refusesAlwaysAllow {
                // D90: a tool that changes My Skills asks every time, for every app.
                Text("Asks every time")
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.secondary)
                    .help("A skill's text reaches every app's assistant, so MacRemote asks you before each change.")
            } else if tool.asksBeforeRunning {
                Toggle(
                    "Always Allow",
                    isOn: Binding(
                        get: { isGrantPending || isAllowed },
                        set: { shouldAllow in
                            guard shouldAllow else {
                                setAllowed(false)
                                return
                            }
                            guard consequence != nil else {
                                setAllowed(true)
                                return
                            }
                            isGrantPending = true
                            isConfirmingAlwaysAllow = true
                        }
                    )
                )
                .toggleStyle(.deferredSwitch)
                .disabled(!appModel.access(for: client).seesTool(tool.id))
                .help(consequence ?? "Turn this on and \(client.displayName) runs \(tool.name) without asking.")
            } else {
                // D79: a read-only tool never asks, so a switch would change nothing.
                Text("Runs without asking")
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.secondary)
                    .help("Read-only tools never ask, so \(client.displayName) runs \(tool.name) without asking.")
            }
        }
        .padding(.vertical, Space.s2)
        .confirmationDialog(
            "Always allow \u{201C}\(tool.name)\u{201D} for \(client.displayName)?",
            isPresented: $isConfirmingAlwaysAllow,
            titleVisibility: .visible
        ) {
            Button("Always Allow") {
                setAllowed(true)
                isGrantPending = false
            }
            Button("Cancel", role: .cancel) {
                isGrantPending = false
            }
        } message: {
            Text(consequence ?? "")
        }
    }

    /// `nil` for ordinary tools — those grant straight from the switch.
    private var consequence: String? {
        AlwaysAllowConsequence.text(for: tool, clientName: client.displayName)
    }

    private func setAllowed(_ isAllowed: Bool) {
        appModel.setToolAlwaysAllowed(
            isAllowed,
            toolID: tool.id,
            clientID: client.id,
            clientTrustID: client.trustID
        )
    }
}

// MARK: - Post-action feedback (spec §5.2 — inline, not logs-only)

private struct InlineSummaryRow: View {
    let text: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: Space.s2) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(text)
                .font(TypeRamp.rowDetail)
            Spacer()
            Button(action: onDismiss) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
        }
    }
}

// MARK: - Nickname

/// The app's name as an editable title (SPEC D96): it reads as the card's
/// title and becomes a field on click. Return or leaving the field saves;
/// an empty name goes back to the name the app sent.
private struct AppNicknameField: View {
    @Environment(AppModel.self) private var appModel
    let client: ConnectedClient

    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(placeholder, text: $draft)
            .textFieldStyle(.plain)
            .font(TypeRamp.cardTitle)
            .focused($isFocused)
            .fixedSize()
            .onSubmit(save)
            .onChange(of: isFocused) { _, focused in
                if !focused { save() }
            }
            .onAppear { draft = currentNickname }
            .onChange(of: client.displayName) { draft = currentNickname }
            .help("Rename \(client.displayName). MacRemote shows this name everywhere.")
            .accessibilityLabel("Name of \(client.name)")
    }

    /// Empty while the app has no nickname, so the field shows its sent
    /// name (or numbered name) as the placeholder.
    private var currentNickname: String {
        appModel.access(for: client).nickname ?? ""
    }

    private var placeholder: String {
        appModel.access(for: client).nickname == nil ? client.displayName : client.name
    }

    private func save() {
        guard draft != currentNickname else { return }
        appModel.setNickname(draft, for: client)
    }
}
