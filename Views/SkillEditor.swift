import SwiftUI

/// The editor for one of the owner's skills (SPEC D90).
///
/// It is built around how an app reads a skill, in three levels, shown as a
/// rail down the left with each level's size against its limit, live as the
/// owner types: (1) the name and description, which every app keeps in its
/// assistant's context; (2) the SKILL.md body, read when the skill is used;
/// (3) the reference files, read only when the body points to them.
///
/// The header is not shown as YAML. Its name and description are fields, the
/// description framed as what it is, the text an app reads to decide whether
/// to load the skill; every other entry is a typed token. An edit changes
/// that one entry (`SkillFrontmatter.setting`), so untouched lines stay byte
/// for byte, and the YAML is one switch away for anything else. A header the
/// exact reader refuses opens as YAML, with the reason beside it.
///
/// The text knows MacRemote: a `references/` mention is checked against the
/// skill's files and opens them, a `skill://` address against what apps get,
/// and a tool id or name against the real tools (shared, Not Shared, or no
/// such tool). Save (⌘S) writes each changed file in one step, only if the
/// disk still holds what the editor opened; a change made elsewhere while
/// the owner types becomes a choice, never an overwrite. AppModel keeps the
/// editor in step with the disk after every read of My Skills.
///
/// A skill MacRemote never writes (built in, from an MCP server, found on
/// this Mac) opens in the same layout, read-only, through `SkillReader`:
/// the text is what apps read, and nothing offers to change it.
struct SkillEditor: View {
    @Environment(AppModel.self) private var appModel

    let skill: Skill
    @Bindable var editor: SkillEditorModel
    let onShare: (SharingAudience) -> Void
    var onRename: () -> Void = {}
    var onTrash: () -> Void = {}
    var onSaved: (Skill) -> Void = { _ in }

    @State private var analysis = SkillHighlighter.Analysis()
    @State private var jump: SkillTextJump?
    @State private var isAddingReference = false
    @State private var newReferenceName = ""
    @State private var referenceError: String?

    var body: some View {
        VStack(spacing: 0) {
            bar
            Divider()
            notices
            HStack(spacing: 0) {
                SkillDisclosureRail(
                    editor: editor,
                    analysis: analysis,
                    canAddReference: isWritable,
                    onSelectFile: { editor.selectedPath = $0 },
                    onJump: { jump = SkillTextJump(range: $0) },
                    onAddReference: {
                        newReferenceName = ""
                        referenceError = nil
                        isAddingReference = true
                    }
                )
                .frame(width: 236)
                Divider()
                VStack(spacing: 0) {
                    if editor.selectedFile.isSkillFile {
                        SkillIdentityHeader(skill: skill, editor: editor)
                        Divider()
                    } else {
                        referenceHeader
                        Divider()
                    }
                    SkillTextView(
                        text: bodyBinding,
                        context: highlightContext,
                        isEditable: isWritable,
                        jump: $jump,
                        onAnalysis: { analysis = $0 },
                        onOpenReference: openReference
                    )
                    .id(editor.selectedPath)
                    Divider()
                    statusLine
                }
            }
        }
        .alert("New Reference File", isPresented: $isAddingReference) {
            TextField("guide.md", text: $newReferenceName)
            Button("Add") {
                referenceError = editor.addReference(named: newReferenceName)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A Markdown file in references/, read only when SKILL.md points to it.")
        }
    }

    /// Writes go only to a skill whose folder sits in My Skills itself.
    private var isWritable: Bool {
        !editor.isReadOnly
            && (editor.folder as NSString).deletingLastPathComponent == appModel.mySkillsFolder?.realRoot
    }

    private var bodyBinding: Binding<String> {
        Binding(
            get: { editor.selectedFile.body },
            set: { editor.setBody($0, of: editor.selectedPath) }
        )
    }

    // MARK: Bar

    private var bar: some View {
        HStack(spacing: Space.s3) {
            if !showsNameField {
                SkillIcon()
                Text(editor.name.isEmpty ? skill.name : editor.name)
                    .font(TypeRamp.sourceTitle)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let chip = appModel.skillState(skill).chip {
                chip
            }
            if !editor.isReadOnly, editor.hasUnsavedChanges {
                Text("Edited")
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: Space.s3)

            SkillAppsButton(skill: skill, compact: true, onShare: onShare)

            if !editor.isReadOnly {
                ownerActions
            }
        }
        .padding(.horizontal, Space.s5)
        .padding(.vertical, Space.s3)
    }

    /// Whether the identity header shows the name as its title, so the bar
    /// leaves it out rather than say it twice.
    private var showsNameField: Bool {
        guard editor.selectedFile.isSkillFile, !editor.showsRawHeader, !editor.headerIsInBody else { return false }
        if case .success = editor.parsedHeader { return true }
        return false
    }

    /// The menu, Revert, and Save, for one of the owner's skills.
    @ViewBuilder
    private var ownerActions: some View {
        Menu {
            Button("Rename…", action: onRename)
                .disabled(editor.hasUnsavedChanges || !isWritable)
            Button("Reveal in Finder") { appModel.revealMySkill(skill) }
            Button("Open in Default Editor") { appModel.openMySkillFile(skill, file: editor.selectedPath) }
                .disabled(editor.selectedFile.disk == nil)
            Divider()
            Button("Move to Trash…", role: .destructive, action: onTrash)
                .disabled(!isWritable)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("More actions")

        Button("Revert") {
            editor.revert()
        }
        .fixedSize()
        .disabled(!editor.hasUnsavedChanges)

        Button("Save") {
            if let saved = appModel.saveSkillEditor(editor), saved.id != skill.id {
                onSaved(saved)
            }
        }
        .keyboardShortcut("s", modifiers: .command)
        .buttonStyle(.glassProminent)
        .fixedSize()
        .disabled(!editor.hasUnsavedChanges || !isWritable)
    }

    // MARK: Notices

    @ViewBuilder
    private var notices: some View {
        let conflicts = editor.files.filter { $0.conflict != nil }
        // A refused skill's warning is its refusal, which has its own line.
        let warning = editor.isReadOnly && skill.refusal == nil ? appModel.skillPreview(skill).warning : nil
        if !isWritable || !conflicts.isEmpty || editor.saveMessage != nil || skill.refusal != nil || referenceError != nil {
            VStack(alignment: .leading, spacing: Space.s2) {
                if editor.isReadOnly {
                    Text(skill.refusal == nil
                        ? "\(skill.originDescription). MacRemote shows what apps read and doesn't change it."
                        : "\(skill.originDescription). MacRemote shows its files as saved and doesn't change them.")
                        .font(TypeRamp.rowDetail)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    if let warning {
                        notice(warning, role: .attention)
                    }
                } else if !isWritable {
                    notice("This skill's folder is a link to a folder outside My Skills, so it opens read-only here. Edit it where it lives.", role: .attention)
                }
                ForEach(conflicts) { file in
                    HStack(spacing: Space.s2) {
                        Image(systemName: StatusRole.attention.symbolName)
                            .foregroundStyle(.orange)
                        Text(file.conflict?.isEmpty == true
                            ? "\(file.path) was removed on disk while you were editing it."
                            : "\(file.path) changed on disk while you were editing it.")
                            .font(TypeRamp.rowDetail)
                        Spacer(minLength: Space.s2)
                        Button("Keep My Version") { editor.keepDraft(file.path) }
                        Button("Use Disk Version") { editor.useDisk(file.path) }
                    }
                }
                if let message = editor.saveMessage {
                    notice(message, role: .error)
                }
                if let referenceError {
                    notice(referenceError, role: .error)
                }
                if let refusal = skill.refusal {
                    notice("Apps can't get this skill as it is saved: \(refusal)", role: .attention)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Space.s5)
            .padding(.vertical, Space.s3)
            Divider()
        }
    }

    private func notice(_ text: String, role: StatusRole) -> some View {
        Label {
            Text(text)
                .font(TypeRamp.rowDetail)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        } icon: {
            Image(systemName: role.symbolName)
                .foregroundStyle(role.tint)
        }
    }

    // MARK: Reference header and status

    private var referenceHeader: some View {
        HStack(spacing: Space.s2) {
            Image(systemName: "doc.text")
                .foregroundStyle(.secondary)
            Text(editor.selectedPath)
                .machineText()
            Text("Read only when SKILL.md points to it.")
                .font(TypeRamp.rowDetail)
                .foregroundStyle(.secondary)
            Spacer()
            if editor.selectedFile.disk == nil {
                StateChip("Not Saved", systemImage: "circle.dashed", role: .attention)
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s2)
    }

    private var statusLine: some View {
        HStack(spacing: Space.s3) {
            Text("\(editor.selectedPath) · \(editor.selectedFile.byteCount.formatted(.byteCount(style: .file)))")
                .font(TypeRamp.truthNote)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Spacer()
            addressLine
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s2)
    }

    /// The address apps read a shared skill at. Not Shared is the bar's
    /// chip; a shared skill apps don't get says so here too, since its chip
    /// alone reads like a switch that is off.
    @ViewBuilder
    private var addressLine: some View {
        switch appModel.skillState(skill) {
        case .served:
            if let uri = appModel.skillPreview(skill).entry?.uri {
                Text(uri)
                    .machineText(TypeRamp.machineCaption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help("Apps read this skill at this address.")
            }
        case .notShared:
            EmptyView()
        case .leftOut, .refused:
            Text("Apps don't get this skill.")
                .font(TypeRamp.truthNote)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Text

    /// What the highlighter checks this skill's text against.
    private var highlightContext: SkillHighlighter.Context {
        var context = SkillHighlighter.Context()
        for tool in appModel.allTools {
            context.tools[tool.id] = SkillHighlighter.Tool(id: tool.id, name: tool.name, isShared: appModel.isToolExposed(tool))
        }
        context.references = Set(editor.references.map(\.path))
        context.servedAddresses = Set(appModel.skillRegistry.servedCatalog(sharing: appModel.skillSharing).entries.flatMap { $0.files.map(\.uri) })
        return context
    }

    /// A click on a reference mention: open the file, or start it.
    private func openReference(_ path: String) {
        if editor.files.contains(where: { $0.path == path }) {
            editor.selectedPath = path
        } else if isWritable {
            referenceError = editor.addReference(named: (path as NSString).lastPathComponent)
        }
    }
}

// MARK: - Read-only skills

/// A skill MacRemote never writes, in the editor's layout: its files are
/// what `AppModel.skillPreview` says apps read (or would read once shared),
/// so the text follows sharing and the served catalog. A refused skill holds
/// no text: one found on this Mac shows its files as saved, read from its
/// folder when the owner opens it; any other keeps `SkillPreviewPane`,
/// which says why apps don't get it.
struct SkillReader: View {
    @Environment(AppModel.self) private var appModel

    let skill: Skill
    let onShare: (SharingAudience) -> Void

    @State private var editor = SkillEditorModel(skillID: "", files: [])
    @State private var isLoaded = false

    var body: some View {
        let files = appModel.skillPreview(skill).files.map {
            (path: $0.path.removingPercentEncoding ?? $0.path, text: $0.text)
        }
        Group {
            if !isLoaded {
                Color.clear
            } else if editor.files.isEmpty {
                SkillPreviewPane(skill: skill, onShare: onShare)
            } else {
                SkillEditor(skill: skill, editor: editor, onShare: onShare)
            }
        }
        .onChange(of: files.map { $0.path + "\u{0}" + $0.text }, initial: true) {
            editor.load(files.isEmpty ? savedFiles : files)
            isLoaded = true
        }
    }

    /// A refused found skill's files as they are on disk.
    private var savedFiles: [(path: String, text: String)] {
        guard skill.refusal != nil, case .foundOnDisk(_, _, let folder) = skill.origin else { return [] }
        return SkillEditorModel.textOnDisk(in: folder)
    }
}

// MARK: - Identity header

/// SKILL.md's header as the skill's identity: the name as a title with its
/// checks, the description framed as the trigger an app reads, every other
/// entry as a typed token, and the YAML one switch away.
private struct SkillIdentityHeader: View {
    @Environment(AppModel.self) private var appModel

    let skill: Skill
    @Bindable var editor: SkillEditorModel

    @State private var headerJump: SkillTextJump?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            // One YAML pane for every state while it is shown, so typing
            // that makes the header valid or not never rebuilds it.
            if editor.showsRawHeader {
                rawEditor(refusal: rawRefusal)
            } else {
                identity
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s3)
    }

    /// Why the YAML pane's header can't be read, or nil.
    private var rawRefusal: String? {
        if editor.skillFile.header.isEmpty { return SkillFrontmatter.Refusal.missingHeader.reason }
        if case .failure(let refusal) = editor.parsedHeader { return refusal.reason }
        return nil
    }

    @ViewBuilder
    private var identity: some View {
        switch editor.parsedHeader {
        case .success(let header):
            if editor.headerIsInBody {
                // Closed in the text below; a save splits it off into this pane.
                Label("SKILL.md's header is at the top of the text below. Save to edit it here.", systemImage: StatusRole.ready.symbolName)
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.secondary)
            } else {
                nameField
                descriptionField
                tokens(header)
            }
        case .failure(let refusal):
            if editor.lacksHeader {
                HStack(spacing: Space.s2) {
                    Label("SKILL.md has no header, so apps can't get this skill.", systemImage: StatusRole.attention.symbolName)
                        .font(TypeRamp.rowDetail)
                        .foregroundStyle(.orange)
                    Spacer()
                    if !editor.isReadOnly {
                        Button("Add Header") { editor.addHeader() }
                    }
                }
            } else if editor.headerIsInBody {
                // It opened with --- and never closed, so it is all in the text below.
                Label(
                    refusal == .neverEnds
                        ? "SKILL.md's header never ends, so apps can't get this skill. Add a --- line after its last entry in the text below."
                        : "MacRemote can't read the header at the top of the text below, so apps can't get this skill: \(refusal.reason)",
                    systemImage: StatusRole.attention.symbolName
                )
                .font(TypeRamp.rowDetail)
                .foregroundStyle(.orange)
                .textSelection(.enabled)
            } else {
                rawEditor(refusal: refusal.reason)
            }
        }
    }

    // MARK: Name

    private var nameBinding: Binding<String> {
        Binding(get: { editor.name }, set: { editor.setHeaderValue("name", to: $0) })
    }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            HStack(spacing: Space.s2) {
                if editor.isReadOnly {
                    Text(verbatim: editor.name)
                        .font(TypeRamp.sourceTitle)
                        .textSelection(.enabled)
                } else {
                    TextField("Name", text: nameBinding, prompt: Text("skill-name"))
                        .textFieldStyle(.plain)
                        .font(TypeRamp.sourceTitle)
                        .autocorrectionDisabled()
                        .accessibilityLabel("Skill name")
                }
                Spacer(minLength: Space.s2)
                Button {
                    editor.showsRawHeader = true
                } label: {
                    Label("YAML", systemImage: "curlybraces")
                }
                .controlSize(.small)
                .help("Show the header as YAML")
            }
            ForEach(nameChecks, id: \.text) { check in
                Label(check.text, systemImage: check.role.symbolName)
                    .font(TypeRamp.truthNote)
                    .foregroundStyle(check.role == .ready ? .secondary : check.role.tint)
            }
        }
    }

    private struct Check {
        let text: String
        let role: StatusRole
    }

    /// The name's live checks: Agent Skills naming, its folder, and a clash
    /// with another skill apps get. Nothing when all is well.
    private var nameChecks: [Check] {
        let name = editor.name
        if editor.isReadOnly {
            // The served copy's name, which differs only after a clash rename.
            guard name != skill.name else { return [] }
            let state = appModel.skillState(skill)
            return state == .served
                ? [Check(text: "Apps know this skill as \(name).", role: .ready)]
                : state == .notShared && appModel.skillPreview(skill).entry != nil
                    ? [Check(text: "Once shared, apps know this skill as \(name).", role: .ready)]
                    : []
        }
        guard Skill.isValidName(name) else {
            return [Check(text: "Use 1 to 64 lowercase letters, digits, and single hyphens.", role: .error)]
        }
        var checks = [Check]()
        let folderName = (editor.folder as NSString).lastPathComponent
        if name != folderName {
            checks.append(Check(text: "Its folder is \u{201C}\(folderName)\u{201D}. Saving renames the folder to match.", role: .attention))
        }
        let clash = appModel.knownSkills.contains {
            $0.id != skill.id && $0.name == name && appModel.skillState($0) == .served
        }
        if clash {
            checks.append(Check(
                text: "Another shared skill is named \(name), so apps may get this one as \(Skill.mySkillsAuthority)-\(name).",
                role: .attention
            ))
        }
        return checks
    }

    // MARK: Description

    private var descriptionBinding: Binding<String> {
        Binding(get: { editor.descriptionText }, set: { editor.setHeaderValue("description", to: $0) })
    }

    /// The rail's first level carries the live count against the limit.
    private var descriptionField: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Text("What an app reads before it loads this skill")
                .font(TypeRamp.rowDetail.weight(.semibold))
                .foregroundStyle(.secondary)
            if editor.isReadOnly {
                // The skill's author wrote this: plain text, never Markdown.
                Text(verbatim: editor.descriptionText)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            } else {
                TextField(
                    "Description",
                    text: descriptionBinding,
                    prompt: Text("Use when … Say what the skill does and when an assistant should load it."),
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .lineLimit(2...6)
                .accessibilityLabel("Skill description")
            }
            if editor.descriptionText.isEmpty {
                Text("Required. Without it, an app never knows when to use the skill.")
                    .font(TypeRamp.truthNote)
                    .foregroundStyle(.orange)
            }
        }
    }

    // MARK: Other entries

    @ViewBuilder
    private func tokens(_ header: SkillFrontmatter) -> some View {
        let keys = header.fields.keys.filter { $0 != "name" && $0 != "description" }.sorted()
        if !keys.isEmpty {
            FlowLayout {
                ForEach(keys, id: \.self) { key in
                    Button {
                        editor.showsRawHeader = true
                        if let entry = header.entries[key] {
                            headerJump = SkillTextJump(range: NSRange(entry.range, in: editor.skillFile.header))
                        }
                    } label: {
                        token(key: key, value: header.fields[key] ?? .null)
                    }
                    .buttonStyle(.plain)
                    .help(editor.isReadOnly ? "Show \(key) in the YAML" : "Edit \(key) in the YAML")
                }
            }
        }
    }

    private func token(key: String, value: JSONValue) -> some View {
        HStack(spacing: Space.s1) {
            Image(systemName: Self.symbol(for: value))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(key)
                .font(TypeRamp.machineCaption.weight(.semibold))
            Text(Self.summary(of: value))
                .font(TypeRamp.machineCaption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, Space.s2)
        .padding(.vertical, Space.s1)
        .background(.quaternary.opacity(0.5), in: Capsule())
    }

    private static func symbol(for value: JSONValue) -> String {
        switch value {
        case .string: "textformat"
        case .number: "number"
        case .bool: "switch.2"
        case .null: "circle.slash"
        case .object: "list.bullet.indent"
        case .array: "square.stack"
        }
    }

    private static func summary(of value: JSONValue) -> String {
        switch value {
        case .string(let text):
            let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            return line.count > 40 ? String(line.prefix(40)) + "…" : line
        case .number(let number):
            return number.formatted()
        case .bool(let flag):
            return flag ? "true" : "false"
        case .null:
            return "empty"
        case .object(let map):
            return map.keys.sorted().prefix(3).joined(separator: ", ") + (map.count > 3 ? " …" : "")
        case .array(let items):
            return counted(items.count, "item")
        }
    }

    // MARK: YAML

    private var headerBinding: Binding<String> {
        Binding(get: { editor.skillFile.header }, set: { editor.setHeader($0) })
    }

    private func rawEditor(refusal: String?) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack {
                Text("Header")
                    .font(TypeRamp.cardTitle)
                Spacer()
                if refusal == nil || editor.skillFile.header.isEmpty {
                    Button("Show Fields") { editor.showsRawHeader = false }
                        .controlSize(.small)
                }
            }
            SkillTextView(
                text: headerBinding,
                mode: .header,
                context: SkillHighlighter.Context(),
                isEditable: !editor.isReadOnly,
                jump: $headerJump
            )
            .frame(height: 150)
            .clipShape(AppShape.mono)
            .overlay(AppShape.mono.stroke(.hairline))
            if let refusal {
                Label("MacRemote can't read this header, so apps can't get the skill: \(refusal)", systemImage: StatusRole.error.symbolName)
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        }
    }
}

// MARK: - Disclosure rail

/// The rail beside the text: the three levels an app loads, each with its
/// size against its limit as the drafts stand, the reference files, the
/// outline of the open file, and what its mentions check out to.
private struct SkillDisclosureRail: View {
    let editor: SkillEditorModel
    let analysis: SkillHighlighter.Analysis
    let canAddReference: Bool
    let onSelectFile: (String) -> Void
    let onJump: (NSRange) -> Void
    let onAddReference: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("What an App Loads")
                        .font(TypeRamp.cardTitle)
                        .padding(.bottom, Space.s3)

                    level(
                        1,
                        title: "Always",
                        detail: "Name and description, in every app's context",
                        meter: BudgetMeter(value: editor.descriptionText.count, limit: Skill.maximumDescriptionCharacters, unit: .characters),
                        isSelected: false,
                        isLast: false
                    ) { onSelectFile(Skill.skillFileName) }

                    level(
                        2,
                        title: "When it's used",
                        detail: "SKILL.md",
                        meter: BudgetMeter(value: editor.skillFile.byteCount, limit: Skill.maximumFileBytes, unit: .bytes),
                        isSelected: editor.selectedFile.isSkillFile,
                        isLast: false
                    ) { onSelectFile(Skill.skillFileName) }

                    levelThree
                }

                BudgetMeter(value: editor.totalBytes, limit: Skill.maximumSkillBytes, unit: .bytes, label: "Whole skill")

                if !analysis.outline.isEmpty {
                    outline
                }
                checks
            }
            .padding(Space.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.4))
    }

    private var levelThree: some View {
        HStack(alignment: .top, spacing: Space.s2) {
            marker(3, isLast: true)
            VStack(alignment: .leading, spacing: Space.s2) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("When it's needed")
                        .font(TypeRamp.rowDetail.weight(.semibold))
                    Text("Each reference, read on demand")
                        .font(TypeRamp.truthNote)
                        .foregroundStyle(.secondary)
                }
                ForEach(editor.references) { file in
                    Button {
                        onSelectFile(file.path)
                    } label: {
                        VStack(alignment: .leading, spacing: Space.s1) {
                            HStack(spacing: Space.s1) {
                                Text((file.path as NSString).lastPathComponent)
                                    .font(TypeRamp.machineCaption)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if file.isDirty {
                                    Image(systemName: "circle.fill")
                                        .font(.caption2)
                                        .imageScale(.small)
                                        .foregroundStyle(.secondary)
                                        .accessibilityLabel("Edited")
                                }
                            }
                            BudgetMeter(value: file.byteCount, limit: Skill.maximumFileBytes, unit: .bytes)
                        }
                        .padding(Space.s2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(editor.selectedPath == file.path ? Color.accentColor.opacity(0.14) : Color.clear, in: AppShape.mono)
                        .contentShape(AppShape.mono)
                    }
                    .buttonStyle(.plain)
                }
                if canAddReference {
                    Button("New Reference…", systemImage: "plus", action: onAddReference)
                        .controlSize(.small)
                } else if editor.references.isEmpty {
                    Text("None")
                        .font(TypeRamp.truthNote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func level(
        _ number: Int,
        title: String,
        detail: String,
        meter: BudgetMeter,
        isSelected: Bool,
        isLast: Bool,
        action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .top, spacing: Space.s2) {
            marker(number, isLast: isLast)
            Button(action: action) {
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(title)
                        .font(TypeRamp.rowDetail.weight(.semibold))
                    Text(detail)
                        .font(TypeRamp.truthNote)
                        .foregroundStyle(.secondary)
                    meter
                }
                .padding(Space.s2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(isSelected ? Color.accentColor.opacity(0.14) : Color.clear, in: AppShape.mono)
                .contentShape(AppShape.mono)
            }
            .buttonStyle(.plain)
            .padding(.bottom, Space.s2)
        }
    }

    /// A numbered step with the line that joins it to the next level.
    private func marker(_ number: Int, isLast: Bool) -> some View {
        VStack(spacing: 0) {
            Text("\(number)")
                .font(TypeRamp.chip)
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .background(.quaternary, in: Circle())
                .padding(.top, Space.s2)
            if !isLast {
                Rectangle()
                    .fill(.quaternary)
                    .frame(width: 2)
                    .frame(maxHeight: .infinity)
            }
        }
        .accessibilityHidden(true)
    }

    private var outline: some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            Text("Outline")
                .font(TypeRamp.cardTitle)
            ForEach(analysis.outline) { heading in
                Button {
                    onJump(heading.range)
                } label: {
                    Text(heading.title)
                        .font(heading.level == 1 ? TypeRamp.rowDetail.weight(.semibold) : TypeRamp.rowDetail)
                        .lineLimit(1)
                        .padding(.leading, CGFloat(max(heading.level - 1, 0)) * Space.s3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var checks: some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            Text("Checks")
                .font(TypeRamp.cardTitle)
            if analysis.issues.isEmpty {
                Label(
                    analysis.sharedToolCount + analysis.referenceCount == 0
                        ? "Nothing to check yet."
                        : "Every reference and tool checks out.",
                    systemImage: StatusRole.ready.symbolName
                )
                .font(TypeRamp.rowDetail)
                .foregroundStyle(.secondary)
            }
            ForEach(analysis.issues.prefix(20)) { issue in
                Button {
                    onJump(issue.range)
                } label: {
                    Label(issue.message, systemImage: StatusRole.attention.symbolName)
                        .font(TypeRamp.rowDetail)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if analysis.issues.count > 20 {
                Text("\(analysis.issues.count - 20) more")
                    .font(TypeRamp.truthNote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Budget meter

/// One size against its limit: the numbers and a bar in the accent colour
/// that turns orange near the limit and red past it.
private struct BudgetMeter: View {
    enum Unit {
        case characters
        case bytes
    }

    let value: Int
    let limit: Int
    let unit: Unit
    var label: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            HStack(spacing: Space.s1) {
                if let label {
                    Text(label)
                        .font(TypeRamp.rowDetail.weight(.semibold))
                }
                Spacer(minLength: 0)
                Text(numbers)
                    .font(TypeRamp.truthNote)
                    .foregroundStyle(value > limit ? Color.red : .secondary)
                    .monospacedDigit()
            }
            ProgressView(value: min(Double(value) / Double(max(limit, 1)), 1))
                .progressViewStyle(.linear)
                .tint(tint)
                .controlSize(.mini)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label ?? "Size")
        .accessibilityValue(numbers)
    }

    private var tint: Color {
        let share = Double(value) / Double(max(limit, 1))
        return share > 1 ? .red : share > 0.85 ? .orange : .accentColor
    }

    private var numbers: String {
        switch unit {
        case .characters:
            "\(value.formatted()) of \(limit.formatted()) characters"
        case .bytes:
            "\(value.formatted(.byteCount(style: .file))) of \(limit.formatted(.byteCount(style: .file)))"
        }
    }
}
