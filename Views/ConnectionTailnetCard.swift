import AppKit
import SwiftUI

// MARK: - Tailnet card (SPEC §4.4, D93 — Share on Your Tailnet)

/// One truthful summary line shared by the collapsed card and the grid tile.
@MainActor
private func tailnetSummaryLine(appModel: AppModel) -> String {
    guard appModel.isTailnetSharingEnabled else {
        return appModel.isTailscaleInstalled ? "Off" : "Off · Tailscale isn't installed"
    }
    switch appModel.tailnetStatus {
    case .off, .waitingForServer:
        return "On · starts when the local server starts"
    case .starting:
        return "Starting Tailscale Serve…"
    case .running(let url):
        return "On · \(url.host() ?? ""):\(url.port ?? 443)"
    case .reconnecting:
        return "Reconnecting to your tailnet…"
    case .unavailable(let problem):
        return "Can't start · \(problem.shortTitle)"
    }
}

struct ConnectionTailnetTile: View {
    @Environment(AppModel.self) private var appModel
    let open: () -> Void

    var body: some View {
        StatusTile(title: "Tailnet", systemImage: "point.3.connected.trianglepath.dotted", open: open) {
            Text(tailnetSummaryLine(appModel: appModel))
                .font(TypeRamp.rowDetail)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ConnectionTailnetCard: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.openURL) private var openURL
    @Binding var isCollapsed: Bool
    /// What the Port field says, until Change Port saves it.
    @State private var portText = ""

    var body: some View {
        Card(
            title: "Tailnet",
            systemImage: "point.3.connected.trianglepath.dotted",
            isCollapsed: $isCollapsed,
            summary: {
                Text(tailnetSummaryLine(appModel: appModel))
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            },
            content: {
                VStack(alignment: .leading, spacing: Space.s4) {
                    sharingSwitch
                    if appModel.isTailscaleInstalled {
                        portRow
                    }
                    if appModel.isTailnetSharingEnabled {
                        statusRow
                        if let url = appModel.tailnetMCPURL {
                            addressDetail(url)
                        }
                    } else if !appModel.isTailscaleInstalled {
                        notInstalledOffer
                    }
                }
            }
        )
    }

    // MARK: Switch

    private var sharingSwitch: some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            Toggle("Share on Your Tailnet", isOn: Binding(
                get: { appModel.isTailnetSharingEnabled },
                set: { appModel.requestTailnetSharing($0) }
            ))
            .toggleStyle(.deferredSwitch)
            .disabled(!appModel.isTailscaleInstalled && !appModel.isTailnetSharingEnabled)

            Text("Tailscale Serve gives MacRemote an address that only devices on your tailnet can reach. Nothing is public.")
                .font(TypeRamp.truthNote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Port (D102)

    private var portRow: some View {
        let port = UInt16(portText.trimmingCharacters(in: .whitespaces))
        let isChanged = port != appModel.tailnetPort
        let isAllowed = port.map(TailnetService.canUse) ?? false
        return VStack(alignment: .leading, spacing: Space.s1) {
            HStack(spacing: Space.s2) {
                Text("Port")
                TextField("Port", text: $portText, prompt: Text(verbatim: String(TailnetService.defaultPort)))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .frame(width: 72)
                    .onSubmit { changePort(to: port) }
                if isChanged {
                    Button("Change Port") { changePort(to: port) }
                        .disabled(!isAllowed)
                }
            }
            if isChanged {
                Text(isAllowed
                     ? "This changes the address, so apps connected at the old one need the new one."
                     : "Choose a port from 1024 to 65535. Tailscale can make 8443 and 10000 public, so MacRemote doesn't use them.")
                    .font(TypeRamp.truthNote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: appModel.tailnetPort, initial: true) { _, saved in
            portText = String(saved)
        }
    }

    private func changePort(to port: UInt16?) {
        if let port {
            appModel.setTailnetPort(port)
        }
    }

    // MARK: Status

    @ViewBuilder
    private var statusRow: some View {
        switch appModel.tailnetStatus {
        case .off, .waitingForServer:
            StateChip("Waiting for the local server", role: .off)
            Text("Sharing starts when the local server starts.")
                .font(TypeRamp.rowDetail)
                .foregroundStyle(.secondary)
        case .starting:
            StateChip("Starting", role: .working)
        case .running:
            // The address below says it's on; a chip would repeat it.
            EmptyView()
        case .reconnecting:
            StateChip("Reconnecting", role: .working)
            Text("Tailscale Serve stopped sharing the address. MacRemote is starting it again.")
                .font(TypeRamp.rowDetail)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .unavailable(let problem):
            StateChip("Can't start", role: .attention)
            problemDetail(problem)
        }
    }

    @ViewBuilder
    private func problemDetail(_ problem: TailnetProblem) -> some View {
        Text(problem.message)
            .font(TypeRamp.rowDetail)
            .fixedSize(horizontal: false, vertical: true)
        if case .didNotStart(let detail?) = problem {
            MonoValue(detail, font: TypeRamp.machineCaption) {
                appModel.appendLog(level: .info, "Copied what Tailscale Serve said when it didn't start.")
            }
            .foregroundStyle(.secondary)
        }
        HStack(spacing: Space.s2) {
            switch problem {
            case .notInstalled:
                Button("Download Tailscale") { openURL(TailnetService.downloadURL) }
            case .noHTTPSCertificate:
                Button("Open Tailscale Admin") { openURL(TailnetService.adminDNSURL) }
            case .serveNotEnabled(let url):
                Button("Open Tailscale Admin") { openURL(url ?? TailnetService.adminURL) }
            case .portInUse(_, nextFree: let free?):
                // A plain string: an interpolated number would read "7,444".
                Button("Use Port " + String(free)) { appModel.setTailnetPort(free) }
            default:
                EmptyView()
            }
            Button("Try Again") {
                appModel.retryTailnetSharing()
            }
        }
        .controlSize(.small)
    }

    private var notInstalledOffer: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Text(TailnetProblem.notInstalled.message)
                .font(TypeRamp.rowDetail)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.s2) {
                Button("Download Tailscale") { openURL(TailnetService.downloadURL) }
                Button("Check Again") { appModel.refreshTailscaleInstalled() }
            }
            .controlSize(.small)
        }
    }

    // MARK: Address and commands (shown only while Serve runs)

    private func addressDetail(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            HStack(spacing: Space.s2) {
                monoLine(url.absoluteString)
                CopyButton(value: url.absoluteString, help: "Copy Address") {
                    appModel.appendLog(level: .info, "Copied the tailnet address for this Mac.")
                }
                .controlSize(.small)
            }
            Text("Apps still sign in, and you approve each one on this Mac.")
                .font(TypeRamp.truthNote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: Space.s2) {
                Text("Connect from another Mac")
                    .font(TypeRamp.cardTitle)
                commandRow("Claude Code", "claude mcp add --transport http macremote \(url.absoluteString)")
                commandRow("Codex", "codex mcp add macremote --url \(url.absoluteString)")
                commandRow("Then sign in to Codex", "codex mcp login macremote")
                if appModel.connectorAuthMode == .singleHeaderToken {
                    Text("Single Header sign-in is on, so the app also needs the header from Settings › Security.")
                        .font(TypeRamp.truthNote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func commandRow(_ label: String, _ command: String) -> some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            Text(label)
                .font(TypeRamp.truthNote)
                .foregroundStyle(.secondary)
            HStack(spacing: Space.s2) {
                monoLine(command)
                CopyButton(value: command, help: "Copy Command") {
                    appModel.appendLog(level: .info, "Copied the \(label) command for the tailnet address.")
                }
                .controlSize(.small)
            }
        }
    }

    private func monoLine(_ text: String) -> some View {
        Text(verbatim: text)
            .machineText(TypeRamp.machineCaption)
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.enabled)
            .padding(.horizontal, Space.s2)
            .padding(.vertical, Space.s1)
            .background(.quaternary.opacity(0.4), in: AppShape.mono)
    }
}

private extension TailnetProblem {
    /// A few words for the tile and the collapsed card.
    var shortTitle: String {
        switch self {
        case .notInstalled: "Tailscale isn't installed"
        case .notConnected: "Tailscale isn't connected"
        case .noHTTPSCertificate: "HTTPS certificates are off"
        case .portInUse(let port, _): "port \(port) is in use"
        case .funnelOn(let port): "Funnel is on for port \(port)"
        case .unreadableAnswer: "couldn't read Tailscale's answer"
        case .serveNotEnabled: "Tailscale Serve isn't turned on"
        case .didNotStart: "Tailscale Serve didn't start"
        }
    }
}
