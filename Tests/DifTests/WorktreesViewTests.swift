import XCTest
@testable import DifKit

/// The Worktrees window (⌃⌘W): git's list of a repository's work trees, what each row says of one, and what may be done
/// with it.
final class WorktreesViewTests: XCTestCase {
    private var base: URL!
    private var repo: URL!
    /// A commit as git writes it: a row shows the first seven of it.
    private static let commit = "0123456789abcdef0123456789abcdef01234567"

    override func setUp() async throws {
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("dif-worktrees-window-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        // As git names it: /private/var, not /var.
        base = URL(fileURLWithPath: made.path.withCString { String(cString: realpath($0, nil)) })
        repo = base.appendingPathComponent("shop")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try git(repo, "init", "-q", "-b", "main")
        try Data("one\n".utf8).write(to: repo.appendingPathComponent("a.txt"))
        try git(repo, "add", "-A")
        try git(repo, "commit", "-q", "-m", "Start")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: base)
    }

    // MARK: Helpers

    private func git(_ directory: URL, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Git.executable)
        process.arguments = ["-c", "user.name=Test Author", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"] + arguments
        process.currentDirectoryURL = directory
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitToEnd()
        XCTAssertEqual(process.terminationStatus, 0, "git \(arguments.joined(separator: " "))")
    }

    private func worktree(_ path: String, branch: String? = nil, head: String? = WorktreesViewTests.commit,
                          bare: Bool = false, locked: String? = nil, prunable: String? = nil) -> Git.Worktree {
        Git.Worktree(path: path, branch: branch, isBare: bare, isPrunable: prunable != nil, head: head, locked: locked,
                     prunableWhy: prunable)
    }

    /// A folder of the list that is there, as a work tree's is.
    private func folder(_ name: String) throws -> String {
        let url = base.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.path
    }

    // MARK: What git says

    /// `git worktree list --porcelain`: a work tree, its commit, the branch it has or `detached`, and git's word on a
    /// locked or prunable one.
    func testThePorcelainLinesOfEveryState() {
        let text = """
        worktree /repos/shop
        HEAD 1111111111111111111111111111111111111111
        branch refs/heads/main

        worktree /repos/cart
        HEAD 2222222222222222222222222222222222222222
        branch refs/heads/feature/cart

        worktree /repos/notes
        HEAD 3333333333333333333333333333333333333333
        detached

        worktree /repos/old
        HEAD 4444444444444444444444444444444444444444
        branch refs/heads/old
        locked on a USB stick

        worktree /repos/gone
        HEAD 5555555555555555555555555555555555555555
        branch refs/heads/gone
        prunable gitdir file points to non-existent location

        worktree /repos/bare
        bare
        """
        let list = Git.parseWorktrees(text)
        XCTAssertEqual(list.map(\.path), ["/repos/shop", "/repos/cart", "/repos/notes", "/repos/old", "/repos/gone", "/repos/bare"])
        XCTAssertEqual(list[0].branch, "refs/heads/main")
        XCTAssertEqual(list[0].head, "1111111111111111111111111111111111111111")
        XCTAssertEqual(list[1].branch, "refs/heads/feature/cart")
        // No branch at all is a commit checked out, not a branch named "detached".
        XCTAssertNil(list[2].branch)
        XCTAssertEqual(list[2].head, "3333333333333333333333333333333333333333")
        // Locked, and why.
        XCTAssertEqual(list[3].locked, "on a USB stick")
        XCTAssertFalse(list[3].isPrunable)
        // Prunable, and why: git's record of a work tree whose folder is gone.
        XCTAssertTrue(list[4].isPrunable)
        XCTAssertEqual(list[4].prunableWhy, "gitdir file points to non-existent location")
        XCTAssertNil(list[4].locked)
        // A bare repository has no work tree to check out.
        XCTAssertTrue(list[5].isBare)
        XCTAssertNil(list[5].branch)
        XCTAssertNil(list[5].head)
    }

    /// A lock git gives no reason for is locked, with nothing to say after it.
    func testALockWithoutAReason() {
        let list = Git.parseWorktrees("worktree /repos/shop\nHEAD 1111111111111111111111111111111111111111\nbranch refs/heads/main\nlocked\n")
        XCTAssertEqual(list.first?.locked, "")
        XCTAssertFalse(list.first?.isPrunable ?? true)
        XCTAssertNil(WorktreeEntry.reason(of: list[0]), "nothing to say after “Locked”")
    }

    /// Git lists the repository's own work tree first, and one made after it follows.
    func testGitListsTheMainWorkTreeFirst() async throws {
        let linked = base.appendingPathComponent("cart").path
        try await Git.addWorktree(at: linked, branch: "feature/cart", create: true, in: repo)
        let list = await Git.worktrees(in: repo)
        XCTAssertEqual(list.count, 2)
        XCTAssertTrue(Git.sameFolder(URL(fileURLWithPath: list[0].path), repo), "the repository's own work tree comes first")
        XCTAssertEqual(list[1].branch, "refs/heads/feature/cart")

        let entries = WorktreeEntry.list(list, of: repo)
        XCTAssertTrue(entries[0].isMain)
        XCTAssertFalse(entries[1].isMain)
        XCTAssertEqual(entries[1].id, linked)
    }

    /// The row of a work tree whose folder has gone says git calls it prunable, and `worktree prune` forgets it.
    func testPruningForgetsAWorkTreeWhoseFolderIsGone() async throws {
        let linked = base.appendingPathComponent("old").path
        try await Git.addWorktree(at: linked, branch: "old", create: true, in: repo)
        try FileManager.default.removeItem(atPath: linked)
        let before = await Git.worktrees(in: repo)
        XCTAssertEqual(before.count, 2)
        XCTAssertTrue(before[1].isPrunable, "git calls a work tree whose folder is gone prunable")
        XCTAssertNil(before[1].locked, "it is not locked, only prunable")
        let entries = WorktreeEntry.list(before, of: repo)
        XCTAssertFalse(entries[1].isOpenable, "there is no folder there to open")
        XCTAssertTrue(Localization.speaking(chinese: false) { entries[1].state.hasPrefix("Prunable") }, "state: \(entries[1].state)")
        XCTAssertTrue(entries[1].reason?.isEmpty == false, "git says why it is prunable")

        _ = try await Git.run(["worktree", "prune"], in: repo)
        let after = await Git.worktrees(in: repo)
        XCTAssertEqual(after.map(\.path), [repo.path], "only the repository's own work tree is left")
    }

    // MARK: What a row says

    func testTheShortBranchNameAndTheShortHash() {
        XCTAssertEqual(WorktreeEntry.branchName(of: worktree("/r", branch: "refs/heads/feature/cart")), "feature/cart")
        // A name git gives without the ref it is under is left as it is.
        XCTAssertEqual(WorktreeEntry.branchName(of: worktree("/r", branch: "main")), "main")
        // The two words that are the app's own, in the language it is showing.
        XCTAssertEqual(Localization.speaking(chinese: false) { WorktreeEntry.branchName(of: worktree("/r")) }, "detached")
        XCTAssertEqual(Localization.speaking(chinese: true) { WorktreeEntry.branchName(of: worktree("/r")) }, "游离")
        XCTAssertEqual(Localization.speaking(chinese: false) { WorktreeEntry.branchName(of: worktree("/r", head: nil, bare: true)) },
                       "bare")

        XCTAssertEqual(WorktreeEntry.shortHash(Self.commit), "0123456")
        XCTAssertEqual(WorktreeEntry.shortHash("abc"), "abc", "a hash shorter than seven is all of it")
        XCTAssertEqual(WorktreeEntry.shortHash(nil), "")
    }

    /// Every row: where it is, ~ for the home folder; what it holds; and the state git gives it.
    func testEachRowSaysWhatItsWorkTreeHolds() throws {
        let linked = try folder("cart")
        let list = [worktree(repo.path, branch: "refs/heads/main"),
                    worktree(linked, branch: "refs/heads/feature/cart", head: Self.commit),
                    worktree(try folder("det"), head: Self.commit),
                    worktree(try folder("usb"), branch: "refs/heads/usb", locked: "on a USB stick"),
                    worktree(base.appendingPathComponent("gone").path, branch: "refs/heads/gone",
                             prunable: "gitdir file points to non-existent location")]
        // Read in English, whatever language this Mac is in: the words the window shows are the app's own.
        let entries = Localization.speaking(chinese: false) { WorktreeEntry.list(list, of: repo) }

        XCTAssertEqual(entries[0].folder, (repo.path as NSString).abbreviatingWithTildeInPath)
        XCTAssertEqual(entries[0].branch, "main")
        XCTAssertEqual(entries[0].head, "0123456")
        XCTAssertEqual(entries[1].branch, "feature/cart")
        XCTAssertEqual(entries[2].branch, "detached", "no branch: the hash beside it says which commit")
        XCTAssertEqual(entries[2].head, "0123456")

        let labels = Localization.speaking(chinese: false) { entries.map(\.state) }
        XCTAssertEqual(labels[0], "Main work tree")
        XCTAssertEqual(labels[1], "Linked work tree")
        XCTAssertEqual(labels[3], "Locked · on a USB stick", "locked, with git's reason")
        XCTAssertEqual(labels[4], "Prunable · gitdir file points to non-existent location")

        // Every string in the window is bilingual.
        let chinese = Localization.speaking(chinese: true) { entries.map(\.state) }
        XCTAssertEqual(chinese[0], "主 worktree")
        XCTAssertEqual(chinese[1], "链接的 worktree")
        XCTAssertEqual(chinese[3], "已锁定 · on a USB stick")
        XCTAssertTrue(chinese[4].hasPrefix("可清理 · "))
    }

    // MARK: What may be done

    /// The repository's own work tree is the repository: git cannot remove it, and neither can the window.
    func testTheMainWorkTreeIsNeverRemoved() throws {
        let entries = WorktreeEntry.list([worktree(repo.path, branch: "refs/heads/main"),
                                          worktree(try folder("cart"), branch: "refs/heads/feature/cart")], of: repo)
        let onMain = WorktreeOffers(entries: entries, selected: entries[0].id, isLocal: true, removable: true)
        XCTAssertFalse(onMain.canRemove, "not even when the list has it as a project")

        let onSecond = WorktreeOffers(entries: entries, selected: entries[1].id, isLocal: true, removable: true)
        XCTAssertTrue(onSecond.canRemove)

        // One the window has no project for, which is what Remove acts on: nothing to remove from here.
        let noProject = WorktreeOffers(entries: entries, selected: entries[1].id, isLocal: true, removable: false)
        XCTAssertFalse(noProject.canRemove)
    }

    /// Prune only with something to prune, Open only with a folder on this Mac to open, and nothing at all with no work
    /// tree picked.
    func testWhatTheWindowOffersForWhatIsPicked() throws {
        let entries = WorktreeEntry.list([worktree(repo.path, branch: "refs/heads/main"),
                                          worktree(try folder("cart"), branch: "refs/heads/feature/cart"),
                                          worktree(base.appendingPathComponent("gone").path, branch: "refs/heads/gone",
                                                   prunable: "gitdir file points to non-existent location")], of: repo)

        let picked = WorktreeOffers(entries: entries, selected: entries[1].id, isLocal: true, removable: true)
        XCTAssertTrue(picked.canOpen)
        XCTAssertTrue(picked.canCopyPath)
        XCTAssertTrue(picked.canNew)
        XCTAssertTrue(picked.canPrune, "git has one whose folder is gone")
        XCTAssertTrue(picked.canRemove)

        // Nothing picked yet: what needs a work tree is off, and a new one can still be made.
        let none = WorktreeOffers(entries: entries, selected: nil, isLocal: true, removable: false)
        XCTAssertFalse(none.canOpen)
        XCTAssertFalse(none.canCopyPath)
        XCTAssertFalse(none.canRemove)
        XCTAssertTrue(none.canNew)
        XCTAssertTrue(none.canPrune)

        // The prunable one has no folder: it is pruned, not opened or removed.
        let gone = WorktreeOffers(entries: entries, selected: entries[2].id, isLocal: true, removable: false)
        XCTAssertFalse(gone.canOpen)
        XCTAssertTrue(gone.canCopyPath, "its path can still be copied")
        XCTAssertFalse(gone.canRemove)
        XCTAssertTrue(gone.canPrune)

        // A repository on another computer: its folders are not this Mac's, so no folder is asked for a new work tree.
        let elsewhere = WorktreeOffers(entries: entries, selected: entries[0].id, isLocal: false, removable: false)
        XCTAssertFalse(elsewhere.canNew)

        // Nothing prunable in the list: nothing for Prune to do.
        let clean = WorktreeOffers(entries: Array(entries.prefix(2)), selected: entries[0].id, isLocal: true, removable: false)
        XCTAssertFalse(clean.canPrune)
    }
}
