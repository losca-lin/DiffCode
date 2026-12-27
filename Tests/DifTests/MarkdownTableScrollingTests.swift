import AppKit
import XCTest
@testable import DifKit

/// Tables wider than the page: they are scrolled sideways, as `windows/crates/ui/src/markdown/view.rs` tests it.
@MainActor
final class MarkdownTableScrollingTests: XCTestCase {
    private typealias Harness = MarkdownViewTests.Harness

    /// An event of a gesture or of a wheel.
    private final class Scroll: NSEvent {
        var delta = NSPoint.zero, place = NSPoint.zero, step: NSEvent.Phase = [], after: NSEvent.Phase = [], isPrecise = true
        override var type: NSEvent.EventType { .scrollWheel }
        override var locationInWindow: NSPoint { place }
        override var phase: NSEvent.Phase { step }
        override var momentumPhase: NSEvent.Phase { after }
        override var scrollingDeltaX: CGFloat { delta.x }
        override var scrollingDeltaY: CGFloat { delta.y }
        override var hasPreciseScrollingDeltas: Bool { isPrecise }
    }

    /// `point` is the text view's. What is there goes to the right by `x` and down by `y`. Returns how far what is left for the page takes that.
    @discardableResult
    private func scroll(_ harness: Harness, at point: NSPoint, by x: CGFloat, _ y: CGFloat = 1, _ phase: NSEvent.Phase = .changed,
                        momentum: NSEvent.Phase = []) -> [CGFloat] {
        let event = Scroll()
        (event.delta, event.place, event.step, event.after) = (NSPoint(x: -x, y: -y), harness.text.convert(point, to: nil), phase, momentum)
        return harness.text.eventsForPage(event).map { -$0.scrollingDeltaY }
    }

    private static func table(columns: Int = 14, rows: Int = 4) -> String {
        let line = { (cell: (Int) -> String) in "| " + (0..<columns).map(cell).joined(separator: " | ") + " |" }
        return ([line { "Heading \($0)" }, line { _ in "---" }] + (1...rows).map { row in line { "words of cell \($0) in \(row)" } }).joined(separator: "\n")
    }

    private func harness(_ source: String, width: CGFloat = 700) -> Harness {
        let harness = Harness(source.replacingOccurrences(of: "TABLE", with: Self.table()), width: width, height: 400, focused: true)
        harness.text.layoutManager!.ensureLayout(for: harness.text.textContainer!)
        harness.text.placeTableBars()
        return harness
    }

    private func across(_ harness: Harness, _ table: Int = 0) -> CGFloat {
        harness.text.tableFrame(table).map { harness.text.across(table, $0.layout) } ?? -1
    }

    private func center(_ harness: Harness, _ table: Int = 0) throws -> NSPoint {
        let window = try XCTUnwrap(harness.text.tableFrame(table)).window
        return NSPoint(x: window.midX, y: window.midY)
    }

    func testATableWiderThanThePageIsScrolledSideways() throws {
        let harness = harness("Before\n\nTABLE\n\nAfter"), text = harness.text
        let (window, _, layout) = try XCTUnwrap(text.tableFrame(0))
        XCTAssertTrue(layout.isWide)
        XCTAssertEqual(window.width, layout.room)
        XCTAssertLessThanOrEqual(window.maxX, text.bounds.width - MarkdownTextView.margin + 0.5)
        XCTAssertTrue(layout.columns.allSatisfy { $0 > 90 }, "its columns can be read: \(layout.columns)")
        let at = NSPoint(x: window.midX, y: window.midY), beside = NSPoint(x: at.x, y: window.minY - 20), most = layout.size.width - layout.room
        XCTAssertGreaterThan(most, 300)
        XCTAssertEqual(scroll(harness, at: at, by: 0, 0, .mayBegin), [0], "it stops the page")
        XCTAssertEqual(scroll(harness, at: at, by: 10, 1, .began), [])
        XCTAssertEqual(scroll(harness, at: at, by: 50), [])
        XCTAssertEqual(across(harness), 60)
        // All of a gesture goes to the table it began on, also where it turns, and so does what it leaves behind.
        XCTAssertEqual(scroll(harness, at: beside, by: 20, 90), [])
        XCTAssertEqual(across(harness), 80)
        XCTAssertEqual(scroll(harness, at: at, by: 0, 0, .ended), [])
        XCTAssertEqual(scroll(harness, at: at, by: 9000, 0, [], momentum: .began), [])
        XCTAssertEqual(across(harness), most, "no farther than its last column")
        XCTAssertEqual(scroll(harness, at: at, by: 0, 0, .mayBegin), [0], "the next one begins as the first")
        // Beside the table there is nothing to scroll.
        XCTAssertEqual(scroll(harness, at: beside, by: -50, 2, .began), [2])
        XCTAssertEqual(scroll(harness, at: at, by: -50, 2), [2])
        XCTAssertEqual(across(harness), most)
        scroll(harness, at: at, by: -9000, 0, .began)
        XCTAssertEqual(across(harness), 0)
        // An ordinary mouse's wheel has no gesture, and comes in lines.
        let wheel = Scroll()
        (wheel.delta, wheel.place, wheel.isPrecise) = (NSPoint(x: -3, y: 0), text.convert(at, to: nil), false)
        text.scrollWheel(with: wheel)
        XCTAssertEqual(across(harness), 48)
        wheel.delta = NSPoint(x: -1, y: -3)
        XCTAssertEqual(text.eventsForPage(wheel).count, 1)
        XCTAssertEqual(across(harness), 48)
    }

    /// Fingers that go down go on where they began, on a table too, whichever way their first points go.
    func testTheWayAGestureGoesIsSeenAfterItsFirstPoints() throws {
        let harness = harness("Before\n\nTABLE\n\nAfter"), at = try center(harness)
        XCTAssertEqual(scroll(harness, at: at, by: 1, 0, .began), [])
        XCTAssertEqual(scroll(harness, at: at, by: 1, 12), [0, 12], "all of it is the page's")
        XCTAssertEqual(scroll(harness, at: at, by: 40, 2), [2])
        XCTAssertEqual(scroll(harness, at: at, by: 0, 0, .ended), [0])
        XCTAssertEqual(scroll(harness, at: at, by: 40, 20, [], momentum: .began), [20])
        XCTAssertEqual(across(harness), 0)
        // The other way round, and with a first event that goes nowhere.
        XCTAssertEqual(scroll(harness, at: at, by: 0, 0, .began), [])
        XCTAssertEqual(scroll(harness, at: at, by: 0, 1), [])
        XCTAssertEqual(scroll(harness, at: at, by: 12, 1), [])
        XCTAssertEqual(across(harness), 12)
        // One that ends before it has gone anywhere moves nothing, and one that goes both ways alike is the page's.
        XCTAssertEqual(scroll(harness, at: at, by: 1, 1, .began), [])
        XCTAssertEqual(scroll(harness, at: at, by: 0, 0, .ended), [])
        XCTAssertEqual(scroll(harness, at: at, by: 9, 9, .began), [9])
        XCTAssertEqual(across(harness), 12)
    }

    func testAPageWithoutWideTablesIsLeftAlone() throws {
        let harness = harness("Before\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nAfter"), text = harness.text
        let layout = try XCTUnwrap(text.tableFrame(0)).layout
        XCTAssertFalse(layout.isWide)
        XCTAssertFalse(text.scrollTable(0, to: 50))
        XCTAssertEqual(across(harness), 0)
        XCTAssertTrue(text.tableBars.isEmpty)
    }

    func testAClickGoesToTheCellThatShowsThere() throws {
        let harness = harness("Before\n\nTABLE\n\nAfter"), text = harness.text
        text.scrollTable(0, to: 500)
        let (window, corner, layout) = try XCTUnwrap(text.tableFrame(0))
        XCTAssertEqual(corner, NSPoint(x: window.minX - 500, y: window.minY))
        for column in 0..<14 {
            let cell = layout.textRect(.init(row: 2, column: column)).offsetBy(dx: corner.x, dy: corner.y)
            let point = NSPoint(x: cell.minX + 4, y: cell.midY), found = text.tableCell(at: point)
            if window.contains(point) {
                XCTAssertEqual(found?.column, column)
                XCTAssertEqual(found?.row, 2)
            } else {
                XCTAssertNil(found, "column \(column) is out of sight")
            }
        }
        // It opens with the caret where the click was.
        let column = try XCTUnwrap(text.tableCell(at: NSPoint(x: window.midX, y: window.midY))).column
        let cell = layout.textRect(.init(row: 2, column: column)).offsetBy(dx: corner.x, dy: corner.y)
        text.editCell(table: 0, row: 2, column: column, at: .drawn(NSPoint(x: cell.minX + 1, y: cell.minY + 5)))
        XCTAssertEqual(text.cellEditor?.string, "words of cell \(column) in 2")
        XCTAssertEqual(text.cellEditor?.selectedRange().location, 0)
    }

    /// Where the field over the cell being edited is, in the text view.
    private func field(_ harness: Harness) throws -> NSRect {
        let editor = try XCTUnwrap(harness.text.cellEditor)
        return harness.text.convert(editor.bounds, from: editor)
    }

    func testTheCellBeingEditedComesIntoView() throws {
        let harness = harness("Before\n\nTABLE\n\nAfter"), text = harness.text
        func assertInView(_ message: String) throws {
            let window = try XCTUnwrap(text.tableFrame(0)).window, field = try field(harness), part = try XCTUnwrap(text.cellEditor?.superview)
            XCTAssertTrue(field.minX >= window.minX && field.maxX <= window.maxX, "\(message): \(field) in \(window)")
            XCTAssertTrue(part.clipsToBounds && window.contains(NSRect(x: part.frame.minX, y: part.frame.minY, width: part.frame.width, height: 10)), message)
        }
        text.editCell(table: 0, row: 1, column: 0, at: .end)
        for column in 1..<14 {
            text.stepCell(.next)
            XCTAssertEqual(text.editedCell?.column, column)
            try assertInView("column \(column)")
        }
        let layout = try XCTUnwrap(text.tableFrame(0)).layout, most = layout.size.width - layout.room
        XCTAssertEqual(across(harness), most, "at its end")
        // Scrolled away meanwhile, it is back with the next key.
        let before = try field(harness)
        text.scrollTable(0, to: 0)
        XCTAssertEqual(try field(harness).minX, before.minX + most, accuracy: 0.01, "the field goes with its cell")
        text.cellEditor?.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
        try assertInView("typed")
        XCTAssertTrue(text.source.contains("words of cell 13 in 1!"))
        text.scrollTable(0, to: 0)
        text.leaveCell(down: true, x: 5)
        XCTAssertEqual(text.editedCell.map { [$0.row, $0.column] }, [2, 13], "down stays in the column")
        try assertInView("down")
        // A column put in after the last one.
        text.changeTable(.columnRight)
        XCTAssertEqual(text.editedCell?.column, 14)
        try assertInView("a new column")
        // The first one again.
        text.editCell(table: 0, row: 2, column: 0, at: .start)
        XCTAssertEqual(across(harness), 0)
    }

    func testATableStaysWhereItWasScrolledTo() throws {
        let harness = harness("Before\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nBetween\n\nTABLE\n\nAfter\n\nTABLE\n"), text = harness.text
        text.scrollTable(1, to: 120)
        text.scrollTable(2, to: 240)
        XCTAssertEqual([across(harness, 1), across(harness, 2)], [120, 240])
        func change(_ from: String, to: String) { text.syncSource(text.source.replacingOccurrences(of: from, with: to)) }
        change("Before", to: "Before all of it")
        XCTAssertEqual([across(harness, 1), across(harness, 2)], [120, 240])
        // One table less, and two more.
        change("| a | b |\n|---|---|\n| 1 | 2 |", to: "paragraph")
        XCTAssertEqual([across(harness, 0), across(harness, 1)], [120, 240])
        change("paragraph", to: "| a | b |\n|---|---|\n| 1 | 2 |\n\n| c | d |\n|---|---|\n| 3 | 4 |")
        XCTAssertEqual([across(harness, 2), across(harness, 3)], [120, 240])
        // A cell of the first one of them typed in.
        let cell = (text.source as NSString).range(of: "cell 5 in 2")
        text.syncSource((text.source as NSString).replacingCharacters(in: cell, with: "cell five in 2"))
        XCTAssertEqual([across(harness, 2), across(harness, 3)], [120, 240])
        // A larger type, and a page wide enough for less of it.
        text.setLook(theme: text.theme, metrics: MarkdownMetrics(codeSize: 15, codeFamily: nil))
        XCTAssertEqual([across(harness, 2), across(harness, 3)], [120, 240])
        text.setSource("TABLE\n\nTABLE".replacingOccurrences(of: "TABLE", with: Self.table()), base: nil, root: nil)
        XCTAssertEqual([across(harness, 0), across(harness, 1)], [0, 0], "another file starts anew")
    }

    func testATableWiderThanThePageHasABarToDrag() throws {
        let harness = harness("Before\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nTABLE\n\nAfter" + String(repeating: "\n\nmore", count: 60)), text = harness.text
        XCTAssertEqual(Array(text.tableBars.keys), [1])
        let bar = try XCTUnwrap(text.tableBars[1]), (window, _, layout) = try XCTUnwrap(text.tableFrame(1)), most = layout.size.width - layout.room
        XCTAssertTrue(window.contains(bar.frame) && bar.superview === text, "\(bar.frame) in \(window)")
        XCTAssertEqual(bar.frame.maxY, window.maxY - 1)
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: bar.convert(NSPoint(x: x, y: 4), to: nil), modifierFlags: [], timestamp: 0,
                               windowNumber: harness.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        // Taken hold of, it goes with the mouse and does not jump before.
        XCTAssertTrue(text.hitTest(text.superview!.convert(NSPoint(x: bar.frame.minX + 10, y: bar.frame.midY), from: text)) === bar)
        bar.mouseDown(with: mouse(.leftMouseDown, 10))
        XCTAssertEqual(across(harness, 1), 0)
        bar.mouseDragged(with: mouse(.leftMouseDragged, 60))
        XCTAssertEqual(across(harness, 1), 50 / (bar.bounds.width * (1 - layout.room / layout.size.width)) * most, accuracy: 0.5)
        bar.mouseDragged(with: mouse(.leftMouseDragged, 5000))
        XCTAssertEqual(across(harness, 1), most)
        bar.mouseUp(with: mouse(.leftMouseUp, 5000))
        // Beside its thumb: the thumb goes there.
        bar.mouseDown(with: mouse(.leftMouseDown, 2))
        XCTAssertEqual(across(harness, 1), 0)
        bar.mouseUp(with: mouse(.leftMouseUp, 2))
        XCTAssertTrue(text.isOnTableBar(NSPoint(x: bar.frame.midX, y: bar.frame.midY)))
        // Out of sight it is gone, and it comes back.
        harness.scroll(to: window.maxY + 40)
        XCTAssertTrue(text.tableBars.isEmpty)
        XCTAssertNil(bar.superview)
        harness.scroll(to: 0)
        XCTAssertEqual(Array(text.tableBars.keys), [1])
    }

    /// Of a table that goes on below, the bar is at the bottom of what shows.
    func testTheBarOfALongTableIsInView() throws {
        let harness = harness("Before\n\n" + Self.table(rows: 60) + "\n\nAfter" + String(repeating: "\n\nmore", count: 60)), text = harness.text
        let window = try XCTUnwrap(text.tableFrame(0)).window
        XCTAssertGreaterThan(window.height, 1500)
        for y in [0, 200, 900] as [CGFloat] {
            harness.scroll(to: y)
            XCTAssertEqual(try XCTUnwrap(text.tableBars[0]).frame.maxY, y + 400 - 1)
        }
        harness.scroll(to: window.maxY - 200)
        XCTAssertEqual(try XCTUnwrap(text.tableBars[0]).frame.maxY, window.maxY - 1)
        // Only its first line shows: the bar would be over it.
        let below = self.harness(String(repeating: "more\n\n", count: 30) + Self.table(rows: 60)), top = try XCTUnwrap(below.text.tableFrame(0)).window.minY
        below.scroll(to: top - 400 + 50)
        XCTAssertTrue(below.text.tableBars.isEmpty)
        below.scroll(to: top - 400 + 70)
        XCTAssertEqual(below.text.tableBars.count, 1)
    }

    /// What is past the sides of the page is out of sight. (The page itself draws nothing beside its text, but a table in a list has
    /// room on its left.)
    func testNothingIsDrawnBesideTheTable() throws {
        try assertNothingIsBesideTheTable("Before\n\nTABLE\n\nAfter", "table-wide")
        try assertNothingIsBesideTheTable("- Before\n\n  " + Self.table().replacingOccurrences(of: "\n", with: "\n  ") + "\n\nAfter", "table-wide-in-list")
    }

    private func assertNothingIsBesideTheTable(_ source: String, _ name: String) throws {
        let harness = harness(source), text = harness.text
        harness.snapshot(name)
        let window = try XCTUnwrap(text.tableFrame(0)).window
        func picture() throws -> NSBitmapImageRep {
            let bitmap = try XCTUnwrap(text.bitmapImageRepForCachingDisplay(in: text.bounds))
            text.cacheDisplay(in: text.bounds, to: bitmap)
            return bitmap
        }
        /// How far the brightest and the darkest of what is between two places across are from each other, all down the table.
        func contrast(_ bitmap: NSBitmapImageRep, _ from: CGFloat, _ to: CGFloat) -> CGFloat {
            let scale = CGFloat(bitmap.pixelsWide) / text.bounds.width
            var least: CGFloat = 1, most: CGFloat = 0
            for x in stride(from: Int((from * scale).rounded()), to: Int((to * scale).rounded()), by: 1) {
                for y in stride(from: Int((window.minY + 8) * scale), to: Int((window.maxY - 12) * scale), by: 1) {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    let shade = (color.redComponent + color.greenComponent + color.blueComponent) / 3
                    (least, most) = (min(least, shade), max(most, shade))
                }
            }
            return most - least
        }
        func assertClear(_ bitmap: NSBitmapImageRep, _ message: String) {
            XCTAssertLessThan(contrast(bitmap, 0, window.minX - 1), 0.01, "\(name) \(message), left of the table")
            XCTAssertLessThan(contrast(bitmap, window.maxX + 1, text.bounds.width), 0.01, "\(name) \(message), right of the table")
        }
        for offset in [0, 130, 700, 9000] as [CGFloat] {
            text.scrollTable(0, to: offset)
            let bitmap = try picture()
            assertClear(bitmap, "at \(offset)")
            XCTAssertGreaterThan(contrast(bitmap, window.minX + 4, window.maxX - 4), 0.4, "\(name) at \(offset), text")
            XCTAssertLessThan(contrast(bitmap, window.minX, window.minX + 1), 0.15, "\(name) at \(offset), its outline is over the text")
        }
        harness.snapshot(name + "-end")
        // The cell being edited, half out of sight: neither its field nor the ring round it is beside the table.
        text.editCell(table: 0, row: 1, column: 5, at: .end)
        let layout = try XCTUnwrap(text.tableFrame(0)).layout, cell = layout.cellRect(.init(row: 1, column: 5))
        for offset in [cell.midX, cell.midX - layout.room] {
            text.scrollTable(0, to: offset)
            harness.snapshot(name + "-editing-\(Int(offset))")
            assertClear(try picture(), "at \(offset), with a cell being edited")
        }
    }
}
