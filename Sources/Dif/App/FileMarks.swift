import AppKit

// Files the user marked, to find them again among many (#221): a flag beside the name wherever a list of the project's files
// has them, and a button that leaves them alone in the changes, a comparison or a group's changes. Kept by project on this
// computer; the repository knows nothing of them. Only the list is shorter: a commit still takes what it takes.

extension Project {
    var marks: Set<String> { Settings.shared.fileMarks[key] ?? [] }

    /// Whether the changes, or the comparison in their place, have marked files: the button is there only then.
    var listsMarkedFiles: Bool {
        let marks = marks
        guard !marks.isEmpty else { return false }
        let compares = comparison != nil
        let version = compares ? comparedVersion : changesVersion
        if let kept = markedKept, kept.compares == compares, kept.version == version, kept.marks == marks { return kept.any }
        let any = (compares ? comparedListed : listed).contains { marks.contains($0.path) }
        markedKept = (compares, version, marks, any)
        return any
    }

    /// Whether they have the marked files alone. Never with none of them left: the list is whole again then.
    var showsOnlyMarked: Bool { onlyMarked && listsMarkedFiles }
}

extension AppStore {
    /// A group's repositories have marked files among their changes.
    func listsMarkedFiles(_ members: [Project]) -> Bool { members.contains(where: \.listsMarkedFiles) }

    var groupShowsOnlyMarked: Bool { groupOnlyMarked && selectedGroup.map { listsMarkedFiles(groupProjects($0)) } ?? false }

    // MARK: The marked files alone

    /// The changes, a comparison or a group's changes with the marked files alone, one of them picked, or whole again.
    func showOnlyMarked(_ on: Bool, in project: Project) {
        project.onlyMarked = on
        // One of the two at a time: together they could leave nothing.
        if on { project.onlyConflicts = false }
        pickMarked()
    }

    func showOnlyMarkedInGroup(_ on: Bool) {
        groupOnlyMarked = on
        pickMarked()
    }

    private func pickMarked() {
        guard let list = markedList(), !list.rows.contains(where: { $0 == list.picked }), let first = list.rows.first else { return }
        pickInMarkedList(first)
    }

    /// The list on screen while it has the marked files alone.
    private func markedList() -> (rows: [String], picked: String?)? {
        if let folder = groupInView {
            guard groupShowsOnlyMarked else { return nil }
            let files = GroupChangeTree.orderedFiles(members: groupMembers(folder), flat: settings.flatList, filter: groupFileFilter, picked: groupSelection)
            return (files.map { GroupChangeTree.id($0.project, ChangeRow.fileID($0.change)) }, groupSelection)
        }
        guard let project = currentProject, project.tab == .changes, project.showsOnlyMarked else { return nil }
        if project.comparison != nil {
            return (project.comparedInOrder(flat: settings.flatList).map { ChangeRow.fileID($0) }, project.compareSelectedID)
        }
        return (project.changesInOrder(flat: settings.flatList).map { ChangeRow.fileID($0) }, project.selectedChangeID)
    }

    private func pickInMarkedList(_ row: String) {
        if groupInView != nil {
            groupSelectedIDs = [row]
            pickInGroup(row)
        } else if let project = currentProject {
            if project.comparison != nil {
                project.compareSelectedID = row
                compareSelectionChanged(project)
            } else {
                project.selectedChangeIDs = [row]
                project.selectedChangeID = row
                changeSelectionChanged(project)
            }
        }
    }

    // MARK: Marking

    /// Marks files, or takes their marks off. In a list of the marked files alone those leave it, and the highlight goes on
    /// to the next one, as it does from a conflict that is resolved.
    func setMarked(_ on: Bool, _ files: [(project: Project, paths: [String])]) {
        // Asked for in a list that has had none since, it is not to come back with the next mark.
        for project in projects where project.onlyMarked && !project.showsOnlyMarked { project.onlyMarked = false }
        if groupOnlyMarked, !groupShowsOnlyMarked { groupOnlyMarked = false }
        let before = markedList()
        for (project, paths) in files {
            let marks = on ? project.marks.union(paths) : project.marks.subtracting(paths)
            settings.fileMarks[project.key] = marks.isEmpty ? nil : marks
        }
        settings.save()
        guard let before, let picked = before.picked, let place = before.rows.firstIndex(of: picked), let after = markedList(),
              !after.rows.contains(picked) else { return }
        let left = Set(after.rows)
        if let next = before.rows[place...].first(where: left.contains) ?? before.rows[..<place].last(where: left.contains) { pickInMarkedList(next) }
    }

    /// Takes every mark of the project off, those on files no list has now too.
    func clearMarks(in project: Project) {
        let marks = project.marks
        guard !marks.isEmpty else { return }
        setMarked(false, [(project, Array(marks))])
        showToast(L("Removed \(marks.count) flags", "已取消 \(marks.count) 个标记"), action: ToastAction(title: L("Undo", "撤销")) { [weak self] in
            self?.setMarked(true, [(project, Array(marks))])
        })
    }

    /// The file on screen: marked, or not any more. Without its list in sight, a word says which.
    func toggleMarkOfCurrentFile() {
        guard let project = currentProject, let request = viewer.request, request.root == project.url else { return }
        let on = !project.marks.contains(request.path), name = (request.path as NSString).lastPathComponent
        setMarked(on, [(project, [request.path])])
        showToast(on ? L("Flagged \(name)", "已标记 \(name)") : L("Unflagged \(name)", "已取消标记 \(name)"))
    }

    /// Files moved in DiffCode keep their marks.
    func moveMarks(in project: Project, _ moved: (String) -> String?) {
        let marks = project.marks
        guard marks.contains(where: { moved($0) != nil }) else { return }
        settings.fileMarks[project.key] = Set(marks.map { moved($0) ?? $0 })
        settings.save()
    }

    // MARK: The menu

    /// "Flag", or "Unflag" where all of `files` are, for the files a menu is about.
    func addMarkItems(to menu: NSMenu, _ files: [(project: Project, paths: [String])]) {
        let count = files.reduce(0) { $0 + $1.paths.count }
        guard count > 0 else { return }
        let marked = files.allSatisfy { $0.project.marks.isSuperset(of: $0.paths) }
        let title = marked ? (count == 1 ? L("Unflag", "取消标记") : L("Unflag \(count) Files", "取消标记 \(count) 个文件"))
                           : (count == 1 ? L("Flag", "标记") : L("Flag \(count) Files", "标记 \(count) 个文件"))
        menu.addItem(ClosureMenuItem(title) { [weak self] in self?.setMarked(!marked, files) })
        // One project's, and only where the item above leaves some.
        guard marked, files.count == 1, let project = files.first?.project, project.marks.count > count else { return }
        let all = project.marks.count
        menu.addItem(ClosureMenuItem(L("Unflag All \(all) Files of This Project", "取消这个项目的全部文件标记（\(all) 个）")) { [weak self] in self?.clearMarks(in: project) })
    }

    func addMarkItems(to menu: NSMenu, _ paths: [String], in project: Project) { addMarkItems(to: menu, [(project, paths)]) }
}
