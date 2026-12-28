/// The files a list may set apart, each kind under a header of its own, in this order: a review leaves them for last.
enum ApartKind: String, CaseIterable {
    case tests, images

    /// None for most files. A file in conflict has none either: it waits for an answer.
    static func of(_ change: FileChange) -> ApartKind? {
        guard change.kind != .conflicted else { return nil }
        return TestFiles.holds(change.path) ? .tests : ImageFiles.holds(change.path) ? .images : nil
    }
}

/// How many files of a list may be set apart, and how many others there are: counted no further than it matters.
struct ApartMix: Equatable {
    private(set) var apart = 0
    private(set) var others = 0

    init(_ changes: [FileChange]) {
        for change in changes {
            if ApartKind.of(change) == nil { others += 1 } else { apart += 1 }
            if isWorthATip { return }
        }
    }

    /// With none to set apart, or no others, a list is left as it is.
    var isMixed: Bool { apart > 0 && others > 0 }
    /// Enough of both to point out that they can be set apart (`FeatureTip`).
    var isWorthATip: Bool { apart >= 2 && others >= 3 }
}
