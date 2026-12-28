import XCTest
@testable import DifKit

/// The tests of a list under a header of their own, folded: what the rows are, what a tick and Next File take, and when
/// they open. The same cases are in `tests_apart.rs`.
@MainActor
final class TestsApartTests: XCTestCase {
    private let changes = [
        FileChange(path: "src/Order.swift", kind: .modified),
        FileChange(path: "Tests/OrderTests.swift", kind: .modified),
        FileChange(path: "Tests/Helpers/Shop.swift", kind: .untracked),
        FileChange(path: "src/Cart.swift", kind: .modified),
        FileChange(path: "notes.txt", kind: .untracked),
    ]
    private var wasOn = false

    override func setUp() async throws { wasOn = Settings.shared.testsApart }

    override func tearDown() async throws {
        Settings.shared.testsApart = wasOn
        Settings.shared.save()
    }

    private func describe(_ rows: [ChangeRow]) -> [String] {
        rows.map { row in
            let label: String
            switch row.kind {
            case .repository(let title, _, let count): label = "@ \(title) \(count)"
            case .group(let title, let count): label = "\(row.isExpanded ? "v" : ">") \(title) \(count)"
            case .directory(let name, let count): label = "\(name)/ \(count)"
            case .file(let change): label = change.path + (change.stage == .staged ? " (staged)" : "")
            }
            return String(repeating: "  ", count: row.depth) + label
        }
    }

    private func makeProject(_ changes: [FileChange]? = nil, on: Bool = true, at path: String = "/nonexistent-dif/shop") -> Project {
        let project = Project(url: URL(fileURLWithPath: path))
        project.status = RepoStatus(changes: changes ?? self.changes)
        project.setsTestsApart = on
        return project
    }

    /// A window of one folder, so nothing is saved to the user's list.
    private func makeStore(_ projects: [Project]) -> AppStore {
        let store = AppStore(single: SingleRepository(folder: URL(fileURLWithPath: "/nonexistent-dif"), roots: [], inRepository: false))
        store.projects = projects
        store.selectedProjectID = projects.first?.id
        return store
    }

    private func rows(_ project: Project) -> [String] {
        let part = project.changesPart
        return describe(ChangeTree.rows(changes: project.shown, flat: false, collapsed: part.collapsed, filter: project.filter, splitUnversioned: true,
                                        testsApart: part.testsApart))
    }

    private func path(_ id: String?) -> String? { id.map(ChangeRow.path(ofFileID:)) }

    // MARK: Rows

    func testTheTestsComeLastAndFolded() {
        let project = makeProject()
        XCTAssertEqual(rows(project), ["v Changes 2", "  src/ 2", "    src/Cart.swift", "    src/Order.swift",
                                       "v Unversioned Files 1", "  notes.txt", "> Tests 2"])
        project.fold("g:tests", false, in: \.collapsed)
        XCTAssertEqual(Array(rows(project).suffix(5)), ["v Tests 2", "  Tests/ 2", "    Helpers/ 1", "      Tests/Helpers/Shop.swift",
                                                        "    Tests/OrderTests.swift"])
    }

    func testAListOfOneKindIsLeftAsItIs() {
        XCTAssertEqual(rows(makeProject([changes[0], changes[3]])).first, "v Changes 2")
        let tests = makeProject([changes[1], changes[2]])
        XCTAssertEqual(rows(tests).first, "v Changes 1")
        XCTAssertFalse(tests.showsMixedTests, "no button either")
        XCTAssertTrue(makeProject().showsMixedTests)
        XCTAssertEqual(rows(makeProject(on: false)).first, "v Changes 3")
        XCTAssertTrue(makeProject(on: false).showsMixedTests, "the button is what turns it on")
        XCTAssertEqual(makeProject(on: false).changesInOrder(flat: true).count, 5, "none is hidden, and Next File goes to each")
    }

    func testATestInConflictStaysAmongTheChanges() {
        let project = makeProject(changes + [FileChange(path: "Tests/CartTests.swift", kind: .conflicted)])
        XCTAssertEqual(rows(project).first, "v Changes 3")
        XCTAssertTrue(rows(project).contains("    Tests/CartTests.swift") || rows(project).contains("  Tests/CartTests.swift"))
        project.onlyConflicts = true
        XCTAssertFalse(project.showsMixedTests, "nothing to set apart among conflicts")
    }

    /// In the staging-area mode a commit takes what is under Staged, so each half keeps its own tests.
    func testEachListOfTheStagingAreaHasItsTestsAtItsEnd() {
        func staged(_ path: String, _ stage: FileChange.Stage, _ kind: FileChange.Kind = .modified) -> FileChange {
            var change = FileChange(path: path, kind: kind)
            change.stage = stage
            return change
        }
        let list = [staged("a.swift", .staged), staged("aTests.swift", .staged), staged("bTests.swift", .staged), staged("b.swift", .unstaged),
                    staged("bTests.swift", .unstaged), staged("cTests.swift", .unstaged, .untracked)]
        func shown(_ folded: Set<String>) -> [String] {
            describe(ChangeTree.rows(changes: list, flat: true, collapsed: folded, filter: "", splitUnversioned: true, testsApart: true))
        }
        XCTAssertEqual(shown(ChangeTree.testHeaders), ["v Staged 3", "  a.swift (staged)", "  > Tests 2", "v Unstaged 2", "  b.swift", "  > Tests 1",
                                                       "v Unversioned Files 1", "  > Tests 1"])
        XCTAssertEqual(Array(shown([]).prefix(5)), ["v Staged 3", "  a.swift (staged)", "  v Tests 2", "    aTests.swift (staged)", "    bTests.swift (staged)"])
        func files(_ row: String) -> [String] {
            ChangeTree.files(for: [row], in: list, testsApart: true).map { ($0.stage == .staged ? "+" : "") + $0.path }
        }
        XCTAssertEqual(files("g:staged"), ["+a.swift", "+aTests.swift", "+bTests.swift"], "with its tests: they are staged too")
        XCTAssertEqual(files("g:staged.tests"), ["+aTests.swift", "+bTests.swift"])
        XCTAssertEqual(files("g:changes"), ["b.swift", "bTests.swift"])
        XCTAssertEqual(files("g:unversioned.tests"), ["cTests.swift"])
    }

    /// What is under each header and folder is found the same way for its tick as for the commands.
    func testTheTickOfEveryRowIsOfTheFilesTheCommandsTake() {
        var list = changes
        func check(line: UInt = #line) {
            // Only the list of changes has halves, and it is split.
            for (filter, split) in [("", true), ("order", true), ("", false), ("order", false)] where split || list[0].stage == nil {
                let rows = ChangeTree.rows(changes: list, flat: false, collapsed: [], filter: filter, splitUnversioned: split, testsApart: true)
                let places = FilesByPlace(changes: list, filter: filter, split: split, testsApart: true)
                let shown = list.filter { ChangeTree.passes($0, filter, from: "") }
                XCTAssertEqual(rows.compactMap(\.file).count, shown.count, line: line)
                XCTAssertEqual(places.files(under: nil).count, shown.count, line: line)
                for row in rows where row.file == nil {
                    let found = places.files(under: row.id).map { ChangeRow.fileID($0) }.sorted()
                    XCTAssertEqual(found, ChangeTree.files(for: [row.id], in: shown, testsApart: true).map { ChangeRow.fileID($0) }.sorted(),
                                   "\(row.id) with “\(filter)”", line: line)
                    guard case .group(_, let count) = row.kind else { continue }
                    XCTAssertEqual(found.count, count, "\(row.id) with “\(filter)”", line: line)
                }
            }
        }
        check()
        for index in list.indices { list[index].stage = index < 2 ? .staged : .unstaged }
        var half = changes[1]
        half.stage = .unstaged
        list.append(half)
        check()
    }

    func testACommitsFilesHaveThemToo() {
        let project = makeProject()
        project.tab = .log
        project.commitFiles = [changes[0], changes[1]]
        let part = project.commitPart
        XCTAssertTrue(part.testsApart)
        XCTAssertEqual(describe(ChangeTree.rows(changes: project.commitFiles, flat: true, collapsed: part.collapsed, filter: "", splitUnversioned: false,
                                                testsApart: true)), ["src/Order.swift", "> Tests 1"])
        XCTAssertTrue(project.showsMixedTests)
        XCTAssertEqual(project.commitFilesInOrder(flat: true).map(\.path), ["src/Order.swift"])
        // A folder of the program's files has none of the tests, though a test is in a folder of the same name.
        XCTAssertEqual(ChangeTree.files(for: ["d:c:Tests"], in: changes, testsApart: true), [])
        XCTAssertEqual(ChangeTree.files(for: ["d:tests:Tests"], in: changes, testsApart: true).count, 2)
    }

    // MARK: Going through the files

    func testNextFilePassesTheFoldedTestsBy() {
        let project = makeProject(), store = makeStore([project])
        var visited: [String] = []
        while store.stepFile(1), visited.count < 10 { visited.append(path(project.selectedChangeID)!) }
        XCTAssertEqual(visited, ["src/Cart.swift", "src/Order.swift", "notes.txt"])
        XCTAssertTrue(project.collapsed.contains("g:tests"), "still folded")
        project.fold("g:tests", false, in: \.collapsed)
        XCTAssertEqual(store.peekFile(1), "Tests/Helpers/Shop.swift")
    }

    /// Folded away with one of them on screen: from there the files before it are a step back.
    func testFromAFoldedTestTheWayBackIsTheOneBeforeIt() {
        let project = makeProject(), store = makeStore([project])
        project.selectedChangeID = "f:Tests/OrderTests.swift"
        XCTAssertNil(store.peekFile(1))
        XCTAssertEqual(store.peekFile(-1), "notes.txt")
    }

    func testAComparisonGoesThroughItsFilesTheSameWay() {
        let project = makeProject(), store = makeStore([project])
        project.comparison = Comparison(target: "main", title: "main", forkPoint: false, base: "0000000")
        project.compareChanges = [changes[1], changes[0]]
        XCTAssertEqual(store.peekFile(1), "src/Order.swift")
        XCTAssertTrue(store.stepFile(1))
        XCTAssertNil(store.peekFile(1))
        XCTAssertTrue(project.showsMixedTests)
    }

    // MARK: Opening and folding

    func testATestGoneToOpensTheirHeaderAndNoOtherFileDoes() {
        let project = makeProject(), store = makeStore([project])
        project.collapsed.insert("d:changes:src")
        store.markInChanges("src/Order.swift", in: project)
        XCTAssertEqual(project.collapsed, ChangeTree.testHeaders)
        store.markInChanges("Tests/OrderTests.swift", in: project)
        XCTAssertFalse(project.collapsed.contains("g:tests"))
    }

    func testWhatIsTypedIsLookedForInTheTestsToo() {
        let project = makeProject()
        project.filter = "order"
        XCTAssertEqual(rows(project), ["v Changes 1", "  src/ 1", "    src/Order.swift", "v Tests 1", "  Tests/ 1", "    Tests/OrderTests.swift"])
        XCTAssertEqual(project.changesInOrder(flat: false).count, 2)
        // Folded meanwhile, they stay so while it is typed.
        project.fold("g:tests", true, in: \.collapsed, filter: project.filter)
        project.filter = "orde"
        XCTAssertEqual(rows(project).last, "> Tests 1")
        project.filter = ""
        XCTAssertEqual(rows(project).last, "> Tests 2", "as they were before")
        project.filter = "order"
        XCTAssertEqual(rows(project).last, "    Tests/OrderTests.swift", "open again the next time")
        project.filter = "  "
        XCTAssertEqual(rows(project).last, "> Tests 2", "nothing is typed")
    }

    func testTurnedOnTheyAreFoldedInEveryList() {
        Settings.shared.testsApart = false
        let project = makeProject(on: false), store = makeStore([project])
        project.unfoldAll(in: \.collapsed)
        XCTAssertEqual(rows(project).first, "v Changes 3")
        store.toggleTestsApart()
        XCTAssertEqual(rows(project).last, "> Tests 2")
        XCTAssertTrue(UserDefaults.standard.bool(forKey: "testsApart"), "and it is remembered")
        store.toggleTestsApart()
        XCTAssertEqual(rows(project).first, "v Changes 3")
    }

    // MARK: Several repositories

    func testAGroupsListHasThemUnderEachRepository() {
        let id = UUID(), other = UUID(), third = UUID()
        let members: [GroupChangeTree.Member] = [
            .init(id: id, title: "shop", branch: nil, changes: changes, collapsed: ChangeTree.testHeaders, testsApart: true),
            .init(id: other, title: "docs", branch: nil, changes: [changes[1]], collapsed: ChangeTree.testHeaders),
            .init(id: third, title: "site", branch: nil, changes: [changes[0], changes[1]], collapsed: ChangeTree.testHeaders, testsApart: true),
        ]
        XCTAssertEqual(describe(GroupChangeTree.rows(members: members, flat: true, folded: [], filter: "")),
                       ["@ shop 5", "  src/Cart.swift", "  src/Order.swift", "  v Unversioned Files 1", "    notes.txt", "  > Tests 2",
                        "@ docs 1", "  Tests/OrderTests.swift", "@ site 2", "  src/Order.swift", "  > Tests 1"])
        let files = GroupChangeTree.files(for: [GroupChangeTree.id(id, "g:tests")], in: members, filter: "")
        XCTAssertEqual(files.map { $0.files.map(\.path) }, [["Tests/OrderTests.swift", "Tests/Helpers/Shop.swift"]])
        func order(picked: String?) -> [String] {
            GroupChangeTree.orderedFiles(members: members, flat: true, filter: "", picked: picked).map(\.change.path)
        }
        XCTAssertEqual(order(picked: nil), ["src/Cart.swift", "src/Order.swift", "notes.txt", "Tests/OrderTests.swift", "src/Order.swift"])
        XCTAssertEqual(order(picked: GroupChangeTree.id(id, "f:Tests/Helpers/Shop.swift")).count, 6)
    }

    func testAGroupsFilterOpensThemInEachRepository() {
        let project = makeProject(), store = makeStore([project])
        XCTAssertEqual(store.groupMembers("/nonexistent-dif", projects: [project]).map(\.collapsed), [ChangeTree.testHeaders])
        store.groupFilter = "order"
        XCTAssertEqual(store.groupMembers("/nonexistent-dif", projects: [project]).map(\.collapsed), [[]])
        project.fold("g:tests", true, in: \.collapsed, filter: store.groupFilter)
        XCTAssertEqual(store.groupMembers("/nonexistent-dif", projects: [project]).map(\.collapsed), [["g:tests"]])
        store.groupFilter = ""
        XCTAssertEqual(project.testsFoldedInSearch, [])
    }
}
