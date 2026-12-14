import AppKit
import CryptoKit
import Foundation

/// My Skills (SPEC D90): the owner's own skills folder, what the Skills page
/// binds to, and how the Skills tools' changes land.
///
/// Sharing defaults: a skill the owner creates on the Skills page starts
/// Shared; one that appears in the folder any other way (it was there when
/// the folder was chosen, another app wrote it, an app created it through
/// `skills_create`) starts Not Shared. A rename MacRemote makes carries the
/// choice to the new folder. Whenever MacRemote reads a folder that is
/// there, a choice for a skill it doesn't find is forgotten, at launch too,
/// so a later skill at the same path starts Not Shared again; choosing
/// another folder forgets every choice, because what a newly chosen folder
/// holds is new to MacRemote even if it was chosen before.
extension AppModel {
    /// The chosen folder, or nil.
    var mySkillsFolder: MySkillsFolder? {
        mySkillsFolderPath.map { MySkillsFolder(root: $0, homeDirectory: foundSkillScanner.homeDirectory) }
    }

    /// True when a folder is chosen but is no longer there.
    var isMySkillsFolderMissing: Bool {
        mySkillsFolder.map { $0.realRoot == nil } ?? false
    }

    /// The owner's skills, in name order.
    var mySkills: [Skill] {
        knownSkills.filter { $0.mySkillsFolder != nil }.sorted { $0.name < $1.name }
    }

    /// The folder the Skills page offers to create: `~/MacRemote Skills`.
    var defaultMySkillsFolderPath: String {
        foundSkillScanner.homeDirectory + "/" + MySkillsFolder.defaultFolderName
    }

    // MARK: Choosing the folder

    /// Makes `path` My Skills and reads it. Returns why it can't be, or nil.
    /// Skills already there start Not Shared, and the log says how many.
    @discardableResult
    func chooseMySkillsFolder(_ path: String) -> String? {
        if let reason = MySkillsFolder.reasonCannotUse(path, homeDirectory: foundSkillScanner.homeDirectory) {
            return reason
        }
        let standardized = (path as NSString).standardizingPath
        // The same folder by path, or by real path when reached another way.
        let isSameFolder = standardized == mySkillsFolderPath
            || (mySkillsFolder?.realRoot).map { $0 == FoundSkillScanner.realDirectory(path) } ?? false
        guard !isSameFolder else {
            // The same folder again, such as one that was missing and is
            // back: read it and watch it, keeping the owner's choices.
            reloadMySkills(announce: false)
            watchMySkills()
            return nil
        }
        mySkillsFolderPath = standardized
        mySkillsDigests = [:]
        skillSharing = Self.forgettingMySkillsChoices(skillSharing) { _ in true }
        reloadMySkills(announce: false)
        watchMySkills()
        let count = mySkills.count
        appendLog(
            level: .info,
            count == 0
                ? "My Skills is now \(standardized)."
                : "My Skills is now \(standardized), with \(counted(count, "skill")). Each one is Not Shared until you share it."
        )
        return nil
    }

    /// Creates `~/MacRemote Skills` if it isn't there, and chooses it.
    @discardableResult
    func createDefaultMySkillsFolder() -> String? {
        let path = defaultMySkillsFolderPath
        do {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
        } catch CocoaError.fileWriteFileExists {
            // Already there: use it as it is.
        } catch {
            return "MacRemote couldn't create \(path): \(error.localizedDescription)"
        }
        return chooseMySkillsFolder(path)
    }

    /// Starts watching the chosen folder, or stops when there is none.
    /// A skill folder that is a link is watched where it leads too: events
    /// in My Skills never cover an edit made there.
    func watchMySkills() {
        mySkillsWatcher = nil
        guard let root = mySkillsFolder?.realRoot else { return }
        mySkillsWatcher = FolderWatcher(paths: mySkillsWatchPaths(root: root)) { [weak self] in
            MainActor.assumeIsolated {
                self?.reloadMySkills(announce: true)
            }
        }
    }

    /// My Skills itself, then the real folder of each linked skill outside it.
    private func mySkillsWatchPaths(root: String) -> [String] {
        let linked = mySkills.compactMap(\.mySkillsFolder).filter { !$0.hasPrefix(root + "/") }
        return [root] + Set(linked).sorted()
    }

    /// `sharing` without the My Skills choices `forget` picks.
    static func forgettingMySkillsChoices(
        _ sharing: SkillSharingPreferences,
        _ forget: (String) -> Bool
    ) -> SkillSharingPreferences {
        var kept = sharing
        kept.choices = sharing.choices.filter { id, _ in !(id.hasPrefix(Skill.mySkillsIDPrefix) && forget(id)) }
        return kept
    }

    /// True when MacRemote may change this owner skill: its folder is
    /// directly in My Skills, not a link to a folder elsewhere.
    func isWritableMySkill(_ skill: Skill) -> Bool {
        guard let folder = skill.mySkillsFolder, let root = mySkillsFolder?.realRoot else { return false }
        return (folder as NSString).deletingLastPathComponent == root
    }

    // MARK: Reading

    /// Reads My Skills again and rebuilds the known skills. With `announce`,
    /// one Activity line per skill that appeared, changed, or left since the
    /// last read: a change MacRemote made itself was already recorded by the
    /// read that followed it, so it is not logged twice.
    func reloadMySkills(announce: Bool) {
        let folder = mySkillsFolder
        let skills = folder?.scan() ?? []
        let digests = Self.digests(of: skills)
        let previous = mySkillsDigests
        let previousNames = Dictionary(knownSkills.filter { $0.mySkillsFolder != nil }.map { ($0.id, $0.name) }) { first, _ in first }
        // Forget the choice of every owner skill that isn't in a folder that
        // is there, so whatever later appears at its path starts Not Shared.
        let root = folder?.realRoot
        if let isStale = folder?.staleChoice(present: Set(digests.keys)) {
            let pruned = Self.forgettingMySkillsChoices(skillSharing, isStale)
            if pruned != skillSharing { skillSharing = pruned }
            forgetAppAccess(skillsWhere: { $0.hasPrefix(Skill.mySkillsIDPrefix) && isStale($0) })
        }
        mySkillsDigests = digests
        skillRegistry.replaceOwnerSkills(skills)
        refreshKnownSkills()
        // A linked skill that came or went changes what is watched. Not
        // from inside the watcher's own callback, which this may be.
        if let root, let watcher = mySkillsWatcher, watcher.paths != mySkillsWatchPaths(root: root) {
            Task { @MainActor [weak self] in
                guard let self, let root = self.mySkillsFolder?.realRoot,
                      self.mySkillsWatcher?.paths != self.mySkillsWatchPaths(root: root) else { return }
                self.watchMySkills()
            }
        }
        // An open editor follows the disk: a clean file takes its new text,
        // an edited one gets the conflict choice. A skill that left takes a
        // clean editor with it; unsaved edits stay until quit.
        for (id, editor) in skillEditors {
            if digests[id] == nil, !editor.hasUnsavedChanges {
                skillEditors[id] = nil
            } else {
                editor.syncWithDisk()
            }
        }
        guard announce else { return }
        for skill in skills {
            if previous[skill.id] == nil {
                appendLog(level: .info, "Found \u{201C}\(skill.name)\u{201D} in My Skills. It's Not Shared until you share it.")
            } else if previous[skill.id] != digests[skill.id] {
                let served = skillState(skill) == .served
                appendLog(level: .info, "\u{201C}\(skill.name)\u{201D} changed in My Skills." + (served ? " Apps get the new text." : ""))
            }
        }
        for id in previous.keys where digests[id] == nil {
            appendLog(level: .info, "\u{201C}\(previousNames[id] ?? "A skill")\u{201D} is no longer in My Skills.")
        }
    }

    /// A short fingerprint of each skill's files and refusal, by `Skill.id`.
    static func digests(of skills: [Skill]) -> [String: String] {
        Dictionary(skills.map { skill in
            var hash = SHA256()
            for file in skill.files {
                hash.update(data: Data(file.path.utf8))
                hash.update(data: file.data)
            }
            hash.update(data: Data((skill.refusal ?? "").utf8))
            return (skill.id, hash.finalize().map { String(format: "%02x", $0) }.joined())
        }) { first, _ in first }
    }

    // MARK: Editors

    /// The editor for one of the owner's skills, with its drafts; nil for a
    /// skill of any other origin, which is read-only.
    func skillEditor(for skill: Skill) -> SkillEditorModel? {
        guard let folder = skill.mySkillsFolder else { return nil }
        if let existing = skillEditors[skill.id] { return existing }
        let editor = SkillEditorModel(folder: folder, skillID: skill.id)
        skillEditors[skill.id] = editor
        return editor
    }

    /// The editors that hold unsaved edits.
    var unsavedSkillEditors: [SkillEditorModel] {
        skillEditors.values.filter(\.hasUnsavedChanges)
    }

    /// Unsaved edits to a skill that has left My Skills (removed, or renamed
    /// outside MacRemote), which can't be saved. The quit question names them.
    var strandedSkillEditors: [SkillEditorModel] {
        unsavedSkillEditors.filter { editor in !knownSkills.contains { $0.id == editor.skillID } }
    }

    /// Saves every editor with unsaved edits whose skill is still in My
    /// Skills. False when one could not be saved; its editor says why.
    func saveAllSkillEditors() -> Bool {
        let stranded = Set(strandedSkillEditors.map(\.skillID))
        return unsavedSkillEditors.filter { !stranded.contains($0.skillID) }.allSatisfy { saveSkillEditor($0) != nil }
    }

    /// True when the skill has an editor with unsaved edits.
    func hasUnsavedEdits(_ skill: Skill) -> Bool {
        skillEditors[skill.id]?.hasUnsavedChanges == true
    }

    /// Saves every unsaved file of an editor, each only if the disk still
    /// holds what the editor opened. Stops at the first failure, which the
    /// editor shows; a file changed on disk becomes a conflict to settle.
    /// When the saved name differs from the folder's, the folder is renamed
    /// to match and keeps its Shared choice. Returns the skill as saved, or
    /// nil when something was not saved.
    @discardableResult
    func saveSkillEditor(_ editor: SkillEditorModel) -> Skill? {
        guard var skill = knownSkills.first(where: { $0.id == editor.skillID }) else {
            editor.saveMessage = "This skill is no longer in My Skills."
            return nil
        }
        for item in editor.unsaved {
            if let failure = saveMySkillFile(skill, file: item.path, text: item.text, expected: item.expected) {
                if failure == .changedOnDisk || failure == .fileMissing { editor.markConflict(item.path) }
                editor.saveMessage = failure.message
                return nil
            }
            editor.didSave(item.path, text: item.text)
        }
        editor.saveMessage = nil
        skill = knownSkills.first(where: { $0.id == editor.skillID }) ?? skill
        let name = editor.name
        if Skill.isValidName(name), (editor.folder as NSString).lastPathComponent != name {
            switch renameMySkill(skill, to: name) {
            case .success(let renamed):
                return renamed
            case .failure(let failure):
                editor.saveMessage = "Saved, but the folder keeps its name: \(failure.message)"
            }
        }
        return skill
    }

    // MARK: Changes from the Skills page

    /// Creates a skill from the New Skill sheet. It starts Shared: the owner
    /// wrote it here. Returns the new skill, or why it couldn't be made.
    func createMySkill(name: String, description: String) -> Result<Skill, MySkillsError> {
        guard let folder = mySkillsFolder else { return .failure(.folderMissing) }
        guard let text = MySkillsFolder.newSkillText(name: name, description: description) else {
            return .failure(.refused("MacRemote can't write that description into a SKILL.md header."))
        }
        switch folder.create(name: name, text: text) {
        case .failure(let failure):
            return .failure(failure)
        case .success(let created):
            reloadMySkills(announce: false)
            guard let skill = knownSkills.first(where: { $0.mySkillsFolder == created }) else {
                return .failure(.refused("MacRemote created \(name) but couldn't read it back."))
            }
            let shared = setSkillShared(skill, isShared: true) == nil
            appendLog(level: .info, "Created \u{201C}\(name)\u{201D} in My Skills." + (shared ? " It's shared." : " It's Not Shared."))
            return .success(skill)
        }
    }

    /// Saves one file from the skill editor. `expected` is the text the
    /// editor opened: when the file on disk no longer holds it, nothing is
    /// written and the result says so. A nil `expected` creates the file.
    @discardableResult
    func saveMySkillFile(_ skill: Skill, file: String, text: String, expected: String?) -> MySkillsError? {
        guard let folder = mySkillsFolder, let skillFolder = skill.mySkillsFolder else { return .folderMissing }
        if let failure = folder.save(folder: skillFolder, file: file, text: text, expected: expected) {
            return failure
        }
        reloadMySkills(announce: false)
        appendLog(
            level: .info,
            (file == Skill.skillFileName ? "Saved \u{201C}\(skill.name)\u{201D}." : "Saved \(file) of \u{201C}\(skill.name)\u{201D}.")
                + (skillState(skill) == .served ? " Apps get the new text." : "")
        )
        return nil
    }

    /// Renames a skill's folder and header name. Its Shared choice moves
    /// with it. Returns the renamed skill, or why it couldn't be renamed.
    func renameMySkill(_ skill: Skill, to newName: String) -> Result<Skill, MySkillsError> {
        guard let folder = mySkillsFolder, let skillFolder = skill.mySkillsFolder else { return .failure(.folderMissing) }
        guard !hasUnsavedEdits(skill) else {
            return .failure(.refused("Save or revert your changes to \(skill.name) first."))
        }
        switch folder.rename(folder: skillFolder, to: newName) {
        case .failure(let failure):
            return .failure(failure)
        case .success(let renamed):
            carryOver(from: skillFolder, to: renamed)
            reloadMySkills(announce: false)
            appendLog(level: .info, "Renamed \u{201C}\(skill.name)\u{201D} to \u{201C}\(newName)\u{201D} in My Skills.")
            guard let skill = knownSkills.first(where: { $0.mySkillsFolder == renamed }) else {
                return .failure(.refused("MacRemote renamed the skill but couldn't read it back."))
            }
            return .success(skill)
        }
    }

    /// Moves a skill's folder to the Trash. Apps lose it at once. Only a
    /// folder directly in My Skills: a linked skill is refused, because its
    /// folder is somewhere else and the Trash would take that one.
    @discardableResult
    func trashMySkill(_ skill: Skill) -> String? {
        guard let skillFolder = skill.mySkillsFolder else { return nil }
        guard mySkillsFolder?.realRoot != nil else { return MySkillsError.folderMissing.message }
        var info = stat()
        guard isWritableMySkill(skill), lstat(skillFolder, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            return MySkillsError.linkedSkill.message
        }
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: skillFolder), resultingItemURL: nil)
        } catch {
            return "MacRemote couldn't move \(skill.name) to the Trash: \(error.localizedDescription)"
        }
        skillSharing.choices[skill.id] = nil
        skillEditors[skill.id] = nil
        reloadMySkills(announce: false)
        appendLog(level: .info, "Moved \u{201C}\(skill.name)\u{201D} to the Trash. Apps no longer get it.")
        return nil
    }

    func revealMySkill(_ skill: Skill) {
        guard let skillFolder = skill.mySkillsFolder else { return }
        NSWorkspace.shared.selectFile(skillFolder + "/" + Skill.skillFileName, inFileViewerRootedAtPath: "")
    }

    func revealMySkillsFolder() {
        guard let root = mySkillsFolder?.realRoot else { return }
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: root)
    }

    /// Opens one of the skill's files in the owner's default editor for it.
    func openMySkillFile(_ skill: Skill, file: String = Skill.skillFileName) {
        guard let skillFolder = skill.mySkillsFolder else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: skillFolder + "/" + file))
    }

    // MARK: Changes from the Skills tools

    /// Lands a change a Skills tool made: a new skill starts Not Shared, a
    /// renamed one keeps its choice, and the folder is read again before the
    /// tool answers, so the served catalog already has the change.
    func applySkillToolChange(_ change: SkillToolChange) {
        switch change {
        case .created(let folder, let name):
            skillSharing.choices[Skill.mySkillsID(folder: folder)] = false
            reloadMySkills(announce: false)
            appendLog(level: .info, "An app created \u{201C}\(name)\u{201D} in My Skills. It's Not Shared until you share it.")
        case .edited(_, let name, let file):
            reloadMySkills(announce: false)
            appendLog(level: .info, "An app changed \(file) of \u{201C}\(name)\u{201D} in My Skills.")
        case .renamed(let from, let to, let name):
            carryOver(from: from, to: to)
            reloadMySkills(announce: false)
            appendLog(level: .info, "An app renamed a skill in My Skills to \u{201C}\(name)\u{201D}. It keeps its Shared choice.")
        }
    }

    /// Moves what MacRemote keeps for an owner skill from its old folder to
    /// its new one after a rename it made: the Shared choice, the digest
    /// (so the read that follows does not log the skill as new), and an
    /// open editor with its drafts.
    private func carryOver(from oldFolder: String, to newFolder: String) {
        let oldID = Skill.mySkillsID(folder: oldFolder)
        let newID = Skill.mySkillsID(folder: newFolder)
        guard oldID != newID else { return }
        var sharing = skillSharing
        sharing.choices[newID] = sharing.choices[oldID]
        sharing.choices[oldID] = nil
        skillSharing = sharing
        carryAppAccess(skillID: oldID, to: newID)
        if let digest = mySkillsDigests.removeValue(forKey: oldID) {
            mySkillsDigests[newID] = digest
        }
        if let editor = skillEditors.removeValue(forKey: oldID) {
            editor.move(to: newFolder)
            skillEditors[newID] = editor
        }
    }
}
