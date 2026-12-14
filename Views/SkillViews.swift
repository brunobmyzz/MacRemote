import SwiftUI

// Skills on the Skills page (SPEC D84, D90): a skill's row, and the read-only
// pane that shows what a connected app reads for a skill that is not the
// owner's own. The owner's skills open in `SkillEditor` instead.

extension Skill {
    /// Where the skill comes from, in the words the Skills page uses.
    var originDescription: String {
        switch origin {
        case .builtIn:
            "Built into MacRemote"
        case .mySkills:
            "In My Skills"
        case .bridgedServer(_, let serverName, _):
            "From \(serverName)'s server"
        case .foundOnDisk(_, let source, _):
            switch source {
            case .claudeSkills: "Found in your Claude skills"
            case .codexSkills: "Found in your Codex skills"
            case .agentSkills: "Found in your agent skills"
            case .claudePlugin(let plugin): "Found in Claude's \(plugin) plugin"
            }
        }
    }
}

extension SkillState {
    /// The chip a row and the inspector header show; none while apps get it.
    /// A shared skill apps don't get reads Not Shared, with the attention
    /// symbol, because that is what apps see.
    @MainActor var chip: StateChip? {
        switch self {
        case .served:
            nil
        case .notShared:
            nil
        case .leftOut:
            StateChip("Not Shared", systemImage: StatusRole.attention.symbolName, role: .attention)
        case .refused:
            StateChip("Can't Share", systemImage: StatusRole.attention.symbolName, role: .attention)
        }
    }
}

/// The picker edits the sharing policy. Warnings describe actual delivery.
struct SkillRowView: View {
    let skill: Skill
    let state: SkillState
    let error: String?
    let onShare: (SharingAudience) -> Void
    /// Off in My Skills, where every row has the same origin.
    var showsOrigin = true
    var isEdited = false
    var compactSharing = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            // The name matters most: the row drops where the skill comes
            // from, then shows its chip as a symbol, before it shortens it.
            ViewThatFits(in: .horizontal) {
                line(showsOrigin: showsOrigin, fullName: true, symbolOnly: false)
                line(showsOrigin: false, fullName: true, symbolOnly: false)
                line(showsOrigin: false, fullName: true, symbolOnly: true)
                line(showsOrigin: false, fullName: false, symbolOnly: true)
            }

            if !skill.description.isEmpty {
                // The skill's author wrote this: plain text, never Markdown.
                Text(verbatim: skill.description)
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(.leading, 24 + Space.s3)
            }

            if let warning = state.warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
            }

            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        }
        .help(skill.originDescription)
    }

    private func line(showsOrigin: Bool, fullName: Bool, symbolOnly: Bool) -> some View {
        HStack(spacing: Space.s3) {
            SkillIcon()

            Text(skill.name)
                .lineLimit(1)
                .fixedSize(horizontal: fullName, vertical: false)

            if isEdited {
                Image(systemName: "circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .help("Edited — not saved yet")
                    .accessibilityLabel("Edited, not saved yet")
            }

            if showsOrigin {
                Text(skill.originDescription)
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }

            Spacer(minLength: 0)

            if let chip = state.chip {
                if symbolOnly {
                    chip.symbolOnly()
                } else {
                    chip
                }
            }

            SkillAppsButton(skill: skill, compact: compactSharing, onShare: onShare)
        }
    }
}

/// The skill glyph: a plain secondary symbol in a tool row icon's 24 pt
/// slot, so rows line up.
struct SkillIcon: View {
    var body: some View {
        Image(systemName: "text.book.closed")
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(width: 24, height: 24)
            .accessibilityHidden(true)
    }
}

/// The Skills page's pane for a skill that is not the owner's own: what a
/// connected app reads, exactly, from `AppModel.skillPreview(_:)`. For a
/// shared skill that is the served copy (MacRemote's note included, and the
/// new name if a clash renamed it); for one that is not shared, what sharing
/// it now would publish; for one apps don't get, the reason and the files
/// under a plain heading. Nothing here edits the skill.
struct SkillPreviewPane: View {
    @Environment(AppModel.self) private var appModel

    let skill: Skill
    let onShare: (SharingAudience) -> Void

    var body: some View {
        let preview = appModel.skillPreview(skill)
        VStack(spacing: 0) {
            header(preview.state)
                .padding(.horizontal, Space.s5)
                .padding(.vertical, Space.s4)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    Text(skill.originDescription)
                        .font(TypeRamp.rowDetail)
                        .foregroundStyle(.secondary)

                    if let warning = preview.warning {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(TypeRamp.rowDetail)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }

                    if !skill.description.isEmpty {
                        // The skill's author wrote this, so it renders as
                        // plain text, never as Markdown (CLI-DISCOVERY R11).
                        Text(verbatim: skill.description)
                            .font(TypeRamp.rowDetail)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }

                    KeyValueGrid(rows: detailRows(preview), onCopy: { row in
                        appModel.appendLog(level: .info, "Copied \(row.label) for the \(skill.name) skill.")
                    })

                    if !preview.files.isEmpty {
                        fileList(preview)
                    }
                }
                .padding(.horizontal, Space.s5)
                .padding(.vertical, Space.s4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func header(_ state: SkillState) -> some View {
        HStack(spacing: Space.s3) {
            SkillIcon()

            Text(skill.name)
                .font(TypeRamp.sourceTitle)
                .lineLimit(1)

            if let chip = state.chip {
                chip
            }

            Spacer()

            SkillAppsButton(skill: skill, compact: true, onShare: onShare)
        }
    }

    private func detailRows(_ preview: SkillPreview) -> [KeyValueRow] {
        var rows = [KeyValueRow]()
        if let entry = preview.entry {
            // Not served yet: the name and address are what sharing gives it.
            let suffix = preview.state == .served ? "" : " When Shared"
            if case .string(let name)? = entry.frontmatter["name"], name != skill.name {
                rows.append(KeyValueRow("Name" + suffix, name))
            }
            rows.append(KeyValueRow("Address" + suffix, entry.uri))
        }
        if !preview.files.isEmpty {
            let bytes = preview.files.reduce(0) { $0 + $1.size }
            rows.append(KeyValueRow("Size", "\(bytes.formatted(.byteCount(style: .file))) in \(counted(preview.files.count, "file"))", isMachine: false))
        }
        switch skill.origin {
        case .builtIn:
            break
        case .mySkills(let folder):
            rows.append(KeyValueRow("File", folder + "/" + Skill.skillFileName))
        case .bridgedServer(_, let serverName, _):
            rows.append(KeyValueRow("Server", serverName, isMachine: false))
        case .foundOnDisk(_, _, let folder):
            rows.append(KeyValueRow("File", folder + "/" + Skill.skillFileName))
        }
        return rows
    }

    /// The preview's files, `SKILL.md` first and open, under a heading that
    /// says whether apps read them.
    private func fileList(_ preview: SkillPreview) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Text(preview.filesHeading)
                .font(TypeRamp.cardTitle)

            ForEach(preview.files) { file in
                DetailsDisclosure(
                    "\(file.path.removingPercentEncoding ?? file.path) · \(file.size.formatted(.byteCount(style: .file)))",
                    id: "skill.\(skill.id).\(file.path)",
                    initiallyExpanded: file.path == Skill.skillFileName
                ) {
                    Text(verbatim: file.text)
                        .machineText(TypeRamp.machineCaption)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Space.s2)
                        .background(.quaternary.opacity(0.4), in: AppShape.mono)
                }
            }
        }
    }
}
