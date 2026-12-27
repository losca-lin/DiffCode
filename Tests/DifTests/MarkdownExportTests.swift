import AppKit
import PDFKit
import XCTest
@testable import DifKit

/// Export as HTML and as PDF (#42): pictures go into the page, code is coloured, and the PDF is the page printed.
@MainActor
final class MarkdownExportTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("dif-export-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func png() -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }

    func testThePageHoldsItsPicturesAndColoursItsCode() throws {
        try png().write(to: folder.appendingPathComponent("dot.png"))
        let text = Array("# Title\n\n![dot](dot.png) ![web](https://example.com/a.png) ![none](missing.png)\n\n```swift\nlet a = \"x\" // c\n```\n".utf16)
        let images = MarkdownImages()
        images.base = folder
        images.root = folder
        let html = MarkdownExport.page(text, MarkdownDocument.parse(text), title: "Title", images: images, webPictures: false, forPrint: false)
        XCTAssertTrue(html.contains("<img src=\"data:image/png;base64,\(png().base64EncodedString())\" alt=\"dot\">"), html)
        XCTAssertTrue(html.contains("<img src=\"https://example.com/a.png\" alt=\"web\">"))
        XCTAssertTrue(html.contains("<img src=\"missing.png\" alt=\"none\">"))
        XCTAssertTrue(html.contains("<span class=\"tok-keyword\">let</span> a = <span class=\"tok-string\">&quot;x&quot;</span> <span class=\"tok-comment\">// c</span>"), html)
        XCTAssertFalse(html.contains("Content-Security-Policy"))
        let printed = MarkdownExport.page(text, MarkdownDocument.parse(text), title: "Title", images: images, webPictures: false, forPrint: true)
        XCTAssertTrue(printed.contains("content=\"default-src 'none'; img-src data:; style-src 'unsafe-inline'; font-src data:\""))
    }

    /// The same as `formulas_are_mathml_and_diagrams_svg_in_both_colours` in `windows/crates/ui/src/markdown/export.rs`.
    func testFormulasAreMathMLAndDiagramsSVGInBothColours() throws {
        let text = Array("In a line $x^2$.\n\n$$\n\\frac{a}{b}\n$$\n\n```mermaid\nflowchart LR\n  A --> B\n```\n\n```mermaid\nmindmap\n  root\n```\n".utf16)
        let html = MarkdownExport.page(text, MarkdownDocument.parse(text), title: "F", images: MarkdownImages(), webPictures: false, forPrint: false)
        XCTAssertTrue(html.contains("<span class=\"math\"><math xmlns=\"http://www.w3.org/1998/Math/MathML\""), html)
        XCTAssertTrue(html.contains("<div class=\"math display\"><math xmlns=\"http://www.w3.org/1998/Math/MathML\" display=\"block\""), html)
        if MarkdownDiagram.isAvailable {
            XCTAssertTrue(html.contains("<figure class=\"diagram\"><svg class=\"diagram-light\" "), html)
            XCTAssertEqual(html.components(separatedBy: "<svg class=\"diagram-dark\" ").count, 2, html)
        }
        // A diagram that cannot be drawn is its source.
        XCTAssertTrue(html.contains("<pre><code class=\"language-mermaid\">mindmap\n  root</code></pre>"), html)
    }

    private func printed(_ source: String, as name: String) throws -> PDFDocument {
        let text = Array(source.utf16)
        let html = MarkdownExport.page(text, MarkdownDocument.parse(text), title: "Exported", images: MarkdownImages(), webPictures: false, forPrint: true)
        let url = (ProcessInfo.processInfo.environment["DIF_PDFS"].map { URL(fileURLWithPath: $0) } ?? folder).appendingPathComponent(name + ".pdf")
        let written = expectation(description: "printed")
        var failure: Error?
        MarkdownPDF.write(html, to: url) { error in
            failure = error
            written.fulfill()
        }
        wait(for: [written], timeout: 60)
        XCTAssertNil(failure)
        return try XCTUnwrap(PDFDocument(url: url))
    }

    func testThePDFIsThePagePrinted() throws {
        let body = (1...80).map { "Paragraph \($0) 段落 with **bold** text." }.joined(separator: "\n\n")
        let pdf = try printed("# Exported\n\n\(body)\n\n| a | b |\n|---|---|\n| 1 | 2 |\n", as: "out")
        XCTAssertGreaterThan(pdf.pageCount, 1)
        let all = (0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.string }.joined(separator: "\n")
        XCTAssertTrue(all.contains("Exported") && all.contains("Paragraph 80"), all)
        let page = try XCTUnwrap(pdf.page(at: 0)).bounds(for: .mediaBox)
        XCTAssertEqual(page.size, NSPrintInfo.shared.paperSize)
    }

    /// On the screen a wide table is scrolled; on paper all of it has to be there.
    func testATableWithManyColumnsFitsOnThePaper() throws {
        var tall: [CGFloat] = []
        for columns in [6, 12, 20] {
            let line = { (cell: (Int) -> String) in "| " + (0..<columns).map(cell).joined(separator: " | ") + " |\n" }
            let table = line { "Heading\($0)" } + line { _ in "---" } + (1...5).map { row in line { "words of cell\(row)x\($0)" } }.joined()
            let pdf = try printed("# Exported\n\nBefore the table.\n\n\(table)\nAfter.\n", as: "table-\(columns)")
            let page = try XCTUnwrap(pdf.page(at: 0)), text = try XCTUnwrap(page.string)
            // Words are only broken where even small type does not do.
            XCTAssertEqual(text.contains("Heading\(columns - 1)"), columns < 20, "\(columns) columns: \(text)")
            let letters = text.filter { !$0.isWhitespace }
            for column in 0..<columns {
                for word in ["Heading\(column)"] + (1...5).map({ "wordsofcell\($0)x\(column)" }) {
                    XCTAssertTrue(letters.contains(word), "\(columns) columns, without \(word): \(text)")
                }
            }
            let all = try XCTUnwrap(page.selection(for: NSRange(location: 0, length: page.numberOfCharacters))).bounds(for: page)
            let paper = page.bounds(for: .mediaBox)
            XCTAssertTrue(all.minX >= 53 && all.maxX <= paper.maxX - 53, "\(columns) columns: \(all) on \(paper)")
            // The rest of the page keeps its size.
            tall.append(try XCTUnwrap(pdf.findString("After", withOptions: []).first).bounds(for: page).height)
        }
        XCTAssertEqual(tall[1], tall[0], accuracy: 0.01)
        XCTAssertEqual(tall[2], tall[0], accuracy: 0.01)
    }
}
