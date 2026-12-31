import AppKit
import SwiftTerm
import XCTest
@testable import DifKit

/// What an input method composes in a terminal (PR #226): shown at the cursor, sent to the program only once it is typed.
@MainActor final class TerminalCompositionTests: XCTestCase {
    private var window: NSWindow!
    private var view: DifTerminalView!
    private var typed = ""

    override func setUp() async throws {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 320), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        view = DifTerminalView(frame: window.contentView!.bounds)
        view.onInput = { [weak self] bytes, isReply in if !isReply { self?.typed += String(decoding: bytes, as: UTF8.self) } }
        window.contentView!.addSubview(view)
        window.makeFirstResponder(view)
        typed = ""
    }

    override func tearDown() async throws {
        window.close()
        (window, view) = (nil, nil)
    }

    private let nowhere = NSRange(location: NSNotFound, length: 0)

    private func compose(_ text: String) {
        view.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0), replacementRange: nowhere)
    }

    private var overlay: TerminalCompositionView? { view.subviews.lazy.compactMap { $0 as? TerminalCompositionView }.first }

    /// What the program prints, and the terminal drawing it.
    private func print(_ text: String) {
        view.feed(text: text)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
    }

    private func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                         characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    func testTheCompositionShowsAtTheCursorAndIsSentOnceTyped() throws {
        print("$ ")
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertEqual(view.markedRange(), nowhere)
        compose("ni hao")
        XCTAssertTrue(view.hasMarkedText())
        XCTAssertEqual(view.markedRange(), NSRange(location: 0, length: 6))
        XCTAssertEqual(view.selectedRange(), NSRange(location: 6, length: 0))
        let shown = try XCTUnwrap(overlay)
        XCTAssertEqual(shown.text, "ni hao")
        XCTAssertEqual(shown.frame.origin, view.caretFrame.origin)
        XCTAssertGreaterThan(shown.frame.minX, 0)
        XCTAssertGreaterThanOrEqual(shown.frame.width, view.caretFrame.width * 5)
        XCTAssertEqual(typed, "", "nothing reaches the program yet")

        // Input methods hand it over underlined, that is as an attributed string.
        let underlined = NSAttributedString(string: "ni hao a", attributes: [.underlineStyle: 1])
        view.setMarkedText(underlined, selectedRange: NSRange(location: 8, length: 0), replacementRange: nowhere)
        XCTAssertEqual(overlay?.text, "ni hao a")

        view.insertText("你好", replacementRange: nowhere)
        XCTAssertEqual(typed, "你好")
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertNil(overlay)
    }

    func testDroppingItTypesNothingAndLeavingItTypesItOnce() {
        print("$ ")
        compose("ni")
        compose("")
        XCTAssertNil(overlay)
        XCTAssertEqual(typed, "", "Escape in the input method")
        view.unmarkText()
        XCTAssertEqual(typed, "")
        compose("ni")
        view.unmarkText()
        XCTAssertEqual(typed, "ni")
        view.unmarkText()
        XCTAssertEqual(typed, "ni")
        XCTAssertNil(overlay)
        compose("hao")
        view.dropComposition()
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertNil(overlay)
        XCTAssertEqual(typed, "ni")
    }

    /// The program goes on printing meanwhile, hides the cursor and shows it again.
    func testItFollowsTheCursorAndStaysOnTop() throws {
        print("$ ")
        compose("ni")
        let before = try XCTUnwrap(overlay).frame.origin
        print("\r\n\r\nabc\u{1b}[?25l")
        let after = try XCTUnwrap(overlay).frame.origin
        XCTAssertEqual(after, view.caretFrame.origin, "also with the cursor hidden")
        XCTAssertLessThan(after.y, before.y)
        XCTAssertGreaterThan(after.x, before.x)
        print("\u{1b}[?25hd")
        XCTAssertTrue(view.subviews.last is TerminalCompositionView, "over the cursor")
        XCTAssertEqual(overlay?.frame.origin, view.caretFrame.origin)
    }

    func testNearTheRightEdgeItStartsFurtherLeft() throws {
        print("\u{1b}[1;\(view.getTerminal().cols)H")
        compose("zhongguo")
        let shown = try XCTUnwrap(overlay)
        XCTAssertLessThan(shown.frame.minX, view.caretFrame.minX)
        XCTAssertLessThanOrEqual(shown.frame.maxX, view.bounds.width)
        XCTAssertGreaterThanOrEqual(shown.frame.minX, 0)
    }

    func testComposingScrollsBackToTheCursor() throws {
        print((0..<200).map { "line \($0)\r\n" }.joined())
        view.scroll(toPosition: 0.5)
        XCTAssertLessThan(view.scrollPosition, 1)
        compose("ni")
        XCTAssertEqual(view.scrollPosition, 1)
        XCTAssertEqual(overlay?.isHidden, false)
        view.scroll(toPosition: 0.5)
        XCTAssertEqual(overlay?.isHidden, true, "the cursor's line is out of sight")
    }

    /// While it composes the input method gets every key but the app's own; otherwise the keys go where they went before:
    /// ⇧← and ⌃← to the program, not through the input method, which would take them.
    func testKeysAreTheInputMethodsOnlyWhileItComposes() {
        let left = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        let shiftLeft = key(123, left, [.shift, .function, .numericPad]), escape = key(53, "\u{1b}"), interrupt = key(8, "c", .control)
        for event in [shiftLeft, escape, interrupt] { XCTAssertFalse(view.composes(with: event)) }
        compose("ni")
        for event in [shiftLeft, escape, interrupt] { XCTAssertTrue(view.composes(with: event)) }
        XCTAssertFalse(view.composes(with: key(8, "c", .command)))
        compose("")
        for event in [shiftLeft, escape, interrupt] { XCTAssertFalse(view.composes(with: event)) }
    }

    /// Two terminals of a window: what was being composed in one does not stay there when the other gets the keyboard.
    func testTheKeyboardGoingElsewhereEndsIt() {
        let store = AppStore()
        let project = Project(url: FileManager.default.temporaryDirectory)
        store.projects = [project]
        defer { store.terminals.terminateAll() }
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        let session = store.terminals.open(in: project, takeFocus: false)!
        other.contentView!.addSubview(session.view)
        store.terminals.attach(to: other)
        other.makeFirstResponder(session.view)
        session.view.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: nowhere)
        XCTAssertTrue(session.view.hasMarkedText())
        other.makeFirstResponder(nil)
        XCTAssertFalse(session.view.hasMarkedText())
    }
}
