import AppKit
import XCTest
@testable import DifKit

/// Pages with words written from right to left among the others (#207).
@MainActor
final class MarkdownDirectionTests: XCTestCase {
    /// Ends the tests when a page is not laid out within ten seconds: that one never would be.
    private final class Watch: @unchecked Sendable {
        private let lock = NSLock()
        private var since = Date(), what: String?

        init() {
            Thread.detachNewThread { [weak self] in
                while true {
                    Thread.sleep(forTimeInterval: 0.5)
                    guard let self else { return }
                    self.lock.lock()
                    let late = self.what.flatMap { Date().timeIntervalSince(self.since) > 10 ? $0 : nil }
                    self.lock.unlock()
                    guard let late else { continue }
                    FileHandle.standardError.write(Data("error: never laid out: \(late)\n".utf8))
                    _exit(3)
                }
            }
        }

        func begin(_ text: String) { lock.lock(); since = Date(); what = text; lock.unlock() }
        func end() { lock.lock(); what = nil; lock.unlock() }
    }

    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private func page(_ source: String, folder: URL? = nil) -> MarkdownTextView {
        let page = MarkdownTextView(theme: MarkdownTheme(dark: false), metrics: MarkdownMetrics(codeSize: 14, codeFamily: nil))
        page.setSource(source, base: folder, root: folder, revision: nil)
        return page
    }

    private struct Fragment: Equatable {
        var glyphs: NSRange, rect: NSRect, used: NSRect, first: NSPoint
    }

    private func layOut(_ page: MarkdownTextView, width: CGFloat) -> [Fragment] {
        page.setFrameSize(NSSize(width: width, height: page.frame.height))
        let manager = page.layoutManager!, container = page.textContainer!
        manager.ensureLayout(for: container)
        var fragments: [Fragment] = []
        manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) { rect, used, _, glyphs, _ in
            fragments.append(Fragment(glyphs: glyphs, rect: rect, used: used, first: manager.location(forGlyphAt: glyphs.location)))
        }
        return fragments
    }

    /// Lines the text system by itself never gets done with, each at some width between 170 and 330.
    private static let known = [
        "- [عربي](docs/ar.md)、[`docs/ar.md`](docs/ar.md)",
        "- العربية、the page[`docs/ar.md`](docs/ar.md)支持locale已完成 ",
        "- [عربي](docs/ar.md)语言`i18n/`界面方向locale[`docs/ar.md`](docs/ar.md)语言",
        "## **عربي**عربي，[`docs/ar.md`](docs/ar.md) 已完成",
        "> 中文、 العربية[文档](docs/a.md)`README.md`**العربية**[`docs/ar.md`](docs/ar.md)、the page",
        "**عربي**`ar-SA`English[文档](docs/a.md)localeEnglish[`docs/ar.md`](docs/ar.md)**عربي**、the page中文",
        "- 语言locale 语言**重点**界面方向**العربية**`README.md``العربية`[文档](docs/a.md)",
        "> **عربي**语言[文档](docs/a.md)、عربي[`docs/ar.md`](docs/ar.md)",
        "- عربي[文档](docs/a.md)中文[`docs/ar.md`](docs/ar.md)：中文**重点**：",
        // This one is only too much for it as long as hidden characters are taken for letters, and all else is right.
        "已完成界面方向[العربية](docs/ar.md)English：：**重点**✅[文档](docs/a.md)）",
    ]

    func testAPageWithWordsWrittenFromRightToLeftIsLaidOutAtEveryWidth() {
        let watch = Watch()
        for source in Self.known {
            let page = page(source)
            for width in stride(from: CGFloat(170), through: 1000, by: 1) {
                watch.begin("\(width) wide: \(source)")
                let fragments = layOut(page, width: width)
                watch.end()
                check(fragments, of: page, "\(width) wide: \(source)")
            }
        }
    }

    /// The rule for the end of a line holds by itself, should such a paragraph ever be set as the others are.
    func testALineHasAnEndInAParagraphSetAsTheOthers() {
        let watch = Watch()
        for source in Self.known {
            let page = page(source), all = NSRange(location: 0, length: page.string.utf16.count)
            page.textStorage!.removeAttribute(.markdownTurned, range: all)
            page.layoutManager!.invalidateGlyphs(forCharacterRange: all, changeInLength: 0, actualCharacterRange: nil)
            page.layoutManager!.invalidateLayout(forCharacterRange: all, actualCharacterRange: nil)
            for width in stride(from: CGFloat(170), through: 600, by: 1) {
                watch.begin("\(width) wide, set as the others are: \(source)")
                let fragments = layOut(page, width: width)
                watch.end()
                check(fragments, of: page, "\(width) wide, set as the others are: \(source)")
            }
        }
    }

    func testMadeUpPagesWithWordsWrittenFromRightToLeftAreLaidOut() {
        let foreign = ["العربية", "עברית", "عربي", "\u{200F}"]
        let bits = ["支持", "中文", "English", "、", "，", " ", "\t", "**重点**", "`README.md`", "`i18n/`", "[文档](docs/a.md)", "[`docs/ar.md`](docs/ar.md)",
                    "已完成", "✅", "⚠️", "（", "）", "：", "![图](none.png)", "$x^2$", "<kbd>⌘K</kbd>", "~~旧~~", "`ar-SA`", "a", "the page", "  \n"]
        let watch = Watch()
        var random = Seeded(state: 207)
        for _ in 0..<400 {
            var parts = (0..<Int.random(in: 2...14, using: &random)).map { _ in bits.randomElement(using: &random)! }
            for _ in 0..<Int.random(in: 1...3, using: &random) {
                let word = foreign.randomElement(using: &random)!
                parts.insert([word, "`\(word)`", "**\(word)**", "[\(word)](docs/ar.md)"].randomElement(using: &random)!, at: Int.random(in: 0...parts.count, using: &random))
            }
            // An entry four levels down has next to no room in a narrow page.
            let depth = Int.random(in: 0...4, using: &random)
            let source = Bool.random(using: &random)
                ? ["", "- ", "- [x] ", "> ", "> - ", "## "].randomElement(using: &random)! + parts.joined()
                : (0..<depth).map { String(repeating: "  ", count: $0) + "- a\n" }.joined() + String(repeating: "  ", count: depth) + "- " + parts.joined()
            let page = page(source)
            for _ in 0..<15 {
                let width = CGFloat(Int.random(in: 170...(Bool.random(using: &random) ? 240 : 700), using: &random))
                watch.begin("\(width) wide: \(source.debugDescription)")
                let fragments = layOut(page, width: width)
                watch.end()
                check(fragments, of: page, "\(width) wide: \(source.debugDescription)")
            }
        }
    }

    /// Every glyph is in a line, the lines follow each other, and what is seen of each is within the column.
    private func check(_ fragments: [Fragment], of page: MarkdownTextView, _ message: String, line: UInt = #line) {
        var next = 0, bottom: CGFloat = 0
        for fragment in fragments {
            guard fragment.glyphs.location == next, fragment.glyphs.length > 0, fragment.rect.minY >= bottom - 0.01 else {
                return XCTFail("the lines do not follow each other: \(message)", line: line)
            }
            // (A row that starts with code stands that much further in.)
            XCTAssertLessThanOrEqual(fragment.used.maxX, fragment.rect.maxX + MarkdownTextView.chipPadding + 0.5, "past the column: \(message)", line: line)
            next = NSMaxRange(fragment.glyphs)
            bottom = fragment.rect.maxY
        }
        XCTAssertEqual(next, page.layoutManager!.numberOfGlyphs, message, line: line)
    }

    /// The answers are the typesetter's alone: anybody else who asks is told what is there.
    func testHiddenCharactersStayWhatTheyAreForEverybodyElse() {
        let page = page("[عربي](docs/ar.md) and\n[文档](docs/a.md) and")
        _ = layOut(page, width: 400)
        let manager = page.layoutManager!, count = manager.numberOfGlyphs, text = page.string as NSString
        var properties = [NSLayoutManager.GlyphProperty](repeating: [], count: count), characters = [Int](repeating: 0, count: count)
        XCTAssertEqual(manager.getGlyphs(in: NSRange(location: 0, length: count), glyphs: nil, properties: &properties, characterIndexes: &characters, bidiLevels: nil), count)
        let lineBreak = text.range(of: "\n").location
        var hidden = 0
        for (property, character) in zip(properties, characters) {
            if page.textStorage!.attribute(.markdownHidden, at: character, effectiveRange: nil) != nil {
                hidden += 1
                XCTAssertEqual(property, .null, "\(character)")
            } else if page.textStorage!.attribute(.markdownBox, at: character, effectiveRange: nil) == nil, character != lineBreak {
                XCTAssertEqual(property, text.character(at: character) == 32 ? .elastic : [], "\(character)")
            }
        }
        XCTAssertEqual(hidden, "](docs/ar.md)](docs/a.md)".count)
    }

    // MARK: What is seen

    /// A character that shows: its glyph, the row it is in and where it stands there.
    private struct Seen: Equatable {
        var character: String, glyph: CGGlyph, row: Int, x: Int
    }

    private func seen(_ page: MarkdownTextView, width: CGFloat) -> [Seen] {
        let fragments = layOut(page, width: width)
        let manager = page.layoutManager!, text = page.string as NSString
        return fragments.enumerated().flatMap { row, fragment in
            (fragment.glyphs.location..<NSMaxRange(fragment.glyphs)).compactMap { glyph -> Seen? in
                guard manager.propertyForGlyph(at: glyph).isDisjoint(with: [.null, .controlCharacter]) else { return nil }
                return Seen(character: text.substring(with: NSRange(location: manager.characterIndexForGlyph(at: glyph), length: 1)),
                            glyph: manager.cgGlyph(at: glyph), row: row, x: Int((manager.location(forGlyphAt: glyph).x * 2).rounded()))
            }
        }
    }

    /// What shows, row by row and from left to right, without the spaces.
    private func leftToRight(_ page: MarkdownTextView, width: CGFloat) -> [String] {
        let manager = page.layoutManager!, text = page.string as NSString
        return layOut(page, width: width).map { row in
            var places: [Int: CGFloat] = [:] // (a letter can have more than one glyph)
            for glyph in row.glyphs.location..<NSMaxRange(row.glyphs) where manager.propertyForGlyph(at: glyph).isEmpty {
                let character = manager.characterIndexForGlyph(at: glyph)
                places[character] = min(places[character] ?? .infinity, manager.location(forGlyphAt: glyph).x)
            }
            return places.sorted { $0.value < $1.value }.map { text.substring(with: NSRange(location: $0.key, length: 1)) }.joined()
        }
    }

    /// Lines of words in both directions, with markup and without: with these kinds of it, or with links and something struck out, in which
    /// words are as wide as they are without.
    private func pairs(_ count: Int, most: Int = 30, _ kinds: (String) -> [String] = { ["[\($0)](docs/a.md)", "~~\($0)~~", "[\($0)](<docs/a b.md>)"] },
                       plainly: (String) -> String = { $0 }) -> [(marked: String, plain: String)] {
        let words = ["العربية", "עברית", "عربي،", "文档", "说明，", "the", "page", "（完成）", "رابط", "2026", "config:", "קישור."]
        var random = Seeded(state: 2070)
        return (0..<count).map { number in
            var marked = [["עברית", "数据库", "تعليمات", "The"][number % 4]], plain = marked
            for _ in 0..<Int.random(in: 4...most, using: &random) {
                let word = words.randomElement(using: &random)!, kinds = kinds(word) + [word, word], kind = Int.random(in: 0..<kinds.count, using: &random)
                plain.append(kind < kinds.count - 2 ? plainly(word) : word)
                marked.append(kinds[kind])
            }
            return (marked.joined(separator: " "), plain.joined(separator: " "))
        }
    }

    /// What is hidden makes no difference to the rest: no bracket shows, no room is kept, and every letter is the one it was.
    func testWordsStandAsTheyWouldWithoutTheMarkup() {
        expectTheSame(pairs(60), at: [260, 411, 700, 1000])
        // Of two spaces that a row ends with one can be the link's.
        expectTheSame(pairs(40, { ["[\($0) ](docs/a.md)"] }, plainly: { $0 + " " }), at: Array(stride(from: 200, through: 420, by: 20)))
    }

    /// Nor in the middle of a word: its letters join as they do without. (Two letters the font moves closer to each other can be apart; with
    /// Chinese punctuation that is half a letter.)
    func testPartsOfWordsStandAsTheyWouldWithoutTheMarkup() {
        expectTheSame(pairs(40) { word in
            guard MarkdownTypesetter.turns(word as NSString, in: NSRange(location: 0, length: 1)) || word.allSatisfy(\.isASCII) else { return ["[\(word)](docs/a.md)"] }
            let first = word.prefix(2), rest = word.dropFirst(2)
            return ["[\(first)](docs/a.md)\(rest)", "\(first)[\(rest)](docs/a.md)", "\(first)<!-- the -->\(rest)"]
        }, at: [4000], within: 2)
    }

    /// Lines with markup and without are the same letters in the same places, give or take so many half points.
    private func expectTheSame(_ pairs: [(marked: String, plain: String)], at widths: [CGFloat], within room: Int = 0) {
        func same(_ a: Seen, _ b: Seen) -> Bool { a.character == b.character && a.glyph == b.glyph && a.row == b.row && abs(a.x - b.x) <= room }
        let watch = Watch()
        for (marked, plain) in pairs {
            let page = page(marked), other = self.page(plain)
            for width in widths {
                watch.begin("\(width) wide: \(marked)")
                let ours = seen(page, width: width), theirs = seen(other, width: width)
                if ours.count != theirs.count || zip(ours, theirs).contains(where: { !same($0, $1) }) {
                    let at = zip(ours, theirs).enumerated().first { !same($0.element.0, $0.element.1) }?.offset ?? min(ours.count, theirs.count)
                    func part(_ list: [Seen]) -> String { list[max(0, at - 3)..<min(list.count, at + 4)].map { "\($0.character)/\($0.glyph)/\($0.row)/\($0.x)" }.joined(separator: " ") }
                    XCTFail("\(width) wide, the \(at)th of \(ours.count) and \(theirs.count): \(part(ours)) — without: \(part(theirs)) — \(marked)")
                }
                watch.end()
            }
        }
    }

    /// Strong words take other room than the words alone; they stand in the same order.
    func testWordsStandInTheSameOrderWithoutTheMarkup() {
        for (marked, plain) in pairs(60, most: 9, { ["**\($0)**", "[**\($0)**](docs/a.md)", "*\($0)*<!-- the -->"] }) {
            let ours = leftToRight(page(marked), width: 2000)
            XCTAssertEqual(ours.count, 1)
            XCTAssertEqual(ours, leftToRight(page(plain), width: 2000), marked)
        }
    }

    /// So does code; but what it begins or ends with, as the colon of `config:`, stays with its letters, as it would between two marks
    /// of their direction.
    func testCodeStaysTogether() {
        func marks(_ word: String) -> String {
            word == "2026" ? word : MarkdownTypesetter.turns(word as NSString, in: NSRange(location: 0, length: 1)) ? "\u{200F}\(word)\u{200F}" : "\u{200E}\(word)\u{200E}"
        }
        for (marked, plain) in pairs(100, most: 9, { ["`\($0)`", "[`\($0)`](docs/a.md)", "<kbd>\($0)</kbd>"] }, plainly: marks) {
            let ours = leftToRight(page(marked), width: 2000)
            XCTAssertEqual(ours.count, 1)
            XCTAssertEqual(ours, leftToRight(page(plain), width: 2000).map { $0.filter { !"\u{200E}\u{200F}".contains($0) } }, marked)
        }
    }

    /// The room beside code is where the code is: nothing else comes between the two.
    func testCodeHasItsRoomBesideIt() {
        for source in ["עברית [page](a.md) and [`docs/b.md`](b.md) דהו", "עברית `config` אבג", "the `code` of an עברית `config:` end", "עברית `אבג` the `x == y` page", "the page `עברית` end"] {
            let page = page(source), manager = page.layoutManager!
            _ = layOut(page, width: 900)
            page.textStorage!.enumerateAttribute(.markdownChip, in: NSRange(location: 0, length: page.string.utf16.count)) { chip, range, _ in
                guard chip != nil else { return }
                let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                let left = (glyphs.location..<NSMaxRange(glyphs)).map { manager.location(forGlyphAt: $0).x }.min()!
                let rooms = [range.location - 1, NSMaxRange(range)].map { manager.location(forGlyphAt: manager.glyphIndexForCharacter(at: $0)).x }
                let code = (page.string as NSString).substring(with: range), width = CGFloat(range.length) * page.metrics.mono.maximumAdvancement.width
                XCTAssertEqual(rooms.min()!, left - MarkdownTextView.chipPadding, accuracy: 0.6, "\(code): \(source)")
                XCTAssertEqual(rooms.max()!, left + width, accuracy: code.contains("א") || code.contains("ע") ? 12 : 1.5, "\(code): \(source)")
            }
        }
    }

    /// The space a row ends with hangs over its end, and takes no room on the left of a paragraph that goes from right to left.
    func testNoRoomIsLeftForTheSpaceARowEndsWith() {
        for (marked, _) in pairs(80, { ["**\($0)**", "[**\($0)**](docs/a.md)", "[\($0)](docs/a.md)", "*\($0)*", "~~\($0)~~", "\($0)<!-- the -->"] }) where "עת".contains(marked.first!) {
            let page = page(marked), manager = page.layoutManager!
            for width in [CGFloat(260), 411, 700] {
                for (row, fragment) in layOut(page, width: width).enumerated() {
                    let letters = (fragment.glyphs.location..<NSMaxRange(fragment.glyphs)).filter { manager.propertyForGlyph(at: $0).isEmpty }
                    XCTAssertEqual(letters.map { manager.location(forGlyphAt: $0).x }.min() ?? 0, 0, accuracy: 0.01, "\(width) wide, row \(row): \(marked)")
                }
            }
        }
    }

    /// The lines of a paragraph of HTML flow on as one, whose words stand as they would in one line.
    func testLinesThatFlowOnAreOneParagraph() {
        for (first, second) in [("עברית <b>the</b>", "page <i>קישור</i> 说明"), ("the עברית", "العربية page"), ("the page", "עברית"), ("עברית", "the page"), ("رابط 2026", "2026 رابط")] {
            let two = page("<p>\n\(first)\n\(second)\n</p>"), one = page("<p>\n\(first) \(second)\n</p>")
            for width in [CGFloat(200), 800] {
                XCTAssertEqual(leftToRight(two, width: width), leftToRight(one, width: width), first + second)
            }
        }
    }

    /// The bullet and the bar of a quote stand on the left: so does the room for them, whatever the text starts with.
    func testWhatStandsBesideABulletKeepsItsPlace() {
        for source in ["- العربية", "- [עברית](README.he.md) و [文档](docs/a.md)", "1. [العربية](README.ar.md)", "> עברית", "- [ ] عربي", "- a\n  - עברית"] {
            let page = page(source)
            for width in [CGFloat(200), 400, 900] {
                let last = layOut(page, width: width).last!
                let indent = page.looks.last!.indent
                XCTAssertGreaterThan(indent, 10, source)
                XCTAssertGreaterThanOrEqual(last.used.minX, indent - 0.5, source)
                XCTAssertGreaterThanOrEqual(last.first.x + last.rect.minX, indent - 0.5, source)
            }
        }
    }

    func testAPageThatChangesIsSetFromWhatItNowHolds() {
        let page = page("The [page](docs/a.md) here")
        _ = layOut(page, width: 500)
        for source in ["The [עברית](docs/a.md) here", "عربي [文档](docs/a.md) ~~the~~ page", "عربي [文档](docs/a.md) ~~the~~ page, [רק](docs/b.md) more", "\u{200F}[a](b)", "The page 完成 ✅ 👨‍👩‍👧"] {
            page.syncSource(source)
            let now = seen(page, width: 500)
            XCTAssertEqual(now, seen(self.page(source), width: 500), source)
        }
        // A link shown as it is written, while Find is at something in its address, and as it reads again.
        let source = "עברית [文档](docs/a.md) the [קישור](docs/b.md)", mixed = self.page(source), found = (source as NSString).range(of: "b.md")
        let before = seen(mixed, width: 500)
        XCTAssertFalse(before.contains { "[]()".contains($0.character) })
        mixed.showMatches([found], current: found, reveal: false)
        let written = seen(mixed, width: 500)
        XCTAssertEqual(written.map(\.character).sorted(), Array("עברית文档the[קישור](docs/b.md)   ").map(String.init).sorted())
        let fresh = self.page(source) // never laid out with the link as it reads
        fresh.showMatches([found], current: found, reveal: false)
        XCTAssertEqual(written, seen(fresh, width: 500))
        mixed.showMatches([], current: nil, reveal: false)
        XCTAssertEqual(seen(mixed, width: 500), before)
    }

    /// A click puts the caret where it would without the markup, and finds the link the letter under it is in.
    func testWhatIsUnderThePointer() {
        /// The characters that show, in their order.
        func shown(_ page: MarkdownTextView) -> [Int] {
            let manager = page.layoutManager!
            return (0..<manager.numberOfGlyphs).filter { manager.propertyForGlyph(at: $0).isDisjoint(with: [.null, .controlCharacter]) }.map { manager.characterIndexForGlyph(at: $0) }
        }
        // (Code is wider than the words, so that the caret is elsewhere.)
        let kinds: (String) -> [String] = { ["[`\($0)`](docs/a.md)", "`\($0)`[\($0)](docs/b.md)", "[\($0)](docs/c.md)`\($0)`"] }
        for (marked, plain) in pairs(40) + pairs(40, kinds).map({ ($0.marked, "2026") }) {
            let page = page(marked), other = self.page(plain), links = page.document.spans.filter { $0.kind == .link }, origin = page.textContainerOrigin
            let rows = layOut(page, width: 411), manager = page.layoutManager!
            _ = layOut(other, width: 411)
            let ours = shown(page), theirs = shown(other)
            for row in rows {
                // (Beside a number there are two places for the caret, before it and behind it, and either is right.)
                for x in stride(from: 1, to: row.used.maxX, by: 3) where !plain.contains("2026") {
                    let point = NSPoint(x: x + origin.x, y: row.rect.midY + origin.y)
                    let one = page.characterIndexForInsertion(at: point), two = other.characterIndexForInsertion(at: point)
                    XCTAssertEqual(ours.filter { $0 < one }.count, theirs.filter { $0 < two }.count, "the caret, at \(point): \(marked)")
                }
                for glyph in row.glyphs.location..<NSMaxRange(row.glyphs) where manager.propertyForGlyph(at: glyph).isEmpty {
                    let character = manager.characterIndexForGlyph(at: glyph), font = page.textStorage!.attribute(.font, at: character, effectiveRange: nil) as! NSFont
                    let width = font.advancement(forCGGlyph: manager.cgGlyph(at: glyph)).width
                    guard width > 3 else { continue }
                    let point = NSPoint(x: row.rect.minX + manager.location(forGlyphAt: glyph).x + width / 2 + origin.x, y: row.rect.midY + origin.y)
                    XCTAssertEqual(page.link(at: point), links.first { $0.range.contains(character) }?.url, "at \(point), the \(character)th: \(marked)")
                }
            }
        }
    }

    /// The arrow keys take the caret through such a line and out of it at the other end, and never to the same place twice.
    func testTheArrowKeysGetThroughALineWithSuchWords() {
        for line in ["the [page](docs/a.md) of an עברית word", "עברית [page](docs/a.md) and `config` more", "The **strong** עברית [עברית](docs/a.md) end",
                     "- العربية [`docs/c.md`](c.md) عربي and `code`", "> עברית <kbd>K</kbd> the ~~old~~ page", "[עברית](docs/a.md)", "## עברית *the* page"] {
            let source = "Before\n\n\(line)\n\nAfter", harness = MarkdownViewTests.Harness(source, width: 1000, height: 400, focused: true), text = harness.text
            let whole = (source as NSString).range(of: line), start = text.document.lines[2].textStart
            var reached: Set<Int> = []
            for (name, key) in [("right", text.moveRight), ("left", text.moveLeft)] {
                for from in [start, NSMaxRange(whole)] {
                    text.setSelectedRange(NSRange(location: from, length: 0))
                    var places = [from]
                    while places.count <= whole.length + 1 {
                        key(nil)
                        let place = text.selectedRange().location
                        guard place >= whole.location, place <= NSMaxRange(whole) else { break }
                        places.append(place)
                    }
                    XCTAssertEqual(Set(places).count, places.count, "\(name) from \(from): \(places) in \(line)")
                    reached.formUnion(places)
                }
            }
            XCTAssertEqual(reached, Set(start...NSMaxRange(whole)), line)
        }
    }

    /// While the caret is in such a line all of it shows as written, wherever in it that is: what shows decides the order of the words. A match
    /// of Find opens what it is in, and no more.
    func testALineWithSuchWordsShowsAsWrittenWhileTheCaretIsInIt() {
        let line = "עברית [page](docs/a.md) and ~~old~~", source = "the [page](docs/a.md)\n\n\(line)\n\n\(line)"
        func hidden(_ page: MarkdownTextView) -> [Int] {
            page.document.lines.map { line in
                (line.range.lowerBound..<line.range.upperBound).filter { page.textStorage!.attribute(.markdownHidden, at: $0, effectiveRange: nil) != nil }.count
            }
        }
        let harness = MarkdownViewTests.Harness(source, width: 1000, height: 400, focused: true), text = harness.text
        let closed = hidden(text)
        XCTAssertGreaterThan(closed[2], 10)
        let start = text.document.lines[2].range.lowerBound
        for place in 0...line.utf16.count {
            text.setSelectedRange(NSRange(location: start + place, length: 0))
            XCTAssertEqual(hidden(text), [closed[0], 0, 0, 0, closed[4]], "\(place)")
        }
        text.setSelectedRange(NSRange(location: 1, length: 0))
        XCTAssertEqual(hidden(text), closed)
        text.setSelectedRange(NSRange(location: 4, length: 0))
        XCTAssertEqual(hidden(text)[0], 0, "the link")

        let read = page(source), all = hidden(read)
        read.showMatches([NSRange(location: start + 1, length: 2)], current: NSRange(location: start + 1, length: 2), reveal: false)
        XCTAssertEqual(hidden(read), all, "a word that shows")
        read.showMatches([NSRange(location: start + 14, length: 4)], current: NSRange(location: start + 14, length: 4), reveal: false)
        XCTAssertLessThan(hidden(read)[2], all[2], "an address")
        XCTAssertEqual(hidden(read)[2], 4, "and nothing else")

        // From the find bar back to the page, whose caret is where the match was.
        harness.window.makeFirstResponder(nil)
        let word = NSRange(location: start + 1, length: 2)
        text.showMatches([word], current: word, reveal: false)
        text.setSelectedRange(word)
        XCTAssertEqual(hidden(text), closed)
        harness.window.makeFirstResponder(text)
        text.updateReveal()
        XCTAssertEqual(hidden(text), [closed[0], 0, 0, 0, closed[4]], "back on the page")
    }

    /// The first such letter typed into a line makes it one of them, and the last one deleted makes it a line like others again.
    func testALineBecomesOneOfTheseWhileItIsTypedIn() {
        let harness = MarkdownViewTests.Harness("the [page](docs/a.md) and more\n\nAfter", width: 1000, height: 400, focused: true), text = harness.text
        func state() -> [Int] {
            let line = NSRange(text.document.lines[0].range), storage = text.textStorage!
            return [NSAttributedString.Key.markdownTurned, .markdownHidden].map { key in
                (line.location..<NSMaxRange(line)).filter { storage.attribute(key, at: $0, effectiveRange: nil) != nil }.count
            }
        }
        text.setSelectedRange(NSRange(location: 30, length: 0))
        let before = state()
        XCTAssertEqual(before, [0, 13])
        text.insertText(" ", replacementRange: NSRange(location: NSNotFound, length: 0))
        for letter in ["ע", "ב"] { text.insertText(letter, replacementRange: NSRange(location: NSNotFound, length: 0)) }
        XCTAssertEqual(text.source, "the [page](docs/a.md) and more עב\n\nAfter")
        XCTAssertEqual(state(), [33, 0])
        XCTAssertEqual(leftToRight(text, width: 1000).first, "the[page](docs/a.md)andmoreבע")
        text.setSelectedRange(NSRange(location: (text.source as NSString).length, length: 0))
        XCTAssertEqual(state(), [33, 13])
        XCTAssertEqual(leftToRight(text, width: 1000).first, "thepageandmoreבע")
        text.setSelectedRange(NSRange(location: 33, length: 0))
        for _ in 0..<3 { text.deleteBackward(nil) }
        XCTAssertEqual(state(), before)
    }

    /// A picture stands between such words as it does between others, and is clicked wherever it is.
    func testAPictureAmongSuchWords() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("direction-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let picture = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 120, pixelsHigh: 30, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                     isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        try XCTUnwrap(picture.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("a.png"))
        for source in ["the page [![a](a.png)](docs/a.md) רקע end", "רקע [![a](a.png)](docs/a.md) the page", "- רקע the ![a](a.png) page"] {
            let page = page(source, folder: folder), manager = page.layoutManager!, origin = page.textContainerOrigin
            for width in stride(from: CGFloat(170), through: 420, by: 5) {
                let rows = layOut(page, width: width)
                var found = 0
                page.textStorage!.enumerateAttribute(.markdownBox, in: NSRange(location: 0, length: page.string.utf16.count)) { value, range, _ in
                    guard let box = value as? MarkdownBox, case .image = box.content else { return }
                    found += 1
                    let frame = page.boxRect(box, at: range.location)
                    XCTAssertGreaterThanOrEqual(frame.minX, -0.5, "\(width) wide: \(source)")
                    XCTAssertLessThanOrEqual(frame.maxX, page.textContainer!.size.width + 0.5, "\(width) wide: \(source)")
                    // No letter under it.
                    let row = rows.first { NSLocationInRange(manager.glyphIndexForCharacter(at: range.location), $0.glyphs) }!
                    for glyph in row.glyphs.location..<NSMaxRange(row.glyphs) where manager.propertyForGlyph(at: glyph).isEmpty {
                        let x = manager.location(forGlyphAt: glyph).x
                        XCTAssertTrue(x < frame.minX || x >= frame.maxX - 0.5, "\(width) wide, at \(x), the picture at \(frame.minX): \(source)")
                    }
                    guard source.contains("docs/a.md") else { return }
                    for x in stride(from: frame.minX + 2, to: frame.maxX, by: 8) {
                        XCTAssertEqual(page.link(at: NSPoint(x: x + origin.x, y: frame.midY + origin.y)), "docs/a.md", "\(width) wide, at \(x): \(source)")
                    }
                }
                XCTAssertEqual(found, 1, source)
            }
        }
    }

    /// A formula stands where its place in the sentence is, also right after a number, which the dollar of its source would go with.
    func testAFormulaAfterANumber() throws {
        let page = page("עברית 5$x^2$ קישור"), manager = page.layoutManager!
        _ = layOut(page, width: 800)
        var formula: NSRect?
        page.textStorage!.enumerateAttribute(.markdownBox, in: NSRange(location: 0, length: page.string.utf16.count)) { value, range, _ in
            if let box = value as? MarkdownBox, box.content != .anchor { formula = page.boxRect(box, at: range.location) }
        }
        func place(_ letter: String) -> CGFloat { manager.location(forGlyphAt: manager.glyphIndexForCharacter(at: (page.string as NSString).range(of: letter).location)).x }
        let frame = try XCTUnwrap(formula)
        XCTAssertLessThan(place("ק"), frame.minX)
        XCTAssertLessThan(frame.maxX, place("5") + 1)
        XCTAssertLessThan(place("5"), place("ת"))
    }

    /// Thousands of such lines in one block take a moment, and not one for every line times every line.
    func testALongBlockOfSuchLines() {
        let lines = (0..<4000).map { "<p>A paragraph <b>\($0)</b> of <code>a.md</code> עברית</p>" }.joined(separator: "\n")
        let page = page("<div>\n\(lines)\n</div>")
        page.setFrameSize(NSSize(width: 800, height: 600))
        let from = CACurrentMediaTime()
        page.layoutManager!.ensureLayout(for: page.textContainer!)
        XCTAssertLessThan(CACurrentMediaTime() - from, 6)
    }

    /// The page holds its typesetter, which must not hold the page.
    func testAPageGoesAway() {
        for source in ["- [文档](docs/a.md) and `code`", "- [عربي](docs/ar.md) and `code`\n- עברית"] {
            weak var text: NSTextStorage?, view: MarkdownTextView?
            autoreleasepool {
                let page = page(source)
                _ = layOut(page, width: 300)
                text = page.textStorage
                view = page
                XCTAssertNotNil(text)
            }
            // (The text system lets go of a view a little later.)
            let limit = Date(timeIntervalSinceNow: 10)
            while view != nil || text != nil, Date() < limit { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
            XCTAssertNil(view, source)
            XCTAssertNil(text, source)
        }
    }

    /// The background of code is as wide as the code, and reaches a little past it on either side.
    func testTheBackgroundOfCodeIsAsWideAsTheCode() throws {
        for source in ["the page `code` of an עברית end", "עברית `config` אבג", "the page `code` end"] {
            let page = page(source), manager = page.layoutManager!, mono = page.metrics.mono
            _ = layOut(page, width: 600)
            page.setFrameSize(NSSize(width: 600, height: 80))
            let bitmap = try XCTUnwrap(page.bitmapImageRepForCachingDisplay(in: page.bounds)), scale = CGFloat(bitmap.pixelsWide) / page.bounds.width
            page.cacheDisplay(in: page.bounds, to: bitmap)
            let code = (source as NSString).range(of: source.contains("code") ? "code" : "config"), first = manager.glyphIndexForCharacter(at: code.location)
            let left = page.textContainerOrigin.x + manager.location(forGlyphAt: first).x, right = left + CGFloat(code.length) * mono.maximumAdvancement.width
            // Along the top edge of the background, above the letters.
            let y = Int((page.textContainerOrigin.y + manager.location(forGlyphAt: first).y - mono.ascender - 0.5) * scale)
            let background = try XCTUnwrap(bitmap.colorAt(x: 2, y: 2)?.usingColorSpace(.deviceRGB)).whiteness
            let dark = (0..<bitmap.pixelsWide).filter { x in (bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB)).map { $0.whiteness < background - 0.02 } ?? false }
            // (Its corners are round, and nothing is finer than a pixel.)
            let accuracy = 1.1 + 1 / scale
            XCTAssertEqual(CGFloat(try XCTUnwrap(dark.first)) / scale, left - MarkdownTextView.chipPadding, accuracy: accuracy, source)
            XCTAssertEqual(CGFloat(try XCTUnwrap(dark.last) + 1) / scale, right + MarkdownTextView.chipPadding, accuracy: accuracy, source)
        }
    }

    func testWhatIsWrittenFromRightToLeft() {
        for text in ["עברית", "العربية", "a\u{0710}b", "\u{FB2A}", "\u{FE8D}", "𐤀𐤁", "\u{10C80}", "𞤀𞤣", "\u{1EE00}", "a\u{200F}b", "\u{202B}a", "\u{202E}a", "\u{2067}a", "\u{2068}a"] {
            XCTAssertTrue(MarkdownTypesetter.turns(text as NSString, in: NSRange(location: 0, length: text.utf16.count)), text.debugDescription)
        }
        for text in ["", "The page (1)", "中文，。", "한국어 ไทย हिन्दी Ελληνικά", "✅ ⚠️ 👨‍👩‍👧 𝒙 𠮷", "\u{FEFF}a", "\u{200E}a\u{200D}\u{202A}\u{2066}", "\u{058F}\u{0900}"] {
            XCTAssertFalse(MarkdownTypesetter.turns(text as NSString, in: NSRange(location: 0, length: text.utf16.count)), text.debugDescription)
        }
        XCTAssertFalse(MarkdownTypesetter.turns("a עברית b", in: NSRange(location: 0, length: 2)))
    }

    /// Everything a page can hold.
    private static let everything = """
    # 发布说明 and what is new

    Some **strong**, *slanted* and ~~old~~ text with `code`, a [link](docs/a.md) and [`code in one`](docs/b.md)，中文与 English 混排，
    还有 ✅、⚠️ 和 👨‍👩‍👧 这样的符号；a word like internationalization is long.\tAnd a tab.  
    A line of its own, with $x^2 + y^2$ and ![图](none.png) in it.

    - 前端 `frontend/`：静态导出，**已完成**
      - [x] 支付回调 `POST /api/v1/orders/:id` → `worker/`
      - [ ] a longer entry which goes on for more than one line in a narrow column, with `git rebase --onto main` in it
    1. one
    2. two

    > 引用 of somebody, with **more** of `everything` in it than fits.

    | 名称 | Value |
    | --- | ---: |
    | `a` | 1 |

    ```swift
    let x = 1
    ```

    <!-- a remark
    over two lines -->
    <details><summary>More <b>of</b> it</summary>

    With a footnote[^1], a [link by name][docs] <!-- and a remark --> and <kbd>⌘K</kbd> and a line break<br>here.\\
    Setext
    ------

    </details>

    ***

    $$
    x = \\frac{1}{2}
    $$

    [docs]: docs/a.md "Docs"
    [^1]: The note, with a [link](docs/b.md).
    """

    /// A word written from right to left somewhere on the page is nothing to its other paragraphs.
    func testParagraphsWithoutSuchWordsAreSetAsOnAnyOtherPage() {
        let plain = page(Self.everything + "\n\nthe"), mixed = page(Self.everything + "\n\nרקע")
        for width in stride(from: CGFloat(170), through: 1000, by: 7) {
            XCTAssertGreaterThan(compare(plain, mixed, width: width), 40)
        }
    }

    /// Holds two pages which only differ in their last word against each other: where each row is, and what is seen in it.
    @discardableResult private func compare(_ plain: MarkdownTextView, _ mixed: MarkdownTextView, width: CGFloat, line: UInt = #line) -> Int {
        let ours = layOut(mixed, width: width).map(\.rect), theirs = layOut(plain, width: width).map(\.rect)
        if let row = zip(ours, theirs).enumerated().first(where: { $0.element.0 != $0.element.1 })?.offset ?? (ours.count == theirs.count ? nil : -1) {
            XCTFail("\(width) wide, row \(row) of \(ours.count) and \(theirs.count): \(row < 0 ? .zero : ours[row]), not \(row < 0 ? .zero : theirs[row]): \(plain.string)", line: line)
        }
        let a = seen(mixed, width: width).dropLast(3), b = seen(plain, width: width).dropLast(3)
        if let at = zip(a, b).enumerated().first(where: { $0.element.0 != $0.element.1 })?.offset ?? (a.count == b.count ? nil : min(a.count, b.count)) {
            func part(_ list: ArraySlice<Seen>) -> String { list[max(0, at - 3)..<min(list.count, at + 4)].map { "\($0.character)/\($0.glyph)/\($0.row)/\($0.x)" }.joined(separator: " ") }
            XCTFail("\(width) wide, the \(at)th of \(a.count) and \(b.count): \(part(a)), not \(part(b)): \(plain.string)", line: line)
        }
        return ours.count
    }

    /// The same for every example the Markdown reader is held to.
    func testParagraphsOfEveryKindAreSetAsOnAnyOtherPage() throws {
        let cases = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Markdown/cases.txt")
        let sources = try String(contentsOf: cases, encoding: .utf8).components(separatedBy: "\n=== ").map { part in
            part.components(separatedBy: "\n--->")[0].components(separatedBy: "\n").dropFirst().joined(separator: "\n")
        }
        XCTAssertGreaterThan(sources.count, 20)
        for source in sources {
            let plain = page(source + "\n\nthe"), mixed = page(source + "\n\nרקע")
            for width in [CGFloat(180), 260, 411, 800] {
                compare(plain, mixed, width: width)
            }
        }
    }

    func testAllOtherPagesAreSetAsTheSystemSetsThem() {
        let source = Self.everything
        let ours = page(source), systems = page(source)
        XCTAssertTrue(ours.layoutManager!.typesetter is MarkdownTypesetter)
        systems.layoutManager!.typesetter = NSATSTypesetter()
        for width in stride(from: CGFloat(170), through: 1000, by: 7) {
            let a = layOut(ours, width: width), b = layOut(systems, width: width)
            XCTAssertGreaterThan(a.count, 15)
            XCTAssertEqual(a, b, "\(width) wide")
        }
    }
}

private extension NSColor {
    var whiteness: CGFloat { (redComponent + greenComponent + blueComponent) / 3 }
}
