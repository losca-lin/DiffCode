import Foundation

/// A line of a file the user marked (#221). Files are changed elsewhere all the time, so a mark is found again by its text and
/// by the lines around it, not by its number; where none of that is left, it is in no line rather than in a wrong one.
///
/// The same rules are in `windows/crates/core/src/line_mark.rs`; the cases of both are in `Tests/LineMarks`.
struct LineMark: Equatable {
    /// Where the line was seen last, 0-based.
    var line: Int
    /// The line without the blanks at its ends, and no more than its start when it is long.
    var text: String
    /// The nearest lines above and below that say something (`tells`), in the same form; empty when there is none.
    var before: String
    var after: String

    static let longest = 200

    init(line: Int, text: String, before: String, after: String) {
        self.line = line
        self.text = text
        self.before = before
        self.after = after
    }

    /// The mark of a line of a text.
    init(line: Int, in lines: [String]) {
        self.init(line: line, text: Self.tidy(lines[line]), before: Self.above(line, lines), after: Self.below(line, lines))
    }

    /// As the settings keep it.
    var stored: [String] { [String(line), text, before, after] }

    init?(stored: [String]) {
        guard stored.count == 4, let line = Int(stored[0]), line >= 0 else { return nil }
        self.init(line: line, text: stored[1], before: stored[2], after: stored[3])
    }

    // MARK: Text

    private static func isBlank(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 || byte == 0x0D }

    private static func trimmed(_ line: String) -> Substring.UTF8View {
        let bytes = line.utf8
        guard let first = bytes.firstIndex(where: { !isBlank($0) }), let last = bytes.lastIndex(where: { !isBlank($0) }) else { return line[line.startIndex..<line.startIndex].utf8 }
        return bytes[first...last]
    }

    static func tidy(_ line: String) -> String {
        let whole = Substring(trimmed(line))
        // As many bytes as that hold no more characters.
        return whole.utf8.count <= longest ? String(whole) : String(String.UnicodeScalarView(whole.unicodeScalars.prefix(longest)))
    }

    private static func isLine(_ line: String, _ text: String) -> Bool {
        let bytes = trimmed(line)
        if bytes.count == text.utf8.count { return bytes.elementsEqual(text.utf8) }
        return bytes.count > longest && bytes.count > text.utf8.count && tidy(line) == text
    }

    /// Whether a line is one of few like it: it has some letters or digits, more than a bracket or "end" does.
    static func tells(_ line: String) -> Bool {
        var weight = 0
        for scalar in line.unicodeScalars {
            switch scalar.value {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: weight += 1
            case 0x80...: weight += 3
            default: continue
            }
            if weight >= 6 { return true }
        }
        return false
    }

    private static func above(_ line: Int, _ lines: [String]) -> String {
        lines[..<line].last(where: tells).map(tidy) ?? ""
    }

    private static func below(_ line: Int, _ lines: [String]) -> String {
        lines[(line + 1)...].first(where: tells).map(tidy) ?? ""
    }

    // MARK: Finding it

    /// Whether the line has its old number, with the lines around it the ones the mark knows.
    func isWhereItWas(in lines: [String]) -> Bool {
        lines.indices.contains(line) && Self.isLine(lines[line], text) && Self.above(line, lines) == before && Self.below(line, lines) == after
    }

    /// The line of `lines` that is the marked one, nil when it is not there any more.
    func place(in lines: [String]) -> Int? {
        // Mostly nothing has moved.
        if isWhereItWas(in: lines) { return line }
        /// How many of the lines around a line are the ones the mark knows.
        func known(_ line: Int) -> Int {
            (!before.isEmpty && Self.above(line, lines) == before ? 1 : 0) + (!after.isEmpty && Self.below(line, lines) == after ? 1 : 0)
        }
        var same = 0, best: (line: Int, known: Int)?
        for index in lines.indices where Self.isLine(lines[index], text) {
            same += 1
            let found = known(index)
            if let best, (found, -abs(index - line)) <= (best.known, -abs(best.line - line)) { continue }
            best = (index, found)
        }
        if let best, best.known == 2 { return best.line }
        // Rewritten where it was: the one line that says something between the two the mark knows.
        if Self.tells(text), !before.isEmpty, !after.isEmpty {
            let telling = lines.indices.filter { Self.tells(lines[$0]) }
            if telling.count > 2 {
                let between = (1..<(telling.count - 1)).filter {
                    Self.isLine(lines[telling[$0 - 1]], before) && Self.isLine(lines[telling[$0 + 1]], after)
                }.map { telling[$0] }
                if let nearest = between.min(by: { abs($0 - line) < abs($1 - line) }) { return nearest }
            }
        }
        // One of several like it, with nothing around it that is known, says nothing, unless it is where it was.
        guard let best, best.known > 0 || same == 1 || best.line == line else { return nil }
        return best.line
    }

    // MARK: Editing

    /// The marks after the text was edited here: they go along with their lines, and know them as they are now. Those of lines
    /// that were deleted are in none.
    static func follow(_ marks: [LineMark?], _ edits: [LineEdit], in lines: [String]) -> [LineMark?] {
        marks.map { mark in
            guard let mark else { return nil }
            var line = mark.line
            for edit in edits {
                // A step over several lines may have moved them, or be a version from disk: the text tells which one it is.
                // (After several steps `lines` is not what the first of them left.)
                guard let next = Self.line(line, after: edit, finding: edits.count == 1 ? mark.text : nil, in: lines) else { return nil }
                line = next
            }
            guard lines.indices.contains(line) else { return nil }
            return LineMark(line: line, in: lines)
        }
    }

    private static func line(_ line: Int, after edit: LineEdit, finding text: String?, in lines: [String]) -> Int? {
        if line < edit.start { return line }
        if line >= edit.start + edit.removed { return line + edit.delta }
        let offset = line - edit.start
        if let text, tells(text), edit.removed > 1 || edit.inserted > 1 {
            let region = edit.start..<min(edit.start + edit.inserted, lines.count)
            if let found = region.filter({ isLine(lines[$0], text) }).min(by: { abs($0 - line) < abs($1 - line) }) { return found }
        }
        // Joined with the line above, its text ends the last of the new lines.
        if edit.removed > edit.inserted, offset > 0, offset == edit.removed - 1, edit.inserted > 0 { return edit.start + edit.inserted - 1 }
        return offset < edit.inserted ? line : nil
    }
}
