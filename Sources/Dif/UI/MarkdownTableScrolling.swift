import AppKit

/// Tables wider than the page. What shows of one is a window onto it, which is scrolled sideways: with a gesture, with a mouse's wheel and
/// Shift, or with the bar at its foot.
extension MarkdownTextView {
    /// How far a table is scrolled to the right.
    func across(_ table: Int, _ layout: MarkdownTableLayout) -> CGFloat {
        min(tablesAcross[table] ?? 0, max(0, layout.size.width - layout.room))
    }

    /// Scrolls a table to a place, or as near to it as it goes. Returns whether that is another one.
    @discardableResult
    func scrollTable(_ table: Int, to place: CGFloat) -> Bool {
        guard let (window, _, layout) = tableFrame(table), layout.isWide else { return false }
        let before = across(table, layout)
        tablesAcross[table] = max(0, place)
        guard across(table, layout) != before else { return false }
        setNeedsDisplay(window)
        if editedCell?.table == table { positionCellEditor() }
        placeTableBars()
        return true
    }

    /// Where two fingers on a trackpad take what is under them.
    enum Gesture {
        /// Up and down, or they began beside the tables.
        case page
        /// They began on this table and have not gone far enough to tell: what came of them so far.
        case open(Int, [NSEvent])
        /// Sideways, with this table, wherever that one is by then.
        case across(Int)
    }

    /// Scrolls a table wider than the page with what goes sideways over it. Returns what is left for the page: the event as a rule, nothing,
    /// or all there was of a gesture once it turns out to go up or down.
    ///
    /// (The view round a scroll view can ask for the gestures that go sideways, with `wantsForwardedScrollEvents`. But of two in a row the
    /// second one did nothing then, on macOS 15 and 26.)
    func eventsForPage(_ event: NSEvent) -> [NSEvent] {
        func tableThere() -> Int? {
            let point = convert(event.locationInWindow, from: nil)
            return tablesShown().first { $0.window.contains(point) }?.table
        }
        func scroll(_ table: Int, by step: CGFloat) {
            if step != 0, let layout = tableFrame(table)?.layout { scrollTable(table, to: across(table, layout) - step) }
        }
        if event.phase.isEmpty, event.momentumPhase.isEmpty {
            // An ordinary mouse's wheel, sideways or with Shift.
            guard abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY), let table = tableThere() else { return [event] }
            scroll(table, by: event.scrollingDeltaX * (event.hasPreciseScrollingDeltas ? 1 : 16))
            return []
        }
        if event.phase.contains(.mayBegin) { gesture = .page }
        if event.phase.contains(.began) { gesture = tableThere().map { .open($0, []) } ?? .page }
        switch gesture {
        case .page:
            return [event]
        case .across(let table):
            scroll(table, by: event.scrollingDeltaX)
            return []
        case .open(let table, let before):
            let events = before + [event]
            let x = events.reduce(0) { $0 + $1.scrollingDeltaX }, y = events.reduce(0) { $0 + $1.scrollingDeltaY }
            // The first points can go anywhere. (Fingers that come off again before that moved nothing.)
            if max(abs(x), abs(y)) < 3 {
                gesture = .open(table, events)
                return []
            }
            gesture = abs(x) > abs(y) ? .across(table) : .page
            guard case .across = gesture else { return events }
            scroll(table, by: x)
            return []
        }
    }

    /// Brings the cell being edited into view.
    func showEditedCell() {
        guard let cell = editedCell, let (_, _, layout) = tableFrame(cell.table), layout.isWide else { return }
        let rect = layout.cellRect(.init(row: cell.row, column: cell.column)), now = across(cell.table, layout)
        if rect.minX < now || rect.width > layout.room {
            scrollTable(cell.table, to: rect.minX)
        } else if rect.maxX > now + layout.room {
            scrollTable(cell.table, to: rect.maxX - layout.room)
        }
    }

    /// Where the tables that are scrolled start in the text, and how far they are.
    func scrolledTables() -> [(start: Int, across: CGFloat)] {
        tablesAcross.filter { document.tables.indices.contains($0.key) && $0.value > 0 }.map { (start(ofTable: $0.key), $0.value) }
    }

    /// Tables stay where they were scrolled to while the text changes. Which number one has can change with the text before it.
    func restoreScrolledTables(_ scrolled: [(start: Int, across: CGFloat)], edited: NSRange, delta: Int) {
        tablesAcross = [:]
        guard !scrolled.isEmpty else { return }
        let numbers = Dictionary(uniqueKeysWithValues: document.tables.indices.map { (start(ofTable: $0), $0) })
        for (start, across) in scrolled {
            // Of one that begins where the change does, either can be so.
            if let table = (start <= edited.location ? numbers[start] : nil) ?? (start >= edited.location ? numbers[start + delta] : nil) {
                tablesAcross[table] = across
            }
        }
    }

    private func start(ofTable table: Int) -> Int { document.lines[document.tables[table].lines.lowerBound].range.lowerBound }

    /// Whether a point of the view is on the bar of a table.
    func isOnTableBar(_ point: NSPoint) -> Bool { tableBars.values.contains { $0.frame.contains(point) } }

    /// The bars drawn again, in another look.
    func redrawTableBars() { tableBars.values.forEach { $0.needsDisplay = true } }

    /// The tables wider than the page that show, and where.
    private func tablesShown() -> [(table: Int, window: NSRect, layout: MarkdownTableLayout)] {
        guard !document.tables.isEmpty, let manager = layoutManager, let container = textContainer else { return [] }
        let origin = textContainerOrigin
        let glyphs = manager.glyphRange(forBoundingRectWithoutAdditionalLayout: visibleRect.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        let characters = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let lines = document.lineIndex(at: characters.location)...document.lineIndex(at: NSMaxRange(characters))
        return document.tables.indices.compactMap { table in
            guard document.tables[table].lines.overlaps(lines), let (window, _, layout) = tableFrame(table), layout.isWide else { return nil }
            return (table, window, layout)
        }
    }

    /// Puts a bar at the foot of every table wider than the page, or at the bottom of what shows of one that goes on below.
    func placeTableBars() {
        let shown = visibleRect
        var tables = Set(tableBars.keys)
        for (table, window, layout) in tablesShown() {
            let bottom = min(window.maxY, shown.maxY)
            // (On the first line of a table that only just comes into view it would be over the text.)
            guard window.maxY <= shown.maxY || bottom - window.minY > 64 else { continue }
            tables.remove(table)
            let bar = tableBars[table] ?? MarkdownTableBar(page: self)
            if tableBars[table] == nil {
                tableBars[table] = bar
                addSubview(bar)
            }
            bar.table = table
            bar.part = (across(table, layout), layout.room, layout.size.width)
            bar.frame = NSRect(x: window.minX + 6, y: bottom - 9, width: max(0, window.width - 12), height: 8)
        }
        for table in tables where tableBars[table]?.isDragged != true {
            tableBars.removeValue(forKey: table)?.removeFromSuperview()
        }
    }
}

/// The bar at the foot of a table wider than the page: which part of the table shows, to be dragged.
final class MarkdownTableBar: NSView {
    var table = 0
    /// How far the table is scrolled, how much of its width shows, and its width.
    var part: (offset: CGFloat, room: CGFloat, width: CGFloat) = (0, 1, 1) { didSet { if part != oldValue { needsDisplay = true } } }
    private weak var page: MarkdownTextView?
    /// Where the thumb was taken hold of, from its left end.
    private var grab: CGFloat? { didSet { needsDisplay = true } }
    private var isHovered = false { didSet { needsDisplay = true } }
    var isDragged: Bool { grab != nil }

    init(page: MarkdownTextView) {
        self.page = page
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    private var thumb: NSRect {
        let width = min(bounds.width, max(24, bounds.width * part.room / part.width))
        return NSRect(x: (bounds.width - width) * part.offset / max(1, part.width - part.room), y: 0, width: width, height: bounds.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let page else { return }
        let isHot = isHovered || isDragged, isStrong = Settings.shared.prominentScrollbars
        let thumb = thumb.insetBy(dx: 0, dy: isHot || isStrong ? 0.5 : 1.5)
        page.theme.text.withAlphaComponent(isHot ? 0.55 : isStrong ? 0.42 : 0.26).setFill()
        NSBezierPath(roundedRect: thumb, xRadius: thumb.height / 2, yRadius: thumb.height / 2).fill()
    }

    override func mouseDown(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x, thumb = thumb
        grab = x >= thumb.minX && x <= thumb.maxX ? x - thumb.minX : thumb.width / 2
        mouseDragged(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        let travel = bounds.width - thumb.width
        guard let grab, travel > 0 else { return }
        page?.scrollTable(table, to: (convert(event.locationInWindow, from: nil).x - grab) / travel * (part.width - part.room))
    }

    override func mouseUp(with event: NSEvent) {
        grab = nil
        page?.placeTableBars()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .cursorUpdate], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }
}

/// What shows of the field over the cell being edited: of a table wider than the page, no more than of the table.
final class MarkdownCellWindow: NSView {
    override var isFlipped: Bool { true }

    /// The cells round the field are the page's to click.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}
