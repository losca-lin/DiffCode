import AppKit

/// Sets the lines of a rendered page. In a paragraph with words written from right to left the text system by itself goes wrong where
/// something is hidden, as the address of a link is: what is put right here, in such paragraphs only.
///
/// It could be busy with one line for ever (#207). It asks which characters round the end of a line may hang over it, as spaces do. In
/// other paragraphs it finds that out by itself, and hidden characters may. Here they were taken for letters, and those after a letter
/// written from right to left for a part of that letter: a line could then end before it began, and was begun again and again.
///
/// And hidden characters counted as text where the direction of the words is decided: brackets among words written from right to left were
/// turned round, which made them show and take room, and the letter next to them was drawn as another one.
final class MarkdownTypesetter: NSATSTypesetter {
    // MARK: The end of a line

    /// The characters asked about last, while a paragraph is being laid out.
    private var asked: NSRange?

    override func layoutParagraph(at lineFragmentOrigin: NSPointPointer) -> Int {
        asked = nil
        defer { asked = nil }
        let start = paragraphCharacterRange.location
        guard let text = attributedString, start < text.length, text.attribute(.markdownTurned, at: start, effectiveRange: nil) != nil else {
            return super.layoutParagraph(at: lineFragmentOrigin)
        }
        let string = shown ?? MarkdownShownText.string(of: text)
        shown = string
        let made = MarkdownShownText(text, showing: string, paragraph: paragraphCharacterRange)
        // (The typesetter does not keep what it is given.)
        attributedString = made
        defer { attributedString = text }
        return withExtendedLifetime(made) { super.layoutParagraph(at: lineFragmentOrigin) }
    }

    override func glyphRange(forCharacterRange charRange: NSRange, actualCharacterRange actualCharRange: NSRangePointer?) -> NSRange {
        asked = charRange
        return super.glyphRange(forCharacterRange: charRange, actualCharacterRange: actualCharRange)
    }

    /// Corrects what the layout manager found for that question, glyph by glyph: what may hang over the end is `elastic`, and passed over in
    /// the search for the end. Hidden characters may; and so must everything that was not asked about, which is found with a hidden
    /// character it was taken for one with.
    func correct(_ properties: UnsafeMutableBufferPointer<NSLayoutManager.GlyphProperty>, of characters: UnsafeMutableBufferPointer<Int>) {
        guard let asked else { return }
        for index in properties.indices where properties[index].contains(.null) || !NSLocationInRange(characters[index], asked) {
            properties[index].insert(.elastic)
        }
    }

    // MARK: Paragraphs with words written from right to left

    /// How hidden characters are marked in such a paragraph (`.null` in all others): as something without a width that counts as a space at
    /// the end of a line. Of those marked `.null` the text system passes over one there and no more, and would give the space before two of
    /// them room within the line.
    static let hidden: NSLayoutManager.GlyphProperty = [.controlCharacter, .elastic]

    /// The page's text as such a paragraph is set from it, once there is one.
    private var shown: NSString?

    /// The page's text changed, or its looks.
    func textChanged() { shown = nil }

    /// Whether a paragraph with these characters in it is one.
    static func turns(_ text: NSString, in range: NSRange) -> Bool {
        var units = [UInt16](repeating: 0, count: range.length)
        text.getCharacters(&units, range: range)
        return units.contains(where: turns)
    }

    /// Hebrew, Arabic and the scripts like them, and the marks that turn the direction, which do not show.
    fileprivate static func turns(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFE: true
        case 0xD802, 0xD803, 0xD83A, 0xD83B: true // the first halves of the scripts past U+FFFF
        case 0x200F, 0x202B, 0x202E, 0x2067, 0x2068: true
        default: false
        }
    }
}

/// A page's text for setting such paragraphs: as long as it is, but with other characters where it does not show the ones it has.
private final class MarkdownShownText: NSAttributedString {
    /// For hidden characters: one that stands for itself and does not show (NOMINAL DIGIT SHAPES, which is how digits are written anyway). It
    /// has no direction, is neither a place to break a line nor one to keep it together, and does not come between two letters that join.
    /// (One that belongs to the character before it, as a variation selector does, is no good: a picture with such characters after it in a
    /// column too narrow for it is again a line without an end.)
    private static let hidden: UInt16 = 0x206F
    /// For the place a line starts at and the room beside code: a sign kept with the word after it. Without a direction, or with the one the
    /// code has there, to stay beside it (an I-beam of APL, a paseq of Hebrew).
    private static let room: UInt16 = 0x0060, roomOnTheLeft: UInt16 = 0x2336, roomOnTheRight: UInt16 = 0x05C0
    /// For what is drawn in place of characters, a picture or a table.
    private static let drawn: UInt16 = 0xFFFC
    /// For hidden characters after a space, which are to go with it wherever it goes, and for a line break that is laid out as one.
    private static let space: UInt16 = 0x0020

    static func string(of source: NSAttributedString) -> NSString {
        let whole = NSRange(location: 0, length: source.length)
        var units = [UInt16](repeating: 0, count: whole.length)
        (source.string as NSString).getCharacters(&units, range: whole)
        func put(_ unit: UInt16, _ range: NSRange) {
            for index in range.location..<NSMaxRange(range) { units[index] = unit }
        }
        source.enumerateAttribute(.markdownTurned, in: whole) { turned, paragraphs, _ in
            guard turned != nil else { return }
            source.enumerateAttribute(.markdownBox, in: paragraphs) { value, range, _ in
                if let box = value as? MarkdownBox { put(box.content == .anchor ? sign(at: range, in: paragraphs, of: source, units) : drawn, range) }
            }
            source.enumerateAttribute(.markdownJoin, in: paragraphs) { value, range, _ in
                if value != nil { put(space, range) }
            }
            source.enumerateAttribute(.markdownHidden, in: paragraphs) { value, range, _ in
                if value != nil { put(range.location > 0 && units[range.location - 1] == space ? space : hidden, range) }
            }
        }
        return NSString(characters: units, length: units.count)
    }

    /// The sign for a place without anything of its own, by the letter of the code beside it that is nearest.
    private static func sign(at place: NSRange, in paragraphs: NSRange, of source: NSAttributedString, _ units: [UInt16]) -> UInt16 {
        func run(_ key: NSAttributedString.Key, at index: Int) -> NSRange? {
            NSLocationInRange(index, paragraphs) ? Self.run(key, at: index, in: paragraphs, of: source) : nil
        }
        func direction(_ unit: UInt16) -> UInt16? {
            MarkdownTypesetter.turns(unit) ? roomOnTheRight : Unicode.Scalar(unit)?.properties.isAlphabetic == true ? roomOnTheLeft : nil
        }
        if let code = run(.markdownChip, at: place.location - 1) {
            return units[code.location..<NSMaxRange(code)].reversed().lazy.compactMap(direction).first ?? room
        }
        // What opens it can be longer than its first character, which is the place.
        let next = run(.markdownHidden, at: NSMaxRange(place)).map(NSMaxRange) ?? NSMaxRange(place)
        guard let code = run(.markdownChip, at: next) else { return room }
        return units[code.location..<NSMaxRange(code)].lazy.compactMap(direction).first ?? room
    }

    /// Where a character's attribute starts and ends; nil for a character without it, whose neighbours without it can be the whole page.
    private static func run(_ key: NSAttributedString.Key, at index: Int, in limits: NSRange, of source: NSAttributedString) -> NSRange? {
        guard source.attribute(key, at: index, effectiveRange: nil) != nil else { return nil }
        var range = NSRange()
        _ = source.attribute(key, at: index, longestEffectiveRange: &range, in: limits)
        return range
    }

    private let source: NSAttributedString
    private let text: NSString
    /// The paragraph that is being set, and its style with the direction said.
    private let paragraph: NSRange
    private let style: NSParagraphStyle?

    override init() { fatalError("init() is not used") }

    init(_ source: NSAttributedString, showing text: NSString, paragraph: NSRange) {
        self.source = source
        self.text = text
        self.paragraph = paragraph
        style = Self.directed(source.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle, text, paragraph)
        super.init()
    }

    /// The first letter decides, as everywhere but in macOS 26. That counts words instead, in all of the page and again for every such
    /// paragraph without a direction of its own: a long page took it half a minute.
    private static func directed(_ style: NSParagraphStyle?, _ text: NSString, _ paragraph: NSRange) -> NSParagraphStyle? {
        guard let style, style.baseWritingDirection == .natural, let made = style.mutableCopy() as? NSMutableParagraphStyle else { return nil }
        let letters = NSAttributedString(string: text.substring(with: paragraph))
        var levels = [UInt8](repeating: 0, count: paragraph.length), directions = levels
        _ = CFAttributedStringGetBidiLevelsAndResolvedDirections(letters, CFRange(location: 0, length: paragraph.length),
                                                                 Int8(NSWritingDirection.natural.rawValue), &levels, &directions)
        made.baseWritingDirection = directions.first == 1 ? .rightToLeft : .leftToRight
        // It stays on the left, as without a direction.
        if made.alignment == .natural { made.alignment = .left }
        return made
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    required init?(pasteboardPropertyList propertyList: Any, ofType type: NSPasteboard.PasteboardType) { fatalError("not read from a pasteboard") }

    override var string: String { text as String }

    /// Only what matters to where letters stand, and hidden characters look like the one before them: so a word, the space after it and what
    /// is hidden there are set as one. Of the spaces at the end of a line the text system only finds those in the very last piece of it, and
    /// would keep the others within the line.
    override func attributes(at location: Int, effectiveRange range: NSRangePointer?) -> [NSAttributedString.Key: Any] {
        guard let hidden = Self.run(.markdownHidden, at: location, in: NSRange(location: 0, length: source.length), of: source) else {
            return looks(at: location, effectiveRange: range)
        }
        range?.pointee = hidden
        return looks(at: max(0, hidden.location - 1), effectiveRange: nil)
    }

    private func looks(at location: Int, effectiveRange range: NSRangePointer?) -> [NSAttributedString.Key: Any] {
        var looks = source.attributes(at: location, effectiveRange: range).filter { Self.kept.contains($0.key) }
        if let style, NSLocationInRange(location, paragraph) {
            looks[.paragraphStyle] = style
            if let range { range.pointee = NSIntersectionRange(range.pointee, paragraph) }
        }
        return looks
    }

    private static let kept: Set<NSAttributedString.Key> = [.font, .paragraphStyle, .baselineOffset, .obliqueness]
}
