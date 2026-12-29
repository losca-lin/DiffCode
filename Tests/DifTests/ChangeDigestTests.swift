import XCTest
@testable import DifKit

/// What an AI gets of large changes. `change_digest.rs` is held to the same cases.
final class ChangeDigestTests: XCTestCase {
    private func shared(_ name: String) throws -> String {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("ChangeDigest")
        return try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
    }

    private func digest(_ diff: String, _ limit: Int) -> String { ChangeDigest.of([(nil, diff)], limit: limit).text }

    /// A digest of `diff` with room for all of it: a file of nothing but blank lines after it makes it one.
    private func all(of diff: String) -> String {
        let end = "M z.txt\n", text = digest(diff + "diff --git a/z.txt b/z.txt\n--- a/z.txt\n+++ b/z.txt\n@@ -1 +1 @@\n"
            + String(repeating: " \n", count: 20_000), ChangeDigest.limit)
        XCTAssertTrue(text.hasSuffix(end), text)
        return String(text.dropLast(end.count))
    }

    func testTheNamesOfWhatLinesDeclare() throws {
        var named = 0, others = 0
        for line in try shared("names.txt").split(separator: "\n") where !line.hasPrefix("#") {
            let ending = line.prefix { $0 != "|" }, name = line[line.index(after: line.lastIndex(of: "|")!)...]
            let text = String(line.dropFirst(ending.count + 1).dropLast(name.count + 1))
            XCTAssertEqual(ChangeDigest.declaredName(text, inFile: "a.\(ending)") ?? "-", String(name), String(line))
            if name == "-" { others += 1 } else { named += 1 }
        }
        XCTAssertGreaterThan(named, 50)
        XCTAssertGreaterThan(others, 30)
    }

    func testChangesOfAShopInSeveralSizes() throws {
        for (name, limits) in [("shop", [3500, 1500, 600]), ("till", [1800, 1050, 700])] {
            let diff = try shared("\(name).diff")
            for limit in limits {
                let wanted = try shared("\(name).\(limit).txt")
                XCTAssertEqual(digest(diff, limit), wanted, "\(limit)")
                XCTAssertLessThanOrEqual(wanted.utf8.count, limit)
                // The ends of lines of Windows make no difference.
                XCTAssertEqual(digest(diff.replacingOccurrences(of: "\n", with: "\r\n"), limit), wanted, "\(limit)")
            }
        }
        // A small one goes as it is.
        let diff = try shared("shop.diff")
        XCTAssertEqual(ChangeDigest.of([(nil, diff)], limit: diff.utf8.count), ChangeDigest(text: diff))
        XCTAssertTrue(ChangeDigest.of([(nil, diff)], limit: diff.utf8.count - 1).isDigest)
    }

    func testWhatIsNoChangeOfLinesIsToldToo() {
        let diff = """
            diff --git a/old name.txt b/new name.txt
            similarity index 100%
            rename from old name.txt
            rename to new name.txt
            diff --git a/a.rs b/b.rs
            similarity index 90%
            copy from a.rs
            copy to b.rs
            --- a/a.rs
            +++ b/b.rs
            @@ -3 +3 @@ fn total() {
            -    1
            +    2
            \\ No newline at end of file
            diff --git a/run.sh b/run.sh
            old mode 100644
            new mode 100755
            diff --git a/empty b/empty
            new file mode 100644
            index 0000000..e69de29
            diff --git "a/a\\tb.png" "b/a\\tb.png"
            Binary files "a/a\\tb.png" and "b/a\\tb.png" differ
            diff --git a/Cargo.lock b/Cargo.lock
            --- a/Cargo.lock
            +++ b/Cargo.lock
            [+12 -3 lines left out: a lock file]
            Submodule libs/tea 1234567..89abcde:
              > Add the green one
              < Drop the black one

            """
        XCTAssertEqual(all(of: diff), """
            R old name.txt → new name.txt
            C a.rs → b.rs +1 -1
            @@ total
            - 1
            + 2
            M run.sh (mode 100755)
            A empty
            M a\\tb.png (binary)
            M Cargo.lock +12 -3 (a lock file)
            S libs/tea 1234567..89abcde +1 -1
            + Add the green one
            - Drop the black one

            """)
    }

    /// Lines that look like git's own inside a hunk, and blank lines git may be told to write without their mark.
    func testOnlyWhatStandsBeforeTheHunksIsGits() {
        XCTAssertEqual(all(of: "diff --git a/q.sql b/q.sql\n--- a/q.sql\n+++ b/q.sql\n@@ -1,4 +1,4 @@\n--- drop it\n+++ keep it\n\n-select 1\n+select 2\n"),
                       "M q.sql +2 -2\n- -- drop it\n+ ++ keep it\n- select 1\n+ select 2\n")
    }

    /// Neither the function before it nor a heading of its own: the line that declares it says whose they are.
    func testACommentBelongsToWhatIsDeclaredUnderIt() {
        let diff = """
            diff --git a/cart.rs b/cart.rs
            --- a/cart.rs
            +++ b/cart.rs
            @@ -10,3 +10,12 @@ fn add(item: Item) {
                 items.push(item);
             }
            \u{20}
            +/// All of them, in cents.
            +#[inline]
            +fn total() -> u32 {
            +    items.iter().sum()
            +}
            +
             fn empty() {
            +    items.clear();
             }
            @@ -40,2 +49,2 @@ mod tests {
            -    use super::*;
            +    use super::{Cart, Item};

            """
        XCTAssertEqual(all(of: diff), """
            M cart.rs +8 -1
            + /// All of them, in cents.
            + #[inline]
            + fn total() -> u32 {
            + items.iter().sum()
            @@ empty
            + items.clear();

            """)
    }

    /// A paragraph on one line: what is shown of it is where it changed.
    func testALongLineIsShownWhereItChanged() {
        let same = String(repeating: "一条很长的说明，", count: 20)
        let text = all(of: "diff --git a/a.md b/a.md\n--- a/a.md\n+++ b/a.md\n@@ -1 +1 @@\n-\(same)旧的\n+\(same)新的结尾\n")
        let lines = text.split(separator: "\n")
        XCTAssertTrue(lines[1].hasPrefix("- 一条") && lines[1].hasSuffix("…"), text)
        XCTAssertTrue(lines[2].hasPrefix("+ …") && lines[2].hasSuffix("说明，新的结尾") && lines[2].count < 45, text)
        // An early difference is seen from the start of the line.
        let words = String(repeating: "one more word ", count: 5)
        let early = all(of: "diff --git a/a.md b/a.md\n--- a/a.md\n+++ b/a.md\n@@ -1 +1 @@\n-\(words)a\(same)\n+\(words)b\(same)\n")
        XCTAssertTrue(early.contains("\n+ \(words)b一条"), early)
    }

    /// The first lines of a comment say what the others explain; and a line outside any function says so.
    func testTheEndOfALongCommentGivesWayToCode() {
        let comment = (0..<8).map { "+    // \($0) is a line of a comment\n" }.joined()
        let diff = "diff --git a/a.go b/a.go\n--- a/a.go\n+++ b/a.go\n@@ -3 +3,9 @@ func total() int {\n\(comment)"
            + "+    sum := count * price(item)\n@@ -90 +99 @@\n+total()\n"
        let first = (0..<3).map { "+ // \($0) is a line of a comment\n" }.joined()
        XCTAssertEqual(digest(diff, 222), "M a.go +10 -0\n@@ total\n\(first)+ sum := count * price(item)\n@@\n+ total()\n… 5 more lines\n")
        // What is written for whoever calls it goes a little further, but not before words for people.
        let words = (0..<8).map { "+/// \($0) is a line of a comment\n" }.joined()
        let documented = "diff --git a/a.rs b/a.rs\n--- a/a.rs\n+++ b/a.rs\n@@ -3 +3,9 @@\n\(words)+print(\"that is it\")\n"
        let start = (0..<4).map { "+ /// \($0) is a line of a comment\n" }.joined()
        XCTAssertEqual(digest(documented, 227), "M a.rs +9 -0\n\(start)+ print(\"that is it\")\n… 4 more lines\n")
    }

    func testManyFilesAreToldByTheirFolders() {
        var diff = (0..<900).map {
            "diff --git a/assets/icons/\($0).png b/assets/icons/\($0).png\nnew file mode 100644\nBinary files /dev/null and b/assets/icons/\($0).png differ\n"
        }.joined()
        diff += "diff --git a/src/icons.rs b/src/icons.rs\n--- a/src/icons.rs\n+++ b/src/icons.rs\n@@ -1 +1,2 @@\n+pub fn icon(name: &str) -> Icon {\n"
        let text = digest(diff, ChangeDigest.limit)
        XCTAssertLessThanOrEqual(text.utf8.count, ChangeDigest.limit)
        // The code is there although the pictures come first and are more.
        XCTAssertTrue(text.contains("\nM src/icons.rs +1 -0\n+ pub fn icon(name: &str) -> Icon {\n"), text)
        XCTAssertTrue(text.hasPrefix("A assets/icons/0.png (binary)\n"))
        let left = 900 - (text.components(separatedBy: "A assets/icons/").count - 1)
        XCTAssertTrue(text.hasSuffix("Another \(left) files: \(left) A. By folder: assets/icons \(left)\n"), text)
    }

    func testSeveralRepositoriesShareTheRoom() throws {
        let diff = try shared("shop.diff"), parts: [(name: String?, diff: String)] = [("shop", diff), ("blog", diff)]
        XCTAssertEqual(ChangeDigest.of(parts, limit: 100_000), ChangeDigest(text: "Repository shop:\n\n\(diff)\nRepository blog:\n\n\(diff)"))
        let text = ChangeDigest.of(parts, limit: 5000).text
        XCTAssertLessThanOrEqual(text.utf8.count, 5000)
        XCTAssertTrue(text.hasPrefix("Repository shop:\nM .env") && text.contains("\n\nRepository blog:\nM .env"), text)
        // Their names count too.
        let many: [(name: String?, diff: String)] = (0..<20).map { ("\($0)" + String(repeating: "-", count: 198), diff) }
        XCTAssertLessThanOrEqual(ChangeDigest.of(many, limit: 9000).text.utf8.count, 9000)
    }

    /// Whatever is in it, a digest keeps to its size and is made at once.
    func testADigestKeepsToItsSize() throws {
        let odd = "diff --git a/a.js b/a.js\n--- a/a.js\n+++ b/a.js\n@@ -1 +1 @@\n+" + String(repeating: "var a=\"é\";", count: 20_000) + "\n"
        for diff in [try shared("shop.diff"), odd, "", "\n", "@@", "diff --git ", "diff --git a/x b/x\n@@\n+", "no diff at all\n"] {
            for limit in [0, 40, 100, 300, 1000, 2500, ChangeDigest.limit] {
                // Folders' names may take a little more of next to no room.
                XCTAssertLessThanOrEqual(digest(diff, limit).utf8.count, max(limit, 200), "\(limit) of \(diff.prefix(40))")
            }
        }
        let long = "diff --git a/a.py b/a.py\nnew file mode 100644\n--- /dev/null\n+++ b/a.py\n@@ -0,0 +1,20000 @@\n"
            + (0..<20_000).map { "+def step_\($0)(a): return a\n" }.joined()
        let start = Date(), text = digest(long, ChangeDigest.limit)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertTrue(text.hasPrefix("A a.py +20000 -0\n+ def step_0(a): return a\n"), text)
        XCTAssertTrue(text.contains("\n… \(20_000 - (text.components(separatedBy: "\n+ ").count - 1)) more lines, also in step_"), text)
    }

    /// What git is asked for names the function of a change in any language, and reads the same whatever the user's settings.
    func testTheDiffForAnAINamesFunctions() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ChangeDigestTests-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Cart.swift"), code = """
            struct Cart {
                var items: [Item]

                @MainActor private func total(of items: [Item]) -> Int {
                    // 1
                    // 2
                    // 3
                    return 0
                }
            }

            """
        try code.write(to: file, atomically: true, encoding: .utf8)
        for arguments in [["init", "-q", "-b", "main"], ["config", "user.name", "Test Author"], ["config", "user.email", "test@example.com"],
                          ["config", "commit.gpgsign", "false"], ["config", "diff.noprefix", "true"], ["config", "diff.mnemonicPrefix", "true"],
                          ["config", "diff.suppressBlankEmpty", "true"], ["add", "-A"], ["commit", "-q", "-m", "Start"]] {
            _ = try await Git.run(arguments, in: root)
        }
        try code.replacingOccurrences(of: "return 0", with: "return items.count").write(to: file, atomically: true, encoding: .utf8)
        let changes = try await Git.status(in: root).changes
        let pending = try await WorkingTree.pendingDiff(whole: changes, partial: [], amend: false, in: root)
        _ = try await Git.run(["add", "-A"], in: root)
        for diff in [pending, try await WorkingTree.stagedDiff(amend: false, in: root)] {
            XCTAssertTrue(diff.contains("@@     @MainActor private func total(of items: [Item]) -> Int {\n"), diff)
            XCTAssertTrue(diff.contains("\n--- a/Cart.swift\n+++ b/Cart.swift\n"), diff)
        }
    }
}
