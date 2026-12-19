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
                HStack(spacing: Space.s2) {
                    Text(title)
                        .font(TypeRamp.sourceTitle)
                        .lineLimit(1)
                    chips
                }
                Text(subtitle)
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.secondary)
                    .countText()
                detail
            }
        }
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
/// inline progress and errors. Sign Out and Remove Server… sit in its More
/// menu.
struct ImportedServerHeader: View {
    @Environment(AppModel.self) private var appModel

    let server: ServerHeaderModel
    /// The server's tools, for its apps button.
    let tools: [ToolDefinition]
    let status: MCPServerStatus
    let error: String?
    let onSharingResult: ([String: String]) -> Void
    let signInAction: () -> Void
    let refreshAction: () -> Void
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

            if let candidate = server.candidate, status.kind == .signedIn || removeAction != nil {
                Menu {
                    if status.kind == .signedIn {
                        Button("Sign Out", role: .destructive) {
                            appModel.signOutOfMCPServer(candidateID: candidate.id)
                        }
                    }
                    if let removeAction {
                        Button("Remove Server…", role: .destructive, action: removeAction)
                            .disabled(!appModel.canRemoveAddedMCPServer(candidate))
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .labelStyle(.iconOnly)
                .fixedSize()
                .help(removeAction == nil ? "Sign out of \(server.name)" : "More actions for \(server.name)")
            }
        } notes: {
            ServerStatusNotes(status: status, serverName: server.name)

            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        }
    }

    /// Where the server comes from and whether MacRemote is signed in to
    /// it are plain facts, so they sit here instead of in chips.
    private var subtitle: String {
        var parts: [String] = []
        if let candidate = server.candidate {
            parts.append("From \(ToolsView.sourceTitle(candidate.source))")
        }
        if status.kind == .signedIn {
            parts.append("Signed in")
        }
        parts.append("\(server.sharedCount) of \(server.totalCount) shared")
        return parts.joined(separator: " · ")
    }
}

/// The page of a server found on this Mac but not imported yet.
struct CandidateServerHeader: View {
    @Environment(AppModel.self) private var appModel

    let candidate: LocalMCPServerCandidate
    let status: MCPServerStatus
    let importError: String?
    let signInAction: () -> Void
    let importAction: () -> Void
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

            if let removeAction {
                Menu {
                    Button("Remove Server…", role: .destructive, action: removeAction)
                        .disabled(!appModel.canRemoveAddedMCPServer(candidate))
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .labelStyle(.iconOnly)
                .fixedSize()
                .help("More actions for \(candidate.displayName)")
            }
        } notes: {
            ServerStatusNotes(status: status, serverName: candidate.displayName)

            if let importError {
                Label(importError, systemImage: "exclamationmark.triangle.fill")
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        }
    }

    private var subtitle: String {
        let source = "From \(ToolsView.sourceTitle(candidate.source))"
        if let tools = candidate.probe?.tools, !tools.isEmpty {
            return "\(source) · \(counted(tools.count, "tool")) found · not imported"
        }
        return "\(source) · not imported"
    }
}

/// Progress and status sentences shared by both server pages.
struct ServerStatusNotes: View {
    let status: MCPServerStatus
    let serverName: String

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
        case .checkFailed, .viewOnly:
            if let detail = status.detail {
                Label(detail, systemImage: status.kind == .viewOnly ? "info.circle" : "exclamationmark.triangle.fill")
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(status.kind == .viewOnly ? Color.secondary : Color.orange)
                    .textSelection(.enabled)
            }
        case .signedIn, .ready, .unknown:
            EmptyView()
        }
    }
}
