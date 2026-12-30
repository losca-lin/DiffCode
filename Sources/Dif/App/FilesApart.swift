import AppKit

// The tests and the images of a list, each under a header of their own, folded: what is left is what the user reviews, and
// they are still counted, ticked and committed. A setting, off at first, for the changes, a comparison and a commit's files.

/// The headers a list of changes has besides the usual ones, or does without.
struct ListHeaders: OptionSet {
    let rawValue: Int
    /// The tests and the images under headers of their own.
    static let filesApart = ListHeaders(rawValue: 1)
    /// Untracked files among the changes, under no header of their own (#222).
    static let newAmong = ListHeaders(rawValue: 2)
}

/// How one list has the files that may be set apart.
struct FilesApart {
    /// Whether they are under headers of their own: with the setting on, in a list that has other files too.
    var isOn = false
    /// Untracked files are among the changes.
    var newAmong = false
    /// The rows folded in the list, those headers among them unless they were opened.
    var collapsed: Set<String> = []

    var headers: ListHeaders { (isOn ? ListHeaders.filesApart : []).union(newAmong ? .newAmong : []) }

    func kind(of change: FileChange) -> ApartKind? { isOn ? ApartKind.of(change) : nil }

    /// Whether a file is set apart and folded away: Next File and a list's first pick pass it by.
    func hides(_ change: FileChange) -> Bool {
        kind(of: change) != nil && collapsed.contains("g:" + ChangeTree.group(of: change, headers))
    }

    /// The files to go through, of all those in a list: without the ones folded away, but for the one picked.
    func reached(_ files: [FileChange], picked: String?) -> [FileChange] {
        guard isOn else { return files }
        let reached = files.filter { !hides($0) || ChangeRow.fileID($0) == picked }
        return reached.isEmpty ? files : reached
    }
}

/// What each of a project's lists has to set apart among other files, worked out once for as long as the list is the same.
struct ApartMixes {
    enum List { case changes, compared, commit }
    private var kept: [List: (version: Int, mix: ApartMix)] = [:]

    mutating func of(_ list: List, version: Int, files: () -> [FileChange]) -> ApartMix {
        if let kept = kept[list], kept.version == version { return kept.mix }
        let mix = ApartMix(files())
        kept[list] = (version, mix)
        return mix
    }
}

extension Project {
    var changesMix: ApartMix { apartMixes.of(.changes, version: changesVersion) { listed } }
    private var comparedMix: ApartMix { apartMixes.of(.compared, version: comparedVersion) { comparedListed } }
    private var commitMix: ApartMix { apartMixes.of(.commit, version: commitFilesVersion) { commitFiles } }

    var changesApart: FilesApart { changesApart(filter: fileFilter) }
    /// - Parameter filter: what is typed over the list they are in, which may be a group's.
    func changesApart(filter: FileFilter) -> FilesApart { apart(changesMix, collapsed, filter: filter) }
    var comparedApart: FilesApart { apart(comparedMix, compareCollapsed, filter: fileFilter) }
    var commitApart: FilesApart { apart(commitMix, commitCollapsed, filter: "") }

    private func apart(_ mix: ApartMix, _ collapsed: Set<String>, filter: FileFilter) -> FilesApart {
        FilesApart(isOn: setsFilesApart && mix.isMixed, newAmong: listsNewAmong, collapsed: filter.isEmpty ? collapsed : foldedInSearch)
    }

    /// Whether the list on screen has files to set apart, and so the button for it.
    var showsMixedFiles: Bool { mixOnScreen.isMixed && (tab == .log || comparison != nil || !showsOnlyConflicts) }

    /// What the list on screen has.
    var mixOnScreen: ApartMix {
        switch tab {
        case .changes: comparison != nil ? comparedMix : changesMix
        case .log: commitMix
        }
    }

    // MARK: The files of a list, top to bottom

    /// The files of the changes listed, those in folded folders too, but not those set apart while they are folded away.
    func changesInOrder(flat: Bool) -> [FileChange] {
        let apart = changesApart
        return apart.reached(ChangeTree.orderedFiles(from: listedFrom, changes: shown, flat: flat, filter: fileFilter, splitUnversioned: true,
                                                     headers: apart.headers), picked: selectedChangeID)
    }

    func comparedInOrder(flat: Bool) -> [FileChange] {
        let apart = comparedApart
        return apart.reached(ChangeTree.orderedFiles(from: comparedFrom, changes: comparedShown, flat: flat, filter: fileFilter, splitUnversioned: true,
                                                     headers: apart.headers), picked: compareSelectedID)
    }

    func commitFilesInOrder(flat: Bool) -> [FileChange] {
        let apart = commitApart
        return apart.reached(ChangeTree.orderedFiles(from: commitFilesFrom, changes: commitFiles, flat: flat, filter: "", splitUnversioned: false,
                                                     headers: apart.headers), picked: selectedCommitFileID)
    }

    // MARK: Folding

    /// Where the rows folded in a list are kept. What is typed over it is looked for in every folder and under every
    /// header: they are open then, but for those folded meanwhile, and as they were once nothing is typed.
    static func folds(_ list: ReferenceWritableKeyPath<Project, Set<String>>, filter: FileFilter) -> ReferenceWritableKeyPath<Project, Set<String>> {
        filter.isEmpty ? list : \.foldedInSearch
    }

    /// Folds a row of one of the lists, or opens it.
    func fold(_ row: String, _ folded: Bool, in list: ReferenceWritableKeyPath<Project, Set<String>>, filter: FileFilter = "") {
        let list = Self.folds(list, filter: filter)
        if folded { self[keyPath: list].insert(row) } else { self[keyPath: list].remove(row) }
    }

    func unfoldAll(in list: ReferenceWritableKeyPath<Project, Set<String>>) {
        self[keyPath: list].removeAll()
        foldedInSearch.removeAll()
    }

    /// Opens what hides a file in one of the lists: its folders, and the header it is set apart under.
    func unfold(_ change: FileChange, in list: ReferenceWritableKeyPath<Project, Set<String>>, apart: FilesApart, but kept: String? = nil) {
        let kind = apart.kind(of: change)
        for list in [list, \.foldedInSearch] {
            for row in ChangeTree.ancestors(of: change.path, in: self[keyPath: list], kind: kind) where row != kept { self[keyPath: list].remove(row) }
        }
    }

    func foldApart() {
        for list in [\Project.collapsed, \Project.compareCollapsed, \Project.commitCollapsed] { self[keyPath: list].formUnion(ChangeTree.apartHeaders) }
    }
}

extension AppStore {
    /// The tests and the images under headers of their own, folded in every list, or among the other files again.
    func toggleFilesApart() {
        settings.filesApart.toggle()
        settings.save()
        for project in projects {
            project.setsFilesApart = settings.filesApart
            if settings.filesApart { project.foldApart() }
        }
        gitGraph.folded = ChangeTree.apartHeaders
    }

    /// Untracked files among the changes, in the order of the paths, or under a header of their own again (#222).
    func setNewFilesAmong(_ on: Bool) {
        guard settings.newFilesAmong != on else { return }
        settings.newFilesAmong = on
        settings.save()
        for project in projects { project.listsNewAmong = on }
    }

    /// The menu item on a header that brings the untracked files among the changes, or sets them apart again.
    func newFilesItem(for row: String) -> NSMenuItem? {
        switch row {
        case "g:unversioned":
            ClosureMenuItem(L("List among the Changes", "和变更排在一起")) { [weak self] in self?.setNewFilesAmong(true) }
        case "g:changes" where settings.newFilesAmong:
            ClosureMenuItem(L("List Unversioned Files Separately", "未跟踪文件单独分组")) { [weak self] in self?.setNewFilesAmong(false) }
        default: nil
        }
    }
}
