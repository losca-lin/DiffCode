import Foundation

/// What is typed over a list of files: words looked for in their paths, or a regular expression (#213).
struct FileFilter: Hashable, Sendable, ExpressibleByStringLiteral {
    let text: String
    let isPattern: Bool
    /// The list has the marked files alone (#221). They are picked out before, by the whole of their paths: here it only says
    /// that the list is a part of itself, in which every folder is open.
    let onlyMarked: Bool

    init(_ text: String, isPattern: Bool = false, onlyMarked: Bool = false) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        // A space at either end may be part of a pattern.
        self.text = isPattern && !trimmed.isEmpty ? text : trimmed
        self.isPattern = isPattern
        self.onlyMarked = onlyMarked
    }

    init(stringLiteral value: String) { self.init(value) }

    var isEmpty: Bool { text.isEmpty && !onlyMarked }

    /// A regular expression that is none, as while it is typed: nothing matches it.
    var isBroken: Bool { isPattern && !text.isEmpty && expression == nil }

    private var expression: NSRegularExpression? { try? NSRegularExpression(pattern: text, options: .caseInsensitive) }

    var finder: Finder {
        if text.isEmpty { return Finder(what: .everything) }
        guard isPattern else { return Finder(what: .text(text.lowercased())) }
        return Finder(what: expression.map { .pattern($0, Patience()) } ?? .nothing)
    }

    /// The filter made ready, for all the files of a list.
    struct Finder {
        fileprivate enum What {
            case everything, nothing
            case text(String)
            case pattern(NSRegularExpression, Patience)
        }

        fileprivate let what: What

        func keeps(_ path: String) -> Bool {
            switch what {
            case .everything: true
            case .nothing: false
            case .text(let text): path.lowercased().contains(text)
            case .pattern(let expression, let patience): Self.first(expression, in: path, patience) != nil
            }
        }

        /// The bytes of `path` a pattern matches, to emphasise them; nil where it does not match.
        fileprivate func match(in path: String) -> Range<Int>? {
            guard case .pattern(let expression, let patience) = what, let found = Self.first(expression, in: path, patience),
                  let range = Range(found, in: path) else { return nil }
            return path.utf8.distance(from: path.startIndex, to: range.lowerBound)..<path.utf8.distance(from: path.startIndex, to: range.upperBound)
        }

        /// Some patterns ("(a+)+$") take for ever on some texts: a path that takes too long is taken not to match.
        private static func first(_ expression: NSRegularExpression, in path: String, _ patience: Patience) -> NSRange? {
            guard !patience.isGone else { return nil }
            var found: NSRange?
            let start = ProcessInfo.processInfo.systemUptime
            expression.enumerateMatches(in: path, options: .reportProgress, range: NSRange(location: 0, length: path.utf16.count)) { match, _, stop in
                if let match {
                    found = match.range
                    stop.pointee = true
                } else if ProcessInfo.processInfo.systemUptime - start > Patience.perPath {
                    patience.stuck += 1
                    stop.pointee = true
                }
            }
            return found
        }
    }

    fileprivate final class Patience {
        static let perPath: TimeInterval = 0.05
        var stuck = 0
        var isGone: Bool { stuck > 2 }
    }

    /// The files of the tree the filter finds: fuzzily, best first, or those whose path a pattern matches, in their order.
    func rank(_ paths: [String], limit: Int, isCancelled: () -> Bool = { false }) -> [Fuzzy.Ranked] {
        guard isPattern else { return Fuzzy.rank(query: text, in: paths, limit: limit, isCancelled: isCancelled) }
        guard !isEmpty else { return [] }
        let finder = finder
        var ranked: [Fuzzy.Ranked] = []
        for (index, path) in paths.enumerated() {
            if index & 0xFF == 0, isCancelled() { return [] }
            guard let match = finder.match(in: path) else { continue }
            ranked.append(Fuzzy.Ranked(path: path, score: 0, positions: Array(match)))
            if ranked.count == limit { break }
        }
        return ranked
    }
}
