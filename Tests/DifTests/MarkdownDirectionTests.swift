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

    private func page(_ source: String) -> MarkdownTextView {
        let page = MarkdownTextView(theme: MarkdownTheme(dark: false), metrics: MarkdownMetrics(codeSize: 14, codeFamily: nil))
        page.setSource(source, base: nil, root: nil, revision: nil)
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
        let page = page("- [عربي](docs/ar.md) and `code`")
        _ = layOut(page, width: 400)
        let manager = page.layoutManager!, count = manager.numberOfGlyphs
        var properties = [NSLayoutManager.GlyphProperty](repeating: [], count: count), characters = [Int](repeating: 0, count: count)
        XCTAssertEqual(manager.getGlyphs(in: NSRange(location: 0, length: count), glyphs: nil, properties: &properties, characterIndexes: &characters, bidiLevels: nil), count)
        let hidden = properties.filter { $0.contains(.null) }
        XCTAssertGreaterThan(hidden.count, 10)
        XCTAssertFalse(hidden.contains { $0.contains(.elastic) })
    }

    func testAllOtherPagesAreSetAsTheSystemSetsThem() {
        let source = """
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
        """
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
