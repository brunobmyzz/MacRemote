import AppKit
import SwiftUI

// MARK: - TargetRow (GUIDELINES §2 — FullDiskAccessTargetRow anatomy + probed access chip)

struct TargetRow: View {
    let target: FullDiskAccessTarget
    let copyAction: () -> Void
    let revealAction: () -> Void

    var body: some View {
        HStack(spacing: Space.s3) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: target.path))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 34, height: 34)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: Space.s1) {
                HStack(spacing: Space.s1) {
                    Text(target.title)
                        .font(TypeRamp.cardTitle)
                        .lineLimit(1)

                    Label("This app", systemImage: "app.badge")
                        .font(TypeRamp.chip)
                        .foregroundStyle(.secondary)
                        .labelStyle(.titleAndIcon)
                        .padding(.horizontal, Space.s2)
                        .padding(.vertical, Space.s1)
                        .background(.quaternary, in: Capsule())

                    accessChip
                }

                Text(target.path)
                    .font(TypeRamp.machineCaption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)

                if !target.subtitle.isEmpty {
                    Text(target.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: Space.s3)

            HStack(spacing: Space.s2) {
                Button("Copy", systemImage: "doc.on.doc", action: copyAction)
                Button("Reveal", systemImage: "finder", action: revealAction)
            }
            .controlSize(.small)
        }
        .padding(Space.s3)
        .background(.quaternary.opacity(0.4), in: AppShape.mono)
        // NSItemProvider(object: NSURL) drags a REFERENCE to the real file,
        // like Finder does. SwiftUI's `.draggable(URL)` stages a COPY of the
        // dragged bundle under ~/Library/Caches/com.apple.SwiftUI.Drag-*, so
        // System Settings granted Full Disk Access to a throwaway copy of
        // MacRemote.app and the real app never gained access.
        .onDrag { NSItemProvider(object: URL(fileURLWithPath: target.path) as NSURL) }
        .help("Drag this row into Full Disk Access, or copy the path and use Command-Shift-G.")
    }

    /// Probed access, never a guess at System Settings rows: green when a
    /// protected read worked, attention when macOS denied it.
    @ViewBuilder
    private var accessChip: some View {
        switch target.accessState {
        case .working:
            StateChip("Access works", systemImage: "checkmark.circle.fill", role: .ready)
        case .blocked:
            StateChip("No access yet", systemImage: "exclamationmark.circle.fill", role: .attention)
        case .unknown:
            EmptyView()
        }
    }
}

// MARK: - AccessFixer (SPEC §5.8 — one component, three hosts)

enum AccessFixerState: Equatable {
    case checking
    case required
    /// Nothing reported a protected-data denial, but at least one target
    /// cannot be proved automatically. One explicit confirmation finishes the
    /// setup; mapping this to `.required` reads as an endless permission loop.
    case confirmSetup
    /// Hosts auto-dismiss on ready, as today.
    case ready
    case failed(String)

    var statusWord: String {
        switch self {
        case .checking: "Checking"
        case .required: "Required"
        case .confirmSetup: "Confirm Setup"
        case .ready: "Ready"
        case .failed: "Failed"
        }
    }

    var role: StatusRole {
        switch self {
        case .checking: .working
        case .required: .attention
        case .confirmSetup: .attention
        case .ready: .ready
        case .failed: .error
        }
    }
}

/// Every action is injected — the component performs no work of its own.
/// Copy closures own their pasteboard writes and audit-log lines.
struct AccessFixerActions {
    var checkAgain: () -> Void
    var openSystemSettings: () -> Void
    var later: () -> Void
    var relaunch: () -> Void
    var readdInSystemSettings: () -> Void
    /// Shown only when non-nil (`requiresManualConfirmation`).
    var confirmSetup: (() -> Void)?
    var copyAllPaths: () -> Void
    /// Nil hides "Open Connection Readiness": the Readiness card hosts the
    /// fixer itself, so the link would lead back to the same place.
    var openConnectionReadiness: (() -> Void)?

    init(
        checkAgain: @escaping () -> Void,
        openSystemSettings: @escaping () -> Void,
        later: @escaping () -> Void,
        relaunch: @escaping () -> Void,
        readdInSystemSettings: @escaping () -> Void,
        confirmSetup: (() -> Void)? = nil,
        copyAllPaths: @escaping () -> Void,
        openConnectionReadiness: (() -> Void)? = nil
    ) {
        self.checkAgain = checkAgain
        self.openSystemSettings = openSystemSettings
        self.later = later
        self.relaunch = relaunch
        self.readdInSystemSettings = readdInSystemSettings
        self.confirmSetup = confirmSetup
        self.copyAllPaths = copyAllPaths
        self.openConnectionReadiness = openConnectionReadiness
    }
}

struct AccessFixer: View {
    static let defaultTitle = "Full Disk Access needed"
    static let readyTitle = "Full Disk Access is on"
    /// Canonical rewrite (GUIDELINES §4.4 #6), minus the relaunch step: the
    /// numbered strip and the ⓘ popover already explain it.
    static let defaultDetail = "Add MacRemote to Full Disk Access in System Settings."
    /// The layering lecture — kept verbatim per SPEC §5.8 (ⓘ popover only).
    static let layeringExplainer = "MacRemote starts the tools you share, and macOS gives them MacRemote's access, so MacRemote is the only item to add. After changing System Settings, run Check Again — MacRemote relaunches itself once if macOS still reports the old answer."

    private let state: AccessFixerState
    private let title: String
    private let detail: String
    private let targets: [FullDiskAccessTarget]
    private let automaticChecksPassed: Bool
    private let actions: AccessFixerActions
    private let onCopyTarget: (FullDiskAccessTarget) -> Void
    private let onRevealTarget: (FullDiskAccessTarget) -> Void

    @State private var isShowingLayeringInfo = false

    /// The header follows the live state: a host's "needed" title is wrong
    /// once access works.
    static func headline(for state: AccessFixerState, title: String) -> String {
        state == .ready ? readyTitle : title
    }

    static func shouldOfferMacRemoteReadd(
        for targets: [FullDiskAccessTarget],
        macRemoteAppPath: String = Bundle.main.bundleURL.path
    ) -> Bool {
        let expectedPath = URL(fileURLWithPath: macRemoteAppPath).standardizedFileURL.path
        return targets.contains { target in
            URL(fileURLWithPath: target.path).standardizedFileURL.path == expectedPath
        }
    }

    /// `title`/`detail` default to the canonical copy; sheet hosts pass the
    /// bespoke re-voiced `FullDiskAccessPrompt` reason copy instead.
    init(
        state: AccessFixerState,
        title: String = AccessFixer.defaultTitle,
        detail: String = AccessFixer.defaultDetail,
        targets: [FullDiskAccessTarget],
        automaticChecksPassed: Bool = true,
        actions: AccessFixerActions,
        onCopyTarget: @escaping (FullDiskAccessTarget) -> Void,
        onRevealTarget: @escaping (FullDiskAccessTarget) -> Void
    ) {
        self.state = state
        self.title = title
        self.detail = detail
        self.targets = targets
        self.automaticChecksPassed = automaticChecksPassed
        self.actions = actions
        self.onCopyTarget = onCopyTarget
        self.onRevealTarget = onRevealTarget
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            header
            if state != .ready {
                statusRow
            }

            if case let .failed(errorDetail) = state {
                Text(errorDetail)
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            targetList
            if state != .ready {
                numberedStrip
            }
            verbRow
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: Space.s3) {
            Image(systemName: state == .ready ? "checkmark.circle.fill" : "lock.shield.fill")
                .font(.title2)
                .foregroundStyle(state.role.tint)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: Space.s1) {
                HStack(spacing: Space.s1) {
                    Text(Self.headline(for: state, title: title))
                        .font(TypeRamp.cardTitle)
                    Button {
                        isShowingLayeringInfo.toggle()
                    } label: {
                        Image(systemName: "info.circle")
                    }
                    .buttonStyle(.borderless)
                    .popover(isPresented: $isShowingLayeringInfo, arrowEdge: .bottom) {
                        Text(Self.layeringExplainer)
                            .font(TypeRamp.rowDetail)
                            .padding(Space.s4)
                            .frame(width: 340)
                    }
                    .accessibilityLabel("About Full Disk Access")
                }
                if state != .ready {
                    Text(detail)
                        .font(TypeRamp.rowDetail)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var statusRow: some View {
        LabeledContent("Status") {
            HStack(spacing: Space.s2) {
                if state == .checking {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(state.statusWord)
                    .foregroundStyle(state.role.tint)
            }
        }
    }

    @ViewBuilder
    private var targetList: some View {
        if targets.isEmpty {
            Text("No items yet — Check Again finds exactly which items need access.")
                .font(TypeRamp.rowDetail)
                .foregroundStyle(.secondary)
        } else {
            VStack(spacing: Space.s2) {
                ForEach(targets) { target in
                    TargetRow(
                        target: target,
                        copyAction: { onCopyTarget(target) },
                        revealAction: { onRevealTarget(target) }
                    )
                }
            }
        }
    }

    private var numberedStrip: some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            if state == .confirmSetup {
                if automaticChecksPassed {
                    Text("Automatic checks passed. The remaining tools can't be proven without running them — Confirm Setup records that you granted their items above.")
                } else {
                    Text("No Full Disk Access denial was reported, but a tool could not complete its automatic check. Confirm Setup records that its items above are enabled; the tool can still report its own error when it runs.")
                }
            } else {
                Text("① Open System Settings   ② Drag rows in   ③ Check Again")
                Text("macOS caches the old answer, so MacRemote quits and reopens itself once if that's what it takes to see the access you granted.")
            }
        }
        .font(TypeRamp.truthNote)
        .foregroundStyle(.secondary)
    }

    private var verbRow: some View {
        HStack(spacing: Space.s2) {
            Menu("Troubleshoot") {
                Button("Relaunch MacRemote", action: actions.relaunch)
                if Self.shouldOfferMacRemoteReadd(for: targets) {
                    Button("Re-add MacRemote in System Settings", action: actions.readdInSystemSettings)
                }
                if let confirmSetup = actions.confirmSetup {
                    Button("Confirm Setup Manually", action: confirmSetup)
                }
                Divider()
                Button(targets.count > 1 ? "Copy All Paths" : "Copy Path", action: actions.copyAllPaths)
                    .disabled(targets.isEmpty)
                if let openConnectionReadiness = actions.openConnectionReadiness {
                    Divider()
                    Button("Open Connection Readiness", action: openConnectionReadiness)
                }
            }
            .fixedSize()
            .disabled(state == .checking)

            Spacer()

            Button("Later", action: actions.later)

            Button("Open System Settings", action: actions.openSystemSettings)
                .buttonStyle(.glass)
                .disabled(state == .checking)

            if state == .confirmSetup, let confirmSetup = actions.confirmSetup {
                Button("Check Again", action: actions.checkAgain)
                    .buttonStyle(.glass)
                Button("Confirm Setup", action: confirmSetup)
                    .buttonStyle(.glassProminent)
            } else {
                Button("Check Again", action: actions.checkAgain)
                    .buttonStyle(.glassProminent)
                    .disabled(state == .checking)
            }
        }
    }
}
