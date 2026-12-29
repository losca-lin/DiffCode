import XCTest
@testable import DifKit

/// Files kept open in tabs above the viewer (#120): a pick in a list goes to the one preview tab, a double-click or
/// typing keeps it open, each project has its own tabs, and refreshes leave a kept tab alone. Against real repositories.
final class ViewerTabsTests: XCTestCase {
    private var root: URL!
    private var other: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let base = fm.temporaryDirectory.appendingPathComponent("dif-tabs-tests-\(UUID().uuidString)")
        root = base.appendingPathComponent("shop")
        other = base.appendingPathComponent("garden")
        for folder in [root!, other!] {
            try fm.createDirectory(at: folder.appendingPathComponent("cart"), withIntermediateDirectories: true)
            try fm.createDirectory(at: folder.appendingPathComponent("order"), withIntermediateDirectories: true)
            for args in [["init", "-q", "-b", "main"], ["config", "user.name", "Test Author"], ["config", "user.email", "test@example.com"],
                         ["config", "commit.gpgsign", "false"]] { try git(args, in: folder) }
            try write("a.txt", "one\n", in: folder)
            try write("b.txt", "two\n", in: folder)
            try write("notes.md", "# Notes\n", in: folder)
            try write("cart/Cart.kt", "class Cart\n", in: folder)
            try write("order/Cart.kt", "class OrderCart\n", in: folder)
            try git(["add", "-A"], in: folder)
            try git(["commit", "-q", "-m", "first"], in: folder)
            try write("a.txt", "one changed\n", in: folder)
            try write("b.txt", "two changed\n", in: folder)
        }
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root.deletingLastPathComponent())
    }

    private func write(_ path: String, _ text: String, in folder: URL) throws {
        try Data(text.utf8).write(to: folder.appendingPathComponent(path))
    }

    private func git(_ arguments: [String], in folder: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Git.executable)
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitToEnd()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    @MainActor private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("timed out", file: file, line: line)
    }

    @MainActor private func open(_ folder: URL) async throws -> (AppStore, Project) {
        let store = AppStore(single: SingleRepository(folder: folder, roots: [], inRepository: true))
        let project = Project(url: folder)
        store.addInstalled(project)
        store.select(project)
        try await waitUntil { project.hasLoaded && !project.isRefreshing }
        store.syncViewer()
        return (store, project)
    }

    /// A click on the file's row in the Changes list, as the list reports it.
    @MainActor private func pick(_ path: String, _ store: AppStore, _ project: Project) {
        project.selectedChangeID = ChangeRow.fileID(path)
        store.pickedInChanges(project)
        store.changeSelectionChanged(project)
    }

    /// The tabs as "~a.txt" (the preview tab) or "b.txt" (kept open), "*" before the one on screen.
    @MainActor private func tabs(_ project: Project) -> [String] {
        project.viewerTabs.map { ($0.id == project.activeTabID ? "*" : "") + ($0.pinned ? "" : "~") + $0.request.path }
    }

    @MainActor func testEachPickReplacesTheOnePreviewTab() async throws {
        let (store, project) = try await open(root)
        defer { project.stopWatching() }
        XCTAssertEqual(tabs(project), ["*~a.txt"], "the list's first change, in the preview tab")

        pick("b.txt", store, project)
        XCTAssertEqual(store.viewer.request?.path, "b.txt")
        XCTAssertEqual(tabs(project), ["*~b.txt"], "replaced, not added")

        // From the file tree, and from a search, the same.
        project.treeSelectedID = TreeRow.fileID("notes.md")
        store.treeSelectionChanged(project)
        XCTAssertEqual(tabs(project), ["*~notes.md"])
        store.openFile(in: project, path: "cart/Cart.kt", line: 1)
        XCTAssertEqual(tabs(project), ["*~cart/Cart.kt"])
        XCTAssertEqual(store.viewer.request?.path, "cart/Cart.kt")
    }

    @MainActor func testADoubleClickKeepsTheTabOpenAndTheNextPickGetsANewOne() async throws {
        let (store, project) = try await open(root)
        defer { project.stopWatching() }

        // A double-click on the row: the tab stays, the next pick opens a preview tab beside it.
        pick("a.txt", store, project)
        store.pinPreview()
        XCTAssertEqual(tabs(project), ["*a.txt"])
        pick("b.txt", store, project)
        XCTAssertEqual(tabs(project), ["a.txt", "*~b.txt"])

        // Picking a file a tab keeps open goes to that tab, and the preview tab keeps what it had.
        pick("a.txt", store, project)
        XCTAssertEqual(tabs(project), ["*a.txt", "~b.txt"])
        XCTAssertEqual(store.viewer.request?.path, "a.txt")

        // A double-click on the preview tab keeps it open too; the next pick makes a third.
        store.activateTab(project.viewerTabs[1].id, in: project)
        XCTAssertEqual(store.viewer.request?.path, "b.txt")
        store.pinTab(project.viewerTabs[1].id, in: project)
        XCTAssertEqual(tabs(project), ["a.txt", "*b.txt"])
        store.browse("notes.md", in: project, line: nil)
        XCTAssertEqual(tabs(project), ["a.txt", "b.txt", "*~notes.md"])

        // Making one the preview tab again takes the place of the preview tab there was.
        store.unpinTab(project.viewerTabs[0].id, in: project)
        XCTAssertEqual(tabs(project).sorted(), ["*~a.txt", "b.txt"].sorted())
    }

    @MainActor func testTypingInThePreviewTabKeepsItOpen() async throws {
        let (store, project) = try await open(root)
        defer { project.stopWatching() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let container = CodeScrollContainer(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        window.contentView = container
        store.viewer.attach(container)

        store.browse("cart/Cart.kt", in: project, line: nil)
        try await waitUntil { store.viewer.document != nil && !store.viewer.isLoading }
        XCTAssertEqual(tabs(project), ["*~cart/Cart.kt"])
        _ = try XCTUnwrap(store.viewer.editor, "a plain file can be typed in")
        container.canvas.placeCaret(line: 0)
        container.canvas.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(tabs(project), ["*cart/Cart.kt"], "the first edit keeps it")
        XCTAssertTrue(store.viewer.saveEdits())

        pick("a.txt", store, project)
        XCTAssertEqual(tabs(project), ["cart/Cart.kt", "*~a.txt"])
    }

    /// Picked again in the list, a file is where it was left (#217), F7 goes on from there, and typing where the caret was.
    /// F7 past the end of the file before it starts at its first change all the same, and so does a pick after a commit.
    @MainActor func testAFilePickedAgainIsWhereItWasLeft() async throws {
        let text = { (changed: Set<Int>) in (1...300).map { "line \($0)\(changed.contains($0) ? " changed" : "")\n" }.joined() }
        for path in ["a.txt", "b.txt"] { try write(path, text([]), in: root) }
        try git(["commit", "-q", "-a", "-m", "second"], in: root)
        for path in ["a.txt", "b.txt"] { try write(path, text([10, 150, 290]), in: root) }

        let (store, project) = try await open(root)
        defer { project.stopWatching() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let container = CodeScrollContainer(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        window.contentView = container
        let viewer = store.viewer
        viewer.attach(container)
        func show(_ path: String) async throws {
            pick(path, store, project)
            try await waitUntil { viewer.request?.path == path && viewer.document != nil && !viewer.isLoading }
        }
        func scroll(toRow row: Int) {
            container.scroll(toRow: row, fraction: 0, animated: false)
            container.onUserScroll?()
        }

        try await show("a.txt")
        XCTAssertEqual(viewer.focusedHunk, 0)
        XCTAssertEqual(container.topRow, 0)
        scroll(toRow: 200)
        container.canvas.placeCaret(line: 205, column: 3)
        let left = container.scrollOrigin
        XCTAssertGreaterThan(left.y, 1000)

        try await show("b.txt")
        XCTAssertEqual(container.topRow, 0, "shown for the first time: at its first change")
        XCTAssertEqual(viewer.focusedHunk, 0)
        scroll(toRow: 100)

        try await show("a.txt")
        XCTAssertEqual(container.scrollOrigin, left)
        XCTAssertEqual(container.canvas.editSelection?.head, TextPosition(row: 205, column: 3))
        viewer.stepDifference(1)
        XCTAssertEqual(viewer.focusedHunk, 2, "from what is on screen, as it was scrolled there by hand")

        // Left at a change F7 went to, it goes on from that one.
        try await show("b.txt")
        XCTAssertEqual(container.topRow, 100)
        try await show("a.txt")
        XCTAssertEqual(viewer.focusedHunk, 2)
        viewer.stepDifference(-1)
        XCTAssertEqual(viewer.focusedHunk, 1)
        viewer.stepDifference(1)

        // Past the last change to the next file: from its start, whatever was looked at in it before.
        viewer.stepDifference(1)
        viewer.stepDifference(1)
        try await waitUntil { viewer.request?.path == "b.txt" && !viewer.isLoading }
        XCTAssertEqual(viewer.focusedHunk, 0)
        XCTAssertEqual(container.topRow, 0)
        viewer.stepDifference(-1)
        viewer.stepDifference(-1)
        try await waitUntil { viewer.request?.path == "a.txt" && !viewer.isLoading }
        XCTAssertEqual(viewer.focusedHunk, 2, "and back to the last one")

        // Nothing on screen for a while, as in a project without changes.
        scroll(toRow: 120)
        viewer.clear()
        store.syncViewer()
        try await waitUntil { viewer.document != nil && !viewer.isLoading }
        XCTAssertEqual(viewer.request?.path, "a.txt")
        XCTAssertEqual(container.topRow, 120)

        // After a commit there are other changes to look at.
        try await show("b.txt")
        try write("notes.md", "# Notes, changed\n", in: root)
        try git(["commit", "-q", "-m", "third", "notes.md"], in: root)
        let head = project.status.headOID
        project.refresh()
        try await waitUntil { project.status.headOID != head && !project.isRefreshing }
        try await show("a.txt")
        XCTAssertEqual(container.topRow, 0)
        XCTAssertEqual(viewer.focusedHunk, 0)
    }

    /// A file read before its view is there can be typed in once it shows.
    @MainActor func testAFileReadBeforeItsViewIsThereCanBeTypedIn() async throws {
        let (store, project) = try await open(root)
        defer { project.stopWatching() }
        try await waitUntil { store.viewer.document != nil && !store.viewer.isLoading }
        let container = CodeScrollContainer(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        store.viewer.attach(container)
        XCTAssertNotNil(store.viewer.editor)
        XCTAssertEqual(container.canvas.editSelection?.head, TextPosition(row: 0, column: 0), "the caret is at its first change")
        container.canvas.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(store.viewer.saveEdits())
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("a.txt"), encoding: .utf8), "xone changed\n")
    }

    @MainActor func testEachProjectHasItsOwnTabs() async throws {
        let (store, shop) = try await open(root)
        defer { shop.stopWatching() }
        let garden = Project(url: other)
        store.addInstalled(garden)
        defer { garden.stopWatching() }

        store.browse("notes.md", in: shop, line: nil)
        store.pinPreview()
        pick("b.txt", store, shop)
        XCTAssertEqual(tabs(shop), ["notes.md", "*~b.txt"])

        store.select(garden)
        try await waitUntil { garden.hasLoaded && !garden.isRefreshing }
        store.syncViewer()
        XCTAssertEqual(store.viewer.request?.root, garden.url)
        XCTAssertEqual(tabs(garden), ["*~a.txt"], "a project's tabs are its own")
        XCTAssertEqual(tabs(shop), ["notes.md", "*~b.txt"], "and the other project's stay as they were")

        // Back, the project's tab on screen is on screen again.
        store.activateTab(shop.viewerTabs[0].id, in: shop)
        store.select(shop)
        store.syncViewer()
        XCTAssertEqual(store.viewer.request?.root, shop.url)
        XCTAssertEqual(store.viewer.request?.path, "notes.md")
    }

    @MainActor func testClosingATabShowsItsNeighbourAndTheLastLeavesTheViewerEmpty() async throws {
        let (store, project) = try await open(root)
        defer { project.stopWatching() }
        for path in ["a.txt", "b.txt"] {
            pick(path, store, project)
            store.pinPreview()
        }
        store.browse("notes.md", in: project, line: nil)
        XCTAssertEqual(tabs(project), ["a.txt", "b.txt", "*~notes.md"])

        // The one on screen: the one before it, as it was the last.
        store.closeTab(project.viewerTabs[2].id, in: project)
        XCTAssertEqual(tabs(project), ["a.txt", "*b.txt"])
        XCTAssertEqual(store.viewer.request?.path, "b.txt")
        // The header's × closes the tab on screen; the one after it shows when there is one.
        store.activateTab(project.viewerTabs[0].id, in: project)
        store.closeViewerFile()
        XCTAssertEqual(tabs(project), ["*b.txt"])
        XCTAssertEqual(store.viewer.request?.path, "b.txt")
        XCTAssertEqual(project.selectedChangeID, ChangeRow.fileID("b.txt"), "the list's highlight follows the tab")

        // The last: nothing on screen until a file is picked (#87), even as the list is read again.
        store.closeTab(project.viewerTabs[0].id, in: project)
        XCTAssertEqual(tabs(project), [])
        XCTAssertNil(store.viewer.request)
        project.refresh()
        try await waitUntil { !project.isRefreshing }
        store.syncViewer()
        XCTAssertNil(store.viewer.request)
        pick("a.txt", store, project)
        XCTAssertEqual(tabs(project), ["*~a.txt"])

        // Close Others and Close Tabs to the Right.
        store.pinPreview()
        pick("b.txt", store, project)
        store.pinPreview()
        store.browse("notes.md", in: project, line: nil)
        store.closeTabsToTheRight(project.viewerTabs[1].id, in: project)
        XCTAssertEqual(tabs(project), ["a.txt", "*b.txt"])
        store.closeOtherTabs(project.viewerTabs[0].id, in: project)
        XCTAssertEqual(tabs(project), ["*a.txt"])
        XCTAssertEqual(store.viewer.request?.path, "a.txt")
    }

    @MainActor func testARefreshLeavesAKeptTabAlone() async throws {
        let (store, project) = try await open(root)
        defer { project.stopWatching() }
        pick("b.txt", store, project)
        store.pinPreview()
        store.browse("notes.md", in: project, line: nil)
        store.pinPreview()
        store.activateTab(project.viewerTabs[0].id, in: project)
        XCTAssertEqual(tabs(project), ["*b.txt", "notes.md"])

        // The list reads again, its first file changes: the tab on screen stays.
        try write("0first.txt", "new\n", in: root)
        project.refresh()
        try await waitUntil { !project.isRefreshing && project.changes.contains { $0.path == "0first.txt" } }
        store.syncViewer()
        XCTAssertEqual(store.viewer.request?.path, "b.txt")
        XCTAssertEqual(tabs(project), ["*b.txt", "notes.md"])

        // Its changes go: the tab shows the file itself, as a file from the tree does.
        try write("b.txt", "two\n", in: root)
        project.refresh()
        try await waitUntil { !project.isRefreshing && !project.changes.contains { $0.path == "b.txt" } }
        store.syncViewer()
        XCTAssertEqual(store.viewer.request?.path, "b.txt")
        XCTAssertEqual(store.viewer.request?.source, .file)
        XCTAssertEqual(tabs(project), ["*b.txt", "notes.md"])

        // Deleted: its tab goes, and the one beside it shows.
        try fm.removeItem(at: root.appendingPathComponent("b.txt"))
        try git(["rm", "-q", "--cached", "b.txt"], in: root)
        try git(["commit", "-q", "-m", "drop b"], in: root)
        project.refresh()
        try await waitUntil { !project.isRefreshing && !project.changes.contains { $0.path == "b.txt" } }
        store.syncViewer()
        XCTAssertEqual(tabs(project), ["*notes.md"])
        XCTAssertEqual(store.viewer.request?.path, "notes.md")
    }

    @MainActor func testTheTreesAppForDoubleClicksStillTakesTheFile() async throws {
        let (store, project) = try await open(root)
        defer { project.stopWatching() }
        var opened: [String] = []
        store.treeAppOpener = { file, _ in opened.append(file.lastPathComponent) }
        let app = "/System/Applications/TextEdit.app"
        try XCTSkipUnless(fm.fileExists(atPath: app))

        store.openFromTree("notes.md", in: project, keep: true)
        XCTAssertEqual(tabs(project), ["*notes.md"], "no app chosen: the double-click keeps the tab")

        store.settings.treeOpenApp = app
        defer { store.settings.treeOpenApp = nil }
        store.openFromTree("cart/Cart.kt", in: project, keep: true)
        XCTAssertEqual(opened, ["Cart.kt"], "the app chosen in Settings opens it")
        XCTAssertEqual(tabs(project), ["notes.md", "*~cart/Cart.kt"], "shown, but not kept open")
    }

    @MainActor func testTabsWithTheSameNameShowTheirFolder() {
        let root = URL(fileURLWithPath: "/tmp/shop")
        func tab(_ path: String, _ source: DiffRequest.Source = .file) -> ViewerTab {
            ViewerTab(request: DiffRequest(root: root, path: path, oldPath: nil, kind: nil, source: source), pinned: true)
        }
        let tabs = [tab("app/cart/Cart.kt"), tab("app/order/Cart.kt"), tab("README.md"), tab("lib/cart/Cart.kt", .revision(hash: "2e76078abc"))]
        let names = ViewerTab.names(tabs)
        XCTAssertEqual(names[tabs[0].id]?.folder, "app/cart")
        XCTAssertEqual(names[tabs[1].id]?.folder, "order")
        XCTAssertNil(names[tabs[2].id]?.folder)
        XCTAssertEqual(names[tabs[3].id]?.folder, "lib/cart")
        XCTAssertEqual(names[tabs[3].id]?.name, "Cart.kt")
        XCTAssertEqual(tabs[3].commit, "2e76078abc")
    }

    @MainActor func testWhatATabFollows() {
        let root = URL(fileURLWithPath: "/tmp/shop")
        func request(_ source: DiffRequest.Source, kind: FileChange.Kind? = .modified) -> DiffRequest {
            DiffRequest(root: root, path: "a.txt", oldPath: nil, kind: kind, source: source)
        }
        XCTAssertEqual(ViewerTab.Content(request(.worktree(base: "HEAD"))), .live("a.txt"))
        XCTAssertEqual(ViewerTab.Content(request(.file, kind: nil)), .live("a.txt"), "a file and its local change are one tab")
        XCTAssertEqual(ViewerTab.Content(request(.worktree(base: Git.indexRev))), .live("a.txt"))
        XCTAssertEqual(ViewerTab.Content(request(.staged(base: "HEAD"))), .staged("a.txt"))
        let compared = request(.worktree(base: "v1.0"))
        XCTAssertEqual(ViewerTab.Content(compared), .fixed(compared), "a comparison's diff stays as it was")
        var commit = request(.commit(hash: "2e76078", parent: "1a2b3c4"))
        XCTAssertTrue(ViewerTab.Content(commit).matches(commit))
        commit.ignoreWhitespace = true
        XCTAssertTrue(ViewerTab.Content(request(.commit(hash: "2e76078", parent: "1a2b3c4"))).matches(commit), "whitespace aside")
        XCTAssertFalse(ViewerTab.Content(request(.commit(hash: "9f9f9f9", parent: "2e76078"))).matches(commit))
    }
}
