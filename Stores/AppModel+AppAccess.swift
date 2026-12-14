import Foundation

/// What the owner picks for an app while approving its connection (SPEC
/// D96): a name, and what it starts out seeing.
struct NewAppSetup: Equatable, Sendable {
    enum Start: Hashable, Sendable {
        /// Items shared with all apps, including future connections.
        case everything
        /// Exactly what another connected app sees, by trust ID.
        case sameAs(String)
        /// Nothing until the owner shows it tools and skills.
        case onlyChosen
    }

    var nickname = ""
    var start = Start.everything
}

/// Selection uses the same trust identity as the server. Selecting every
/// current app explicitly still excludes apps that connect later.
enum SharingAudience: Hashable {
    case off
    case all
    // An existing policy can include future connections while excluding
    // a current app that started with no access. Explicit picks never do.
    case selected(Set<String>, includesNew: Bool = false)

    func includes(_ id: String?) -> Bool {
        switch self {
        case .off: false
        case .all: true
        case .selected(let ids, let includesNew): id.map(ids.contains) ?? includesNew
        }
    }
}

/// Per-app access and nicknames (SPEC D96). Sharing stays the master switch;
/// everything here narrows it for one app at a time.
extension AppModel {
    // MARK: - Names

    /// Fills each client's `displayName`: the owner's nickname, or the name
    /// the app sent, numbered by first connection when several apps sent the
    /// same one ("Claude Code 1", "Claude Code 2").
    nonisolated static func namingClients(_ clients: [ConnectedClient], access: [String: AppAccess]) -> [ConnectedClient] {
        let firstConnected = clients.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        var countsByName = [String: Int]()
        for client in clients { countsByName[client.name, default: 0] += 1 }
        var numbers = [String: Int]()
        var seen = [String: Int]()
        for client in firstConnected where countsByName[client.name, default: 0] > 1 {
            seen[client.name, default: 0] += 1
            numbers[client.id] = seen[client.name]
        }
        return clients.map { client in
            var named = client
            if let nickname = access[client.trustID]?.nickname {
                named.displayName = nickname
            } else if let number = numbers[client.id] {
                named.displayName = "\(client.name) \(number)"
            } else {
                named.displayName = client.name
            }
            return named
        }
    }

    /// The name to show for whoever sent a request: the connected app's
    /// name when it is still connected, otherwise what the request carried.
    func appDisplayName(trustID: String?, fallback: String?) -> String? {
        if let trustID, let client = connectedClients.first(where: { $0.trustID == trustID }) {
            return client.displayName
        }
        return fallback
    }

    func appDisplayName(for interrupt: PendingInterrupt) -> String? {
        switch interrupt {
        case .authorization(let request):
            appDisplayName(trustID: request.clientTrustID, fallback: request.clientName)
        case .toolCall(let request):
            appDisplayName(trustID: request.clientTrustID, fallback: request.clientName)
        }
    }

    /// Saves the owner's name for an app. An empty name goes back to the
    /// name the app sent.
    func setNickname(_ nickname: String, for client: ConnectedClient) {
        let old = client.displayName
        updateAccess([client.trustID]) { $0.nickname = nickname }
        let new = connectedClients.first { $0.id == client.id }?.displayName ?? nickname
        if new != old {
            appendLog(level: .info, "Renamed \(old) to \(new).")
        }
    }

    // MARK: - Which apps get what

    func access(for client: ConnectedClient) -> AppAccess {
        appAccessSnapshot[client.trustID] ?? accessForNewApps
    }

    /// Whether `tool` is shared with `client`: shared, and not held back from it.
    func appSharing(_ tool: ToolDefinition, with client: ConnectedClient) -> Bool {
        isToolExposed(tool) && access(for: client).seesTool(tool.id)
    }

    func appSharing(_ skill: Skill, with client: ConnectedClient) -> Bool {
        isSkillShared(skill) && access(for: client).seesSkill(skill.id)
    }

    func audience(for tool: ToolDefinition) -> SharingAudience {
        guard isToolExposed(tool) else { return .off }
        return audience(appsSharing(tool), future: accessForNewApps.seesTool(tool.id))
    }

    func audience(for skill: Skill) -> SharingAudience {
        guard isSkillShared(skill) else { return .off }
        return audience(appsSharing(skill), future: accessForNewApps.seesSkill(skill.id))
    }

    private func audience(_ clients: [ConnectedClient], future: Bool) -> SharingAudience {
        if future && clients.count == connectedClients.count { return .all }
        return .selected(Set(clients.map(\.trustID)), includesNew: future)
    }

    /// nil means mixed, including a mix of shared and unshared tools.
    func audience(for tools: [ToolDefinition]) -> SharingAudience? {
        guard let first = tools.first else { return .off }
        let common = audience(for: first)
        return tools.dropFirst().allSatisfy { audience(for: $0) == common } ? common : nil
    }

    @discardableResult
    func share(_ tools: [ToolDefinition], with audience: SharingAudience) -> [String: String] {
        setToolsEnabled(ids: tools.map(\.id), enabled: audience != .off, audience: audience)
    }

    func applyAudience(_ audience: SharingAudience, to tools: [ToolDefinition]) {
        let ids = Set(tools.map(\.id))
        updateAudience { id, access in
            for toolID in ids { access.setTool(toolID, visible: audience.includes(id)) }
        }
        for (trustID, grants) in clientToolPermissionSnapshot
            where !audience.includes(trustID) && !ids.isDisjoint(with: grants) {
            clientToolPermissionStore.setAllowed(false, clientTrustID: trustID, tools: tools)
        }
        clientToolPermissionSnapshot = clientToolPermissionStore.snapshot(matching: securityFingerprints)
        if audience != .off {
            let names = connectedClients.filter { audience.includes($0.trustID) }.map(\.displayName)
            let target = audience == .all ? "all apps" : names.formatted()
            let subject = tools.count == 1 ? tools[0].name : "\(tools.count) tools"
            appendLog(level: .info, "Shared \(subject) with \(target).")
        }
    }

    func applyAudience(_ audience: SharingAudience, to skill: Skill) {
        updateAudience { id, access in
            access.setSkill(skill.id, visible: audience.includes(id))
        }
        let names = connectedClients.filter { audience.includes($0.trustID) }.map(\.displayName)
        let target = audience == .all ? "all apps" : names.formatted()
        appendLog(level: .info, audience == .off
            ? "Stopped sharing \(skill.name)." : "Shared \(skill.name) with \(target).")
    }

    private func updateAudience(_ change: (String?, inout AppAccess) -> Void) {
        appAccessSnapshot = appAccessStore.updateAudience(including: Set(connectedClients.map(\.trustID)), change)
        accessForNewApps = appAccessStore.initialAccess
    }

    /// The connected apps a tool is shared with, in the Apps page's order.
    func appsSharing(_ tool: ToolDefinition) -> [ConnectedClient] {
        connectedClients.filter { appSharing(tool, with: $0) }
    }

    func appsSharing(_ skill: Skill) -> [ConnectedClient] {
        connectedClients.filter { appSharing(skill, with: $0) }
    }

    var sharedTools: [ToolDefinition] {
        allTools.filter(isToolExposed)
    }

    var sharedSkills: [Skill] {
        knownSkills.filter(isSkillShared)
    }

    func visibleToolCount(for client: ConnectedClient) -> Int {
        let access = access(for: client)
        return sharedTools.count { access.seesTool($0.id) }
    }

    func visibleSkillCount(for client: ConnectedClient) -> Int {
        let access = access(for: client)
        return sharedSkills.count { access.seesSkill($0.id) }
    }

    func setSkills(_ skills: [Skill], shared visible: Bool, with clients: [ConnectedClient]) {
        guard !skills.isEmpty, !clients.isEmpty else { return }
        updateAccess(clients.map(\.trustID)) { access in
            for skill in skills { access.setSkill(skill.id, visible: visible) }
        }
        appendLog(level: .info, Self.visibilityLogLine(
            names: skills.map(\.name), noun: "skill", visible: visible, apps: clients.map(\.displayName)
        ))
    }

    /// Whether items shared by default reach this app automatically.
    /// Changing it keeps what the app gets today.
    func setSeesNewItems(_ on: Bool, for client: ConnectedClient) {
        // Only what is shared now: an item shared later must count as new.
        let toolIDs = Set(sharedTools.map(\.id))
        let skillIDs = Set(sharedSkills.map(\.id))
        updateAccess([client.trustID]) { access in
            access.setSeesNewItems(on, toolIDs: toolIDs, skillIDs: skillIDs)
            if on {
                access.toolExceptions.formUnion(accessForNewApps.toolExceptions.subtracting(toolIDs))
                access.skillExceptions.formUnion(accessForNewApps.skillExceptions.subtracting(skillIDs))
            }
        }
        appendLog(level: .info, on
            ? "\(client.displayName) now gets new items shared by default."
            : "\(client.displayName) now gets new items only when you explicitly include it.")
    }

    /// Applies what the owner picked while approving an app.
    func applyNewAppSetup(_ setup: NewAppSetup, trustID: String) {
        let source: AppAccess? = switch setup.start {
        case .everything: nil
        case .sameAs(let otherTrustID): appAccessSnapshot[otherTrustID] ?? accessForNewApps
        case .onlyChosen: AppAccess(nickname: nil, seesNewItems: false, toolExceptions: [], skillExceptions: [])
        }
        updateAccess([trustID]) { access in
            if let source {
                access.seesNewItems = source.seesNewItems
                access.toolExceptions = source.toolExceptions
                access.skillExceptions = source.skillExceptions
            }
            access.nickname = setup.nickname
        }
    }

    /// What an app asking to connect will see once approved: the choice on
    /// its card, or what its identity already has (an app that keeps its
    /// trust ID across sign-ins).
    func prospectiveAccess(for request: ApprovalRequest) -> AppAccess {
        let existing = appAccessSnapshot[request.clientTrustID] ?? accessForNewApps
        guard let setup = newAppSetups[request.id] else { return existing }
        switch setup.start {
        case .everything: return existing
        case .sameAs(let trustID): return appAccessSnapshot[trustID] ?? accessForNewApps
        case .onlyChosen: return AppAccess(nickname: nil, seesNewItems: false, toolExceptions: [], skillExceptions: [])
        }
    }

    /// The setup for a waiting connection request, as a binding source.
    func newAppSetup(for requestID: UUID) -> NewAppSetup {
        newAppSetups[requestID] ?? NewAppSetup()
    }


    // MARK: - Helpers

    /// An item that keeps its Shared choice under a new ID (a renamed skill,
    /// an adopted catalog tool) keeps each app's view of it too, so a hidden
    /// one stays hidden and a picked one stays picked.
    func carryAppAccess(toolID oldID: String, to newID: String) {
        guard oldID != newID else { return }
        updateAudience { _, access in
            if access.toolExceptions.remove(oldID) != nil {
                access.toolExceptions.insert(newID)
            } else {
                access.toolExceptions.remove(newID)
            }
        }
    }

    func carryAppAccess(skillID oldID: String, to newID: String) {
        guard oldID != newID else { return }
        updateAudience { _, access in
            if access.skillExceptions.remove(oldID) != nil {
                access.skillExceptions.insert(newID)
            } else {
                access.skillExceptions.remove(newID)
            }
        }
    }

    /// A deleted tool or skill leaves every app's list, so whatever later
    /// appears under the same ID is new to each app, like its Shared choice.
    func forgetAppAccess(toolIDs: Set<String>) {
        guard !toolIDs.isEmpty else { return }
        updateAudience { _, access in access.toolExceptions.subtract(toolIDs) }
    }

    func forgetAppAccess(skillsWhere isGone: (String) -> Bool) {
        guard accessForNewApps.skillExceptions.contains(where: isGone)
                || appAccessSnapshot.values.contains(where: { $0.skillExceptions.contains(where: isGone) }) else { return }
        updateAudience { _, access in
            access.skillExceptions = access.skillExceptions.filter { !isGone($0) }
        }
    }

    private func updateAccess(_ trustIDs: [String], _ change: (inout AppAccess) -> Void) {
        appAccessSnapshot = appAccessStore.update(trustIDs, change)
        connectedClients = Self.namingClients(connectedClients, access: appAccessSnapshot)
    }

    nonisolated static func visibilityLogLine(names: [String], noun: String, visible: Bool, apps: [String]) -> String {
        let subject = names.count == 1 ? names[0] : "\(names.count) \(noun)s"
        let target = apps.count == 1 ? apps[0] : "\(apps.count) apps"
        let verb = names.count == 1 ? "is" : "are"
        return visible ? "\(subject) \(verb) now shared with \(target)." : "\(subject) \(verb) no longer shared with \(target)."
    }
}
