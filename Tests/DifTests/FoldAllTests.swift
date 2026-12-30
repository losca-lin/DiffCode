import XCTest
@testable import DifKit

/// The button that folds every folder of a list of changed files or opens them again, in each of the lists, and the files
/// of a commit in the Git graph, which are a tree or flat as everywhere else. The same cases are in `fold_all.rs`.
@MainActor
final class FoldAllTests: XCTestCase {
    private let changes = [
        FileChange(path: "src/shop/Order.swift", kind: .modified),
        FileChange(path: "src/shop/cart/Cart.swift", kind: .modified),
        FileChange(path: "docs/guide.md", kind: .modified),
        FileChange(path: "Tests/Helpers/OrderTests.swift", kind: .modified),
        FileChange(path: "tools/run.sh", kind: .untracked),
        FileChange(path: "readme.md", kind: .modified),
    ]
    private var was = (flat: false, apart: false, details: Settings.LogDetails.all)

    override func setUp() async throws {
        let settings = Settings.shared
        was = (settings.flatList, settings.filesApart, settings.logDetails)
        (settings.flatList, settings.filesApart, settings.logDetails) = (false, false, .all)
    }

    override func tearDown() async throws {
        let settings = Settings.shared
        (settings.flatList, settings.filesApart, settings.logDetails) = was
        settings.save()
    }

    private func makeProject(_ name: String = "shop", apart: Bool = false) -> Project {
        let project = Project(url: URL(fileURLWithPath: "/nonexistent-dif/\(name)"))
        project.status = RepoStatus(changes: changes)
        project.setsFilesApart = apart
        return project
    }

    /// A window of one folder, so nothing is saved to the user's list.
    private func makeStore(_ projects: [Project]) -> AppStore {
        let store = AppStore(single: SingleRepository(folder: URL(fileURLWithPath: "/nonexistent-dif"), roots: [], inRepository: false))
        store.projects = projects
        store.selectedProjectID = projects.first?.id
        return store
    }

    private func describe(_ rows: [ChangeRow]) -> [String] {
        rows.map { row in
            let mark = row.isExpanded ? "v" : ">"
            let label = switch row.kind {
            case .repository(let title, _, _): "\(mark) @\(title)"
            case .group(let title, let count): "\(mark) \(title) \(count)"
            case .directory(let name, let count): "\(mark) \(name)/ \(count)"
            case .file(let change): change.name
            }
            return String(repeating: "  ", count: row.depth) + label
        }
    }

    func testTheButtonFoldsWhileAFolderInSightIsOpen() {
        func all(_ folded: Set<String>, flat: Bool = false) -> FoldAll? {
            FoldAll(ChangeTree.rows(changes: changes, flat: flat, collapsed: folded, filter: "", splitUnversioned: true))
        }
        XCTAssertEqual(all([]), .fold)
        XCTAssertEqual(all(["d:changes:docs", "d:changes:Tests/Helpers", "d:unversioned:tools"]), .fold, "src is still open")
        // What is open inside a folded folder is not in sight.
        XCTAssertEqual(all(["d:changes:docs", "d:changes:Tests/Helpers", "d:changes:src/shop", "d:unversioned:tools"]), .open)
        XCTAssertNil(all([], flat: true), "no folder, no button")
        XCTAssertNil(all(["g:changes", "g:unversioned"]), "nor one in sight")
        XCTAssertNil(FoldAll([]))
    }

    func testTheChangesFoldToTheirTopFoldersAndOpenAgain() {
        let project = makeProject(apart: true), store = makeStore([project])
        func rows() -> [String] { describe(store.changesListing(project).rows) }
        XCTAssertEqual(store.listingOnScreen(project)?.foldAll, .fold)
        store.foldOrOpenAllOnScreen()
        XCTAssertEqual(rows(), ["v Changes 4", "  > docs/ 1", "  > src/shop/ 2", "  readme.md", "v Unversioned Files 1", "  > tools/ 1", "> Tests 1"])
        XCTAssertEqual(store.listingOnScreen(project)?.foldAll, .open)
        // One opened by hand shows its own folders folded, and the button folds again.
        project.fold("d:changes:src/shop", false, in: \.collapsed)
        XCTAssertEqual(Array(rows()[2...4]), ["  v src/shop/ 2", "    > cart/ 1", "    Order.swift"])
        XCTAssertEqual(store.listingOnScreen(project)?.foldAll, .fold)
        store.foldOrOpenAll(in: project)
        store.foldOrOpenAll(in: project)
        XCTAssertEqual(rows(), ["v Changes 4", "  v docs/ 1", "    guide.md", "  v src/shop/ 2", "    v cart/ 1", "      Cart.swift", "    Order.swift",
                                "  readme.md", "v Unversioned Files 1", "  v tools/ 1", "    run.sh", "> Tests 1"])
        XCTAssertEqual(project.collapsed, ChangeTree.apartHeaders, "the tests stay folded away")
        // Their folders fold with the others, for when they are opened.
        store.foldOrOpenAll(in: project)
        project.fold("g:tests", false, in: \.collapsed)
        XCTAssertEqual(Array(rows().suffix(2)), ["v Tests 1", "  > Tests/Helpers/ 1"])
        store.settings.flatList = true
        XCTAssertNil(store.listingOnScreen(project)?.foldAll)
        let folded = project.collapsed
        store.foldOrOpenAllOnScreen()
        XCTAssertEqual(project.collapsed, folded, "nothing to fold in a flat list")
    }

    func testASearchOpensWhatItFindsAndLeavesTheRestAsItWas() {
        let project = makeProject(), store = makeStore([project])
        func rows() -> [String] { describe(store.listingOnScreen(project)!.rows) }
        for _ in 0..<2 {
            project.fold("g:unversioned", true, in: project.comparison == nil ? \.collapsed : \.compareCollapsed)
            store.foldOrOpenAll(in: project)
            let folded = rows()
            XCTAssertEqual(folded.count, 6)
            project.filter = "r"
            XCTAssertFalse(rows().contains { $0.contains(">") }, "what is looked for is in sight")
            project.filter = "cart"
            XCTAssertEqual(rows(), ["v Changes 1", "  v src/shop/cart/ 1", "    Cart.swift"])
            // Folded meanwhile, for as long as something is typed.
            store.foldOrOpenAll(in: project)
            XCTAssertEqual(rows(), ["v Changes 1", "  > src/shop/cart/ 1"])
            project.filter = "car"
            XCTAssertEqual(rows(), ["v Changes 1", "  > src/shop/cart/ 1"])
            project.filter = " "
            XCTAssertEqual(rows(), folded, "nothing is typed")
            project.filter = "cart"
            XCTAssertEqual(rows().count, 3, "open again the next time")
            // The next file is in sight with the search and after it.
            project.fold("d:changes:src/shop/cart", true, in: \.collapsed, filter: project.fileFilter)
            let list = project.comparison == nil ? \Project.collapsed : \.compareCollapsed
            project.unfold(changes[1], in: list, apart: project.changesApart)
            XCTAssertEqual(rows().count, 3)
            project.filter = ""
            XCTAssertEqual(Array(rows()[2...4]), ["  v src/shop/ 2", "    v cart/ 1", "      Cart.swift"])
            // A comparison has the same filter over it, and folds of its own.
            project.comparison = Comparison(target: "main", title: "main", forkPoint: false, base: "0000000")
            project.compareChanges = changes
        }
    }

    func testAComparisonAndACommitHaveTheirOwn() {
        let project = makeProject(), store = makeStore([project])
        project.comparison = Comparison(target: "main", title: "main", forkPoint: false, base: "0000000")
        project.compareChanges = changes
        project.commitFiles = changes
        store.foldOrOpenAllOnScreen()
        XCTAssertEqual(describe(store.comparedListing(project).rows), ["v Changes 5", "  > docs/ 1", "  > src/shop/ 2", "  > Tests/Helpers/ 1", "  readme.md",
                                                                       "v Unversioned Files 1", "  > tools/ 1"])
        XCTAssertEqual(project.collapsed, ChangeTree.apartHeaders)
        project.tab = .log
        XCTAssertEqual(store.listingOnScreen(project)?.foldAll, .fold)
        store.foldOrOpenAllOnScreen()
        XCTAssertEqual(describe(store.commitListing(project).rows), ["> docs/ 1", "> src/shop/ 2", "> Tests/Helpers/ 1", "> tools/ 1", "readme.md"])
        store.settings.logDetails = .message
        XCTAssertNil(store.listingOnScreen(project), "no files, no button")
        store.settings.logDetails = .files
        store.foldOrOpenAllOnScreen()
        XCTAssertEqual(project.commitCollapsed, ChangeTree.apartHeaders)
    }

    func testAGroupFoldsToItsRepositories() {
        let shop = makeProject(apart: true), web = makeProject("web"), store = makeStore([shop, web])
        let folder = URL(fileURLWithPath: "/nonexistent-dif").projectKey
        store.projectGroups = [folder]
        store.selectedGroup = folder
        let members = store.groupProjects(folder)
        XCTAssertEqual(members.count, 2)
        func rows() -> [String] { describe(store.groupListing(folder, members).rows) }
        XCTAssertEqual(store.groupListing(folder, members).foldAll, .fold)
        shop.fold("d:changes:docs", true, in: \.collapsed)
        store.foldOrOpenAllOnScreen()
        XCTAssertEqual(rows(), ["> @shop", "> @web"])
        XCTAssertEqual(store.groupListing(folder, members).foldAll, .open)
        store.foldOrOpenAllOnScreen()
        XCTAssertEqual(shop.collapsed, ChangeTree.apartHeaders, "its folders open too, the tests stay away")
        XCTAssertEqual(Array(rows().prefix(3)), ["v @shop", "  v docs/ 1", "    guide.md"])
        // A search opens the repositories, and theirs: what is folded meanwhile is so for as long as it lasts.
        store.foldOrOpenAllOnScreen()
        store.groupFilter = "cart"
        XCTAssertEqual(rows(), ["v @shop", "  v src/shop/cart/ 1", "    Cart.swift", "v @web", "  v src/shop/cart/ 1", "    Cart.swift"])
        shop.fold("d:changes:src/shop/cart", true, in: \.collapsed, filter: store.groupFileFilter)
        store.foldOrOpenAllOnScreen()
        XCTAssertEqual(rows(), ["> @shop", "> @web"])
        store.foldOrOpenAllOnScreen()
        XCTAssertEqual(rows().count, 6)
        XCTAssertEqual(shop.collapsed, ChangeTree.apartHeaders)
        store.groupFilter = ""
        XCTAssertEqual(rows(), ["> @shop", "> @web"], "as they were")
        store.foldOrOpenAllOnScreen()
        // In a flat list there are the repositories still.
        store.settings.flatList = true
        store.foldOrOpenAllOnScreen()
        XCTAssertEqual(rows(), ["> @shop", "> @web"])
    }

    // MARK: The Git graph

    private func graphStore(_ files: [FileChange]? = nil) -> AppStore {
        let store = makeStore([])
        store.gitGraph.details = .init(hash: "abc", message: "Checkout", files: files ?? changes)
        return store
    }

    func testTheGraphsFilesAreATreeOrFlatAsTheOthers() throws {
        let store = graphStore(), details = try XCTUnwrap(store.gitGraph.details)
        func rows() -> [String] { describe(store.graphListing(details).rows) }
        XCTAssertEqual(rows(), ["v docs/ 1", "  guide.md", "v src/shop/ 2", "  v cart/ 1", "    Cart.swift", "  Order.swift", "v Tests/Helpers/ 1",
                                "  OrderTests.swift", "v tools/ 1", "  run.sh", "readme.md"])
        // The command goes to what is on screen.
        store.foldOrOpenAllOnScreen()
        XCTAssertEqual(store.gitGraph.folded, ChangeTree.apartHeaders)
        store.popup = .gitGraph
        store.foldOrOpenAllOnScreen()
        XCTAssertEqual(rows(), ["> docs/ 1", "> src/shop/ 2", "> Tests/Helpers/ 1", "> tools/ 1", "readme.md"])
        store.settings.filesApart = true
        XCTAssertEqual(rows().last, "> Tests 1")
        store.foldOrOpenAllInGraph()
        XCTAssertEqual(store.gitGraph.folded, ChangeTree.apartHeaders)
        store.toggleFlatList()
        XCTAssertEqual(rows(), ["Cart.swift", "guide.md", "Order.swift", "readme.md", "run.sh", "> Tests 1"])
        XCTAssertNil(store.graphListing(details).foldAll)
        // Another commit's are not those kept.
        store.gitGraph.details = .init(hash: "def", message: "Again", files: [changes[0]])
        XCTAssertEqual(describe(store.graphListing(try XCTUnwrap(store.gitGraph.details)).rows), ["Order.swift"])
    }

    /// A commit's files are dragged out as they are on disk now, those that still are; a folder's row, and the header of
    /// files set apart, stand for theirs.
    func testACommitsFilesCanBeDraggedOut() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("drag-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["src/shop/cart/Cart.swift", "src/shop/tests/OrderTests.swift", "readme.md"] {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("now\n".utf8).write(to: file)
        }
        // One was deleted by the commit, and one after it.
        let files = [FileChange(path: "src/shop/cart/Cart.swift", kind: .modified), FileChange(path: "src/shop/Order.swift", kind: .modified),
                     FileChange(path: "src/shop/tests/OrderTests.swift", kind: .added), FileChange(path: "readme.md", kind: .deleted)]
        let project = Project(url: root), store = makeStore([project])
        project.commitFiles = files
        store.gitGraph.prepare(for: project, takesKeyboard: false)
        store.gitGraph.details = .init(hash: "abc", message: "Orders", files: files)
        let details = try XCTUnwrap(store.gitGraph.details)
        func dragged(_ row: String) -> [[String]] {
            [project.commitURLs(of: row), store.graphURLs(of: row, in: details)].map { $0.map { String($0.path.dropFirst(root.path.count + 1)) } }
        }
        let cart = "src/shop/cart/Cart.swift", tests = "src/shop/tests/OrderTests.swift"
        XCTAssertEqual(dragged("f:" + cart), [[cart], [cart]])
        XCTAssertEqual(dragged("f:src/shop/Order.swift"), [[], []])
        XCTAssertEqual(dragged("f:readme.md"), [[], []])
        XCTAssertEqual(dragged("d:c:src/shop"), [[cart, tests], [cart, tests]])
        // Set apart, the tests are not in the folder's row.
        store.settings.filesApart = true
        project.setsFilesApart = true
        XCTAssertEqual(dragged("d:c:src/shop"), [[cart], [cart]])
        let header = try XCTUnwrap(store.commitListing(project).rows.first { $0.id.hasPrefix("g:") }?.id)
        XCTAssertEqual(dragged(header), [[tests], [tests]])
    }

    func testTheArrowKeysGoThroughTheGraphsFolders() throws {
        let store = graphStore(), graph = store.gitGraph, details = try XCTUnwrap(graph.details)
        func rows() -> [ChangeRow] { store.graphListing(details).rows }
        func row(_ id: String) throws -> ChangeRow { try XCTUnwrap(rows().first { $0.id == id }) }
        graph.foldKey(true, try row("f:src/shop/cart/Cart.swift"), in: rows())
        XCTAssertEqual(graph.pickedRow, "d:c:src/shop/cart")
        graph.foldKey(true, try row("d:c:src/shop/cart"), in: rows())
        XCTAssertTrue(graph.folded.contains("d:c:src/shop/cart"))
        graph.foldKey(true, try row("d:c:src/shop/cart"), in: rows())
        XCTAssertEqual(graph.pickedRow, "d:c:src/shop", "folded, it goes to the one it is in")
        graph.foldKey(false, try row("d:c:src/shop/cart"), in: rows())
        XCTAssertFalse(graph.folded.contains("d:c:src/shop/cart"))
        graph.foldKey(false, try row("d:c:src/shop/cart"), in: rows())
        XCTAssertFalse(graph.folded.contains("d:c:src/shop/cart"), "open already")
        graph.foldKey(true, try row("f:readme.md"), in: rows())
        XCTAssertEqual(graph.pickedRow, "d:c:src/shop", "a file at the top is in none")
    }

    func testAFileOnScreenIsInSightInTheGraph() {
        let store = graphStore(), graph = store.gitGraph
        store.settings.filesApart = true
        store.foldOrOpenAllInGraph()
        graph.pickedRow = "d:c:docs"
        graph.showOnScreen("f:src/shop/cart/Cart.swift")
        XCTAssertNil(graph.pickedRow)
        XCTAssertFalse(graph.folded.contains("d:c:src/shop") || graph.folded.contains("d:c:src/shop/cart"))
        XCTAssertTrue(graph.folded.contains("d:c:docs") && graph.folded.contains("g:tests"), "the others stay")
        graph.showOnScreen("f:Tests/Helpers/OrderTests.swift")
        XCTAssertFalse(graph.folded.contains("g:tests"))
        // The branches of the same commit come later; another commit starts anew.
        graph.pickedRow = "d:c:docs"
        graph.details?.branches = ["main"]
        XCTAssertEqual(graph.pickedRow, "d:c:docs")
        graph.details = .init(hash: "def", message: "", files: [])
        XCTAssertNil(graph.pickedRow)
    }

    // MARK: Two folders

    func testTwoComparedFoldersFoldToo() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("dif-fold-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let left = base.appendingPathComponent("left"), right = base.appendingPathComponent("right")
        for (side, text) in [(left, "one\n"), (right, "two\n")] {
            for path in ["src/a/one.txt", "src/b/two.txt", "top.txt"] {
                let file = side.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try text.write(to: file, atomically: true, encoding: .utf8)
            }
        }
        let store = AppStore(comparesFolders: true)
        defer { store.closeDown() }
        let folders = try XCTUnwrap(store.folders)
        XCTAssertNil(store.foldersListing(folders).foldAll)
        store.dropFolders([left, right], on: .left)
        for _ in 0..<500 where folders.outcome == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(store.foldersListing(folders).foldAll, .fold)
        store.foldOrOpenAllOnScreen()
        func ids() -> [String] { store.foldersListing(folders).rows.map(\.id) }
        XCTAssertEqual(ids(), ["g:differ", "d:differ:src", "f:top.txt"])
        folders.filter = "one"
        XCTAssertEqual(ids(), ["g:differ", "d:differ:src/a", "f:src/a/one.txt"], "a search opens them")
        store.foldOrOpenAllOnScreen()
        XCTAssertEqual(ids(), ["g:differ", "d:differ:src/a"])
        folders.filter = ""
        XCTAssertEqual(ids(), ["g:differ", "d:differ:src", "f:top.txt"], "as they were")
        store.foldOrOpenAllOnScreen()
        XCTAssertEqual(folders.collapsed, [])
    }
}
