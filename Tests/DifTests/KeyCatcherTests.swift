import AppKit
import XCTest
@testable import DifKit

/// Which list has the keyboard.
final class KeyCatcherTests: XCTestCase {
    /// A list may be made a moment before it is put in the window, and be asked for in between: the arrow keys did nothing then.
    @MainActor func testAListAskedForBeforeItIsInTheWindowGetsTheKeyboardThere() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let (early, late) = (KeyCatcher.CatcherView(), KeyCatcher.CatcherView())
        var focused: [Bool] = []
        early.onFocusChange = { focused.append($0) }
        early.takeKeyboard()
        window.contentView?.addSubview(early)
        for _ in 0..<100 where window.firstResponder !== early { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(window.firstResponder === early)
        XCTAssertEqual(focused, [true])
        // One nobody asked for leaves it where it is, and so does the first when it is put elsewhere later.
        window.contentView?.addSubview(late)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(window.firstResponder === early)
        late.takeKeyboard()
        XCTAssertTrue(window.firstResponder === late)
        early.removeFromSuperview()
        window.contentView?.addSubview(early)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(window.firstResponder === late)
    }
}
