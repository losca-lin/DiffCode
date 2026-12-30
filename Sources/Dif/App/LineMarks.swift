import AppKit

// Lines of files the user marked, to come back to them (#221): the number of a marked line stands on a patch in the marks'
// colour, commands go from one to the next through all the project's files, and a list has them all, with the marked files.
// Kept on this computer like those. A mark is of a line of the project's file; other versions of it show it where they have
// that line.

extension Project {
    var lineMarks: [String: [LineMark]] { Settings.shared.lineMarks[key] ?? [:] }

    var hasMarks: Bool { !marks.isEmpty || !lineMarks.isEmpty }

    /// The files with marks, or marked themselves, as the list has them.
    var markedPaths: [String] {
        marks.union(lineMarks.keys).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

/// A line of the list of marks: a file, and below it each of its marked lines.
struct MarkRow: Identifiable, Equatable {
    var projectID: UUID
    var path: String
    /// Nil for the file.
    var mark: LineMark?
    /// Of a file: it is marked itself.
    var isFlagged = false
    /// Which of the file's marks.
    var index = 0

    var id: String { "\(projectID.uuidString)\u{0}\(path)\u{0}\(mark == nil ? -1 : index)" }
}

extension AppStore {
    /// The projects whose marks the list has and the commands go through: the current one, or a group's.
    var markedProjects: [Project] {
        if let folder = groupInView { return groupProjects(folder) }
        return currentProject.map { [$0] } ?? []
    }

    var hasMarks: Bool { markedProjects.contains(where: \.hasMarks) }
    var hasLineMarks: Bool { markedProjects.contains { !$0.lineMarks.isEmpty } }

    private func project(at root: URL) -> Project? { projects.first { $0.url == root } }

    // MARK: On screen

    func lineMarks(of request: DiffRequest) -> [LineMark] { project(at: request.root)?.lineMarks[request.path] ?? [] }

    /// Where the marks are in the version on screen. In the project's own file that is where they are from now on.
    func lineMarksPlaced(_ request: DiffRequest, _ placed: [LineMark?], byTyping: Bool) {
        switch request.source {
        case .file, .worktree: break
        default: return
        }
        guard let project = project(at: request.root) else { return }
        let marks = project.lineMarks[request.path] ?? []
        guard marks.count == placed.count else { return }
        let now = zip(marks, placed).map { $1 ?? $0 }
        guard now != marks else { return }
        setLineMarks(now, path: request.path, in: project)
        // Lines that changed places, or became one.
        if project.lineMarks[request.path] != now { viewer.placeLineMarks() }
        // What was typed is not in the file yet: they are saved when it is.
        lineMarksUnsaved = true
        if !byTyping { saveLineMarks() }
    }

    func saveLineMarks() {
        guard lineMarksUnsaved else { return }
        lineMarksUnsaved = false
        settings.save()
    }

    /// From the top of the file down, and each once.
    private func setLineMarks(_ marks: [LineMark], path: String, in project: Project) {
        var kept: [LineMark] = []
        for mark in marks.sorted(by: { $0.line < $1.line }) where !kept.contains(mark) { kept.append(mark) }
        var files = project.lineMarks
        files[path] = kept.isEmpty ? nil : kept
        settings.lineMarks[project.key] = files.isEmpty ? nil : files
    }

    // MARK: Marking

    /// The mark a line of the version on screen has.
    private func markIndex(ofLine line: Int) -> Int? {
        viewer.container?.canvas.lineMarks.firstIndex { $0?.line == line }
    }

    /// Marks a line of the version on screen (0-based), or takes its mark off.
    func toggleLineMark(_ line: Int) {
        guard viewer.marksLines, let request = viewer.request, let project = project(at: request.root), let doc = viewer.document,
              doc.right.lines.indices.contains(line) else { return }
        var marks = project.lineMarks[request.path] ?? []
        if let index = markIndex(ofLine: line), marks.indices.contains(index) {
            marks.remove(at: index)
        } else {
            marks.append(LineMark(line: line, in: doc.right.lines))
        }
        setLineMarks(marks, path: request.path, in: project)
        settings.save()
        viewer.placeLineMarks()
    }

    /// The line with the caret, or the one in view of a file that has none.
    func toggleMarkOfCurrentLine() {
        guard canMarkCurrentLine, let canvas = viewer.container?.canvas else { return }
        toggleLineMark(canvas.lineForMarks())
    }

    /// Not in Markdown as it reads, where no line is to be seen.
    var canMarkCurrentLine: Bool {
        viewer.marksLines && viewer.markdownMode != .rendered && viewer.request.flatMap { project(at: $0.root) } != nil
    }

    /// Files moved in DiffCode keep the marks of their lines.
    func moveLineMarks(in project: Project, _ moved: (String) -> String?) {
        let files = project.lineMarks
        guard files.keys.contains(where: { moved($0) != nil }) else { return }
        settings.lineMarks[project.key] = Dictionary(files.map { (moved($0.key) ?? $0.key, $0.value) }) { _, new in new }
        settings.save()
    }

    func removeMark(_ row: MarkRow) {
        guard let project = project(row.projectID) else { return }
        if let mark = row.mark {
            var marks = project.lineMarks[row.path] ?? []
            guard let index = marks.firstIndex(of: mark) else { return }
            marks.remove(at: index)
            setLineMarks(marks, path: row.path, in: project)
            settings.save()
            viewer.placeLineMarks()
        } else if row.isFlagged {
            setMarked(false, [(project, [row.path])])
        }
    }

    /// Takes off every mark the list has, files' and lines'.
    func clearAllMarks() {
        let kept = markedProjects.filter(\.hasMarks).map { (project: $0, files: $0.marks, lines: $0.lineMarks) }
        let count = kept.reduce(0) { $0 + $1.files.count + $1.lines.values.reduce(0) { $0 + $1.count } }
        guard count > 0 else { return }
        for (project, _, _) in kept { settings.lineMarks[project.key] = nil }
        // Saves them all.
        setMarked(false, kept.map { ($0.project, Array($0.files)) })
        viewer.placeLineMarks()
        showToast(count == 1 ? L("Removed 1 flag", "已取消 1 个标记") : L("Removed \(count) flags", "已取消 \(count) 个标记"),
                  action: ToastAction(title: L("Undo", "撤销")) { [weak self] in
            guard let self else { return }
            for (project, _, lines) in kept { self.settings.lineMarks[project.key] = lines.isEmpty ? nil : lines }
            self.setMarked(true, kept.map { ($0.project, Array($0.files)) })
            self.viewer.placeLineMarks()
        })
    }

    // MARK: Going to them

    /// The list's rows: every file with marks and its lines, those that hold every word of `query`, in the path or in the line.
    func markRows(_ query: String = "") -> [MarkRow] {
        func holds(_ text: String) -> Bool { Self.holds(text, query) }
        var rows: [MarkRow] = []
        for project in markedProjects {
            let flagged = project.marks, lines = project.lineMarks
            for path in project.markedPaths {
                let whole = holds(path)
                let marks = (lines[path] ?? []).enumerated().filter { whole || holds(path + " " + $0.element.text) }
                guard whole || !marks.isEmpty else { continue }
                rows.append(MarkRow(projectID: project.id, path: path, isFlagged: flagged.contains(path)))
                rows += marks.map { MarkRow(projectID: project.id, path: path, mark: $0.element, index: $0.offset) }
            }
        }
        return rows
    }

    private static func holds(_ text: String, _ query: String) -> Bool {
        let text = text.lowercased()
        return query.lowercased().split(separator: " ").allSatisfy { text.contains($0) }
    }

    /// The row typing goes to: the first file, or its first line where only that has the words.
    func markRowFound(_ rows: [MarkRow], _ query: String) -> Int {
        rows.first.map { Self.holds($0.path, query) ? 0 : 1 } ?? 0
    }

    /// The row the list opens on: the mark at the caret or the next one in the file on screen, else that file, else the first.
    func markRowAtCaret(_ rows: [MarkRow]) -> Int {
        guard let request = viewer.request, let project = project(at: request.root) else { return 0 }
        let own = rows.indices.filter { rows[$0].projectID == project.id && rows[$0].path == request.path }
        let line = viewer.container?.canvas.lineForMarks() ?? 0
        return own.first { rows[$0].mark.map { $0.line >= line } ?? false } ?? own.last ?? 0
    }

    func goTo(_ row: MarkRow) {
        guard let project = project(row.projectID) else { return }
        if let mark = row.mark { goTo(mark, path: row.path, in: project) } else { openFile(in: project, path: row.path, line: nil) }
    }

    private func goTo(_ mark: LineMark, path: String, in project: Project) {
        viewer.askedMark = ViewerModel.AskedMark(root: project.url, path: path, mark: mark) { [weak self] in
            self?.showToast(L("The flagged line is not in the file any more", "现在的文件里找不到标记的那一行了"),
                            action: ToastAction(title: L("Unflag", "取消标记")) {
                guard let self else { return }
                let index = (project.lineMarks[path] ?? []).firstIndex(of: mark) ?? 0
                self.removeMark(MarkRow(projectID: project.id, path: path, mark: mark, index: index))
            })
        }
        openFile(in: project, path: path, line: mark.line + 1)
        // On screen already: the number was where the line had been.
        if !viewer.isLoading, let line = viewer.lineOfAskedMark() { viewer.reveal(line: line) }
    }

    /// The next marked line, or the one before, through all the files that have some, and round again at the end.
    func stepLineMark(_ delta: Int) {
        let shown = viewer.marksLines ? viewer.request : nil
        var stops: [(place: [Int], project: Project, path: String, mark: LineMark)] = []
        // Where the caret is among them; before them all while nothing shows.
        var caret: [Int] = []
        for (number, project) in markedProjects.enumerated() {
            let marks = project.lineMarks, own = shown.flatMap { $0.root == project.url ? $0.path : nil }
            let paths = Set(marks.keys).union(own.map { [$0] } ?? []).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            for (index, path) in paths.enumerated() {
                if path == own, let canvas = viewer.container?.canvas {
                    caret = [number, index, canvas.lineForMarks()]
                    // Those that are in the version on screen, where they are in it.
                    stops += canvas.lineMarks.compactMap { $0 }.map { ([number, index, $0.line], project, path, $0) }
                } else {
                    stops += (marks[path] ?? []).map { ([number, index, $0.line], project, path, $0) }
                }
            }
        }
        let next = delta > 0 ? stops.first { caret.lexicographicallyPrecedes($0.place) } ?? stops.first
            : stops.last { $0.place.lexicographicallyPrecedes(caret) } ?? stops.last
        guard let next else { return }
        if next.project.url == shown?.root, next.path == shown?.path {
            viewer.reveal(line: next.mark.line + 1)
        } else {
            goTo(next.mark, path: next.path, in: next.project)
        }
    }

    // MARK: The menu

    /// "Flag This Line" for the line a menu was opened on, and the list where there are marks. False when there is neither.
    func addLineMarkItems(to menu: NSMenu, line: Int?) -> Bool {
        var added = false
        if let line, canMarkCurrentLine {
            let marked = markIndex(ofLine: line) != nil
            menu.addItem(ClosureMenuItem(marked ? L("Unflag This Line", "取消标记这一行") : L("Flag This Line", "标记这一行")) { [weak self] in
                self?.toggleLineMark(line)
            })
            added = true
        }
        if hasMarks, !hasNoProjects {
            menu.addItem(ClosureMenuItem(L("All Flags…", "所有标记…")) { [weak self] in self?.present(.marks) })
            added = true
        }
        return added
    }
}
