import Foundation

/// What one connected app gets from MacRemote beyond sharing (SPEC D96): the
/// name the owner gave it, and which shared tools and skills it sees.
///
/// Sharing stays the master switch. This only narrows it, per app: a tool
/// that is not shared reaches no app, whatever this says.
struct AppAccess: Codable, Hashable, Sendable {
    /// The owner's name for the app, shown in place of the name the app sent.
    var nickname: String?
    /// True: the app sees every shared tool and skill except the exceptions,
    /// so a tool shared later reaches it too. False: it sees only the
    /// exceptions, so a tool shared later stays hidden from it until the
    /// owner shows it.
    var seesNewItems: Bool
    var toolExceptions: Set<String>
    var skillExceptions: Set<String>

    /// Every app starts here: it sees everything shared, as before D96.
    static let everything = AppAccess(nickname: nil, seesNewItems: true, toolExceptions: [], skillExceptions: [])

    func seesTool(_ toolID: String) -> Bool {
        seesNewItems != toolExceptions.contains(toolID)
    }

    func seesSkill(_ skillID: String) -> Bool {
        seesNewItems != skillExceptions.contains(skillID)
    }

    /// Whether the app sees every tool and skill, which is also when the
    /// store needs no record for it apart from a nickname.
    var seesEverything: Bool {
        seesNewItems && toolExceptions.isEmpty && skillExceptions.isEmpty
    }

    mutating func setTool(_ toolID: String, visible: Bool) {
        if visible == seesNewItems {
            toolExceptions.remove(toolID)
        } else {
            toolExceptions.insert(toolID)
        }
    }

    mutating func setSkill(_ skillID: String, visible: Bool) {
        if visible == seesNewItems {
            skillExceptions.remove(skillID)
        } else {
            skillExceptions.insert(skillID)
        }
    }

    /// Switches between "sees new tools" and "sees only what I pick" without
    /// changing what the app sees today: the exceptions are rewritten against
    /// the tools and skills shared now. Pass only those; anything left out
    /// counts as new, so with the switch off it stays hidden when shared later.
    mutating func setSeesNewItems(_ on: Bool, toolIDs: Set<String>, skillIDs: Set<String>) {
        guard on != seesNewItems else { return }
        let visibleTools = toolIDs.filter(seesTool)
        let visibleSkills = skillIDs.filter(seesSkill)
        seesNewItems = on
        toolExceptions = on ? toolIDs.subtracting(visibleTools) : visibleTools
        skillExceptions = on ? skillIDs.subtracting(visibleSkills) : visibleSkills
    }
}

/// The request being served right now: which app sent it and what it may
/// see. The server sets it for each MCP request, so everything that runs
/// for that request (the skills tools included) answers for that app alone.
/// Nil outside a request, such as when the owner tests a tool on this Mac.
enum AppAccessContext {
    // Read policy after taking the catalog snapshot. A request can straddle
    // the first publication of an item restricted to selected apps.
    @TaskLocal static var provider: (@Sendable () -> AppAccess)?
    static var current: AppAccess? { provider?() }
}

/// Persists `AppAccess` by stable OAuth trust identity, next to the Always
/// Allow grants (`ClientToolPermissionStore`). An app with no record inherits the
/// items shared with all apps, including future connections. Read from any thread by the server.
final class AppAccessStore: @unchecked Sendable {
    private static let storageKey = "MacRemote.appAccess.v1"

    private struct PersistedState: Codable {
        let version: Int
        let newApps: AppAccess?
        let accessByClientTrustID: [String: AppAccess]
    }

    private let lock = NSLock()
    private let userDefaults: UserDefaults
    private var newApps: AppAccess
    private var accessByClientTrustID: [String: AppAccess]

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        let state = Self.load(from: userDefaults)
        self.newApps = state?.newApps ?? .everything
        self.accessByClientTrustID = state?.accessByClientTrustID ?? [:]
    }

    func access(for clientTrustID: String) -> AppAccess {
        lock.withLock { accessByClientTrustID[clientTrustID] ?? newApps }
    }

    var initialAccess: AppAccess { lock.withLock { newApps } }

    /// Change the default for later connections and all individual exceptions
    /// in one save. Missing records inherit the previous default until edited.
    func updateAudience(including ids: Set<String>, _ change: (String?, inout AppAccess) -> Void) -> [String: AppAccess] {
        lock.withLock {
            let previous = newApps
            change(nil, &newApps)
            for id in ids.union(accessByClientTrustID.keys) {
                var access = accessByClientTrustID[id] ?? previous
                change(id, &access)
                storeLocked(access, for: id)
            }
            persistLocked()
            return accessByClientTrustID
        }
    }

    func snapshot() -> [String: AppAccess] {
        lock.withLock { accessByClientTrustID }
    }

    /// Changes one app's record and saves. Returns the new snapshot.
    @discardableResult
    func update(_ clientTrustID: String, _ change: (inout AppAccess) -> Void) -> [String: AppAccess] {
        lock.withLock {
            var access = accessByClientTrustID[clientTrustID] ?? newApps
            change(&access)
            storeLocked(access, for: clientTrustID)
            persistLocked()
            return accessByClientTrustID
        }
    }

    /// Changes several apps at once with one save.
    @discardableResult
    func update(_ clientTrustIDs: some Sequence<String>, _ change: (inout AppAccess) -> Void) -> [String: AppAccess] {
        lock.withLock {
            for trustID in clientTrustIDs {
                var access = accessByClientTrustID[trustID] ?? newApps
                change(&access)
                storeLocked(access, for: trustID)
            }
            persistLocked()
            return accessByClientTrustID
        }
    }

    /// Signing an app out forgets it: if it signs in again it is a new app.
    @discardableResult
    func remove(_ clientTrustID: String) -> [String: AppAccess] {
        lock.withLock {
            accessByClientTrustID.removeValue(forKey: clientTrustID)
            persistLocked()
            return accessByClientTrustID
        }
    }

    @discardableResult
    func clear() -> [String: AppAccess] {
        lock.withLock {
            accessByClientTrustID.removeAll()
            persistLocked()
            return [:]
        }
    }

    // MARK: - Persistence

    private func storeLocked(_ access: AppAccess, for trustID: String) {
        var access = access
        let trimmed = access.nickname?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        access.nickname = trimmed.isEmpty ? nil : trimmed
        if access == newApps {
            accessByClientTrustID.removeValue(forKey: trustID)
        } else {
            accessByClientTrustID[trustID] = access
        }
    }

    private func persistLocked() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let state = PersistedState(version: 1, newApps: newApps, accessByClientTrustID: accessByClientTrustID)
        guard let data = try? encoder.encode(state) else { return }
        userDefaults.set(data, forKey: Self.storageKey)
    }

    private static func load(from userDefaults: UserDefaults) -> PersistedState? {
        guard let data = userDefaults.data(forKey: storageKey),
              let state = try? JSONDecoder().decode(PersistedState.self, from: data),
              state.version == 1 else {
            return nil
        }
        return state
    }
}
