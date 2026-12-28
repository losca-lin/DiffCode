import Foundation

// The tests of a list under a header of their own, folded: what is left is what the user reviews, and the tests are still
// counted, ticked and committed. A setting, off at first, for the changes, a comparison and a commit's files.

/// How one list has its tests.
struct TestsApart {
    /// Whether they are under a header of their own: with the setting on, in a list that has other files too.
    var isOn = false
    /// The rows folded in the list, that header among them unless it was opened.
    var collapsed: Set<String> = []

    func holds(_ change: FileChange) -> Bool { isOn && TestFiles.holds(change) }

    /// Whether a file is a test folded away: Next File and a list's first pick pass it by.
    func hides(_ change: FileChange) -> Bool {
        holds(change) && collapsed.contains("g:" + ChangeTree.group(of: change, testsApart: true))
    }

    /// The files to go through, of all those in a list: without the tests folded away, but for the one picked.
    func reached(_ files: [FileChange], picked: String?) -> [FileChange] {
        guard isOn else { return files }
        let reached = files.filter { !hides($0) || ChangeRow.fileID($0) == picked }
        return reached.isEmpty ? files : reached
    }
}

/// Whether each of a project's lists has tests among other files, worked out once for as long as the list is the same.
struct TestMixes {
    enum List { case changes, compared, commit }
    private var kept: [List: (version: Int, isMixed: Bool)] = [:]

    mutating func isMixed(_ list: List, version: Int, files: () -> [FileChange]) -> Bool {
        if let kept = kept[list], kept.version == version { return kept.isMixed }
        let isMixed = TestFiles.areMixed(in: files())
        kept[list] = (version, isMixed)
        return isMixed
    }
}

extension Project {
    var changesMixTests: Bool { testMixes.isMixed(.changes, version: changesVersion) { listed } }
    private var comparedMixTests: Bool { testMixes.isMixed(.compared, version: comparedVersion) { compareChanges } }
    private var commitMixesTests: Bool { testMixes.isMixed(.commit, version: commitFilesVersion) { commitFiles } }

    var changesTests: TestsApart { changesTests(filter: filter) }
    /// - Parameter filter: what is typed over the list they are in, which may be a group's.
    func changesTests(filter: String) -> TestsApart { apart(changesMixTests, collapsed, filter: filter) }
    var comparedTests: TestsApart { apart(comparedMixTests, compareCollapsed, filter: filter) }
    var commitTests: TestsApart { apart(commitMixesTests, commitCollapsed, filter: "") }

    /// What is typed over a list is looked for in the tests too: they are open then, whatever they are without it.
    private func apart(_ isMixed: Bool, _ collapsed: Set<String>, filter: String) -> TestsApart {
        guard setsTestsApart, isMixed else { return TestsApart(collapsed: collapsed) }
        let searching = !ChangeTree.needle(filter).isEmpty
        return TestsApart(isOn: true, collapsed: searching ? collapsed.subtracting(ChangeTree.testHeaders).union(testsFoldedInSearch) : collapsed)
    }

    /// Whether the list on screen has tests to set apart, and so the button for it.
    var showsMixedTests: Bool {
        switch tab {
        case .changes: comparison != nil ? comparedMixTests : changesMixTests && !showsOnlyConflicts
        case .log: commitMixesTests
        }
    }

    // MARK: The files of a list, top to bottom

    /// The files of the changes listed, those in folded folders too, but not the tests while they are folded away.
    func changesInOrder(flat: Bool) -> [FileChange] {
        let tests = changesTests
        return tests.reached(ChangeTree.orderedFiles(from: listedFrom, changes: shown, flat: flat, filter: filter, splitUnversioned: true,
                                                     testsApart: tests.isOn), picked: selectedChangeID)
    }

    func comparedInOrder(flat: Bool) -> [FileChange] {
        let tests = comparedTests
        return tests.reached(ChangeTree.orderedFiles(from: comparedFrom, changes: compareChanges, flat: flat, filter: filter, splitUnversioned: true,
                                                     testsApart: tests.isOn), picked: compareSelectedID)
    }

    func commitFilesInOrder(flat: Bool) -> [FileChange] {
        let tests = commitTests
        return tests.reached(ChangeTree.orderedFiles(from: commitFilesFrom, changes: commitFiles, flat: flat, filter: "", splitUnversioned: false,
                                                     testsApart: tests.isOn), picked: selectedCommitFileID)
    }

    // MARK: Folding

    /// Folds a row of one of the lists, or opens it. The tests folded while something is typed over the list are open again
    /// the next time.
    func fold(_ row: String, _ folded: Bool, in list: ReferenceWritableKeyPath<Project, Set<String>>, filter: String = "") {
        let searching = ChangeTree.testHeaders.contains(row) && !ChangeTree.needle(filter).isEmpty
        let list = searching ? \Project.testsFoldedInSearch : list
        if folded { self[keyPath: list].insert(row) } else { self[keyPath: list].remove(row) }
    }

    func unfoldAll(in list: ReferenceWritableKeyPath<Project, Set<String>>) {
        self[keyPath: list].removeAll()
        testsFoldedInSearch.removeAll()
    }

    /// Opens what hides a file in one of the lists: its folders, and the tests if it is one of them.
    func unfold(_ change: FileChange, in list: ReferenceWritableKeyPath<Project, Set<String>>, tests: TestsApart, but kept: String? = nil) {
        let isTest = tests.holds(change)
        for row in ChangeTree.ancestors(of: change.path, in: self[keyPath: list], isTest: isTest) where row != kept { self[keyPath: list].remove(row) }
        if isTest, !testsFoldedInSearch.isEmpty { testsFoldedInSearch.removeAll() }
    }

    func foldTests() {
        for list in [\Project.collapsed, \Project.compareCollapsed, \Project.commitCollapsed] { self[keyPath: list].formUnion(ChangeTree.testHeaders) }
    }
}

extension AppStore {
    /// The tests under a header of their own, folded in every list, or among the other files again.
    func toggleTestsApart() {
        settings.testsApart.toggle()
        settings.save()
        for project in projects {
            project.setsTestsApart = settings.testsApart
            if settings.testsApart { project.foldTests() }
        }
        gitGraph.testsFolded = true
    }
}
