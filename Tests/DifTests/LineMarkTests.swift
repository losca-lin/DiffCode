import XCTest
@testable import DifKit

/// Where a marked line is found again (#221). `line_mark.rs` is held to the same cases.
final class LineMarkTests: XCTestCase {
    private struct Case {
        var name: String
        var old: [String], new: [String]
        var marked: Int?, found: Int?
        var isEdit: Bool
    }

    private func cases() throws -> [Case] {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("LineMarks/cases.txt")
        /// The lines of a part, and the one with ">". The blank ones at its end only set it apart from what follows.
        func part(_ lines: ArraySlice<String>) -> (lines: [String], place: Int?) {
            let lines = lines[...(lines.lastIndex { !$0.isEmpty } ?? lines.startIndex - 1)]
            return (lines.map { String($0.dropFirst()) }, lines.firstIndex { $0.hasPrefix(">") }.map { $0 - lines.startIndex })
        }
        let text = try String(contentsOf: file, encoding: .utf8)
        return text.components(separatedBy: "\n== ").dropFirst().map { block in
            let lines = block.components(separatedBy: "\n"), middle = lines.firstIndex { $0 == "--" || $0 == "~~" }!
            let old = part(lines[1..<middle]), new = part(lines[(middle + 1)...])
            return Case(name: lines[0], old: old.lines, new: new.lines, marked: old.place, found: new.place, isEdit: lines[middle] == "~~")
        }
    }

    /// The lines that differ, as an edit of them.
    private func edit(_ old: [String], _ new: [String]) -> LineEdit {
        let head = zip(old, new).prefix { $0 == $1 }.count
        let tail = zip(old.dropFirst(head).reversed(), new.dropFirst(head).reversed()).prefix { $0 == $1 }.count
        return LineEdit(start: head, removed: old.count - head - tail, inserted: new.count - head - tail)
    }

    func testTheLineIsFoundAgain() throws {
        let cases = try cases()
        XCTAssertGreaterThan(cases.count, 25)
        for item in cases {
            let marked = try XCTUnwrap(item.marked, item.name)
            let mark = LineMark(line: marked, in: item.old)
            guard item.isEdit else {
                XCTAssertEqual(mark.place(in: item.new), item.found, item.name)
                continue
            }
            let after = LineMark.follow([mark, nil], [edit(item.old, item.new)], in: item.new)
            XCTAssertEqual(after.count, 2)
            XCTAssertEqual(after[0], item.found.map { LineMark(line: $0, in: item.new) }, item.name)
            XCTAssertNil(after[1], item.name)
        }
    }

    func testALongLineIsKnownByItsStart() {
        let long = String(repeating: "字", count: 300)
        let mark = LineMark(line: 1, in: ["one line", "  " + long + "x", "another"])
        XCTAssertEqual(mark.text.unicodeScalars.count, LineMark.longest)
        XCTAssertEqual(mark.place(in: ["changed", "too", long + "y", "nothing"]), 2)
        XCTAssertNil(mark.place(in: ["changed", String(long.prefix(150)), "nothing"]))
    }

    func testSeveralStepsAtOnce() {
        let old = ["import Shop", "func load() {", "    read(file)", "}"]
        let new = ["// Orders", "import Shop", "func load() {", "    check(file)", "    read(file)", "}"]
        let edits = [LineEdit(start: 2, removed: 0, inserted: 1), LineEdit(start: 0, removed: 0, inserted: 1)]
        XCTAssertEqual(LineMark.follow([LineMark(line: 2, in: old)], edits, in: new), [LineMark(line: 4, in: new)])
    }

    /// A long file does not make the window wait.
    func testALongFileTakesNoTime() {
        let lines = (0..<200_000).map { $0 % 4 == 3 ? "}" : "    let value\($0 % 5000) = compute(\($0))" }
        let mark = LineMark(line: 150_001, in: lines)
        let moved = Array(lines[0..<1000]) + Array(lines[2000...])
        let start = Date()
        XCTAssertEqual(mark.place(in: moved), 149_001)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }
}
