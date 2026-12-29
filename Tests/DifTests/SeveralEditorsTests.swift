import AppKit
import XCTest
@testable import DifKit

/// Several editors kept (#215): F4's, and others for a file's menu. The same cases are in `external_editor.rs` and
/// `editor_actions.rs`.
final class SeveralEditorsTests: XCTestCase {
    private let goland = ExternalEditor(name: "GoLand", command: "/usr/bin/open -na /Applications/GoLand.app --args --line {line} {file}")
    private let code = ExternalEditor(name: "Code", command: "code --goto {file}:{line}")
    private let work = ExternalEditor(name: "Code (work)", command: "code --profile work --goto {file}:{line}")

    private func kept(_ first: ExternalEditor?, _ all: ExternalEditor...) -> KeptEditors { KeptEditors(first: first, all: all) }

    func testOneEditorIsReplacedAsBefore() {
        var editors = KeptEditors()
        editors.choose(goland)
        XCTAssertEqual(editors, kept(goland, goland))
        editors.choose(code)
        XCTAssertEqual(editors, kept(code, code), "the one before makes way")
        XCTAssertEqual(editors.others, [])
        editors.choose(nil)
        XCTAssertEqual(editors, KeptEditors())
    }

    func testTheFirstChoiceMovesAmongSeveral() {
        var editors = KeptEditors()
        for editor in [goland, code, work, code] { editors.add(editor) }
        XCTAssertEqual(editors, kept(goland, goland, code, work), "the first one added, and none twice")
        XCTAssertEqual(editors.others, [code, work])
        editors.choose(code)
        XCTAssertEqual(editors, kept(code, goland, code, work), "in the same places")
        XCTAssertEqual(editors.others, [goland, work])
        // One not kept takes the place of the first choice, and leaves the rest.
        let vim = ExternalEditor(name: "vim", command: "vim {file}")
        editors.choose(vim)
        XCTAssertEqual(editors, kept(vim, goland, vim, work))
        editors.choose(nil)
        XCTAssertEqual(editors, kept(nil, goland, vim, work))
        XCTAssertEqual(editors.others.count, 3)
        editors.choose(code)
        XCTAssertEqual(editors, kept(code, goland, vim, work, code))
    }

    func testAnEditorIsChangedAndRemoved() {
        var editors = kept(goland, goland, code, work)
        let renamed = ExternalEditor(name: "Go", command: "goland {file}")
        editors.change(goland, to: renamed)
        XCTAssertEqual(editors, kept(renamed, renamed, code, work))
        editors.change(code, to: ExternalEditor(name: "Twin", command: work.command))
        XCTAssertEqual(editors, kept(renamed, renamed, code, work), "no two have the same command")
        editors.remove(code)
        XCTAssertEqual(editors, kept(renamed, renamed, work))
        editors.remove(renamed)
        XCTAssertEqual(editors, kept(work, work), "the next one is the first choice")
        editors.remove(work)
        XCTAssertEqual(editors, KeptEditors())
    }

    func testAListSaysWhatTellsThemApart() {
        let twice = kept(goland, goland, code, work)
        XCTAssertEqual(twice.detail(of: goland), "/Applications/GoLand.app")
        XCTAssertEqual(twice.detail(of: work), work.command)
        let other = ExternalEditor(name: "GoLand here", command: goland.command + " --here")
        XCTAssertEqual(kept(goland, goland, other).detail(of: goland), goland.command, "both are in the same place")
    }

    @MainActor func testTheyAreRemembered() {
        let suite = "DifTests.SeveralEditors"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        func reread() -> KeptEditors { Settings(defaults: defaults).editors }
        let settings = Settings(defaults: defaults)
        XCTAssertEqual(settings.editors, KeptEditors())
        settings.editors = kept(goland, goland)
        settings.save()
        XCTAssertNil(defaults.array(forKey: "editors"), "one is written as it always was")
        XCTAssertEqual(reread(), kept(goland, goland))
        for editors in [kept(code, goland, code, work), kept(nil, goland, code), kept(nil, work)] {
            settings.editors = editors
            settings.save()
            XCTAssertEqual(reread(), editors)
        }
        // An older version, which knows one, chose another.
        settings.editors = kept(goland, goland, code)
        settings.save()
        defaults.set("vim", forKey: "editorName")
        defaults.set("vim {file}", forKey: "editorCommand")
        let vim = ExternalEditor(name: "vim", command: "vim {file}")
        XCTAssertEqual(reread(), kept(vim, vim, goland, code))
        settings.editors = KeptEditors()
        settings.save()
        XCTAssertEqual(reread(), KeptEditors())
        XCTAssertNil(defaults.object(forKey: "editors"))
    }

    // MARK: The menu and the dialogs

    /// A window of one folder with a file to open, and editors that write down what they were given.
    @MainActor private func makeStore() throws -> (store: AppStore, root: URL, editor: (String) -> ExternalEditor) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dif-editors-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "one\ntwo\n".write(to: root.appendingPathComponent("a file.txt"), atomically: true, encoding: .utf8)
        let store = AppStore(single: SingleRepository(folder: root, roots: [], inRepository: false)), before = store.settings.editors
        store.settings.editors = KeptEditors()
        addTeardownBlock { @MainActor in
            store.settings.editors = before
            store.settings.save()
            store.closeDown()
            try? FileManager.default.removeItem(at: root)
        }
        return (store, root, { name in
            ExternalEditor(name: name, command: "/bin/sh -c 'printf %s \"$0\" > \"\(root.path)/\(name).out\"' {file}:{line}:{column}")
        })
    }

    @MainActor private func click(_ item: NSMenuItem?) throws {
        let item = try XCTUnwrap(item)
        _ = try XCTUnwrap(item.target as? NSObject).perform(try XCTUnwrap(item.action))
    }

    @MainActor func testAFilesMenuOffersTheOthers() async throws {
        let (store, root, editor) = try makeStore()
        func menu() -> NSMenu {
            let menu = NSMenu()
            store.addOpenInEditorItems(to: menu, root: root, path: "a file.txt") { (line: 2, column: 3) }
            return menu
        }
        XCTAssertEqual(menu().items.map(\.title), [L("Open in Editor…", "在编辑器中打开…")])
        store.settings.editors.add(editor("one"))
        XCTAssertEqual(menu().items.map(\.title), [L("Open in one", "在 one 中打开")], "with one editor the menu is as it was")
        store.settings.editors.add(editor("two"))
        store.settings.editors.add(editor("three"))
        XCTAssertEqual(menu().items.map(\.title), [L("Open in one", "在 one 中打开"), L("Open in Another Editor", "用其他编辑器打开")])
        XCTAssertEqual(menu().items.last?.submenu?.items.map(\.title), ["two", "three"])
        for (item, name) in [(menu().items.first, "one"), (menu().items.last?.submenu?.items.last, "three")] {
            try click(item)
            let out = root.appendingPathComponent("\(name).out")
            for _ in 0..<500 where (try? String(contentsOf: out, encoding: .utf8))?.isEmpty != false { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(try String(contentsOf: out, encoding: .utf8), "\(root.path)/a file.txt:2:3")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("two.out").path))
        XCTAssertEqual(store.settings.editors.first?.name, "one", "still F4's")
        let list = NSMenu()
        store.addOpenInEditorItem(to: list, root: root, path: "a file.txt")
        XCTAssertEqual(list.items.count, 2, "the same in the lists")
    }

    @MainActor func testTheyAreManagedInADialog() throws {
        let (store, _, editor) = try makeStore()
        func titles() -> [String]? { store.dialog?.items.map(\.title) }
        func symbols() -> [[String]]? { store.dialog?.items.map { $0.actions.map(\.symbol) } }
        store.manageEditors()
        XCTAssertEqual(titles(), [])
        // Added by its command, and named after its program where no name is given.
        func add(_ name: String, _ command: String) throws {
            store.dialog?.onAlternate()
            if let choices = store.dialog?.choices, !choices.isEmpty {
                store.dialog?.onAnswer?(.init(text: "", choice: choices.count - 1, option: false))
            }
            XCTAssertNotNil(store.dialog?.secondInput?.problem("vim"), "it has to say where the file goes")
            try XCTUnwrap(store.dialog?.onAnswer)(.init(text: name, choice: 0, option: false, secondText: command))
        }
        try add("", "vim {file}")
        try add("Second", editor("two").command)
        try add("Third", editor("three").command)
        XCTAssertEqual(titles(), [L("vim (default)", "vim（默认）"), "Second", "Third"])
        XCTAssertEqual(symbols(), [["pencil", "minus.circle"], ["star", "pencil", "minus.circle"], ["star", "pencil", "minus.circle"]])

        store.dialog?.onItemAction(1, 0)
        XCTAssertEqual(titles(), ["vim", L("Second (default)", "Second（默认）"), "Third"])
        // Changed: the default one has a button less.
        store.dialog?.onItemAction(1, 0)
        XCTAssertEqual(store.dialog?.input?.text, "Second")
        let second = editor("two").command
        XCTAssertEqual(store.dialog?.secondInput?.text, second)
        XCTAssertNil(store.dialog?.secondInput?.problem(second), "its own command")
        XCTAssertNotNil(store.dialog?.secondInput?.problem("vim {file}"), "another's")
        store.dialog?.onAnswer?(.init(text: "2nd", choice: 0, option: false, secondText: second + " x"))
        XCTAssertEqual(store.settings.editors.first, ExternalEditor(name: "2nd", command: second + " x"))
        // Left as it is, the list comes back.
        store.dialog?.onItemAction(0, 1)
        store.answerDialog(confirmed: false)
        XCTAssertEqual(titles(), ["vim", L("2nd (default)", "2nd（默认）"), "Third"])

        let before = store.settings.editors
        store.dialog?.onItemAction(1, 1)
        XCTAssertEqual(titles(), [L("vim (default)", "vim（默认）"), "Third"])
        try XCTUnwrap(store.toastAction).handler()
        XCTAssertEqual(store.settings.editors, before, "brought back from the toast")
        store.settings.editors = before
        store.manageEditors()
        store.dialog?.onItemAction(2, 2)
        XCTAssertEqual(titles(), ["vim", L("2nd (default)", "2nd（默认）")])
    }
}
