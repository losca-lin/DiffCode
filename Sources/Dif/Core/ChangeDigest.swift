import Foundation

/// What an AI gets of the changes it writes a commit message for: a small diff as it is, a large one as a digest made here.
/// The start of a large diff says nothing of the files after it, and all of it is slow, costs tokens, and buries what
/// matters. The digest has every file with how much changed in it, the functions the changes are in, and the lines that say
/// most, with the room shared between the files.
///
/// The same rules are in `windows/crates/core/src/change_digest.rs`; the cases of both are in `Tests/ChangeDigest`.
struct ChangeDigest: Equatable, Sendable {
    /// The changes as a prompt has them.
    var text: String
    /// A digest rather than the diff.
    var isDigest = false

    /// The most of the changes a prompt carries, in bytes. A diff up to this size goes whole.
    static let limit = 14_000

    /// The diff of an index that goes to an AI, `git diff --cached --stat --patch`, with what `read` relies on whatever the
    /// user's own git settings say.
    static let gitDiff = ["-c", functionNames, "diff", "--cached", "--no-ext-diff", "--stat", "--patch", "-M", "--src-prefix=a/", "--dst-prefix=b/"]

    /// Has git name the function above each change, whatever the language; an attribute the repository gives a file comes
    /// before it.
    private static let functionNames = "diff.default.xfuncname=^("
        // At the left edge: anything but a statement. A heading, or a table of a settings file.
        + "[A-Za-z_$].*[^;]|##+ .*|[[][A-Za-z].*"
        // Further in: what is declared with a word for it,
        + "|[[:space:]]+(@[A-Za-z]+([(][^)]*[)])?[[:space:]]+|pub[(][a-z]+[)][[:space:]]+|[a-z]+[[:space:]]+)*"
        + "(func|function|fn|fun|def|defp|class|struct|enum|union|trait|impl|interface|protocol|extension|actor|object|module|mod|namespace"
        + "|record|init|deinit|subscript|constructor)([[:space:]<(?!].*)?"
        // or with who may use it, or with its type.
        + "|[[:space:]]+((public|private|protected|internal|static|final|abstract|virtual|override|async|synchronized|native|sealed|unsafe"
        + "|extern|inline|get|set)[[:space:]]+)+[A-Za-z_$].*[(].*"
        + "|[[:space:]]+[A-Za-z_][A-Za-z0-9_<>?,.]*[[:space:]]+[*&]?[A-Za-z_][A-Za-z0-9_]*[(][^;=]*[)][^;=]*[{][[:space:]]*"
        + ")$"

    /// `diffs`, each of a repository with its name when there are several: as they are up to `limit` bytes, else a digest of
    /// them no longer than that.
    static func of(_ diffs: [(name: String?, diff: String)], limit: Int = limit) -> ChangeDigest {
        let whole = diffs.reduce(0) { $0 + $1.diff.utf8.count + ($1.name.map { $0.utf8.count + 14 } ?? 0) }
        if whole <= limit {
            return ChangeDigest(text: diffs.map { ($0.name.map { "Repository \($0):\n\n" } ?? "") + $0.diff }.joined(separator: "\n"))
        }
        return ChangeDigest(text: digest(diffs, limit), isDigest: true)
    }

    /// The most lines of one file that are looked at for what they say; the rest is only counted.
    private static let linesRead = 4000
    /// The most of a line that is shown, and of a function's name, in characters.
    private static let lineShown = 120, nameShown = 60

    // MARK: The digest

    private static func digest(_ diffs: [(name: String?, diff: String)], _ limit: Int) -> String {
        var files: [File] = []
        for (part, item) in diffs.enumerated() { read(Array(item.diff.utf8), part, &files) }
        weigh(&files)
        let budget = max(0, limit - diffs.reduce(0) { $0 + ($1.name.map { $0.utf8.count + 14 } ?? 0) })

        // Every file with a line of its own, as long as they leave more than half of the room; the rest by their folders.
        let heads = files.map { Array($0.head.utf8) }
        var own = Array(repeating: true, count: files.count)
        var taken = heads.reduce(0) { $0 + $1.count + 1 }
        if taken > budget * 9 / 20 {
            taken = 0
            let room = budget * 7 / 20
            for i in files.indices.sorted(by: { (-files[$0].weight, $0) < (-files[$1].weight, $1) }) {
                own[i] = taken + heads[i].count < room
                if own[i] { taken += heads[i].count + 1 }
            }
            taken = budget * 9 / 20
        }

        let needs = files.indices.map { own[$0] ? files[$0].need : 0 }
        let shares = shared(needs, files.map(\.weight), max(0, budget - taken))

        var out: [UInt8] = []
        for (part, item) in diffs.enumerated() {
            if let name = item.name { out += Array("\(part == 0 ? "" : "\n")Repository \(name):\n".utf8) }
            for i in files.indices where own[i] && files[i].part == part {
                out += heads[i]
                out.append(newline)
                files[i].write(shares[i], isWhole: needs[i] <= shares[i], to: &out)
            }
        }
        let others = files.indices.filter { !own[$0] }.map { files[$0] }
        if !others.isEmpty { out += Array(byFolder(others, room: budget / 10).utf8) }
        return String(decoding: out, as: UTF8.self)
    }

    /// "Another 340 files: 300 A, 40 M. By folder: assets/icons 300, docs 40": the files there was no room for, within `room` bytes.
    private static func byFolder(_ files: [File], room: Int) -> String {
        let kinds = "AMDRCS".compactMap { status in
            let count = files.count { $0.status == status }
            return count > 0 ? "\(count) \(status)" : nil
        }
        var folders: [(name: Bytes, count: Int)] = [], places: [Bytes: Int] = [:]
        for file in files {
            let folder = self.folder(of: file.path)
            if let at = places[folder] {
                folders[at].count += 1
            } else {
                places[folder] = folders.count
                folders.append((folder, 1))
            }
        }
        // The fullest first; of the same size as they come.
        let order = folders.indices.sorted { (-folders[$0].count, $0) < (-folders[$1].count, $1) }
        var text = "Another \(files.count) files: \(kinds.joined(separator: ", ")). By folder: ", shown = 0
        for at in order {
            let one = "\(shown == 0 ? "" : ", ")\(string(folders[at].name)) \(folders[at].count)"
            if shown > 0, text.utf8.count + one.utf8.count > room { break }
            text += one
            shown += 1
        }
        if shown < folders.count { text += " and \(folders.count - shown) more folders" }
        return text + "\n"
    }

    /// The first two folders of a path; "." for a file at the top.
    private static func folder(of path: Bytes) -> Bytes {
        guard let first = path.firstIndex(of: UInt8(ascii: "/")) else { return Bytes(".".utf8) }
        return path[..<(path[(first + 1)...].firstIndex(of: UInt8(ascii: "/")) ?? first)]
    }

    /// `total` shared out by weight, to none more than it needs.
    private static func shared(_ needs: [Int], _ weights: [Int], _ total: Int) -> [Int] {
        var shares = Array(repeating: 0, count: needs.count)
        var open = needs.indices.filter { needs[$0] > 0 && weights[$0] > 0 }
        var rest = total
        while !open.isEmpty {
            let sum = open.reduce(0) { $0 + weights[$1] }, before = rest
            let full = open.filter { needs[$0] <= before * weights[$0] / sum }
            if full.isEmpty {
                for i in open { shares[i] = rest * weights[i] / sum }
                break
            }
            open.removeAll { needs[$0] <= before * weights[$0] / sum }
            for i in full {
                shares[i] = needs[i]
                rest -= needs[i]
            }
        }
        return shares
    }

    // MARK: Files

    private typealias Bytes = ArraySlice<UInt8>

    private enum Language {
        /// Prose: Markdown and the like.
        case text
        /// Nothing is declared in it: JSON, YAML, style sheets…
        case data
        /// JavaScript and its kin: a method has no word that says so.
        case script
        /// C, Java and theirs: a function starts with its type.
        case typed
        /// Functions and types have a word that says so.
        case worded
    }

    private struct Line {
        var text: Bytes
        /// The line starts before `text`.
        var isCut = false
        var isAdded: Bool
        var kind = Kind.other
        /// Which of the file's `names` it belongs to.
        var function: Int?
        /// How many lines of comment in a row are before it.
        var nthComment = 0
        /// Of a test, which may stand in the file it tests.
        var isTest = false
        var score = 0

        /// The bytes it takes: its sign, a blank, and the break after it.
        var cost: Int {
            let shown = start(of: text, characters: lineShown).count
            return shown + 3 + (shown < text.count ? 3 : 0) + (isCut ? 3 : 0)
        }
    }

    private struct File {
        var part: Int
        /// A, M, D, R, C, or S for a submodule.
        var status: Character
        var path: Bytes
        var oldPath: Bytes?
        var note: String?
        var added = 0, removed = 0
        var language: Language
        var names: [Bytes] = []
        private var places: [Bytes: Int] = [:]
        /// Its lines belong to tests from here on.
        var inTests: Bool
        var lines: [Line] = []
        /// The lines with something to read in them, those past `linesRead` too.
        var telling = 0
        var isMoved = false
        var weight = 0

        init(part: Int, status: Character, path: Bytes) {
            self.part = part
            self.status = status
            self.path = path
            language = ChangeDigest.language(of: path)
            inTests = TestFiles.holds(string(path))
        }

        mutating func rename(_ path: Bytes?) {
            guard let path else { return }
            self.path = path
            language = ChangeDigest.language(of: path)
            inTests = TestFiles.holds(string(path))
        }

        /// The place of a function's name among the file's, put there when it is new.
        mutating func place(of name: Bytes) -> Int {
            if let at = places[name] { return at }
            places[name] = names.count
            names.append(name)
            return names.count - 1
        }

        /// "M src/login.rs +12 -3", "R old.rs → new.rs", "A logo.png (binary)".
        var head: String {
            var text = "\(status) " + (oldPath.map { string($0) + " → " } ?? "") + string(path)
            if added > 0 || removed > 0 { text += " +\(added) -\(removed)" }
            if let note { text += " (\(note))" } else if isMoved { text += " (mostly moved or indented)" }
            return text
        }

        /// The bytes all of its lines take, each function named once.
        var need: Int {
            let touched = self.touched
            return lines.reduce(0) { $0 + $1.cost } + names.indices.reduce(0) { $0 + (touched[$1] ? names[$1].count + 4 : 0) }
                // What says that there are more of them.
                + (telling > lines.count ? 20 : 0)
        }

        /// Which of its names have a changed line.
        private var touched: [Bool] {
            var touched = Array(repeating: false, count: names.count)
            for line in lines { if let name = line.function { touched[name] = true } }
            return touched
        }

        /// Its lines that say most, within `share` bytes, in the order they stand in the file.
        func write(_ share: Int, isWhole: Bool, to out: inout [UInt8]) {
            if lines.isEmpty || !isWhole && share < 24 { return }
            // How much of each line is shown, in bytes; none of one that is left out.
            var picked = lines.map { isWhole ? start(of: $0.text, characters: lineShown).count : 0 }
            var named = Array(repeating: isWhole, count: names.count)
            var used = 0
            if !isWhole {
                // What is left over goes to the names of the other functions.
                let room = share * 4 / 5
                // The first line of each function comes before the second of any.
                var nth = Array(repeating: 0, count: names.count + 1)
                var order: [(Int, Int, Int)] = []
                order.reserveCapacity(lines.count)
                for (i, line) in lines.enumerated() {
                    let function = line.function.map { $0 + 1 } ?? 0
                    order.append((-line.score, nth[function], i))
                    nth[function] += 1
                }
                order.sort { $0 < $1 }
                for (_, _, i) in order {
                    let line = lines[i], name = line.function.flatMap { named[$0] ? nil : $0 }
                    let size = line.cost + (name.map { line.kind.declared != nil ? 0 : names[$0].count + 4 } ?? 0)
                    // The first one is cut to fit rather than left out.
                    let over = max(0, used + size - room), text = start(of: line.text, characters: lineShown)
                    let fits = over == 0 ? text.count : used == 0 ? start(of: text, bytes: max(0, text.count - over - 3)).count : 0
                    if over == 0 || fits >= 24 {
                        used += size - over
                        picked[i] = fits
                        if let name { named[name] = true }
                    }
                    if room - used < 12 { break }
                }
            }
            // Where a function is shown being declared, it needs no other word of whose the lines are.
            var declared: [Int?] = Array(repeating: nil, count: names.count)
            for (i, line) in lines.enumerated() where picked[i] > 0 && line.kind.declared != nil {
                if let name = line.function { declared[name] = i }
            }
            var last: Int?
            var count = 0
            for (i, line) in lines.enumerated() where picked[i] > 0 {
                if line.function != last {
                    if let name = line.function {
                        if (declared[name] ?? -1) < i { out += Array("@@ ".utf8) + names[name] + [newline] }
                    } else {
                        out += Array("@@\n".utf8)
                    }
                    last = line.function
                }
                out += Array((line.isAdded ? "+ " : "- ").utf8)
                if line.isCut { out += ellipsis }
                out += line.text.prefix(picked[i])
                if picked[i] < line.text.count { out += ellipsis }
                out.append(newline)
                count += 1
            }
            if count == telling { return }
            var more = Array("… \(telling - count) more lines".utf8)
            let touched = self.touched
            let others = names.indices.filter { touched[$0] && !named[$0] }
            var listed = 0
            for name in others {
                let before = Array((listed == 0 ? ", also in " : ", ").utf8)
                if used + more.count + before.count + names[name].count + 14 > share { break }
                more += before + names[name]
                listed += 1
            }
            if listed > 0, listed < others.count { more += Array(" and \(others.count - listed) more".utf8) }
            if used + more.count < share { out += more + [newline] }
        }
    }

    private static let newline = UInt8(ascii: "\n")
    private static let ellipsis = Array("…".utf8)

    private static func string(_ bytes: Bytes) -> String { String(decoding: bytes, as: UTF8.self) }

    /// The first `count` characters of `text`.
    private static func start(of text: Bytes, characters count: Int) -> Bytes {
        guard text.count > count else { return text }
        var left = count
        for at in text.indices where text[at] & 0xC0 != 0x80 {
            if left == 0 { return text[..<at] }
            left -= 1
        }
        return text
    }

    /// The most whole characters of `text` in `bytes`.
    private static func start(of text: Bytes, bytes: Int) -> Bytes {
        guard bytes < text.count else { return text }
        var end = text.startIndex + bytes
        while end > text.startIndex, text[end] & 0xC0 == 0x80 { end -= 1 }
        return text[..<end]
    }

    private static func lowercased(_ bytes: Bytes) -> String {
        String(decoding: bytes.map { (0x41...0x5A).contains($0) ? $0 + 0x20 : $0 }, as: UTF8.self)
    }

    private static func ending(of path: Bytes) -> String {
        let name = path[((path.lastIndex(of: UInt8(ascii: "/")) ?? path.startIndex - 1) + 1)...]
        return name.lastIndex(of: UInt8(ascii: ".")).map { lowercased(name[($0 + 1)...]) } ?? ""
    }

    private static func language(of path: Bytes) -> Language {
        switch ending(of: path) {
        case "md", "markdown", "mdx", "txt", "rst", "adoc", "tex": return .text
        case "json", "jsonc", "yml", "yaml", "toml", "ini", "conf", "cfg", "properties", "xml", "plist", "csv", "html", "htm", "css", "scss",
             "less", "svg", "strings", "xcstrings", "po", "arb", "resx", "lock", "pbxproj", "map", "snap": return .data
        case "js", "jsx", "mjs", "cjs", "ts", "tsx", "mts", "cts", "vue", "svelte", "ets", "dart": return .script
        case "c", "h", "cc", "cpp", "cxx", "hh", "hpp", "m", "mm", "java", "cs", "php", "groovy": return .typed
        default: return .worded
        }
    }

    /// How much room a file's lines are worth, in tenths: what a program writes says little, tests and tables less than code,
    /// and a text, which says in words what is new, more.
    private static func worth(_ path: Bytes) -> Int {
        let name = string(path), lower = lowercased(path)
        if ImageFiles.holds(name) || [".map", ".snap", ".pbxproj", ".min.js", ".min.css"].contains(where: lower.hasSuffix) { return 1 }
        if ["json", "csv", "strings", "xcstrings", "po", "arb", "resx"].contains(ending(of: path)) || TestFiles.holds(name) { return 4 }
        return language(of: path) == .text ? 15 : 10
    }

    // MARK: Reading a diff

    private static func read(_ diff: [UInt8], _ part: Int, _ files: inout [File]) {
        let first = files.count
        var inHunk = false
        var reader = HunkReader()
        var at = 0
        while at <= diff.count {
            let end = diff[at...].firstIndex(of: newline) ?? diff.count
            var line = diff[at..<end]
            at = end + 1
            if line.last == UInt8(ascii: "\r") { line.removeLast() }
            let mark = line.first
            if inHunk, let mark, !" +-\\@".utf8.contains(mark) { inHunk = false }
            if !inHunk {
                if let names = rest(of: line, after: "diff --git ") ?? rest(of: line, after: "diff --cc ") {
                    files.append(File(part: part, status: "M", path: pathInHeader(names)))
                    continue
                }
                if var name = rest(of: line, after: "Submodule ") {
                    // With `diff.submodule` set, git lists its commits instead of a diff.
                    while name.last == UInt8(ascii: ":") { name.removeLast() }
                    var file = File(part: part, status: "S", path: name)
                    file.language = .text
                    files.append(file)
                    continue
                }
            }
            // What git counts before the first file.
            if files.count == first { continue }
            if mark == UInt8(ascii: "@") {
                inHunk = true
                reader.start(line, &files[files.count - 1])
            } else if inHunk {
                reader.take(line, &files[files.count - 1])
            } else {
                readHeader(line, &files[files.count - 1])
            }
        }
    }

    /// A line git writes between a file's name and its first change.
    private static func readHeader(_ line: Bytes, _ file: inout File) {
        func path(_ text: Bytes) -> Bytes? {
            var text = text
            while text.last == UInt8(ascii: "\t") { text.removeLast() }
            text = trimmed(text) { $0 == UInt8(ascii: "\"") }
            return equal(text, "/dev/null") ? nil : rest(of: text, after: "a/") ?? rest(of: text, after: "b/") ?? text
        }
        if file.status == "S" {
            guard let subject = rest(of: line, after: "  > ") ?? rest(of: line, after: "  < ") else { return }
            let isAdded = begins(line, "  >")
            if isAdded { file.added += 1 } else { file.removed += 1 }
            file.telling += 1
            if file.lines.count < linesRead { file.lines.append(Line(text: trimmed(subject), isAdded: isAdded)) }
        } else if begins(line, "new file ") {
            file.status = "A"
        } else if begins(line, "deleted file ") {
            file.status = "D"
        } else if let from = rest(of: line, after: "rename from ") {
            (file.status, file.oldPath) = ("R", path(from))
        } else if let from = rest(of: line, after: "copy from ") {
            (file.status, file.oldPath) = ("C", path(from))
        } else if let name = rest(of: line, after: "rename to ") ?? rest(of: line, after: "copy to ") ?? rest(of: line, after: "+++ ")
                    ?? rest(of: line, after: "--- ") {
            file.rename(path(name))
        } else if begins(line, "Binary files ") || begins(line, "GIT binary patch") {
            file.note = "binary"
        } else if let mode = rest(of: line, after: "new mode ") {
            file.note = "mode \(string(mode))"
        } else if let left = rest(of: line, after: "[+"), let mark = left.firstRange(of: Array(" lines left out: ".utf8)) {
            // What `Withheld` puts in the place of the lines of a file that holds keys, or of a lock file.
            let counts = left[..<mark.lowerBound]
            if let between = counts.firstRange(of: Array(" -".utf8)) {
                file.added = Int(string(counts[..<between.lowerBound])) ?? 0
                file.removed = Int(string(counts[between.upperBound...])) ?? 0
            }
            var why = left[mark.upperBound...]
            while why.last == UInt8(ascii: "]") { why.removeLast() }
            file.note = string(why)
        }
    }

    /// The name in `a/x b/x`: the only word on a file that has neither a change nor a new name.
    private static func pathInHeader(_ names: Bytes) -> Bytes {
        let plain = Bytes(names.filter { $0 != UInt8(ascii: "\"") })
        return plain.lastRange(of: Array(" b/".utf8)).map { plain[$0.upperBound...] } ?? plain
    }

    /// Goes through the lines of a file's hunks, and knows which function it is in.
    private struct HunkReader {
        var function: Int?
        /// Where the comment starts that may belong to what is declared next.
        var pending: Int?
        var comments = 0
        /// The removed lines right before this one, to show where a long line differs from the one it replaces.
        var removed: [Bytes] = []
        var replaced = 0

        mutating func start(_ line: Bytes, _ file: inout File) {
            self = HunkReader()
            let ranges = line.drop { $0 == UInt8(ascii: "@") }
            guard let mark = ranges.firstRange(of: Array("@@".utf8)) else { return }
            let heading = trimmed(ranges[mark.upperBound...].drop { $0 == UInt8(ascii: "@") })
            function = headingName(heading, file.language).map { file.place(of: $0) }
        }

        mutating func take(_ line: Bytes, _ file: inout File) {
            let mark = line.first ?? 0x20
            if mark == UInt8(ascii: "\\") { return }
            let isAdded = mark == UInt8(ascii: "+"), isChanged = isAdded || mark == UInt8(ascii: "-")
            let whole = trimmed(line.dropFirst())
            if isAdded { file.added += 1 } else if isChanged { file.removed += 1 }
            var text = whole
            if isAdded {
                // The line this one stands for, when as many went as came.
                if replaced < removed.count { text = fromDifference(whole, removed[replaced]) }
                replaced += 1
            } else if isChanged {
                if replaced > 0 {
                    removed.removeAll(keepingCapacity: true)
                    replaced = 0
                }
                removed.append(whole)
            } else {
                removed.removeAll(keepingCapacity: true)
                replaced = 0
            }
            if whole.isEmpty {
                comments = 0
                return
            }
            let kind = kind(of: whole, file.language)
            if file.lines.count == linesRead {
                if isChanged, kind != .noise { file.telling += 1 }
                return
            }
            if begins(whole, "mod tests ") || equal(whole, "#[cfg(test)]") { file.inTests = true }
            switch kind {
            case .declaration(let name):
                let place = file.place(of: name)
                if let pending { for i in pending..<file.lines.count { file.lines[i].function = place } }
                pending = nil
                function = place
            case .comment, .documentation, .attribute:
                pending = pending ?? file.lines.count
            // The start and the end of a comment are not the end of it.
            case .noise where begins(whole, "/*") || begins(whole, "*") || begins(whole, "//") || begins(whole, "#"): break
            case .noise, .other, .heading: pending = nil
            }
            if isChanged, kind != .noise {
                file.telling += 1
                file.lines.append(Line(text: text, isCut: text.count < whole.count, isAdded: isAdded, kind: kind, function: function,
                                       nthComment: comments, isTest: file.inTests))
            }
            comments = kind == .comment || kind == .documentation ? comments + 1 : 0
        }
    }

    /// `text` from a little before where it starts to differ from `old`, when that is far into a long line.
    private static func fromDifference(_ text: Bytes, _ old: Bytes) -> Bytes {
        guard text.count > lineShown else { return text }
        var starts: [Int] = []
        var at = text.startIndex, other = old.startIndex
        while at < text.endIndex {
            var end = at + 1
            while end < text.endIndex, text[end] & 0xC0 == 0x80 { end += 1 }
            let size = end - at
            guard other + size <= old.endIndex, text[at..<end] == old[other..<(other + size)] else { break }
            starts.append(at)
            at = end
            other += size
        }
        // Seen all the same when the line is shown from its start.
        return starts.count < lineShown * 3 / 4 ? text : text[starts[starts.count - 30]...]
    }

    // MARK: What a line says

    private enum Kind: Equatable {
        /// Declares a function or a type, by this name.
        case declaration(Bytes)
        /// Heads a part of a text.
        case heading
        case documentation
        case comment
        /// `@Override`, `#[test]`: belongs to what is declared next.
        case attribute
        case other
        /// Brackets, imports, `else`.
        case noise

        var declared: Bytes? {
            if case .declaration(let name) = self { return name }
            return nil
        }
    }

    private static func kind(of line: Bytes, _ language: Language) -> Kind {
        guard line.contains(where: { isAlphanumeric($0) || $0 >= 0x80 }) else { return .noise }
        if language == .text { return line.first == UInt8(ascii: "#") ? .heading : .other }
        if begins(line, "///") || begins(line, "//!") || begins(line, "/**") || begins(line, "\"\"\"") { return .documentation }
        // `@param name the name`: about what is declared next, and mostly said there again.
        if begins(line, "* @") { return .attribute }
        if begins(line, "//") || begins(line, "/*") || begins(line, "* ") || begins(line, "# ") || begins(line, "## ") || begins(line, "-- ")
            || begins(line, "<!--") || begins(line, ";; ") { return .comment }
        if isNoise(line) { return .noise }
        if language == .data { return .other }
        if let name = declaration(line, language) { return .declaration(name) }
        if line.first == UInt8(ascii: "@") || begins(line, "#["), withoutAttributes(line).isEmpty { return .attribute }
        return .other
    }

    private static let emptyWords: Set = ["else", "end", "break", "continue", "return", "default", "try", "do", "begin", "finally", "then", "fi",
                                          "done", "pass"]

    /// What stands in every program and says nothing of this one.
    private static func isNoise(_ line: Bytes) -> Bool {
        if begins(line, "import ") || begins(line, "#include") || begins(line, "package ") || begins(line, "@import ")
            || begins(line, "@testable import ") || begins(line, "mod tests ") || equal(line, "#[cfg(test)]") { return true }
        if begins(line, "use ") || begins(line, "using "), let last = line.last, ";{,".utf8.contains(last) { return true }
        if begins(line, "from "), contains(line, " import") { return true }
        let word = trimmed(line) { !isLetter($0) }
        return word.count <= 8 && !line.contains { isDigit($0) || $0 >= 0x80 } && emptyWords.contains(string(word))
    }

    private static let modifiers: Set = [
        "public", "private", "protected", "internal", "fileprivate", "open", "static", "final", "abstract", "virtual", "override", "async", "export",
        "default", "sealed", "partial", "unsafe", "extern", "const", "inline", "mutating", "nonmutating", "nonisolated", "convenience", "required",
        "suspend", "data", "inner", "companion", "operator", "infix", "tailrec", "external", "expect", "actual", "annotation", "synchronized",
        "native", "explicit", "friend", "constexpr", "readonly", "declare", "indirect", "distributed", "get", "set", "factory", "pub",
    ]
    /// Words that say a type or a function follows.
    private static let types: Set = [
        "class", "struct", "enum", "union", "trait", "impl", "interface", "protocol", "extension", "actor", "object", "module", "mod", "namespace",
        "record", "type", "typealias", "defmodule",
    ]
    private static let functions: Set = ["func", "function", "fn", "fun", "def", "defp"]
    /// Functions without a name of their own.
    private static let unnamed: Set = ["init", "deinit", "subscript", "constructor"]
    /// Words a statement starts with, where a type would stand.
    private static let statements: Set = [
        "if", "for", "while", "switch", "return", "else", "catch", "await", "throw", "new", "delete", "try", "do", "case", "goto", "sizeof",
        "using", "assert", "yield", "in", "of", "typeof", "not", "and", "or", "with", "when", "echo", "print", "guard", "function",
    ]

    /// Whether `word` is one of `words`, none of which is longer than fifteen letters.
    private static func isOne(_ word: Bytes, of words: Set<String>) -> Bool { word.count <= 15 && words.contains(string(word)) }

    /// The name of what a line declares, a function or a type; nil when it declares neither.
    private static func declaration(_ line: Bytes, _ language: Language) -> Bytes? {
        if let name = rest(of: line, after: "@interface ") ?? rest(of: line, after: "@implementation ") ?? rest(of: line, after: "@protocol ") {
            return self.name(at: trimmedStart(name), isFunction: false)
        }
        var rest = withoutAttributes(line)
        if language == .typed, let sign = rest.first, "-+".utf8.contains(sign) {
            // Objective-C: `- (void)close:(id)sender {`
            let after = trimmedStart(rest.dropFirst())
            return begins(after, "(") ? name(at: trimmedStart(afterBrackets(after)), isFunction: false) : nil
        }
        var count = 0
        while true {
            let word = self.word(at: rest), after = rest[word.endIndex...]
            if word.isEmpty { return nil }
            if language == .script, equal(word, "const") || equal(word, "let") || equal(word, "var") { return functionValue(trimmedStart(after)) }
            if equal(word, "pub"), begins(after, "(") {
                rest = trimmedStart(afterBrackets(after))
                count += 1
                continue
            }
            let isApart = after.first.map(isBlank) == true
            if isApart, isOne(word, of: modifiers) {
                rest = trimmedStart(after)
                count += 1
                continue
            }
            if language != .typed, isOne(word, of: unnamed), let next = trimmedStart(after).first, "(?!<{".utf8.contains(next) { return word }
            let isType = isOne(word, of: types)
            // In C a variable's type may start with `struct`, and so may a function's.
            let isUse = language == .typed && isType
                && (after.contains(UInt8(ascii: "(")) && !equal(word, "record") || after.last == UInt8(ascii: ";"))
            guard isType && !isUse || isOne(word, of: functions) else { break }
            guard let first = after.first, " \t<(".utf8.contains(first) else { return nil }
            var next = trimmedStart(after)
            if begins(next, "<") { next = trimmedStart(afterBrackets(next)) }
            // Go says whose method it is first.
            if equal(word, "func"), begins(next, "(") { next = trimmedStart(afterBrackets(next)) }
            if equal(word, "impl") {
                var head = next
                for end in [" {", " where "] { if let at = head.firstRange(of: Array(end.utf8)) { head = head[..<at.lowerBound] } }
                if let at = head.lastRange(of: Array(" for ".utf8)) { head = head[at.upperBound...] }
                return name(at: trimmedStart(head), isFunction: false)
            }
            let second = self.word(at: next)
            if next[second.endIndex...].first.map(isBlank) == true, isOne(second, of: types) || isOne(second, of: functions) || isOne(second, of: modifiers) {
                // `class func`, `enum class`, `fun interface`
                rest = next
                continue
            }
            return name(at: next, isFunction: !isType)
        }
        switch language {
        case .script: return method(rest)
        case .typed: return typedFunction(rest, modifiers: count)
        default: return nil
        }
    }

    /// `line` without the `@Override`, `@available(…)` and `#[test]` it starts with.
    private static func withoutAttributes(_ line: Bytes) -> Bytes {
        var rest = line
        while true {
            if begins(rest, "#[") {
                rest = trimmedStart(afterBrackets(rest.dropFirst()))
            } else if begins(rest, "@"), let first = rest.dropFirst().first, isName(first) {
                rest = rest.dropFirst().drop { isName($0) || $0 == UInt8(ascii: ".") }
                if begins(rest, "(") { rest = afterBrackets(rest) }
                rest = trimmedStart(rest)
            } else {
                return rest
            }
        }
    }

    /// What follows the bracket `text` starts with and all it holds; nothing when it does not close.
    private static func afterBrackets(_ text: Bytes) -> Bytes {
        var depth = 0
        var before = UInt8(ascii: " ")
        for at in text.indices {
            let c = text[at]
            switch c {
            case UInt8(ascii: "("), UInt8(ascii: "["), UInt8(ascii: "<"), UInt8(ascii: "{"): depth += 1
            // Not the one of an arrow.
            case UInt8(ascii: ">") where before == UInt8(ascii: "-") || before == UInt8(ascii: "="): break
            case UInt8(ascii: ")"), UInt8(ascii: "]"), UInt8(ascii: ">"), UInt8(ascii: "}"): depth -= 1
            default: break
            }
            before = c
            if depth == 0 { return text[(at + 1)...] }
        }
        return text[text.endIndex...]
    }

    /// The name `text` starts with. A function's is without the type it belongs to, and may be an operator.
    private static func name(at text: Bytes, isFunction: Bool) -> Bytes? {
        func joins(_ c: UInt8) -> Bool { c == UInt8(ascii: ".") || c == UInt8(ascii: ":") }
        var name = text.prefix { isName($0) || joins($0) }
        let after = text[name.endIndex...]
        while let last = name.last, joins(last) { name.removeLast() }
        if isFunction {
            // Kotlin: `fun List<Order>.total()`
            if begins(after, "<"), let next = rest(of: afterBrackets(after), after: ".") { return self.name(at: next, isFunction: true) }
            if let at = name.lastIndex(where: joins) { name = name[(at + 1)...] }
            if name.isEmpty, let first = text.first, !"({ ".utf8.contains(first) {
                name = text.prefix { $0 != UInt8(ascii: "(") && !isBlank($0) }
            }
        }
        return name.isEmpty ? nil : start(of: name, characters: nameShown)
    }

    /// `name = (a, b) => {`, `name = async function () {`: what follows `const` in JavaScript, when it is a function.
    private static func functionValue(_ text: Bytes) -> Bytes? {
        let name = word(at: text)
        guard let equals = text[name.endIndex...].firstIndex(of: UInt8(ascii: "=")) else { return nil }
        var value = trimmedStart(text[(equals + 1)...])
        if let after = rest(of: value, after: "async") { value = trimmedStart(after) }
        let first = word(at: value)
        var isFunction = equal(first, "function") || equal(value, "(")
        if !isFunction, begins(value, "(") {
            let after = trimmedStart(afterBrackets(value))
            isFunction = begins(after, "=>") || begins(after, ":") && contains(after, "=>")
        }
        if !isFunction, !first.isEmpty { isFunction = begins(trimmedStart(value[first.endIndex...]), "=>") }
        return isFunction ? self.name(at: name, isFunction: false) : nil
    }

    /// JavaScript: `render(items) {` in a class, and `it("does this", …` in a test.
    private static func method(_ rest: Bytes) -> Bytes? {
        let word = self.word(at: rest), after = rest[word.endIndex...]
        if equal(word, "it") || equal(word, "test") || equal(word, "describe") || equal(word, "context"),
           begins(after, "(\"") || begins(after, "('") || begins(after, "(`") {
            let quote = after[after.startIndex + 1], title = after.dropFirst(2).prefix { $0 != quote }
            return title.isEmpty ? nil : start(of: title, characters: nameShown)
        }
        let isMethod = !word.isEmpty && begins(after, "(") && rest.last == UInt8(ascii: "{") && !isOne(word, of: statements)
            && !after.contains { "\"'`".utf8.contains($0) } && !contains(after, "=>") && !contains(after, "function")
        return isMethod ? name(at: word, isFunction: false) : nil
    }

    /// C, Java and theirs: `static int run(char *line) {`, `public Login(String name) {`, `void Window::close()`
    private static func typedFunction(_ rest: Bytes, modifiers: Int) -> Bytes? {
        guard let bracket = rest.firstIndex(of: UInt8(ascii: "(")) else { return nil }
        var head = rest[..<bracket]
        while let last = head.last, isBlank(last) { head.removeLast() }
        if isOne(word(at: rest), of: statements) || head.contains(where: { "=\";|+-/!%'{})#".utf8.contains($0) }) || contains(head, "&&") { return nil }
        let colon = UInt8(ascii: ":")
        let from = (head.lastIndex { !isName($0) && $0 != colon && $0 != UInt8(ascii: "~") } ?? head.startIndex - 1) + 1
        var kind = head[..<from]
        let name = head[from...]
        while let last = kind.last, isBlank(last) { kind.removeLast() }
        let hasType = kind.last.map { isName($0) || ">]*&?".utf8.contains($0) } ?? false
        // Without a type, `Window::Window() {` is one and `Window::close();` calls one.
        let isOwn = modifiers > 0 || contains(name, "::") && rest.last != UInt8(ascii: ";")
        guard !name.isEmpty, hasType || kind.isEmpty && isOwn else { return nil }
        return start(of: name.lastIndex(of: colon).map { name[($0 + 1)...] } ?? name, characters: nameShown)
    }

    /// The function git names over a hunk, or the part of a text or of a settings file.
    private static func headingName(_ heading: Bytes, _ language: Language) -> Bytes? {
        // Git cuts it at eighty bytes, inside a character too.
        var heading = heading
        while heading.suffix(3).elementsEqual([0xEF, 0xBF, 0xBD]) { heading.removeLast(3) }
        heading = trimmed(heading)
        // Any line of a text looks like a heading to git.
        if language == .text, !begins(heading, "#") { return nil }
        guard language == .text || language == .data else { return declaration(heading, language) }
        let name = trimmed(heading) { $0 < 0x80 && !isAlphanumeric($0) }
        return name.isEmpty ? nil : start(of: name, characters: nameShown)
    }

    // MARK: Which lines say most

    /// Gives each line its score and each file its weight.
    private static func weigh(_ files: inout [File]) {
        // How often a line went and came, wherever: what did both was moved, and what came often tells nothing any more.
        var counts: [Bytes: (gone: Int, come: Int)] = [:]
        for file in files {
            for line in file.lines where line.text.count >= 8 {
                if line.isAdded { counts[line.text, default: (0, 0)].come += 1 } else { counts[line.text, default: (0, 0)].gone += 1 }
            }
        }
        var seen: [Bytes: Int] = [:]
        for f in files.indices {
            // That a file is gone says it all.
            let worth = files[f].status == "D" ? 1 : self.worth(files[f].path)
            let isNew = files[f].status == "A", language = files[f].language
            var moved = 0
            for i in files[f].lines.indices {
                let line = files[f].lines[i], count = counts[line.text] ?? (0, 0)
                if count.gone > 0, count.come > 0 {
                    moved += 1
                    files[f].lines[i].score = line.kind.declared != nil ? 12 : 3
                } else {
                    seen[line.text, default: 0] += 1
                    files[f].lines[i].score = line.text.count >= 8 && seen[line.text]! > 2 ? 4 : score(line, isOpening: isNew && i == 0, language)
                }
            }
            let lines = files[f].lines.count
            files[f].isMoved = lines >= 5 && moved * 2 >= lines
            // More room for more lines, but by the root: one large file does not take it all, nor do a few lines get nothing.
            files[f].weight = lines == 0 ? 0 : Int(Double(min(max(lines, 12), 400) * 10_000).squareRoot()) * worth
        }
    }

    private static func score(_ line: Line, isOpening: Bool, _ language: Language) -> Int {
        let score: Int
        switch line.kind {
        // What a new file is for, in its first line.
        case .documentation where isOpening, .comment where isOpening: score = 60
        // A test's long name says what holds now; a short one is a helper's.
        case .declaration(let name) where line.isTest && name.count < 15: score = 30
        case .declaration, .heading: score = 50
        case .documentation where !line.isTest: score = 40 - 5 * min(line.nthComment, 4)
        case .comment where !line.isTest: score = 30 - 5 * min(line.nthComment, 4)
        case .documentation, .comment: score = 15
        // A route or a name in it says something.
        case .attribute: score = line.text.contains(UInt8(ascii: "\"")) ? 25 : 10
        case .other, .noise: score = line.isTest ? 10 : language == .text || hasPhrase(line.text) ? 25 : 20
        }
        return max(1, line.isAdded ? score : score - 15)
    }

    /// Whether a line has a text with more than one word in quotes, or one that is not in ASCII: words for people.
    private static func hasPhrase(_ text: Bytes) -> Bool {
        if text.contains(where: { $0 >= 0x80 }) { return true }
        guard let start = text.firstIndex(of: UInt8(ascii: "\"")), let end = text.lastIndex(of: UInt8(ascii: "\"")) else { return false }
        return text[start..<end].contains(UInt8(ascii: " "))
    }

    // MARK: Bytes

    private static func isBlank(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0C || c == 0x0D }
    private static func isDigit(_ c: UInt8) -> Bool { (0x30...0x39).contains(c) }
    private static func isLetter(_ c: UInt8) -> Bool { (0x41...0x5A).contains(c) || (0x61...0x7A).contains(c) }
    private static func isAlphanumeric(_ c: UInt8) -> Bool { isDigit(c) || isLetter(c) }
    /// Of a name; any letter outside ASCII is one.
    private static func isName(_ c: UInt8) -> Bool { isAlphanumeric(c) || c == UInt8(ascii: "_") || c == UInt8(ascii: "$") || c >= 0x80 }

    private static func word(at text: Bytes) -> Bytes { text.prefix(while: isName) }

    private static func trimmed(_ text: Bytes, of isLeftOut: (UInt8) -> Bool = isBlank) -> Bytes {
        var text = text.drop(while: isLeftOut)
        while let last = text.last, isLeftOut(last) { text.removeLast() }
        return text
    }

    private static func trimmedStart(_ text: Bytes) -> Bytes { text.drop(while: isBlank) }

    private static func begins(_ text: Bytes, _ word: StaticString) -> Bool {
        let count = word.utf8CodeUnitCount
        guard text.count >= count else { return false }
        for i in 0..<count where text[text.startIndex + i] != word.utf8Start[i] { return false }
        return true
    }

    private static func equal(_ text: Bytes, _ word: StaticString) -> Bool { text.count == word.utf8CodeUnitCount && begins(text, word) }

    /// What follows `word` at the start of `text`; nil when it does not start with it.
    private static func rest(of text: Bytes, after word: StaticString) -> Bytes? {
        begins(text, word) ? text.dropFirst(word.utf8CodeUnitCount) : nil
    }

    private static func contains(_ text: Bytes, _ word: String) -> Bool { text.firstRange(of: Array(word.utf8)) != nil }

    /// For the tests: the name of what `line` declares in the file `name`.
    static func declaredName(_ line: String, inFile name: String) -> String? {
        kind(of: trimmed(Bytes(line.utf8)), language(of: Bytes(name.utf8))).declared.map(string)
    }
}
