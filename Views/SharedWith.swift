import SwiftUI

/// The button always names its state, even in a narrow list. Only the icons
/// and long names give way as space runs out.
struct SharingButton: View {
    @Environment(AppModel.self) private var model
    /// `.increased` on a selected row, where the accent color is the background.
    @Environment(\.backgroundProminence) private var backgroundProminence
    let name: String
    let audience: SharingAudience?
    var compact = false
    var tools: [ToolDefinition] = []
    let apply: (SharingAudience) -> Void
    @State private var showing = false

    private var caption: String {
        switch audience {
        case nil: return "Mixed"
        case .off: return "Not Shared"
        case .all: return "All Apps"
        case .selected(let ids, let includesNew):
            let names = model.connectedClients.filter { ids.contains($0.trustID) }.map(\.displayName)
            if includesNew {
                guard let first = names.first else { return "New Apps Only" }
                let current = !compact && names.count == 1 && first.count <= 10 ? first : String(names.count)
                return "\(current) + New Apps"
            }
            if names.isEmpty { return "No Apps" }
            let label = names.joined(separator: ", ")
            if names.count == 1 || (names.count == 2 && !compact && label.count <= 24) { return label }
            return "\(names.count) Apps"
        }
    }

    private var captionStyle: AnyShapeStyle {
        if backgroundProminence == .increased { return AnyShapeStyle(.primary) }
        return audience == .off ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.accentColor)
    }

    var body: some View {
        Button {
            showing = true
        } label: {
            HStack(spacing: Space.s1) {
                if !compact, let audience, audience != .off {
                    ForEach(model.connectedClients.filter { audience.includes($0.trustID) }.prefix(3)) { app in
                        SharingIcon(app: app, size: .mini)
                    }
                }
                Text(caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: compact ? 92 : 152, alignment: .trailing)
                    .fixedSize()
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
            }
            .font(TypeRamp.rowDetail)
            .foregroundStyle(captionStyle)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Share \(name) with apps, \(caption)")
        .help("Choose which apps get \(name)")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            SharingPicker(name: name, audience: audience, tools: tools) { choice in
                showing = false
                apply(choice)
            }
            // The popover has its own background, not the selected row's.
            .environment(\.backgroundProminence, .standard)
        }
    }
}

private struct SharingIcon: View {
    @Environment(AppModel.self) private var model
    let app: ConnectedClient
    let size: AppIconSize

    var body: some View {
        ConnectedAppIconView(clientName: app.name, redirectURIs: app.redirectURIs,
            clientSuppliedIcons: model.clientSuppliedIcons(forClientID: app.id), size: size)
            .accessibilityHidden(true)
    }
}

/// A draft belongs to this presentation. Nothing changes until Apply, and
/// a mixed group has no implicit choice.
struct SharingPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let name: String
    let audience: SharingAudience?
    let tools: [ToolDefinition]
    let apply: (SharingAudience) -> Void
    @State private var draft: SharingAudience?

    init(name: String, audience: SharingAudience?, tools: [ToolDefinition],
         apply: @escaping (SharingAudience) -> Void) {
        self.name = name
        self.audience = audience
        self.tools = tools
        self.apply = apply
        _draft = State(initialValue: audience)
    }

    private var selected: Bool {
        if case .selected = draft { return true }
        return false
    }

    private var choice: SharingAudience? {
        // Applying Selected Apps always limits sharing to the checked apps.
        if case .selected(let ids, _) = draft {
            guard !ids.isEmpty, ids.isSubset(of: model.connectedClients.map(\.trustID)) else { return nil }
            return .selected(ids)
        }
        return draft
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            Text("Share “\(name)” With")
                .font(TypeRamp.cardTitle)
                .lineLimit(3)
            if tools.count > 1 {
                Text("Replaces sharing for all \(tools.count) tools.")
                    .font(TypeRamp.rowDetail).foregroundStyle(.secondary)
            }
            Picker("Sharing", selection: Binding(
                get: { selected ? SharingAudience.selected([]) : draft },
                set: { draft = $0 }
            )) {
                Text("Not Shared").tag(SharingAudience.off as SharingAudience?)
                Text("All Apps").tag(SharingAudience.all as SharingAudience?)
                Text("Selected Apps").tag(SharingAudience.selected([]) as SharingAudience?)
                    .disabled(model.connectedClients.isEmpty)
                if audience == nil {
                    Text("Mixed").tag(nil as SharingAudience?).disabled(true)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            if !model.connectedClients.isEmpty {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        ForEach(model.connectedClients) { app in
                            Toggle(isOn: binding(for: app)) {
                                HStack(spacing: Space.s2) {
                                    SharingIcon(app: app, size: .compact)
                                    Text(app.displayName).lineLimit(2).truncationMode(.middle)
                                    Spacer(minLength: Space.s1)
                                    if draft == nil {
                                        Text("\(tools.count { model.appSharing($0, with: app) }) of \(tools.count)")
                                            .font(TypeRamp.rowDetail).foregroundStyle(.secondary)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .toggleStyle(.checkbox)
                            .accessibilityLabel(app.displayName)
                        }
                    }
                    .padding(.vertical, Space.s1)
                }
                .frame(maxHeight: 320)
                .fixedSize(horizontal: false, vertical: true)
            }
            Text(explanation)
                .font(TypeRamp.rowDetail)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    if let choice { apply(choice) }
                }
                .disabled(choice == nil)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Space.s4)
        .frame(width: 326, alignment: .leading)
    }

    private var explanation: String {
        switch draft {
        case nil: "Sharing varies by tool. Choose a setting to replace it for this group."
        case .off: "No app will have access."
        case .all: "Includes apps you connect later unless you restrict them at sign-in."
        case .selected(let ids, includesNew: true) where ids.isEmpty:
            "Only new apps get access. Check an app to limit sharing to your selection, or choose Not Shared."
        case .selected(_, includesNew: true):
            "New apps currently get access. Apply to limit sharing to the checked apps."
        case .selected: "Only checked apps get access. New apps start unchecked."
        }
    }

    private func binding(for app: ConnectedClient) -> Binding<Bool> {
        Binding(get: { draft?.includes(app.trustID) == true }, set: { on in
            var ids = Set(model.connectedClients.filter { draft?.includes($0.trustID) == true }.map(\.trustID))
            if on { ids.insert(app.trustID) } else { ids.remove(app.trustID) }
            draft = ids.isEmpty ? .off : .selected(ids)
        })
    }
}

struct ToolSharingButton: View {
    @Environment(AppModel.self) private var model
    let name: String
    let tools: [ToolDefinition]
    var compact = false
    let onResult: ([String: String]) -> Void

    var body: some View {
        SharingButton(name: name, audience: model.audience(for: tools), compact: compact,
                      tools: tools) {
            onResult(model.share(tools, with: $0))
        }
        .disabled(tools.isEmpty)
    }
}

struct SkillAppsButton: View {
    @Environment(AppModel.self) private var model
    let skill: Skill
    var compact = false
    let onShare: (SharingAudience) -> Void

    var body: some View {
        SharingButton(name: skill.name, audience: model.audience(for: skill), compact: compact,
                      apply: onShare)
            .disabled(skill.refusal != nil)
    }
}
