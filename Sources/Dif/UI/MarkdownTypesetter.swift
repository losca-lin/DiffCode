import AppKit

/// Sets the lines of a rendered page, and sees to it that one question of the text system's is answered as it should be (#207).
///
/// Of a paragraph with letters written from right to left, the text system asks which characters round the end of a line may hang over
/// it, as spaces do. In every other paragraph it finds that out by itself, and hidden characters may. Here they are taken for letters,
/// and those after a letter written from right to left for a part of that letter: a line could then end before it began, and was begun
/// again and again, for ever.
final class MarkdownTypesetter: NSATSTypesetter {
    /// The characters asked about last, while a paragraph is being laid out.
    private var asked: NSRange?

    override func layoutParagraph(at lineFragmentOrigin: NSPointPointer) -> Int {
        asked = nil
        defer { asked = nil }
        return super.layoutParagraph(at: lineFragmentOrigin)
    }

    override func glyphRange(forCharacterRange charRange: NSRange, actualCharacterRange actualCharRange: NSRangePointer?) -> NSRange {
        asked = charRange
        return super.glyphRange(forCharacterRange: charRange, actualCharacterRange: actualCharRange)
    }

    /// Corrects what the layout manager found for that question, glyph by glyph: what may hang over the end is `elastic`. Hidden characters
    /// may, and the letter they were taken for a part of was not asked about.
    func correct(_ properties: UnsafeMutableBufferPointer<NSLayoutManager.GlyphProperty>, of characters: UnsafeMutableBufferPointer<Int>) {
        guard let asked else { return }
        for index in properties.indices where properties[index].contains(.null) || characters[index] < asked.location {
            properties[index].insert(.elastic)
        }
    }
}
