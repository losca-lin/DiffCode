import SwiftUI
import XCTest
@testable import DifKit

/// The files of a comparison that one person changed (#213).
final class ChangeAuthorsTests: XCTestCase {
    private var root: URL!
    private var store: AppStore!
    private var shop: Project!

    /// "feature" forked from main: Lin changed two files, one of them renamed by Ada since; a squash of Ada's names Lin and
    /// Grace; what Grace added alone was taken out again. main went on with a commit of Max's.
    @MainActor override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("diffcode-who-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for line in [["init", "-q", "-b", "main"], ["config", "user.name", "Test Author"], ["config", "user.email", "test@example.com"],
                     ["config", "commit.gpgsign", "false"]] { try await git(line) }
        let long = (1...30).map { "line \($0)\n" }.joined()
        for name in ["cart.txt", "old.txt", "search.txt", "main.txt", "价格 表.txt"] { try write(name, long) }
        try await commit("Ada <ada@example.com>", "base")
        try await git(["checkout", "-q", "-b", "feature"])
        try write("cart.txt", long + "lin\n")
        try write("old.txt", long + "lin\n")
        try await commit("Lin <lin@example.com>", "Cart")
        try await git(["mv", "old.txt", "new.txt"])
        try await commit("Ada <ada@example.com>", "Rename")
        try write("gone.txt", "grace\n")
        try await commit("Grace <grace@example.com>", "Try")
        try await git(["rm", "-q", "gone.txt"])
        try await commit("Ada <ada@example.com>", "Drop")
        try write("search.txt", long + "all\n")
        try write("价格 表.txt", long + "all\n")
        try await commit("Ada <ada@example.com>", "Search (#7)\n\n* one\n\nCo-authored-by: Lin <LIN@work.example>\nco-authored-by: Grace <grace@example.com>")
        try await git(["checkout", "-q", "main"])
        try write("main.txt", long + "max\n")
        try await commit("Max <max@example.com>", "On main")
        try await git(["checkout", "-q", "feature"])
        store = AppStore(single: SingleRepository(folder: root, roots: [], inRepository: true))
        shop = Project(url: root)
        store.viewer.attach(CodeScrollContainer(frame: NSRect(x: 0, y: 0, width: 900, height: 400)))
        store.addInstalled(shop)
        store.select(shop)
        try await waitUntil("the status") { self.shop.hasLoaded && !self.shop.isBeingRead }
    }

    @MainActor override func tearDown() async throws {
        shop.stopWatching()
        store.closeDown()
        (store, shop) = (nil, nil)
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult private func git(_ arguments: [String]) async throws -> String {
        String(decoding: try await Git.run(arguments, in: root), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func write(_ file: String, _ text: String) throws {
        try text.write(to: root.appendingPathComponent(file), atomically: true, encoding: .utf8)
    }

    private func commit(_ author: String, _ message: String) async throws {
        try await git(["add", "-A"])
        try await git(["commit", "-q", "--author=" + author, "-m", message])
    }

    @MainActor private func waitUntil(_ what: String, _ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("timed out: \(what)", file: file, line: line)
    }

    @MainActor private var who: [String] { shop.comparedAuthors.map { "\($0.name) \($0.commits)" } }
    @MainActor private var shown: [String] { shop.comparedInOrder(flat: true).map(\.path) }

    /// The two branches compared, in one of the two ways.
    @MainActor private func compare(_ left: String, _ right: String, fork: Bool) async throws {
        let refs = try await Git.refs(in: root)
        let (a, b) = (try XCTUnwrap(refs.first { $0.name.hasSuffix("/" + left) }), try XCTUnwrap(refs.first { $0.name.hasSuffix("/" + right) }))
        store.compareRefs(a, b, forkPoint: fork, in: shop)
        try await waitUntil("who changed what") { self.shop.comparison?.other?.title == right && self.shop.compareWho != nil && !self.shop.compareChanges.isEmpty }
    }

    // MARK: What the commits say

    func testACommitsFilesAreItsAuthorsAndItsCoAuthors() async throws {
        let read = await Git.changeAuthors(["feature", "^main"], in: root)
        let found = try XCTUnwrap(read)
        let changes = ["cart.txt", "new.txt", "search.txt", "价格 表.txt"].map { FileChange(path: $0, kind: .modified) }
        XCTAssertEqual(found.authors(of: changes).map { "\($0.name) <\($0.email)> \($0.commits)" },
                       ["Lin <LIN@work.example> 4", "Ada <ada@example.com> 3", "Grace <grace@example.com> 2"])
        // Lin's old.txt is the one that is called new.txt now. Two addresses with one name are one person.
        let lin = LogAuthor(name: "Someone", email: "lin@EXAMPLE.com")
        XCTAssertEqual(found.files(of: lin, in: changes).map(\.path), changes.map(\.path))
        XCTAssertTrue(found.isSame(lin, LogAuthor(name: "Lin", email: "")))
        XCTAssertFalse(found.isSame(lin, LogAuthor(name: "Ada", email: "")))
        XCTAssertEqual(found.files(of: LogAuthor(name: "Max", email: "max@example.com"), in: changes), [], "main's commits are not the branch's")
        let none = await Git.changeAuthors(["nowhere"], in: root)
        XCTAssertNil(none)
    }

    func testCoAuthorsAreReadFromTheirLines() {
        let message = """
        Closes the cart

        Co-Authored-By:  Lin Wu <lin@example.com>\r
          co-authored-by: Ada
        See Co-authored-by: Nobody <no@example.com>
        Co-authored-by:
        Co-authored-by: <only@example.com>
        """
        XCTAssertEqual(ChangeAuthors.coAuthors(in: message).map { "\($0.name)|\($0.email)" }, ["Lin Wu|lin@example.com", "Ada|", "|only@example.com"])
    }

    /// A file renamed twice, changed under each name, and another that took its first name since.
    func testAFileIsFollowedThroughItsRenames() {
        func commit(_ name: String, _ files: String...) -> String {
            "\u{1}\(name)\u{2}\(name)@example.com\u{2}\u{3}\0\n" + files.map { $0 + "\0" }.joined()
        }
        // Newest first.
        let log = commit("Eve", "A\0a.txt") + commit("Dan", "R090\0b.txt\0c.txt") + commit("Cat", "M\0b.txt") + commit("Bob", "R100\0a.txt\0b.txt")
            + commit("Al", "M\0a.txt", "M\0x.txt") + commit("Zoe")
        let found = ChangeAuthors.parse(Data(log.utf8))
        let changes = [FileChange(path: "a.txt", kind: .modified), FileChange(path: "c.txt", kind: .added), FileChange(path: "x.txt", kind: .modified)]
        XCTAssertEqual(found.authors(of: changes).map { "\($0.name) \($0.commits)" }, ["Al 2", "Eve 1", "Dan 1", "Cat 1", "Bob 1"])
        XCTAssertEqual(found.files(of: LogAuthor(name: "Al", email: ""), in: changes).map(\.path), ["c.txt", "x.txt"])
        // Where only the comparison takes it for a rename: by the name it had.
        let moved = FileChange(path: "elsewhere.txt", oldPath: "x.txt", kind: .renamed)
        XCTAssertEqual(found.files(of: LogAuthor(name: "Al", email: ""), in: [moved]), [moved])
    }

    // MARK: In the list

    @MainActor func testOnePersonsFilesAloneAreListed() async throws {
        try await compare("main", "feature", fork: true)
        XCTAssertEqual(who, ["Lin 4", "Ada 3", "Grace 2"])
        XCTAssertTrue(shop.offersComparedAuthors)
        XCTAssertNil(shop.meInComparison, "none of the commits is mine")
        let menu = LogAuthorMenu.menu(comparedIn: shop) { self.store.showCompared(by: $0, in: self.shop) }
        XCTAssertEqual(menu.items.map(\.title), [L("All Authors", "所有作者"), "", "Lin  ·  4", "Ada  ·  3", "Grace  ·  2"])
        XCTAssertEqual(menu.items.map(\.state), [.on, .off, .off, .off, .off])

        // The file on screen is not one of Grace's: the first of those is shown.
        try await waitUntil("a file on screen") { self.shop.compareSelectedID != nil }
        shop.compareSelectedID = "f:cart.txt"
        let version = shop.comparedVersion
        _ = menu.items[4].target?.perform(menu.items[4].action, with: menu.items[4])
        XCTAssertEqual(shown, ["search.txt", "价格 表.txt"])
        XCTAssertEqual(shop.compareSelectedID, "f:search.txt")
        XCTAssertEqual(store.viewer.request?.path, "search.txt")
        XCTAssertNotEqual(shop.comparedVersion, version, "the rows are made again")
        XCTAssertEqual(LogAuthorMenu.menu(comparedIn: shop) { _ in }.items.map(\.state), [.off, .off, .off, .off, .on])
        XCTAssertEqual(shop.compareChanges.count, 4, "the comparison itself is whole")
        // Next File stays among them, and so does what is typed over the list.
        XCTAssertEqual(store.peekFile(1), "价格 表.txt")
        XCTAssertNil(store.peekFile(-1))
        shop.filter = "价格"
        XCTAssertEqual(shown, ["价格 表.txt"])
        shop.filter = ""
        // Ada's have the file on screen.
        store.showCompared(by: shop.comparedAuthors[1], in: shop)
        XCTAssertEqual(shown, ["new.txt", "search.txt", "价格 表.txt"])
        XCTAssertEqual(shop.compareSelectedID, "f:search.txt")
        store.showCompared(by: nil, in: shop)
        XCTAssertEqual(shown.count, 4)

        // Another comparison starts with everyone's.
        store.showCompared(by: shop.comparedAuthors[1], in: shop)
        try await compare("feature", "main", fork: true)
        XCTAssertNil(shop.compareAuthor)
        XCTAssertEqual(who, ["Max 1"])
        XCTAssertFalse(shop.offersComparedAuthors, "there is no choice")
        store.endComparison(in: shop)
        XCTAssertNil(shop.compareWho)
        XCTAssertEqual(shown, [])
    }

    /// Both branches' own commits make a difference where they are compared as they are.
    @MainActor func testTheOtherSidesCommitsCountWhereTheyMakeADifference() async throws {
        try await compare("main", "feature", fork: false)
        XCTAssertEqual(who, ["Lin 4", "Ada 3", "Grace 2", "Max 1"])
        store.showCompared(by: shop.comparedAuthors[3], in: shop)
        XCTAssertEqual(shown, ["main.txt"])
        // The other way round they are the same files, of the same person.
        store.swapComparison(in: shop)
        try await waitUntil("the other way round") { self.shop.comparison?.other?.title == "main" && !self.shop.compareChanges.isEmpty && self.shop.compareWho != nil }
        XCTAssertEqual(shown, ["main.txt"])
    }

    /// What is not committed is of whoever commits here.
    @MainActor func testChangesNotCommittedAreMine() async throws {
        try write("cart.txt", "mine\n")
        try write("mine.txt", "mine\n")
        shop.refresh()
        try await waitUntil("the change") { self.shop.status.changes.count == 2 }
        store.compare(with: "refs/heads/main", title: "main", forkPoint: true)
        try await waitUntil("who changed what") { self.shop.compareWho != nil && self.shop.compareChanges.count == 5 }
        XCTAssertEqual(who, ["Lin 4", "Ada 3", "Grace 2", "Test Author 2"])
        XCTAssertEqual(shop.meInComparison?.name, "Test Author")
        XCTAssertEqual(LogAuthorMenu.menu(comparedIn: shop) { _ in }.items.map(\.title).prefix(4),
                       [L("All Authors", "所有作者"), "", L("Me (Test Author)", "我（Test Author）"), ""])
        store.showCompared(by: shop.meInComparison, in: shop)
        XCTAssertEqual(shown, ["cart.txt", "mine.txt"])
        // One more, while mine alone are listed: the list follows.
        try write("search.txt", "mine too\n")
        shop.refresh()
        try await waitUntil("the third") { self.shown == ["cart.txt", "search.txt", "mine.txt"] }
    }

    @MainActor func testWithVeryManyCommitsItIsReadOnceAskedFor() async throws {
        try await compare("main", "feature", fork: true)
        let comparison = try XCTUnwrap(shop.comparison), many = CompareCounts(newer: Project.commitsReadUnasked + 1, older: 0)
        let known = await shop.whoChanged(comparison, many)
        XCTAssertNotNil(known, "these were read already")
        shop.compareWhoRead = nil
        let unasked = await shop.whoChanged(comparison, many)
        XCTAssertNil(unasked)
        shop.setWhoChanged(unasked)
        XCTAssertTrue(shop.offersComparedAuthors, "the button is there to ask")
        XCTAssertEqual(LogAuthorMenu.menu(comparedIn: shop) { _ in }.items.last?.title, L("Reading the authors…", "正在读取作者…"))
        // The other side's commits do not count from where the two forked.
        let few = await shop.whoChanged(comparison, CompareCounts(newer: 2, older: many.newer))
        XCTAssertNotNil(few)
        shop.compareWhoRead = nil
        shop.compareWhoWaits = true
        store.askWhoChanged(in: shop)
        try await waitUntil("the answer") { self.shop.compareWho != nil }
        XCTAssertFalse(shop.compareWhoWaits)
        XCTAssertEqual(who.count, 3)
    }

    @MainActor func testAStashHasNoAuthorsToPick() async throws {
        try write("cart.txt", "mine\n")
        try await git(["stash"])
        let list = await Git.stashes(in: root)
        let stash = try XCTUnwrap(list.first)
        store.showStash(stash, in: shop)
        try await waitUntil("the stash") { !self.shop.compareChanges.isEmpty && !self.shop.isLoadingCompare }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(shop.offersComparedAuthors)
    }
}
