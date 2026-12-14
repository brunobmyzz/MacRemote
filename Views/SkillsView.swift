import SwiftUI
import UniformTypeIdentifiers

/// What the Skills page shows on the right: the My Skills folder, or one skill.
enum SkillsSelection: Hashable {
    case mySkills
    case skill(String)
}

/// The column's chips, by what apps get (`AppModel.skillState`).
enum SkillsFilter: String, CaseIterable, Identifiable {
    case all
    case shared
    case notShared
    /// Every skill whose row carries a warning: it can't be shared, or it is
    /// shared and apps still don't get it.
    case issues

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .shared: "Shared"
        case .notShared: "Not Shared"
        case .issues: "Issues"
        }
    }

    func includes(_ state: SkillState) -> Bool {
        switch self {
        case .all: true
        case .shared: state == .served
        case .notShared: state != .served
        case .issues: state.warning != nil
        }
    }
}

/// The toolbar's Filter menu: where a skill comes from, matching the
/// column's sections.
enum SkillsSource: String, CaseIterable, Identifiable {
    case all
    case mySkills
    case builtIn
    case mcpServers
    case thisMac

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All Sources"
        case .mySkills: "My Skills"
        case .builtIn: "Built into MacRemote"
        case .mcpServers: "From MCP Servers"
        case .thisMac: "Found on This Mac"
        }
    }

    func includes(_ origin: Skill.Origin) -> Bool {
        switch (self, origin) {
        case (.all, _), (.mySkills, .mySkills), (.builtIn, .builtIn),
             (.mcpServers, .bridgedServer), (.thisMac, .foundOnDisk): true
        default: false
        }
    }
}

/// The toolbar's Sort menu. Each section of the column is ordered on its own.
enum SkillsSort: String, CaseIterable, Identifiable {
    case name
    case dateModified

    var id: String { rawValue }

    var title: String {
        switch self {
        case .name: "Name"
        case .dateModified: "Date Modified"
        }
    }

    /// The two orders the menu offers, unreversed first.
    var orderTitles: (forward: String, reversed: String) {
        switch self {
        case .name: ("A to Z", "Z to A")
        case .dateModified: ("Newest First", "Oldest First")
        }
    }

    /// `skills` in this order. A skill with no date (built in, from a
    /// server) follows the dated ones by name, whichever way the dates run.
    func ordered(_ skills: [Skill], reversed: Bool, dates: [String: Date]) -> [Skill] {
        func byName(_ a: Skill, _ b: Skill) -> Bool {
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
        return skills.sorted { a, b in
            switch self {
            case .name:
                return reversed ? byName(b, a) : byName(a, b)
            case .dateModified:
                switch (dates[a.id], dates[b.id]) {
                case let (dateA?, dateB?) where dateA != dateB:
                    return reversed ? dateA < dateB : dateA > dateB
                case (_?, nil): return true
                case (nil, _?): return false
                default: return byName(a, b)
                }
            }
        }
    }
}

/// The Skills page (SPEC D90): every skill MacRemote knows, the owner's own
/// first. A column on the left lists **My Skills** (the folder the owner
/// chose, its skills, and how to choose or create it), then the skills built
/// into MacRemote, from MCP servers, and found on this Mac. The right shows
/// the selection: the folder's page, the editor for one of the owner's
/// skills, or what apps read for any other.
struct SkillsView: View {
    @Environment(AppModel.self) private var appModel

    @State private var selection: SkillsSelection? = .mySkills
    @State private var compactSharing = false
    @State private var searchText = ""
    @FocusState private var isSearchFocused: Bool
    @State private var filter: SkillsFilter = .all
    @State private var source: SkillsSource = .all
    @AppStorage("MacRemote.skills.sort") private var sort: SkillsSort = .name
    @AppStorage("MacRemote.skills.sortReversed") private var isSortReversed = false
    /// Read only while sorting by date (`Skill.lastModified`), again when the skills change.
    @State private var modificationDates: [String: Date] = [:]
    @State private var rowErrors: [String: String] = [:]
    @State private var isChoosingFolder = false
    @State private var folderError: String?
    @State private var isNewSkillPresented = false
    @State private var skillPendingRename: Skill?
    @State private var skillPendingTrash: Skill?

    var body: some View {
        // A fixed column and a Divider, measured by a GeometryReader, like the
        // Tools page: it keeps the page's minimum size at zero (see ToolsView).
        GeometryReader { proxy in
            HStack(spacing: 0) {
                column
                    .frame(width: 300)
                Divider()
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .navigationTitle("Skills")
        .navigationSubtitle("\(servedCount) of \(appModel.knownSkills.count) shared")
        .searchable(text: $searchText, prompt: "Search skills")
        .searchFocused($isSearchFocused)
        .toolbar {
            ToolbarItemGroup {
                sortMenu
                sourceMenu
            }
            ToolbarItem {
                Button("New Skill…", systemImage: "plus") { isNewSkillPresented = true }
                    .disabled(appModel.mySkillsFolder?.realRoot == nil)
                    .help(appModel.mySkillsFolder == nil ? "Choose a folder for your skills first." : "Create a skill in My Skills")
            }
        }
        .fileImporter(isPresented: $isChoosingFolder, allowedContentTypes: [.folder]) { result in
            guard case .success(let url) = result else { return }
            folderError = appModel.chooseMySkillsFolder(url.path)
            if folderError == nil { selection = .mySkills }
        }
        .sheet(isPresented: $isNewSkillPresented) {
            NewSkillSheet { skill in selection = .skill(skill.id) }
        }
        .sheet(item: $skillPendingRename) { skill in
            RenameSkillSheet(skill: skill) { renamed in selection = .skill(renamed.id) }
        }
        .confirmationDialog(
            "Move \u{201C}\(skillPendingTrash?.name ?? "")\u{201D} to the Trash?",
            isPresented: trashDialogPresented,
            titleVisibility: .visible,
            presenting: skillPendingTrash
        ) { skill in
            Button("Move to Trash", role: .destructive) {
                rowErrors[skill.id] = appModel.trashMySkill(skill)
                if rowErrors[skill.id] == nil { selection = .mySkills }
            }
        } message: { skill in
            Text("Apps stop getting it at once. If you put it back from the Trash, it starts Not Shared."
                + (appModel.hasUnsavedEdits(skill) ? " Your unsaved changes to it are lost." : ""))
        }
        .onChange(of: sort, initial: true) { readModificationDates() }
        .onChange(of: appModel.knownSkills) { readModificationDates() }
        .onChange(of: appModel.searchFocusToken) {
            isSearchFocused = true
        }
        .onChange(of: appModel.isNewSkillRequested, initial: true) {
            guard appModel.isNewSkillRequested else { return }
            appModel.isNewSkillRequested = false
            if appModel.mySkillsFolder?.realRoot != nil { isNewSkillPresented = true }
        }
        .pageContainerShape()
    }

    private var servedCount: Int {
        appModel.knownSkills.count { appModel.skillState($0) == .served }
    }

    private var showsMySkills: Bool {
        source == .all || source == .mySkills
    }

    private func readModificationDates() {
        guard sort == .dateModified else { return }
        modificationDates = Dictionary(
            appModel.knownSkills.compactMap { skill in skill.lastModified().map { (skill.id, $0) } }
        ) { first, _ in first }
    }

    // MARK: Toolbar

    private var sortMenu: some View {
        Menu {
            Picker("Sort By", selection: $sort) {
                ForEach(SkillsSort.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            Picker("Order", selection: $isSortReversed) {
                Text(sort.orderTitles.forward).tag(false)
                Text(sort.orderTitles.reversed).tag(true)
            }
            .pickerStyle(.inline)
        } label: {
            Label("Sort By", systemImage: "arrow.up.arrow.down")
        }
        .onChange(of: sort) { isSortReversed = false }
        .help("Sort skills by name or date modified")
    }

    private var sourceMenu: some View {
        Menu {
            Picker("Show", selection: $source) {
                ForEach(SkillsSource.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Filter", systemImage: source == .all
                ? "line.3.horizontal.decrease.circle"
                : "line.3.horizontal.decrease.circle.fill")
        }
        .help("Show skills from one source")
    }

    private var trashDialogPresented: Binding<Bool> {
        Binding(get: { skillPendingTrash != nil }, set: { if !$0 { skillPendingTrash = nil } })
    }

    // MARK: Column

    private var column: some View {
        VStack(spacing: 0) {
            FlowLayout {
                ForEach(SkillsFilter.allCases) { option in
                    StatChip(count: count(for: option), label: option.title, isSelected: filter == option) {
                        filter = option
                    }
                }
            }
            .padding(.horizontal, Space.s3)
            .padding(.vertical, Space.s2)
            .frame(maxWidth: .infinity, alignment: .leading)

            List(selection: $selection) {
                if showsMySkills {
                    Section {
                        mySkillsRow
                        ForEach(visible(appModel.mySkills)) { skill in
                            row(skill, showsOrigin: false)
                                .contextMenu { ownerSkillMenu(skill) }
                        }
                    } header: {
                        Text("My Skills")
                    }
                }

                ForEach(otherGroups, id: \.title) { group in
                    Section(group.title) {
                        ForEach(group.skills) { skill in
                            row(skill, showsOrigin: group.showsOrigin)
                        }
                    }
                }
            }
            .accessibilityLabel("Skills")
            .onGeometryChange(for: Bool.self) { $0.size.width < 520 } action: {
                compactSharing = $0
            }
        }
    }

    /// The first row: the folder itself, which opens its page.
    private var mySkillsRow: some View {
        Label {
            VStack(alignment: .leading, spacing: 0) {
                Text("My Skills")
                    .font(TypeRamp.cardTitle)
                Text(mySkillsCaption)
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(appModel.isMySkillsFolderMissing ? .orange : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        } icon: {
            Image(systemName: appModel.mySkillsFolder == nil ? "folder.badge.plus" : "folder")
                .foregroundStyle(.secondary)
        }
        .badge(appModel.mySkills.count)
        .tag(SkillsSelection.mySkills)
    }

    private var mySkillsCaption: String {
        guard let folder = appModel.mySkillsFolder else { return "Choose a folder" }
        if appModel.isMySkillsFolderMissing { return "Folder is missing" }
        return (folder.root as NSString).abbreviatingWithTildeInPath
    }

    private func row(_ skill: Skill, showsOrigin: Bool) -> some View {
        SkillRowView(
            skill: skill,
            state: appModel.skillState(skill),
            error: rowErrors[skill.id],
            onShare: shareAction(for: skill),
            showsOrigin: showsOrigin,
            isEdited: appModel.hasUnsavedEdits(skill),
            compactSharing: compactSharing
        )
        .tag(SkillsSelection.skill(skill.id))
    }

    @ViewBuilder
    private func ownerSkillMenu(_ skill: Skill) -> some View {
        // A linked skill's folder is somewhere else; MacRemote changes it nowhere.
        let isWritable = appModel.isWritableMySkill(skill)
        Button("Rename…") { skillPendingRename = skill }
            .disabled(!isWritable)
        Button("Reveal in Finder") { appModel.revealMySkill(skill) }
        Button("Open in Default Editor") { appModel.openMySkillFile(skill) }
        Divider()
        Button("Move to Trash…", role: .destructive) { skillPendingTrash = skill }
            .disabled(!isWritable)
    }

    private struct Group {
        let title: String
        let skills: [Skill]
        let showsOrigin: Bool
    }

    /// The skills that are not the owner's, by where they come from.
    private var otherGroups: [Group] {
        let skills = visible(appModel.knownSkills.filter { $0.mySkillsFolder == nil })
        let groups = [
            Group(title: "Built into MacRemote", skills: skills.filter { $0.origin == .builtIn }, showsOrigin: false),
            Group(title: "From MCP Servers", skills: skills.filter {
                if case .bridgedServer = $0.origin { return true }
                return false
            }, showsOrigin: true),
            Group(title: "Found on This Mac", skills: skills.filter {
                if case .foundOnDisk = $0.origin { return true }
                return false
            }, showsOrigin: true)
        ]
        return groups.filter { !$0.skills.isEmpty }
    }

    /// `skills` after the source, the chip, and search, in the chosen
    /// order. Chips follow what apps get (`skillState`), so a shared skill
    /// apps don't get is Not Shared.
    private func visible(_ skills: [Skill]) -> [Skill] {
        let matching = skills.filter { skill in
            source.includes(skill.origin)
                && filter.includes(appModel.skillState(skill))
                && (searchText.isEmpty
                    || skill.name.localizedCaseInsensitiveContains(searchText)
                    || skill.description.localizedCaseInsensitiveContains(searchText))
        }
        return sort.ordered(matching, reversed: isSortReversed, dates: modificationDates)
    }

    /// A chip's count, within the chosen source.
    private func count(for filter: SkillsFilter) -> Int {
        appModel.knownSkills.count { source.includes($0.origin) && filter.includes(appModel.skillState($0)) }
    }

    private func shareAction(for skill: Skill) -> (SharingAudience) -> Void {
        { choice in
            rowErrors[skill.id] = appModel.setSkillShared(skill, isShared: choice != .off, audience: choice)
        }
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        if case .skill(let id) = selection, let skill = appModel.knownSkills.first(where: { $0.id == id }) {
            if let editor = appModel.skillEditor(for: skill) {
                SkillEditor(
                    skill: skill,
                    editor: editor,
                    onShare: shareAction(for: skill),
                    onRename: { skillPendingRename = skill },
                    onTrash: { skillPendingTrash = skill },
                    onSaved: { selection = .skill($0.id) }
                )
                .id(skill.id)
            } else {
                SkillReader(skill: skill, onShare: shareAction(for: skill))
                    .id(skill.id)
            }
        } else if !showsMySkills {
            // The source filter hides My Skills, so its page would answer no row.
            EmptyState("Select a skill", systemImage: "text.book.closed", message: "Pick a skill in the list to see what apps read.")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            MySkillsOverview(
                skills: sort.ordered(appModel.mySkills, reversed: isSortReversed, dates: modificationDates),
                folderError: folderError,
                onChooseFolder: { isChoosingFolder = true },
                onCreateFolder: { folderError = appModel.createDefaultMySkillsFolder() },
                onNewSkill: { isNewSkillPresented = true },
                onSelect: { selection = .skill($0.id) }
            )
        }
    }
}

// MARK: - My Skills overview

/// The My Skills page: how to choose the folder when there is none, and
/// otherwise the folder, its verbs, what trusting it means, and its skills.
private struct MySkillsOverview: View {
    @Environment(AppModel.self) private var appModel

    /// `appModel.mySkills` in the column's order.
    let skills: [Skill]
    let folderError: String?
    let onChooseFolder: () -> Void
    let onCreateFolder: () -> Void
    let onNewSkill: () -> Void
    let onSelect: (Skill) -> Void

    var body: some View {
        if let folder = appModel.mySkillsFolder, !appModel.isMySkillsFolderMissing {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    header(folder)
                    if appModel.mySkills.isEmpty {
                        EmptyState(
                            "No skills yet.",
                            systemImage: "text.book.closed",
                            message: "Create one here, or add a folder with a SKILL.md to \(folder.root.abbreviatedPath) in any editor.",
                            actionTitle: "New Skill…",
                            action: onNewSkill
                        )
                        .frame(maxWidth: .infinity)
                    } else {
                        ForEach(skills) { skill in
                            skillCard(skill)
                        }
                    }
                    trustNote
                }
                .padding(.bottom, Space.s5)
            }
        } else {
            chooseFolder
        }
    }

    private func header(_ folder: MySkillsFolder) -> some View {
        let skills = appModel.mySkills
        return ToolsPageHeader(
            systemImage: "folder",
            tint: .secondary,
            title: "My Skills",
            subtitle: "\(skills.count { appModel.skillState($0) == .served }) of \(counted(skills.count, "skill")) shared"
        ) {
            EmptyView()
        } detail: {
            MonoValue(folder.root.abbreviatedPath, font: TypeRamp.machineCaption) {
                appModel.appendLog(level: .info, "Copied the My Skills folder.")
            }
            .foregroundStyle(.secondary)
        } actions: {
            // New Skill… lives in the toolbar, once.
            Menu {
                Button("Change Folder…", action: onChooseFolder)
                Button("Reveal in Finder") { appModel.revealMySkillsFolder() }
            } label: {
                Label("Folder", systemImage: "folder")
            }
            .fixedSize()
        } notes: {
            if let folderError {
                Label(folderError, systemImage: "exclamationmark.triangle.fill")
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.red)
            }
        }
    }

    /// What it means that the folder is trusted, as the page's footer.
    private var trustNote: some View {
        Text("MacRemote watches this folder. When a skill changes here, in MacRemote or in any editor, apps get the new text the next time they read it, without asking you again. A skill you create in MacRemote starts shared; one that shows up any other way starts Not Shared.")
            .font(TypeRamp.truthNote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Space.s5)
    }

    private func skillCard(_ skill: Skill) -> some View {
        Button {
            onSelect(skill)
        } label: {
            HStack(alignment: .top, spacing: Space.s3) {
                SkillIcon()
                VStack(alignment: .leading, spacing: Space.s1) {
                    HStack(spacing: Space.s2) {
                        Text(skill.name)
                            .font(TypeRamp.cardTitle)
                        if let chip = appModel.skillState(skill).chip {
                            chip
                        }
                    }
                    Text(verbatim: skill.refusal ?? skill.description)
                        .font(TypeRamp.rowDetail)
                        .foregroundStyle(skill.refusal == nil ? .secondary : Color.orange)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: Space.s3)
                Text(skill.byteCount.formatted(.byteCount(style: .file)))
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(Space.s3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.4), in: AppShape.card)
            .contentShape(AppShape.card)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Space.s5)
    }

    @ViewBuilder
    private var chooseFolder: some View {
        if let folder = appModel.mySkillsFolder {
            ContentUnavailableView {
                Label("Your skills folder is missing", systemImage: "folder.badge.questionmark")
            } description: {
                Text("MacRemote can't find \(folder.root.abbreviatedPath). Apps get none of your skills until you choose it again or pick another folder.")
            } actions: {
                Button("Choose Folder…", action: onChooseFolder)
            }
        } else {
            ContentUnavailableView {
                Label("No skills folder yet", systemImage: "folder.badge.plus")
            } description: {
                Text("Pick the folder that holds your own skills, one folder each with a SKILL.md. MacRemote watches it, so what you change in any editor is what apps get. Skills already in it start Not Shared.")
            } actions: {
                Button("Create \u{201C}\(MySkillsFolder.defaultFolderName)\u{201D} Folder", action: onCreateFolder)
                    .buttonStyle(.glassProminent)
                Button("Choose Folder…", action: onChooseFolder)
                if let folderError {
                    Text(folderError)
                        .font(TypeRamp.rowDetail)
                        .foregroundStyle(.red)
                }
            }
        }
    }
}

private extension String {
    /// The path with the home folder written as `~`.
    var abbreviatedPath: String {
        (self as NSString).abbreviatingWithTildeInPath
    }
}

// MARK: - New Skill sheet

/// Name and description, then the skill is created in My Skills from a
/// short outline, starts Shared, and opens in the editor (SPEC D90).
struct NewSkillSheet: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss

    let onCreated: (Skill) -> Void

    @State private var name = ""
    @State private var description = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            Text("New Skill")
                .font(TypeRamp.cardTitle)

            Form {
                TextField("Name", text: $name, prompt: Text("meeting-notes"))
                    .textContentType(nil)
                    .autocorrectionDisabled()
                Text(nameProblem ?? "Lowercase letters, digits, and single hyphens. It's also the folder's name.")
                    .font(TypeRamp.truthNote)
                    .foregroundStyle(nameProblem == nil ? .secondary : Color.orange)

                TextField("Description", text: $description, prompt: Text("Use when …"), axis: .vertical)
                    .lineLimit(3...6)
                Text("What an app reads before it loads the skill, to decide when to use it. \(description.count.formatted()) of \(Skill.maximumDescriptionCharacters.formatted()) characters.")
                    .font(TypeRamp.truthNote)
                    .foregroundStyle(description.count > Skill.maximumDescriptionCharacters ? Color.red : .secondary)
                    .monospacedDigit()
            }
            .formStyle(.grouped)

            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create Skill") { create() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .disabled(!canCreate)
            }
        }
        .padding(Space.s5)
        .frame(width: 460)
    }

    private var nameProblem: String? {
        guard !name.isEmpty else { return nil }
        if !Skill.isValidName(name) { return MySkillsError.invalidName.message }
        if appModel.mySkills.contains(where: { $0.name == name }) { return "My Skills already has a skill named \(name)." }
        return nil
    }

    private var canCreate: Bool {
        Skill.isValidName(name) && nameProblem == nil
            && (1...Skill.maximumDescriptionCharacters).contains(description.trimmingCharacters(in: .whitespacesAndNewlines).count)
    }

    private func create() {
        switch appModel.createMySkill(name: name, description: description.trimmingCharacters(in: .whitespacesAndNewlines)) {
        case .success(let skill):
            dismiss()
            onCreated(skill)
        case .failure(let failure):
            error = failure.message
        }
    }
}

// MARK: - Rename sheet

/// Renames an owner skill's folder and header name together; its Shared
/// choice moves with it.
struct RenameSkillSheet: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss

    let skill: Skill
    let onRenamed: (Skill) -> Void

    @State private var name = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            Text("Rename \u{201C}\(skill.name)\u{201D}")
                .font(TypeRamp.cardTitle)
            TextField("Name", text: $name)
                .autocorrectionDisabled()
                .onAppear { name = skill.name }
            Text(Skill.isValidName(name) || name.isEmpty
                ? "Renames its folder and the name in its header. It keeps its Shared choice."
                : MySkillsError.invalidName.message)
                .font(TypeRamp.truthNote)
                .foregroundStyle(Skill.isValidName(name) || name.isEmpty ? .secondary : Color.orange)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Rename") { rename() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .disabled(!Skill.isValidName(name) || name == skill.name)
            }
        }
        .padding(Space.s5)
        .frame(width: 400)
    }

    private func rename() {
        switch appModel.renameMySkill(skill, to: name) {
        case .success(let renamed):
            dismiss()
            onRenamed(renamed)
        case .failure(let failure):
            error = failure.message
        }
    }
}
