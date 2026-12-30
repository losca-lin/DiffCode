import Foundation

/// The marked lines of the file on screen (#221): where they are in the version that shows, and the one it was opened for.
extension ViewerModel {
    /// A mark the file being opened is to show.
    struct AskedMark {
        var root: URL
        var path: String
        var mark: LineMark
        /// Its line is not in the file any more.
        var isGone: () -> Void
    }

    /// Whether lines can be marked here: those of the right side, whichever version of a project's file it is.
    var marksLines: Bool {
        // In three panes (#178) the result's lines are not those of the file, and a turn of Codex (#206) knows only some of them.
        guard let request, !isStandalone, texts == nil, !isLoading, let doc = document, case .text = doc.content, !doc.isSubmodule,
              doc.threeWay == nil, doc.right.numbers == nil, !doc.right.lines.isEmpty, request.kind != .deleted else { return false }
        switch request.source {
        case .file, .worktree, .commit, .revision, .staged: return true
        case .folders, .turn: return false
        }
    }

    /// Finds the file's marks in the version on screen: after it was read, and after marks were set or taken off.
    func placeLineMarks() {
        guard let canvas = container?.canvas else { return }
        guard marksLines, let request, let doc = document, let marks = lineMarks?(request), !marks.isEmpty else {
            if !canvas.lineMarks.isEmpty { canvas.lineMarks = [] }
            return
        }
        let lines = doc.right.lines
        canvas.lineMarks = marks.map { mark in mark.place(in: lines).map { LineMark(line: $0, in: lines) } }
        onLineMarksPlaced?(request, canvas.lineMarks, false)
    }

    /// The text was edited, and the canvas took the marks along.
    func lineMarksFollowed(on canvas: CodeCanvasView) {
        guard !canvas.lineMarks.isEmpty, let request, let doc = document, let marks = lineMarks?(request),
              marks.count == canvas.lineMarks.count else { return }
        // A line that was deleted, and is back by ⌘Z, has its mark again.
        canvas.lineMarks = zip(canvas.lineMarks, marks).map { $0 ?? ($1.isWhereItWas(in: doc.right.lines) ? $1 : nil) }
        onLineMarksPlaced?(request, canvas.lineMarks, true)
    }

    /// The 1-based line of the mark the file was opened for, once. Nil without one, and when its line is gone.
    func lineOfAskedMark() -> Int? {
        guard let asked = askedMark else { return nil }
        askedMark = nil
        guard marksLines, asked.root == request?.root, asked.path == request?.path, let doc = document else { return nil }
        if let line = asked.mark.place(in: doc.right.lines) { return line + 1 }
        asked.isGone()
        return nil
    }
}
