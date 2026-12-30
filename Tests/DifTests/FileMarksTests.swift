import XCTest
@testable import DifKit

/// Files the user marked (#221): flags in the lists, and the lists with those files alone. The same cases are in `file_marks.rs`.
@MainActor
final class FileMarksTests: XCTestCase {
    private let changes = [
        FileChange(path: "src/shop/Order.swift", kind: .modified),
        FileChange(path: "src/shop/cart/Cart.swift", kind: .modified),
        FileChange(path: "docs/guide.md", kind: .modified),
        FileChange(path: "Tests/Helpers/OrderTests.swift", kind: .modified),
        FileChange(path: "tools/run.sh", kind: .untracked),
        FileChange(path: "readme.md", kind: .modified),
    ]
    private var was = (flat: false, apart: false, marks: [String: Set<String>]())

    override func setUp() async throws {
        let settings = Settings.shared
        was = (settings.flatList, settings.filesApart, settings.fileMarks)
        (settings.flatList, settings.filesApart, settings.fileMarks) = (false, false, [:])
    }

    override func tearDown() async throws {
        let settings = Settings.shared
        (settings.flatList, settings.filesApart, settings.fileMarks) = was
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

    private func names(_ rows: [ChangeRow]) -> [String] { rows.compactMap { $0.file?.name } }
    private func id(_ path: String) -> String { ChangeRow.fileID(path) }

    func testTheChangesHoldTheMarkedFilesAlone() {
        let project = makeProject(), store = makeStore([project])
        func rows() -> [String] { names(store.changesListing(project).rows) }
        XCTAssertFalse(project.listsMarkedFiles, "no button before the first mark")
        project.selectedChangeID = id("readme.md")
        project.collapsed.insert("d:changes:src/shop")
        store.setMarked(true, [(project, ["src/shop/cart/Cart.swift", "tools/run.sh", "docs/guide.md"])])
        XCTAssertTrue(project.listsMarkedFiles)
        XCTAssertEqual(rows(), ["guide.md", "OrderTests.swift", "readme.md", "run.sh"], "a mark leaves the list as it is")
        XCTAssertEqual(store.changesListing(project).rows.filter { $0.isMarked(project.marks) }.compactMap { $0.file?.name }, ["guide.md", "run.sh"])
        let ticked = project.includedChanges.map(\.path)

        store.showOnlyMarked(true, in: project)
        XCTAssertEqual(rows(), ["guide.md", "Cart.swift", "run.sh"], "out of a folded folder")
        XCTAssertEqual(project.selectedChangeID, id("docs/guide.md"), "the one picked is not among them")
        XCTAssertEqual(project.selectedChangeIDs, [id("docs/guide.md")])
        XCTAssertEqual(project.includedChanges.map(\.path), ticked, "a commit takes what it took")
        XCTAssertEqual(store.visibleChanges(in: project).count, 3, "a tick of the list's heading takes no more")
        // The words typed over the list look among them.
        project.filter = "sh"
        XCTAssertEqual(rows(), ["Cart.swift", "run.sh"])
        project.filter = ""

        // A mark taken off: the file leaves the list, and the highlight goes on to the next one, or back from the last.
        project.selectedChangeID = id("src/shop/cart/Cart.swift")
        store.setMarked(false, [(project, ["src/shop/cart/Cart.swift"])])
        XCTAssertEqual(rows(), ["guide.md", "run.sh"])
        XCTAssertEqual(project.selectedChangeID, id("tools/run.sh"))
        store.setMarked(false, [(project, ["tools/run.sh"])])
        XCTAssertEqual(project.selectedChangeID, id("docs/guide.md"))
        // The last one: every file is back, folded as they were, and the next mark leaves them there.
        store.setMarked(false, [(project, ["docs/guide.md"])])
        XCTAssertEqual(rows(), ["guide.md", "OrderTests.swift", "readme.md", "run.sh"])
        XCTAssertEqual(project.selectedChangeID, id("docs/guide.md"))
        store.setMarked(true, [(project, ["readme.md"])])
        XCTAssertEqual(rows().count, 4)
        XCTAssertFalse(project.onlyMarked)
        XCTAssertEqual(Settings.shared.fileMarks, [project.key: ["readme.md"]], "no line left for a project without marks")
    }

    func testFilesSetApartAreShownToo() {
        Settings.shared.filesApart = true
        let project = makeProject(apart: true), store = makeStore([project])
        store.setMarked(true, [(project, ["Tests/Helpers/OrderTests.swift"])])
        XCTAssertFalse(names(store.changesListing(project).rows).contains("OrderTests.swift"))
        store.showOnlyMarked(true, in: project)
        XCTAssertEqual(names(store.changesListing(project).rows), ["OrderTests.swift"])
        XCTAssertEqual(project.selectedChangeID, id("Tests/Helpers/OrderTests.swift"))
        store.showOnlyMarked(false, in: project)
        XCTAssertFalse(names(store.changesListing(project).rows).contains("OrderTests.swift"), "folded away again")
    }

    func testAComparisonHasItsOwnFiles() {
        let project = makeProject(), store = makeStore([project])
        store.setMarked(true, [(project, ["docs/guide.md"])])
        store.showOnlyMarked(true, in: project)
        project.comparison = Comparison(target: "main", title: "main", forkPoint: false, base: "0000000")
        project.compareChanges = [changes[0], changes[1], changes[5]]
        XCTAssertFalse(project.listsMarkedFiles || project.showsOnlyMarked, "none of its files is marked")
        XCTAssertEqual(names(store.comparedListing(project).rows).count, 3)
        store.setMarked(true, [(project, ["readme.md"])])
        XCTAssertEqual(names(store.comparedListing(project).rows).count, 3, "only the button leaves files out")
        store.showOnlyMarked(true, in: project)
        XCTAssertEqual(names(store.comparedListing(project).rows), ["readme.md"])
        XCTAssertEqual(project.compareSelectedID, id("readme.md"))
        XCTAssertEqual(project.comparedInOrder(flat: false).map(\.path), ["readme.md"], "the next file is looked for among them too")
        store.showOnlyMarked(false, in: project)
        XCTAssertEqual(names(store.comparedListing(project).rows).count, 3)
    }

    func testAGroupHasThoseOfEachRepository() {
        let shop = makeProject(), web = makeProject("web"), store = makeStore([shop, web])
        let folder = URL(fileURLWithPath: "/nonexistent-dif").projectKey
        store.projectGroups = [folder]
        store.selectedGroup = folder
        let members = store.groupProjects(folder)
        func rows() -> [String] { names(store.groupListing(folder, members).rows) }
        store.setMarked(true, [(web, ["readme.md", "docs/guide.md"])])
        XCTAssertTrue(store.listsMarkedFiles(members))
        store.showOnlyMarkedInGroup(true)
        XCTAssertEqual(rows(), ["guide.md", "readme.md"], "the same files of the other one are not marked")
        // The ticks of its folders and headings are those of the files under them, one of the two left out here.
        web.commitOverrides["readme.md"] = false
        let listing = store.groupListing(folder, members)
        XCTAssertEqual(listing.rows.map { store.groupInclusion($0, members: members, listing) }, [.mixed, .on, .on, .off],
                       "the repository, docs, guide.md, readme.md")
        XCTAssertEqual(store.groupSelection, GroupChangeTree.id(web.id, id("docs/guide.md")))
        XCTAssertEqual(store.selectedProjectID, web.id)
        store.setMarked(true, [(shop, ["tools/run.sh"])])
        XCTAssertEqual(rows(), ["run.sh", "guide.md", "readme.md"])
        store.setMarked(false, [(web, ["readme.md", "docs/guide.md"])])
        XCTAssertEqual(store.groupSelection, GroupChangeTree.id(shop.id, id("tools/run.sh")))
        store.setMarked(false, [(shop, ["tools/run.sh"])])
        XCTAssertEqual(rows().count, 12)
        store.setMarked(true, [(shop, ["tools/run.sh"])])
        XCTAssertEqual(rows().count, 12)
    }

    func testTheMarkedFilesAndTheConflictsTakeTurns() {
        let project = makeProject(), store = makeStore([project])
        project.status = RepoStatus(changes: changes + [FileChange(path: "src/shop/Price.swift", kind: .conflicted)])
        func rows() -> [String] { names(store.changesListing(project).rows) }
        store.setMarked(true, [(project, ["readme.md"])])
        store.showOnlyMarked(true, in: project)
        XCTAssertEqual(rows(), ["readme.md"])
        store.showOnlyConflicts(true, in: project)
        XCTAssertEqual(rows(), ["Price.swift"], "together they would leave nothing")
        XCTAssertEqual(project.selectedChangeID, id("src/shop/Price.swift"))
        store.showOnlyMarked(true, in: project)
        XCTAssertEqual(rows(), ["readme.md"])
        store.showOnlyMarked(false, in: project)
        XCTAssertEqual(rows().count, 7)
    }

    func testMarksAreKeptAndFollowFilesThatMove() {
        let project = makeProject(), store = makeStore([project])
        store.setMarked(true, [(project, ["src/shop/Order.swift", "src/shop/cart/Cart.swift", "数据 = 1.txt"])])
        store.moveMarks(in: project) { $0.hasPrefix("src/shop/") ? "src/pay/" + $0.dropFirst(9) : nil }
        XCTAssertEqual(project.marks, ["src/pay/Order.swift", "src/pay/cart/Cart.swift", "数据 = 1.txt"])
        // As the next launch reads them, and in another window: by the project, not by its place in the list.
        let defaults = ownDefaults()
        let first = Settings(defaults: defaults)
        first.fileMarks = Settings.shared.fileMarks
        first.save()
        XCTAssertEqual(Settings(defaults: defaults).fileMarks, [project.key: project.marks])
        XCTAssertEqual(makeProject().marks.count, 3)

        store.clearMarks(in: project)
        XCTAssertEqual(Settings.shared.fileMarks, [:])
        store.toastAction?.handler()
        XCTAssertEqual(project.marks.count, 3, "undone")
    }

    func testTheMenuSaysWhatItWillDo() {
        let project = makeProject(), store = makeStore([project])
        func menu(_ paths: [String]) -> NSMenu {
            let menu = NSMenu()
            store.addMarkItems(to: menu, paths, in: project)
            return menu
        }
        XCTAssertEqual(menu([]).items.count, 0)
        XCTAssertEqual(menu(["readme.md"]).items.map(\.title), [L("Flag", "标记")])
        store.setMarked(true, [(project, ["readme.md"])])
        XCTAssertEqual(menu(["readme.md"]).items.map(\.title), [L("Unflag", "取消标记")])
        XCTAssertEqual(menu(["readme.md", "docs/guide.md"]).items.map(\.title), [L("Flag 2 Files", "标记 2 个文件")], "until all of them are")
        store.setMarked(true, [(project, ["docs/guide.md"])])
        XCTAssertEqual(menu(["readme.md", "docs/guide.md"]).items.map(\.title), [L("Unflag 2 Files", "取消标记 2 个文件")])
        XCTAssertEqual(menu(["readme.md"]).items.map(\.title), [L("Unflag", "取消标记"), L("Unflag All 2 Files of This Project", "取消这个项目的全部文件标记（2 个）")])
        // The file's command, for a key of the user's own.
        XCTAssertNotNil(store.commands.first { $0.id == "file.mark" })
    }
}
