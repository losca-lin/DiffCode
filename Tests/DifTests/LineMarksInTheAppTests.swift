import AppKit
import XCTest
@testable import DifKit

/// Marked lines (#221) in a window: on screen in every version of a file, along with what is typed, and from one to the next.
/// The same cases are in `line_marks.rs`.
@MainActor
final class LineMarksInTheAppTests: XCTestCase {
    private var root: URL!
    private var container: CodeScrollContainer!
    private var window: NSWindow!
    private var unified = false
    private var marks = (files: [String: Set<String>](), lines: [String: [String: [LineMark]]]())

    private static let cart = ["class Cart {", "  val items = load()", "  fun total() = items.sum()", "  fun clear() = items.clear()", "}"]

    override func setUp() async throws {
        let settings = Settings.shared
        marks = (settings.fileMarks, settings.lineMarks)
        unified = settings.unified
        settings.unified = false
        (settings.fileMarks, settings.lineMarks) = ([:], [:])
        root = FileManager.default.temporaryDirectory.appendingPathComponent("dif-line-marks-\(UUID().uuidString)/shop")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for args in [["init", "-q", "-b", "main"], ["config", "user.name", "Test Author"], ["config", "user.email", "test@example.com"],
                     ["config", "commit.gpgsign", "false"]] { try git(args) }
        try write("Cart.kt", Self.cart)
        try write("Order.kt", ["class Order {", "  val number = next()", "  val name = ask()", "}"])
        try write("Till.kt", ["class Till {", "  fun open() = check()", "}"])
        try git(["add", "-A"])
        try git(["commit", "-q", "-m", "first"])
        // The working tree has a line more above the others, and one less.
        try write("Cart.kt", ["import shop.Items"] + Self.cart.filter { !$0.contains("clear") })
    }

    override func tearDown() async throws {
        let settings = Settings.shared
        (settings.fileMarks, settings.lineMarks) = marks
        settings.unified = unified
        settings.save()
        window?.close()
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    private func write(_ path: String, _ lines: [String]) throws {
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: root.appendingPathComponent(path))
    }

    private func git(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Git.executable)
        process.arguments = arguments
        process.currentDirectoryURL = root
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitToEnd()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("timed out", file: file, line: line)
    }

    private func open() async throws -> (AppStore, Project) {
        let store = AppStore(single: SingleRepository(folder: root, roots: [], inRepository: true))
        let project = Project(url: root)
        store.addInstalled(project)
        store.select(project)
        try await waitUntil { project.hasLoaded && !project.isRefreshing }
        container = CodeScrollContainer(frame: NSRect(x: 0, y: 0, width: 900, height: 300))
        window = NSWindow(contentRect: container.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        store.viewer.attach(container)
        return (store, project)
    }

    private func show(_ path: String, _ store: AppStore, _ project: Project) async throws {
        store.openFile(in: project, path: path, line: nil)
        try await shown(path, store)
    }

    private func shown(_ path: String, _ store: AppStore) async throws {
        try await waitUntil { store.viewer.request?.path == path && !store.viewer.isLoading && store.viewer.document != nil }
        container.layoutSubtreeIfNeeded()
        container.canvas.layout()
    }

    /// The numbers of the marked lines on screen, "-" for a mark that is not in this version.
    private var onScreen: String { container.canvas.lineMarks.map { $0.map { String($0.line + 1) } ?? "-" }.joined(separator: " ") }

    private func rows(_ store: AppStore, _ query: String = "") -> [String] {
        store.markRows(query).map { row in row.mark.map { "\($0.line + 1) \($0.text)" } ?? row.path + (row.isFlagged ? " *" : "") }
    }

    func testMarksAreSetInAnyVersionAndGoAlongWithTheLines() async throws {
        let (store, project) = try await open()
        defer { project.stopWatching() }
        try await show("Cart.kt", store, project)
        XCTAssertTrue(store.canMarkCurrentLine)
        XCTAssertFalse(store.hasMarks)
        // `total`, the fourth line of six.
        store.toggleLineMark(3)
        XCTAssertEqual(onScreen, "4")
        XCTAssertEqual(rows(store), ["Cart.kt", "4 fun total() = items.sum()"])

        // As the commit has it, it is a line higher; the line the working tree has lost can be marked there as well.
        let hash = try XCTUnwrap(project.commits.first?.id ?? project.status.headOID)
        store.viewer.open(DiffRequest(root: project.url, path: "Cart.kt", kind: .added, source: .commit(hash: hash, parent: nil)))
        try await shown("Cart.kt", store)
        XCTAssertEqual(onScreen, "3")
        XCTAssertEqual(rows(store).last, "4 fun total() = items.sum()", "the list keeps to the project's file")
        store.toggleLineMark(3)
        XCTAssertEqual(onScreen, "3 4")

        // Back in the working tree that one is nowhere, and its mark is kept.
        try await show("Cart.kt", store, project)
        XCTAssertEqual(onScreen.split(separator: " ").sorted().joined(separator: " "), "- 4")
        XCTAssertEqual(rows(store).count, 3)

        // Taken off again, on the line itself.
        store.toggleLineMark(3)
        XCTAssertEqual(onScreen, "-")
        XCTAssertEqual(rows(store), ["Cart.kt", "4 fun clear() = items.clear()"])
    }

    func testMarksFollowTyping() async throws {
        let (store, project) = try await open()
        defer { project.stopWatching() }
        try await show("Cart.kt", store, project)
        store.toggleLineMark(3)
        let canvas = container.canvas
        // A line above, then in the line.
        canvas.setSelection((TextPosition(row: 0, column: 0), TextPosition(row: 0, column: 0)), takesKeyboard: false)
        canvas.insertText("// Shop\n", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(onScreen, "5")
        canvas.setSelection((TextPosition(row: 4, column: 0), TextPosition(row: 4, column: 0)), takesKeyboard: false)
        canvas.insertText("final", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(rows(store).last, "5 final  fun total() = items.sum()")
        // The line deleted: the mark is in no line, until ⌘Z brings the line back.
        canvas.setSelection((TextPosition(row: 4, column: 0), TextPosition(row: 5, column: 0)), takesKeyboard: false)
        XCTAssertTrue(canvas.performEditingCommand(#selector(NSResponder.deleteBackward(_:))))
        XCTAssertEqual(onScreen, "-")
        canvas.undoTyping()
        XCTAssertEqual(onScreen, "5")
        XCTAssertTrue(store.viewer.saveEdits())
        XCTAssertEqual(saved("Cart.kt", project), ["4 final  fun total() = items.sum()"], "saved with the file")
    }

    /// The marks of a file as the settings on the disk have them, numbered from 0.
    private func saved(_ path: String, _ project: Project) -> [String]? {
        let stored = UserDefaults.standard.dictionary(forKey: "lineMarks") as? [String: [String: [[String]]]]
        return stored?[project.key]?[path]?.map { $0.prefix(2).joined(separator: " ") }
    }

    func testTwoLinesBecomeOne() async throws {
        let (store, project) = try await open()
        defer { project.stopWatching() }
        try write("Steps.kt", ["prepare()", "repeatIt()", "repeatIt()", "finish()"])
        try await show("Steps.kt", store, project)
        store.toggleLineMark(1)
        store.toggleLineMark(2)
        XCTAssertEqual(onScreen, "2 3")
        try await show("Till.kt", store, project)
        try write("Steps.kt", ["import shop", "prepare()", "repeatIt()", "finish()"])
        try await show("Steps.kt", store, project)
        XCTAssertEqual(onScreen, "3")
        XCTAssertEqual(rows(store), ["Steps.kt", "3 repeatIt()"], "one mark for one line")
        XCTAssertEqual(saved("Steps.kt", project), ["2 repeatIt()"])
    }

    func testNoLineToMarkInAPage() async throws {
        let (store, project) = try await open()
        defer { project.stopWatching() }
        try write("Notes.md", ["# Notes", "", "Some words."])
        try await show("Notes.md", store, project)
        store.viewer.markdownMode = .rendered
        XCTAssertFalse(store.canMarkCurrentLine)
        store.toggleMarkOfCurrentLine()
        XCTAssertFalse(store.hasMarks)
        store.viewer.markdownMode = .source
        XCTAssertTrue(store.canMarkCurrentLine)
        store.toggleMarkOfCurrentLine()
        XCTAssertTrue(store.hasMarks)
    }

    func testChangedElsewhereAndGone() async throws {
        let (store, project) = try await open()
        defer { project.stopWatching() }
        try await show("Order.kt", store, project)
        store.toggleLineMark(2)
        try await show("Till.kt", store, project)
        // Another program adds lines meanwhile: the list's number is an old one, the line is found all the same.
        try write("Order.kt", ["import a", "import b", "import c", "class Order {", "  val number = next()", "  val name = ask()", "}"])
        let row = try XCTUnwrap(store.markRows().last)
        XCTAssertEqual(row.mark?.line, 2)
        store.goTo(row)
        try await shown("Order.kt", store)
        try await waitUntil { container.canvas.focusLine?.line == 5 }
        XCTAssertEqual(rows(store).last, "6 val name = ask()")
        XCTAssertEqual(saved("Order.kt", project), ["5 val name = ask()"])
        XCTAssertNil(store.toast)

        // Now the line is gone: it says so, and takes the mark off on request.
        try await show("Till.kt", store, project)
        try write("Order.kt", ["class Order {", "}"])
        store.goTo(try XCTUnwrap(store.markRows().last))
        try await shown("Order.kt", store)
        try await waitUntil { store.toast != nil }
        XCTAssertEqual(onScreen, "-")
        store.toastAction?.handler()
        XCTAssertFalse(store.hasMarks)
        XCTAssertEqual(Settings.shared.lineMarks, [:], "nothing left for a project without marks")
    }

    func testFromOneToTheNext() async throws {
        let (store, project) = try await open()
        defer { project.stopWatching() }
        /// The file and line gone to.
        func step(_ delta: Int, _ path: String, _ line: Int, at: UInt = #line) async throws {
            store.stepLineMark(delta)
            try await shown(path, store)
            try await waitUntil({ container.canvas.focusLine?.line == line - 1 }, line: at)
        }
        store.stepLineMark(1)
        try await show("Cart.kt", store, project)
        store.toggleLineMark(1)
        store.toggleLineMark(3)
        try await show("Till.kt", store, project)
        store.toggleLineMark(1)
        // A file without marks is among them in its place.
        try await show("Order.kt", store, project)
        try await step(1, "Till.kt", 2)
        try await step(1, "Cart.kt", 2)
        try await step(1, "Cart.kt", 4)
        try await step(1, "Till.kt", 2)
        try await step(-1, "Cart.kt", 4)
        try await step(-1, "Cart.kt", 2)
        try await step(-1, "Till.kt", 2)
        try await show("Order.kt", store, project)
        try await step(-1, "Cart.kt", 4)
    }

    func testTheList() async throws {
        let (store, project) = try await open()
        defer { project.stopWatching() }
        try await show("Till.kt", store, project)
        store.toggleLineMark(1)
        try await show("Cart.kt", store, project)
        [4, 1, 3].forEach(store.toggleLineMark)
        store.setMarked(true, [(project, ["Order.kt", "Till.kt"])])
        XCTAssertEqual(rows(store), ["Cart.kt", "2 class Cart {", "4 fun total() = items.sum()", "5 }", "Order.kt *", "Till.kt *", "2 fun open() = check()"])
        XCTAssertEqual(rows(store, "FUN"), ["Cart.kt", "4 fun total() = items.sum()", "Till.kt *", "2 fun open() = check()"])
        XCTAssertEqual(rows(store, "till"), ["Till.kt *", "2 fun open() = check()"])
        XCTAssertEqual(rows(store, "cart sum"), ["Cart.kt", "4 fun total() = items.sum()"])
        XCTAssertEqual(rows(store, "nothing"), [])
        XCTAssertEqual(["", "FUN", "till", "nothing"].map { store.markRowFound(store.markRows($0), $0) }, [0, 1, 0, 0], "the row typing goes to")

        // It opens on the mark at the caret, or the next one in the file.
        store.viewer.reveal(line: 3)
        XCTAssertEqual(store.markRowAtCaret(store.markRows()), 2)
        store.viewer.reveal(line: 6)
        XCTAssertEqual(store.markRowAtCaret(store.markRows()), 3, "the last one of the file")

        store.removeMark(store.markRows()[1])
        XCTAssertEqual(onScreen, "4 5")
        store.removeMark(store.markRows()[3])
        XCTAssertEqual(project.marks, ["Till.kt"])
        store.clearAllMarks()
        XCTAssertFalse(store.hasMarks)
        XCTAssertEqual(onScreen, "")
        store.toastAction?.handler()
        XCTAssertEqual(rows(store), ["Cart.kt", "4 fun total() = items.sum()", "5 }", "Till.kt *", "2 fun open() = check()"])
        XCTAssertEqual(onScreen, "4 5")

        // A file moved in DiffCode takes the marks along.
        store.moveLineMarks(in: project) { $0 == "Cart.kt" ? "Basket.kt" : nil }
        XCTAssertEqual(rows(store).first, "Basket.kt")
    }

    func testTheSettingsKeepThem() throws {
        let name = "dif-line-marks-\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = Settings(defaults: defaults)
        XCTAssertEqual(settings.lineMarks, [:])
        let lines = ["let a = 100", "", "  let b = \"\\t|\"\t// 合计", "}"]
        settings.lineMarks = ["/work/shop": ["src/Cart file.kt": [LineMark(line: 1, in: lines), LineMark(line: 2, in: lines)], "a.txt": []], "/work/till": [:]]
        settings.save()
        XCTAssertEqual(Settings(defaults: defaults).lineMarks,
                       ["/work/shop": ["src/Cart file.kt": [LineMark(line: 1, in: lines), LineMark(line: 2, in: lines)]]])
        defaults.set(["/work/shop": ["a.txt": [["x", "a", "b", "c"], ["3", "a"], ["-1", "a", "b", "c"]]]], forKey: "lineMarks")
        XCTAssertEqual(Settings(defaults: defaults).lineMarks, [:], "what is no mark is left out")
    }

    func testTheLineUnderThePointer() async throws {
        let (store, project) = try await open()
        defer { project.stopWatching() }
        try await show("Cart.kt", store, project)
        let canvas = container.canvas, lh = canvas.codeFont.lineHeight, strip = try XCTUnwrap(canvas.dividerRect)
        /// The line for the row on either side of the strip between them, in the text and at its number.
        func line(_ row: Int, left: Bool) -> [Int?] {
            let y = (CGFloat(row) + 0.5) * lh
            return (left ? [strip.minX - 200, strip.minX - 12] : [strip.maxX + 16, strip.maxX + 200]).map { canvas.markLine(at: CGPoint(x: $0, y: y)) }
        }
        XCTAssertEqual(line(3, left: false), [3, 3])
        XCTAssertEqual(line(2, left: true), [3, 3], "an unchanged line on the left is the one on the right")
        XCTAssertEqual(line(3, left: true), [nil, nil], "only the left side has it")
    }
}
