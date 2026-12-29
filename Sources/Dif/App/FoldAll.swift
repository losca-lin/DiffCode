import Foundation

// One button over a list of changed files folds all of its folders, which leaves the top ones with their numbers of
// files, and opens them all again. In a group's list it is the repositories that fold. The other headers stay as they are.

/// What a click on that button does.
enum FoldAll {
    case fold, open

    /// nil for a list without anything to fold: it needs no button.
    init?(_ rows: [ChangeRow]) {
        let repositories = rows.contains(where: \.isRepository)
        var isOpen: Bool?
        for row in rows where repositories ? row.isRepository : (row.isFolder || row.isModule) {
            isOpen = row.isExpanded
            if row.isExpanded { break }
        }
        guard let isOpen else { return nil }
        self = isOpen ? .fold : .open
    }

    /// What is folded in a list after the click. `folders`: the ids of its folders, those in folded ones too.
    func applied(to folded: Set<String>, folders: () -> [String]) -> Set<String> {
        switch self {
        case .fold: folded.union(folders())
        case .open: folded.filter { ChangeTree.directory(ofID: $0) == nil && !ChangeTree.isModuleID($0) }
        }
    }

    /// The folders among rows made with nothing folded — and the modules, in the layout that has those instead.
    static func folders(_ rows: [ChangeRow]) -> [String] { rows.filter { $0.isFolder || $0.isModule }.map(\.id) }
}

/// The rows folded in a list. A search opens them all: those folded meanwhile are folded for as long as it lasts.
struct SearchedFolds {
    private var kept: Set<String> = []
    var inSearch: Set<String> = []

    subscript(searching isSearching: Bool) -> Set<String> {
        get { isSearching ? inSearch : kept }
        set { if isSearching { inSearch = newValue } else { kept = newValue } }
    }
}

extension ChangeRow {
    var isFolder: Bool {
        if case .directory = kind { return true }
        return false
    }

    var isRepository: Bool {
        if case .repository = kind { return true }
        return false
    }

    /// A module's row, in the layout that groups by modules: a header of the section it sits in.
    var isModule: Bool {
        if case .group = kind { return ChangeTree.isModuleID(id) }
        return false
    }
}

extension GitGraphModel {
    // MARK: The files of the picked commit

    func toggle(_ row: ChangeRow) {
        if row.file == nil { folded.formSymmetricDifference([row.id]) }
    }

    /// ← folds a folder, or goes to the one a row is in; → unfolds.
    func foldKey(_ left: Bool, _ row: ChangeRow, in rows: [ChangeRow]) {
        if row.file == nil, row.isExpanded == left {
            toggle(row)
        } else if left, let index = rows.firstIndex(where: { $0.id == row.id }), let parent = rows[..<index].last(where: { $0.depth < row.depth }) {
            pickedRow = parent.id
        }
    }

    /// Another file's diff came on screen: it is the one picked, and what hides it opens.
    func showOnScreen(_ id: String?) {
        pickedRow = nil
        guard let details, let id, let change = details.files.first(where: { ChangeRow.fileID($0) == id }) else { return }
        let kind = Settings.shared.filesApart && details.isMixed ? ApartKind.of(change) : nil
        folded.subtract(ChangeTree.ancestors(of: change.path, in: folded, kind: kind))
    }
}

extension AppStore {
    /// Tree or flat, for every list of changed files: the two layouts a press of the old button went between.
    func toggleFlatList() {
        settings.flatList.toggle()
        settings.save()
    }

    /// The list of `project` on screen; nil while there is none.
    func listingOnScreen(_ project: Project) -> ChangeListing? {
        switch project.tab {
        case _ where showsFilesTab(project): nil
        case .changes: project.comparison != nil ? comparedListing(project) : changesListing(project)
        case .log: settings.logDetails == .message ? nil : commitListing(project)
        }
    }

    /// The button over the list of `project` on screen. `wanted`: a menu says which of the two it does.
    func foldOrOpenAll(in project: Project, _ wanted: FoldAll? = nil) {
        guard let all = wanted ?? listingOnScreen(project)?.foldAll else { return }
        let changes = Project.folds(\.collapsed, filter: project.fileFilter), compared = Project.folds(\.compareCollapsed, filter: project.fileFilter)
        switch project.tab {
        case .changes where project.comparison != nil:
            project[keyPath: compared] = all.applied(to: project[keyPath: compared]) { FoldAll.folders(comparedRows(project, folded: [])) }
        case .changes:
            project[keyPath: changes] = all.applied(to: project[keyPath: changes]) { FoldAll.folders(changesRows(project, folded: [])) }
        case .log:
            project.commitCollapsed = all.applied(to: project.commitCollapsed) { FoldAll.folders(commitRows(project, folded: [])) }
        }
    }

    /// The button over the files of the commit picked in the Git graph.
    func foldOrOpenAllInGraph() {
        guard let details = gitGraph.details, let all = graphListing(details).foldAll else { return }
        gitGraph.folded = all.applied(to: gitGraph.folded) { FoldAll.folders(graphRows(details, folded: [])) }
    }

    /// The button over a group's list.
    func foldOrOpenAll(inGroup folder: String, _ wanted: FoldAll? = nil) {
        let members = groupProjects(folder), rows = groupListing(folder, members).rows
        switch wanted ?? FoldAll(rows) {
        case .fold: groupFolded.formUnion(rows.filter(\.isRepository).map(\.id))
        case .open:
            groupFolded = []
            let list = Project.folds(\.collapsed, filter: groupFileFilter)
            for project in members { project[keyPath: list] = FoldAll.open.applied(to: project[keyPath: list]) { [] } }
        case nil: break
        }
    }

    /// The button over two compared folders.
    func foldOrOpenAllInFolders(_ wanted: FoldAll? = nil) {
        guard let folders, let all = wanted ?? foldersListing(folders).foldAll else { return }
        folders.collapsed = all.applied(to: folders.collapsed) { FoldAll.folders(foldersRows(folders, folded: [])) }
    }

    /// The command: the button over whichever list is on screen.
    func foldOrOpenAllOnScreen() {
        if folders != nil {
            foldOrOpenAllInFolders()
        } else if popup == .gitGraph || graphIsOpen, showsGraphDetails {
            foldOrOpenAllInGraph()
        } else if let folder = groupInView {
            foldOrOpenAll(inGroup: folder)
        } else if let project = currentProject {
            foldOrOpenAll(in: project)
        }
    }
}
