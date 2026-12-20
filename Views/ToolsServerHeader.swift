import SwiftUI

/// Everything the Tools page knows about one imported MCP server family.
struct ServerHeaderModel {
    let identity: String
    let name: String
    let totalCount: Int
    let sharedCount: Int
    let candidate: LocalMCPServerCandidate?
    let serverURL: String?
    let usesUpstreamOAuth: Bool

    var location: MCPServerLocation { MCPServerLocation(serverURL: serverURL) }
}

extension LocalMCPServerCandidate {
    var location: MCPServerLocation { MCPServerLocation(serverURL: url) }
}

/// The header of every Tools page: an icon, the source's name, one count
/// line, chips for exceptions only, machine detail, verbs on the right, and
/// progress or error lines underneath. Content layer, never glass.
struct ToolsPageHeader<Chips: View, Detail: View, Actions: View, Notes: View>: View {
    let systemImage: String
    let tint: Color
    let title: String
    let subtitle: String
    @ViewBuilder let chips: Chips
    @ViewBuilder let detail: Detail
    @ViewBuilder let actions: Actions
    @ViewBuilder let notes: Notes

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            // Verbs sit beside the identity when the page is wide enough and
            // drop under it when the inspector leaves little room.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: Space.s3) {
                    identity
                    Spacer(minLength: Space.s3)
                    actionsRow
                }
                VStack(alignment: .leading, spacing: Space.s3) {
                    identity
                    actionsRow
                }
            }

            notes
        }
        // Without this a page with no notes floats to the middle once its
        // verbs drop under the identity.
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.s5)
        .padding(.top, Space.s5)
        .padding(.bottom, Space.s2)
    }

    private var identity: some View {
        HStack(alignment: .top, spacing: Space.s3) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(tint)
                .frame(width: 28)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: Space.s1) {
                // Chips drop under the title before they would shorten it.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.s2) {
                        titleText
                        chips
                    }
                    VStack(alignment: .leading, spacing: Space.s1) {
                        titleText
                        HStack(spacing: Space.s2) { chips }
                    }
                }
                Text(subtitle)
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.secondary)
                    // Wraps in a narrow column: the sign-in state is in it.
                    .fixedSize(horizontal: false, vertical: true)
                    .countText()
                detail
            }
        }
    }

    private var titleText: some View {
        Text(title)
            .font(TypeRamp.sourceTitle)
            .lineLimit(1)
    }

    /// Wraps instead of squeezing, so a narrow column never shortens a verb
    /// to "…".
    private var actionsRow: some View {
        FlowLayout(spacing: Space.s2, lineSpacing: Space.s2) {
            actions
        }
    }
}

/// The page of one imported MCP server: identity, status, and every verb
/// that used to sit on the group row (Sign In, Refresh, sharing), plus
/// inline progress and errors. The other verbs sit in its More menu.
struct ImportedServerHeader: View {
    @Environment(AppModel.self) private var appModel

    let server: ServerHeaderModel
    /// The server's tools, for its apps button.
    let tools: [ToolDefinition]
    let status: MCPServerStatus
    let errors: [String]
    let onSharingResult: ([String: String]) -> Void
    let signInAction: () -> Void
    let refreshAction: () -> Void
    /// Set only for an address MacRemote's own list declares (D103).
    let optionsAction: (() -> Void)?
    /// Set only for a server MacRemote's own list declares (D94).
    let removeAction: (() -> Void)?

    var body: some View {
        ToolsPageHeader(
            systemImage: "point.3.connected.trianglepath.dotted",
            tint: .teal,
            title: server.name,
            subtitle: subtitle
        ) {
            status.chip
        } detail: {
            if let candidate = server.candidate {
                MonoValue(candidate.displayEndpoint, font: TypeRamp.machineCaption, onCopy: {
                    appModel.appendLog(level: .info, "Copied MCP server address for \(server.name).")
                })
                .foregroundStyle(.secondary)
            }
            if let description = server.candidate?.probe?.serverInfo.description, !description.isEmpty {
                Text(description)
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let remoteNote {
                FormNote(remoteNote)
            }
        } actions: {
            if status.kind == .needsSignIn, server.candidate != nil {
                Button("Sign In…", systemImage: "person.crop.circle.badge.checkmark", action: signInAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(appModel.mcpSignInServerID != nil)
                    .help(ServerStatusNotes.signInHelp(serverName: server.name))
            }

            if let candidate = server.candidate {
                // Off only while this server's own import runs or waits:
                // another one's just goes first in the queue (D103).
                Button("Refresh", systemImage: "arrow.clockwise", action: refreshAction)
                    .disabled(appModel.hasPendingImport(candidateID: candidate.id) || status.kind == .signingIn || status.kind == .checking)
                    .help("Fetch this server's tools again")
            }

            ToolSharingButton(name: server.name, tools: tools, onResult: onSharingResult)

            if let candidate = server.candidate {
                ServerMoreMenu(
                    candidate: candidate,
                    serverName: server.name,
                    status: status,
                    signInAction: signInAction,
                    optionsAction: optionsAction,
                    removeAction: removeAction
                )
            }
        } notes: {
            ServerStatusNotes(status: status, serverName: server.name, optionsAction: optionsAction)
            ForEach(errors, id: \.self) { error in
                ServerProblemNote(text: error, tint: .red, optionsAction: optionsAction)
            }
        }
    }

    /// Where the server comes from and how MacRemote gets in to it are plain
    /// facts, so they sit here instead of in chips.
    private var subtitle: String {
        var parts: [String] = []
        if let candidate = server.candidate {
            parts.append("From \(ToolsView.sourceTitle(candidate.source))")
            parts += appModel.signInState(of: candidate).subtitle.map { [$0] } ?? []
        }
        parts.append("\(server.sharedCount) of \(server.totalCount) shared")
        return parts.joined(separator: " · ")
    }

    /// Where the tools of a server on another computer run, what sharing they
    /// start with, and when the server last listed them (D103).
    private var remoteNote: String? {
        guard let host = server.serverURL.flatMap(LocalMCPScanner.remoteHost(of:)) else { return nil }
        let sharing = server.sharedCount == 0
            ? "No app gets one until you share it."
            : "New ones start Not Shared."
        let lastCheck = server.candidate.flatMap(appModel.lastToolCheck(of:)).map {
            " Last checked \($0.formatted(date: .abbreviated, time: .shortened))."
        }
        return "These tools run at \(host), not on this Mac. \(sharing)\(lastCheck ?? "")"
    }
}

/// The page of a server found on this Mac but not imported yet.
struct CandidateServerHeader: View {
    @Environment(AppModel.self) private var appModel

    let candidate: LocalMCPServerCandidate
    let status: MCPServerStatus
    let errors: [String]
    let signInAction: () -> Void
    let importAction: () -> Void
    /// Set only for an address MacRemote's own list declares (D103).
    let optionsAction: (() -> Void)?
    /// Set only for a server MacRemote's own list declares (D94).
    let removeAction: (() -> Void)?

    var body: some View {
        ToolsPageHeader(
            systemImage: candidate.bridgeable ? "point.3.connected.trianglepath.dotted" : "eye",
            tint: candidate.bridgeable ? .teal : .secondary,
            title: candidate.displayName,
            subtitle: subtitle
        ) {
            status.chip
            if candidate.isNewSinceLastScan {
                StateChip("New", role: .working)
            }
        } detail: {
            MonoValue(candidate.displayEndpoint, font: TypeRamp.machineCaption, onCopy: {
                appModel.appendLog(level: .info, "Copied MCP server address for \(candidate.displayName).")
            })
            .foregroundStyle(.secondary)

            if let description = candidate.probe?.serverInfo.description, !description.isEmpty {
                Text(description)
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let host = candidate.remoteHost, candidate.bridgeable {
                FormNote("This server runs at \(host), not on this Mac. Its tools start Not Shared.")
            }
        } actions: {
            if status.kind == .needsSignIn {
                Button("Sign In…", systemImage: "person.crop.circle.badge.checkmark", action: signInAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(appModel.mcpSignInServerID != nil)
                    .help(ServerStatusNotes.signInHelp(serverName: candidate.displayName))
            } else if candidate.bridgeable {
                Button("Import", systemImage: "tray.and.arrow.down", action: importAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(appModel.hasPendingImport(candidateID: candidate.id) || status.kind == .signingIn)
                    .help("Import this server's tools so apps can use them through MacRemote")
            }

            ServerMoreMenu(
                candidate: candidate,
                serverName: candidate.displayName,
                status: status,
                signInAction: signInAction,
                optionsAction: optionsAction,
                removeAction: removeAction
            )
        } notes: {
            ServerStatusNotes(status: status, serverName: candidate.displayName, optionsAction: optionsAction)
            ForEach(errors, id: \.self) { error in
                ServerProblemNote(text: error, tint: .red, optionsAction: optionsAction)
            }
        }
    }

    private var subtitle: String {
        var parts = ["From \(ToolsView.sourceTitle(candidate.source))"]
        parts += appModel.signInState(of: candidate).subtitle.map { [$0] } ?? []
        if let tools = candidate.probe?.tools, !tools.isEmpty {
            parts.append("\(counted(tools.count, "tool")) found")
        }
        parts.append("not imported")
        return parts.joined(separator: " · ")
    }
}

extension MCPServerSignInState {
    /// How MacRemote gets in to the server, for the count line of its page.
    var subtitle: String? {
        switch self {
        case .none: nil
        case .signedIn(renewsAutomatically: true): "Signed in · renews automatically"
        case .signedIn(renewsAutomatically: false): "Signed in"
        case .apiKeySaved: "API key saved"
        case .apiKeyMissing: "API key missing"
        }
    }
}

/// The More menu of both server pages. Each verb shows only where it works.
private struct ServerMoreMenu: View {
    @Environment(AppModel.self) private var appModel

    let candidate: LocalMCPServerCandidate
    let serverName: String
    let status: MCPServerStatus
    let signInAction: () -> Void
    let optionsAction: (() -> Void)?
    let removeAction: (() -> Void)?

    var body: some View {
        if offersSignIn || isSignedIn || optionsAction != nil || removeAction != nil {
            Menu {
                if offersSignIn {
                    Button("Sign In…", action: signInAction)
                        .disabled(appModel.mcpSignInServerID != nil)
                }
                if let optionsAction {
                    Button("Sign-In Options…", action: optionsAction)
                }
                if isSignedIn {
                    Button("Sign Out", role: .destructive) {
                        appModel.signOutOfMCPServer(candidateID: candidate.id)
                    }
                }
                if let removeAction {
                    Button("Remove Server…", role: .destructive, action: removeAction)
                        .disabled(!appModel.canRemoveAddedMCPServer(candidate))
                }
            } label: {
                // The word stays in view: macOS 27 leaves a menu that shows
                // only an icon out of accessibility, so VoiceOver can't reach it.
                Label("More", systemImage: "ellipsis.circle")
            }
            .fixedSize()
            .help("More actions for \(serverName)")
        }
    }

    private var isSignedIn: Bool {
        if case .signedIn = appModel.signInState(of: candidate) { return true }
        return false
    }

    /// Some servers list their tools without a sign-in and ask for one only
    /// when a tool runs (Google), or list more with one (Hugging Face), so a
    /// server on another computer can always be signed in to (D103). So can one
    /// whose saved sign-in the Keychain won't open. One that asked for it has
    /// the button on its page instead.
    private var offersSignIn: Bool {
        (candidate.remoteHost != nil || candidate.usesUpstreamOAuth) && candidate.bridgeable
            && !candidate.usesSavedAPIKey && !isSignedIn
            && status.kind != .needsSignIn && status.kind != .signingIn
    }
}

/// What went wrong with a server, on its page. A sentence that sends the
/// owner to Sign-In Options… has that button under it.
struct ServerProblemNote: View {
    let text: String
    let tint: Color
    let optionsAction: (() -> Void)?

    static func namesSignInOptions(_ text: String) -> Bool {
        text.contains("Sign-In Options…")
    }

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(TypeRamp.rowDetail)
            .foregroundStyle(tint)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        if let optionsAction, Self.namesSignInOptions(text) {
            Button("Sign-In Options…", action: optionsAction)
        }
    }
}

/// Progress and status sentences shared by both server pages.
struct ServerStatusNotes: View {
    @Environment(AppModel.self) private var appModel

    let status: MCPServerStatus
    let serverName: String
    let optionsAction: (() -> Void)?

    /// The Sign In… button's help: what happens when you click it.
    static func signInHelp(serverName: String) -> String {
        "Opens \(serverName)'s approval page in your browser. MacRemote keeps the sign-in in your Keychain."
    }

    var body: some View {
        switch status.kind {
        case .signingIn:
            HStack(spacing: Space.s2) {
                ProgressView()
                    .controlSize(.small)
                Text("Waiting for your approval in \(serverName)…")
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.secondary)
                Button("Cancel") { appModel.cancelMCPSignIn() }
                    .controlSize(.small)
            }
        case .importing:
            HStack(spacing: Space.s2) {
                ProgressView()
                    .controlSize(.small)
                Text("Importing tools…")
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.secondary)
            }
        case .checking:
            HStack(spacing: Space.s2) {
                ProgressView()
                    .controlSize(.small)
                Text("Checking \(serverName)…")
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.secondary)
            }
        case .needsSignIn:
            // The orange Sign-in Required chip carries the state; this line
            // says what to do.
            if let detail = status.detail {
                Text(detail)
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.secondary)
            }
        case .checkFailed:
            if let detail = status.detail {
                ServerProblemNote(text: detail, tint: .orange, optionsAction: optionsAction)
            }
        case .viewOnly:
            if let detail = status.detail {
                Label(detail, systemImage: "info.circle")
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        case .signedIn, .ready, .unknown:
            EmptyView()
        }
    }
}
