import XCTest
@testable import DifKit

/// End-to-end checks against a real repository built in a temporary directory.
final class RepositoryTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("dif-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("src"), withIntermediateDirectories: true)
        try git("init", "-q", "-b", "main")
        try write("src/Cart.kt", (1...20).map { "val line\($0) = \($0)" }.joined(separator: "\n") + "\n")
        try write("src/Legacy.kt", "class Legacy\n")
        try write("docs.md", "# Docs\n\nSome text that stays the same.\nMore text.\n")
        try git("add", "-A")
        try git("commit", "-q", "-m", "Initial import")

        // One of each: an edit, a deletion, a rename, an untracked file.
        try write("src/Cart.kt", (1...20).map { $0 == 5 ? "val line5 = 500" : "val line\($0) = \($0)" }.joined(separator: "\n")
                  + "\nval extra = true\n")
        try FileManager.default.removeItem(at: root.appendingPathComponent("src/Legacy.kt"))
        try git("mv", "docs.md", "guide.md")
        try write("notes with space.txt", "todo\n")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ path: String, _ text: String) throws {
        try Data(text.utf8).write(to: root.appendingPathComponent(path))
    }

    private func git(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Git.executable)
        process.arguments = ["-c", "user.name=Dif Tests", "-c", "user.email=tests@example.invalid", "-c", "commit.gpgsign=false"] + arguments
        process.currentDirectoryURL = root
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitToEnd()
        XCTAssertEqual(process.terminationStatus, 0, "git \(arguments.joined(separator: " "))")
    }

    func testRepositoryRootIsFoundFromASubdirectory() async {
        let found = await Git.repositoryRoot(for: root.appendingPathComponent("src"))
        XCTAssertEqual(found?.resolvingSymlinksInPath().path, root.resolvingSymlinksInPath().path)
        let outside = await Git.repositoryRoot(for: FileManager.default.temporaryDirectory)
        XCTAssertNil(outside)
    }

    func testStatusReportsEveryKindOfChangeWithLineCounts() async throws {
        let status = try await Git.status(in: root)
        XCTAssertEqual(status.branch, "main")
        let byPath = Dictionary(uniqueKeysWithValues: status.changes.map { ($0.path, $0) })
        XCTAssertEqual(byPath["src/Cart.kt"]?.kind, .modified)
        XCTAssertEqual(byPath["src/Cart.kt"]?.additions, 2)
        XCTAssertEqual(byPath["src/Cart.kt"]?.deletions, 1)
        XCTAssertEqual(byPath["src/Legacy.kt"]?.kind, .deleted)
        XCTAssertEqual(byPath["guide.md"]?.kind, .renamed)
        XCTAssertEqual(byPath["guide.md"]?.oldPath, "docs.md")
        XCTAssertEqual(byPath["notes with space.txt"]?.kind, .untracked)
        XCTAssertEqual(status.changes.count, 4)
    }

    func testWorktreeDiffHasTheExpectedHunks() async throws {
        let doc = await DiffLoader.load(DiffRequest(root: root, path: "src/Cart.kt", oldPath: nil, kind: .modified,
                                                    source: .worktree(base: "HEAD")))
        guard case .text = doc.content else { return XCTFail("expected a text diff") }
        XCTAssertEqual(doc.left.lines.count, 20)
        XCTAssertEqual(doc.right.lines.count, 21)
        XCTAssertEqual(doc.hunks.map(\.kind), [.modified, .added])
        XCTAssertEqual(doc.hunks[0].leftStart, 4)
        XCTAssertEqual(doc.hunks[0].rightInline, [[12..<15]], "only the number changed on line 5")
        XCTAssertEqual(doc.hunks[1].rightStart, 20)
        XCTAssertEqual(doc.right.lines[20], "val extra = true")
    }

    func testDeletedAndUntrackedFilesDiffAgainstNothing() async {
        let deleted = await DiffLoader.load(DiffRequest(root: root, path: "src/Legacy.kt", oldPath: nil, kind: .deleted,
                                                        source: .worktree(base: "HEAD")))
        XCTAssertEqual(deleted.left.lines, ["class Legacy"])
        XCTAssertTrue(deleted.right.lines.isEmpty)
        XCTAssertEqual(deleted.hunks.map(\.kind), [.deleted])

        let untracked = await DiffLoader.load(DiffRequest(root: root, path: "notes with space.txt", oldPath: nil, kind: .untracked,
                                                          source: .worktree(base: "HEAD")))
        XCTAssertTrue(untracked.left.lines.isEmpty)
        XCTAssertEqual(untracked.right.lines, ["todo"])
        XCTAssertEqual(untracked.hunks.map(\.kind), [.added])
    }

    func testRenameIsComparedAgainstItsOldPath() async {
        let doc = await DiffLoader.load(DiffRequest(root: root, path: "guide.md", oldPath: "docs.md", kind: .renamed,
                                                    source: .worktree(base: "HEAD")))
        XCTAssertEqual(doc.left.lines, doc.right.lines)
        XCTAssertTrue(doc.hunks.isEmpty)
    }

    func testLogAndCommitFiles() async throws {
        let commits = try await Git.log(in: root, skip: 0, limit: 10, query: "", allBranches: false)
        XCTAssertEqual(commits.map(\.subject), ["Initial import"])
        let files = try await Git.commitFiles(commits[0], in: root)
        XCTAssertEqual(Set(files.map(\.path)), ["docs.md", "src/Cart.kt", "src/Legacy.kt"])
        XCTAssertTrue(files.allSatisfy { $0.kind == .added })
    }

    func testGrepSearchesTrackedAndUntrackedFiles() async throws {
        final class Collector: @unchecked Sendable { var hits: [GrepHit] = [] }
        let collector = Collector()
        try await Git.grep("todo", options: GrepOptions(), in: root, limit: 100) { collector.hits += $0 }
        XCTAssertEqual(collector.hits.map(\.path), ["notes with space.txt"])
        XCTAssertEqual(collector.hits.first?.line, 1)
    }

    /// A refresh of ours can hold the index for a moment: a command that changes it waits, and its hooks run once.
    func testACommandWaitsForAnIndexLockedForAMoment() async throws {
        let hook = root.appendingPathComponent(".git/hooks/pre-commit"), runs = root.appendingPathComponent(".git/runs")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho run >> .git/runs\n".utf8).write(to: hook)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        try write("new.txt", "new\n")
        let blob = try await Git.runString(["hash-object", "-w", "new.txt"], in: root).trimmingCharacters(in: .whitespacesAndNewlines)
        try git("reset", "-q", "--hard")
        let lock = root.appendingPathComponent(".git/index.lock")
        func held(_ args: [String], input: Data? = nil) async throws {
            try Data().write(to: lock)
            let other = Task.detached {
                try await Task.sleep(for: .milliseconds(300))
                try FileManager.default.removeItem(at: lock)
            }
            _ = try await Git.run(args, in: root, input: input)
            try await other.value
        }
        func staged() async throws -> [String] {
            try await Git.runString(["diff", "--cached", "--name-only"], in: root).split(separator: "\n").map(String.init)
        }
        try await held(["--literal-pathspecs", "add", "--", "new.txt"])
        var names = try await staged()
        XCTAssertEqual(names, ["new.txt"])
        // What it reads is there for the next try too.
        try await held(["update-index", "-z", "--index-info"], input: Data("100644 \(blob) 0\tfed.txt\0".utf8))
        names = try await staged()
        XCTAssertEqual(names, ["fed.txt", "new.txt"])
        try await held(["-c", "user.name=Dif Tests", "-c", "user.email=tests@example.invalid", "-c", "commit.gpgsign=false",
                        "commit", "--quiet", "-m", "Waited"])
        let subject = try await Git.runString(["log", "-1", "--format=%s"], in: root)
        XCTAssertEqual(subject, "Waited\n")
        XCTAssertEqual(try String(contentsOf: runs, encoding: .utf8), "run\n")
    }

    /// A lock that stays (a git at work, or one that crashed) is said, not waited for without end, and left alone.
    func testAnIndexThatStaysLockedIsSaid() async throws {
        let lock = root.appendingPathComponent(".git/index.lock"), root = root!
        try Data().write(to: lock)
        let started = Date()
        do {
            _ = try await Git.run(["add", "--", "src/Cart.kt"], in: root)
            XCTFail("The index is locked")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("index.lock"), "\(error)")
        }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: lock.path))
        // Stopped while it waits, it does not go on.
        let work = Task.detached { try await Git.run(["add", "--", "src/Cart.kt"], in: root) }
        try await Task.sleep(for: .milliseconds(400))
        work.cancel()
        do {
            _ = try await work.value
            XCTFail("Stopped")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    /// Only a command that did nothing yet is run again.
    func testOnlyCommandsOfOneStepAreRunAgain() {
        let locked = "fatal: Unable to create '/w/shop/.git/index.lock': File exists.\n\nAnother git process seems to be running"
        func again(_ args: [String], _ status: Int32, _ message: String) -> Bool {
            Git.foundIndexLocked(args, Git.Failure(status: status, message: message))
        }
        XCTAssertTrue(again(["add", "--", "a"], 128, locked))
        XCTAssertTrue(again(["-c", "submodule.recurse=false", "checkout", "HEAD", "--", "a"], 128, locked))
        XCTAssertTrue(again(["--literal-pathspecs", "rm", "--", "a"], 128, "warning: something else\n" + locked))
        XCTAssertFalse(again(["stash", "push"], 1, locked.replacingOccurrences(of: "fatal", with: "error")))
        XCTAssertFalse(again(["stash", "push"], 128, locked), "of several steps")
        XCTAssertFalse(again(["merge", "add"], 128, locked), "a branch named as a command")
        XCTAssertFalse(again(["commit"], 1, locked), "said by a hook")
        XCTAssertFalse(again(["add", "--", "a"], 128, "fatal: pathspec 'index.lock' did not match any files"))
        XCTAssertFalse(again(["add", "--", "a"], 128, "fatal: Unable to create '/w/shop/.git/index.lock': Permission denied"))
    }

    func testViewerNeverTakesTheIndexLock() async throws {
        // A stale lock makes any index-writing git command fail; read-only use must not care.
        let lock = root.appendingPathComponent(".git/index.lock")
        try Data().write(to: lock)
        defer { try? FileManager.default.removeItem(at: lock) }
        let status = try await Git.status(in: root)
        XCTAssertEqual(status.changes.count, 4)
        XCTAssertTrue(FileManager.default.fileExists(atPath: lock.path), "the lock was left exactly as found")
    }
}
