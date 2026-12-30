import Foundation

// The files of a branch or commit comparison that one person changed (#213).

extension Project {
    /// With more commits than this between the two sides, who changed what is read once the button for it is clicked: git
    /// has to look into each of them.
    static let commitsReadUnasked = 3000

    /// Who changed the files between the two sides of `comparison`: the authors of the commits, and for the working tree
    /// whoever commits here. nil for a stash, and while it waits to be asked for.
    func whoChanged(_ comparison: Comparison, _ counts: CompareCounts?, asked: Bool = false) async -> ChangeAuthors? {
        compareWhoWaits = false
        guard comparison.stash == nil else { return nil }
        let newer = comparison.other?.hash ?? status.headOID ?? "HEAD"
        // Where the left side is not what the right one forked from, its own commits make a difference too.
        let revisions = comparison.forkPoint ? [newer, "^" + comparison.base] : [comparison.base + "..." + newer]
        if revisions != compareWhoKey || compareWhoRead == nil {
            let commits = counts.map { comparison.forkPoint ? $0.newer : $0.newer + $0.older } ?? 0
            guard asked || compareAuthor != nil || commits <= Self.commitsReadUnasked else {
                compareWhoWaits = true
                return nil
            }
            async let identity = Git.identity(in: url)
            async let read = Git.changeAuthors(revisions, in: url)
            let (found, who) = await (read, identity)
            guard !Task.isCancelled, let found else { return nil }
            (compareWhoKey, compareWhoRead) = (revisions, found)
            if let who { me = who }
        }
        guard var result = compareWhoRead else { return nil }
        if comparison.other == nil, let me { result.add(me, status.changes.flatMap { [$0.path, $0.oldPath].compactMap(\.self) }) }
        return result
    }

    /// Written only when it is something else, so that the rows made from it are kept.
    func setWhoChanged(_ who: ChangeAuthors?) {
        if who != compareWho { compareWho = who }
    }

    /// What the comparison lists: every file that differs, or those one person changed.
    var comparedListed: [FileChange] { compareAuthor == nil ? compareChanges : compared.shown }

    /// The files the list has rows for: all of them, or the marked ones alone (#221).
    var comparedShown: [FileChange] {
        guard showsOnlyMarked else { return comparedListed }
        let marks = marks
        return comparedListed.filter { marks.contains($0.path) }
    }

    /// Who changed the files that differ, with how many of them, most first.
    var comparedAuthors: [LogAuthor] { compared.authors }

    private var compared: (shown: [FileChange], authors: [LogAuthor]) {
        let version = comparedVersion
        if let kept = comparedCache, kept.version == version { return (kept.shown, kept.authors) }
        let shown = compareAuthor.map { compareWho?.files(of: $0, in: compareChanges) ?? [] } ?? compareChanges
        let authors = compareWho?.authors(of: compareChanges) ?? []
        comparedCache = (version, shown, authors)
        return (shown, authors)
    }

    /// Whether there is a choice: not with one person's changes alone.
    var offersComparedAuthors: Bool { compareAuthor != nil || compareWhoWaits || comparedAuthors.count > 1 }

    /// The user, where they are one of them.
    var meInComparison: LogAuthor? {
        guard let me, let who = compareWho else { return nil }
        return comparedAuthors.first { who.isSame($0, me) }
    }
}

extension AppStore {
    /// Lists only the files `author` changed, with one of them picked, or every file again.
    func showCompared(by author: LogAuthor?, in project: Project) {
        project.compareAuthor = author
        let files = project.comparedInOrder(flat: settings.flatList)
        guard author != nil, let first = files.first else { return }
        guard !files.contains(where: { ChangeRow.fileID($0) == project.compareSelectedID }) else { return }
        project.unfold(first, in: \.compareCollapsed, apart: project.comparedApart)
        project.compareSelectedID = ChangeRow.fileID(first)
        compareSelectionChanged(project)
    }

    /// Reads who changed what where that waited to be asked for.
    func askWhoChanged(in project: Project) {
        guard project.compareWhoWaits, let comparison = project.comparison else { return }
        Task { @MainActor in
            let who = await project.whoChanged(comparison, project.compareCounts, asked: true)
            if project.comparison == comparison { project.setWhoChanged(who) }
        }
    }

    /// What is typed over every list of files is a regular expression, or words again.
    func togglePatternFilter() {
        settings.filtersByPattern.toggle()
        settings.save()
        for project in projects where !project.treeFilter.isEmpty { project.updateTreeFilter() }
    }
}
