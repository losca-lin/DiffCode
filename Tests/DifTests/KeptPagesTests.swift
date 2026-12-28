import SwiftUI
import XCTest
@testable import DifKit

/// Settings' pages (#211): each has its own height and its own place, and the one that shows gets the wheel.
@MainActor final class KeptPagesTests: XCTestCase {
    @Observable final class Model {
        var pages = ["long"]
        var shown = "long"
        func show(_ page: String) {
            if !pages.contains(page) { pages.append(page) }
            shown = page
        }
    }

    struct Host: View {
        let model: Model
        var body: some View {
            KeptPages(pages: model.pages, shown: model.shown) { page in Color.red.frame(height: page == "long" ? 900 : 300) }
        }
    }

    func testAPageScrolledDownLeavesTheOthersWhereTheyAre() async throws {
        let model = Model()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Host(model: model))
        defer {
            window.contentView = nil
            window.close()
        }
        /// The scroll view under the pointer, which is the one that shows.
        func scroller() async throws -> NSScrollView {
            for _ in 0..<5 {
                try await Task.sleep(for: .milliseconds(20))
                window.contentView?.layoutSubtreeIfNeeded()
            }
            let hit = try XCTUnwrap(window.contentView?.hitTest(NSPoint(x: 200, y: 250)))
            return try XCTUnwrap(hit as? NSScrollView ?? hit.enclosingScrollView)
        }
        func height(_ view: NSScrollView) -> CGFloat { view.documentView?.frame.height ?? 0 }

        let long = try await scroller()
        XCTAssertEqual(height(long), 900)
        long.contentView.scroll(to: NSPoint(x: 0, y: 400))
        long.reflectScrolledClipView(long.contentView)

        model.show("short")
        let short = try await scroller()
        XCTAssertFalse(short === long)
        XCTAssertLessThanOrEqual(height(short), 500, "nothing to scroll to")
        XCTAssertEqual(short.contentView.bounds.minY, 0)

        model.show("long")
        let again = try await scroller()
        XCTAssertTrue(again === long, "kept, not built again")
        XCTAssertEqual(again.contentView.bounds.minY, 400)
    }
}
