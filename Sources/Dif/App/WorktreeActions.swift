import AppKit
import Observation
import QuartzCore

/// New Worktree… and Remove Worktree in a repository's menu (#104), and the window that lists a repository's work trees
/// with what may be done to each. The worktrees git lists already show under their repository; these make and delete
/// them, and that list follows.
extension AppStore {
    /// Asks for a branch and a folder, then checks the branch out there as a new worktree: a local branch already
    /// there as it is, a new name made first from the current branch. The folder is beside the repository unless
    /// changed, named after the branch, as git's own examples put them.
    func newWorktree(from project: Project) {
        let main = project.worktreeOf.flatMap { id in projects.first { $0.id == id } } ?? project
        Task { @MainActor [weak self] in
            async let refs = try? await Git.refs(in: project.url)
            async let listed = Git.worktrees(in: project.url)
            let locals = Set((await refs ?? []).filter { $0.kind == .local }.map(\.shortName))
            // Each branch checked out somewhere already, and where: git checks a branch out in one worktree only.
            var checkedOut: [String: String] = [:]
            for worktree in await listed {
                if let branch = worktree.branch?.replacingOccurrences(of: "refs/heads/", with: "") { checkedOut[branch] = worktree.path }
            }
            guard let self else { return }
            let current = project.status.branch ?? "HEAD"
            let parent = main.url.deletingLastPathComponent()
            var request = DialogRequest(style: .info, symbol: "square.on.square",
                                        title: L("New Worktree", "新建 worktree"),
                                        message: L("A new name makes the branch from \(current); a local branch already there is checked out as it is.",
                                                   "输入新的分支名会从 \(current) 新建分支；输入已有的本地分支会直接检出它。"),
                                        confirmTitle: L("Create", "创建"))
            request.input = .init(placeholder: L("Branch name", "分支名"), label: L("Branch", "分支"), problem: { name in
                if let path = checkedOut[name] {
                    return L("“\(name)” is checked out in \(URL(fileURLWithPath: path).displayPath)", "“\(name)” 已在 \(URL(fileURLWithPath: path).displayPath) 检出")
                }
                return locals.contains(name) ? nil : Git.branchNameProblem(name, existing: [])
            })
            request.secondInput = .init(placeholder: L("Folder", "文件夹"), label: L("Folder", "位置"),
                                        problem: Self.worktreeFolderProblem,
                                        follows: { branch in Self.worktreeFolder(for: branch, beside: parent) },
                                        pickParent: L("Choose the folder the worktree goes in", "选择 worktree 放在哪个文件夹里"))
            request.width = 520
            request.onAnswer = { [weak self] answer in
                let branch = answer.text
                let path = (answer.secondText as NSString).expandingTildeInPath
                self?.runActivity(L("Creating worktree \(branch)…", "正在新建 worktree \(branch)…"), in: project) { [weak self] in
                    do {
                        try await Git.addWorktree(at: path, branch: branch, create: !locals.contains(branch), in: project.url)
                        guard let self else { return }
                        self.awaitWorktree(path)
                        self.syncWorktrees(of: main, force: true)
                        self.afterBranchesChanged(project)
                        self.showToast(L("Created worktree \(URL(fileURLWithPath: path).lastPathComponent)",
                                         "已新建 worktree \(URL(fileURLWithPath: path).lastPathComponent)"))
                    } catch {
                        self?.showFailure(L("Could not create the worktree", "无法新建 worktree"), error)
                    }
                }
            }
            self.ask(request)
        }
    }

    /// The folder a new worktree of `branch` goes in by default: beside the repository, named after the branch, its
    /// slashes made dashes ("feature/cart" → "feature-cart"); the home folder written ~, so the end shows.
    nonisolated static func worktreeFolder(for branch: String, beside parent: URL) -> String {
        let name = branch.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "-")
        return name.isEmpty ? "" : (parent.appendingPathComponent(name).path as NSString).abbreviatingWithTildeInPath
    }

    /// Why a new worktree cannot go in `path`: git makes the folder, or takes an empty one.
    nonisolated static func worktreeFolderProblem(_ path: String) -> String? {
        let expanded = (path as NSString).expandingTildeInPath
        if expanded.isEmpty { return L("Type a folder", "请填写位置") }
        guard expanded.hasPrefix("/") else { return L("Type the whole path, from /", "请填写完整路径（从 / 开始）") }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory) else { return nil }
        if !isDirectory.boolValue { return L("A file of that name is there", "那里已有同名文件") }
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: expanded)) ?? []
        return entries.isEmpty ? nil : L("That folder is there and not empty", "这个文件夹已存在，而且不是空的")
    }

    /// Deletes a linked worktree's folder; its branch stays. Changes not committed there go too, so then it asks.
    func removeWorktree(_ project: Project) {
        guard let mainID = project.worktreeOf, let main = projects.first(where: { $0.id == mainID }) else { return }
        guard viewer.saveEdits() else { return }
        let name = project.url.lastPathComponent
        let branch = project.status.branch
        let changes = project.changedFiles
        let remove = { [weak self] (force: Bool) in
            self?.runActivity(L("Removing worktree \(name)…", "正在删除 worktree \(name)…"), in: main) { [weak self] in
                do {
                    try await Git.removeWorktree(at: project.url.path, force: force, in: main.url)
                    guard let self else { return }
                    // One the user added to the list goes from it too: its folder is gone.
                    if self.projects.contains(where: { $0.id == project.id }) { self.remove(project) }
                    self.syncWorktrees(of: main, force: true)
                    self.afterBranchesChanged(main)
                    self.showToast(branch.map { L("Removed worktree \(name); branch \($0) stays", "已删除 worktree \(name)，分支 \($0) 仍保留") }
                                   ?? L("Removed worktree \(name)", "已删除 worktree \(name)"))
                } catch {
                    self?.showFailure(L("Could not remove worktree \(name)", "无法删除 worktree \(name)"), error)
                }
            }
        }
        guard !changes.isEmpty else {
            remove(false)
            return
        }
        var request = DialogRequest(style: .destructive, symbol: "trash",
                                    title: L("Remove worktree \(name) and its changes?", "删除 worktree \(name) 和其中的改动？"),
                                    message: L("Its folder is deleted with the changes not committed there. The branch stays.",
                                               "会删除它的文件夹，里面没有提交的改动也会一起丢掉。分支仍会保留。"),
                                    confirmTitle: L("Remove", "删除"))
        (request.items, request.hiddenCount) = DialogRequest.files(changes)
        request.onConfirm = { remove(true) }
        ask(request)
    }
}

// MARK: - The Worktrees window

/// One row of the Worktrees window: a work tree git lists, with what it holds written the way a person reads it. Where it
/// is, its branch and its hash are settled once, as git's list comes in, so that drawing a row costs nothing; its state
/// is put together as the row is drawn, being only a word and git's reason.
struct WorktreeEntry: Identifiable, Equatable {
    /// Its path as git writes it, which is also what tells the rows apart.
    var path: String
    /// Its place in git's list: 0 is the repository's own work tree, which git always lists first.
    var index: Int
    /// Where it is, with ~ for the home folder.
    var folder: String
    /// "feature/cart", or "detached" when it has no branch — the hash beside it says which commit it holds.
    var branch: String
    /// The first seven of the commit it has checked out; empty for a bare repository, which holds none.
    var head: String
    /// Why git calls it locked or prunable, when it says.
    var reason: String?
    var isBare = false
    var isLocked = false
    var isPrunable = false
    /// Whether its folder is on this Mac and there to be opened: a work tree of a repository on another computer has
    /// no folder here to open, and one whose folder is gone has none at all.
    var isOpenable = false

    var id: String { path }

    /// The repository's own work tree. It is the repository: git cannot remove it, and neither can this.
    var isMain: Bool { index == 0 }

    /// What state it is in, in a word, with git's reason after it when it gave one.
    var state: String {
        let word: String
        if isPrunable {
            word = L("Prunable", "可清理")
        } else if isLocked {
            word = L("Locked", "已锁定")
        } else if isMain {
            word = L("Main work tree", "主 worktree")
        } else {
            word = L("Linked work tree", "链接的 worktree")
        }
        guard let reason, !reason.isEmpty else { return word }
        return word + " · " + reason
    }

    /// Everything about it, for the tip a row shows when it is held over: the whole path, which the row shortens.
    var tip: String {
        [path, branch, head.isEmpty ? "" : head, state].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

extension WorktreeEntry {
    /// Git's list of `repository`'s work trees as the window shows it.
    nonisolated static func list(_ worktrees: [Git.Worktree], of repository: URL) -> [WorktreeEntry] {
        // A folder of this Mac's is written ~ where it is under the home folder. One on another computer is written as
        // it is there: that home folder is not this one's, so ~ would point somewhere else.
        let here = !repository.isSSH
        return worktrees.enumerated().map { index, worktree in
            WorktreeEntry(path: worktree.path,
                          index: index,
                          folder: here ? (worktree.path as NSString).abbreviatingWithTildeInPath : worktree.path,
                          branch: branchName(of: worktree),
                          head: shortHash(worktree.head),
                          reason: reason(of: worktree),
                          isBare: worktree.isBare,
                          isLocked: worktree.locked != nil,
                          isPrunable: worktree.isPrunable,
                          isOpenable: here && !worktree.isBare
                              && FileManager.default.fileExists(atPath: worktree.path))
        }
    }

    /// The branch it has checked out, as a person writes it: "refs/heads/feature/cart" is "feature/cart". "detached"
    /// for one git holds no branch for, and "bare" for a repository with no work tree at all.
    nonisolated static func branchName(of worktree: Git.Worktree) -> String {
        if let branch = worktree.branch, !branch.isEmpty {
            let prefix = "refs/heads/"
            return branch.hasPrefix(prefix) ? String(branch.dropFirst(prefix.count)) : branch
        }
        return worktree.isBare ? L("bare", "裸仓库") : L("detached", "游离")
    }

    /// The first seven of a commit's hash, as git is read; "" when it holds none.
    nonisolated static func shortHash(_ head: String?) -> String {
        String((head ?? "").prefix(7))
    }

    /// Why git calls the work tree locked or prunable — a lock first, since that is what the user did, where a prunable
    /// one is git's own bookkeeping. "" is what git says for a lock given no reason, which says nothing to a reader.
    nonisolated static func reason(of worktree: Git.Worktree) -> String? {
        let why = worktree.locked ?? worktree.prunableWhy
        return (why?.isEmpty ?? true) ? nil : why
    }
}

/// What the Worktrees window may do with the list it has, and the work tree picked there.
struct WorktreeOffers: Equatable {
    var canNew = false
    var canRemove = false
    var canPrune = false
    var canOpen = false
    var canCopyPath = false

    /// - Parameter isLocal: whether the repository is on this Mac. The folder a new work tree goes in is one of its
    ///   folders, so a repository on another computer has no folder here to ask for.
    /// - Parameter removable: whether the work tree picked is one of the list's projects, which is what Remove acts on.
    ///   One the user never opened, or one whose folder is gone, has no project.
    nonisolated init(entries: [WorktreeEntry], selected: String?, isLocal: Bool, removable: Bool) {
        let entry = entries.first { $0.id == selected }
        canNew = isLocal
        // The repository's own work tree cannot be removed, whatever the list says of it.
        canRemove = removable && entry.map { !$0.isMain } == true
        canPrune = entries.contains { $0.isPrunable }
        canOpen = entry?.isOpenable == true
        canCopyPath = entry != nil
    }
}

/// The Worktrees window: git's list of a repository's work trees, the one picked there, and the asking for it again.
@MainActor
@Observable
final class WorktreesModel {
    /// The repository whose work trees these are.
    private(set) var main: Project?
    /// Git's list, the repository's own work tree first.
    private(set) var entries: [WorktreeEntry] = []
    /// The work tree picked, by its path as git writes it.
    var selection: String?
    /// Git is being asked for the list: the window says so while it has nothing to show.
    private(set) var loading = false
    /// Moves to put the keyboard in the list as the window opens.
    private(set) var focusToken = 7_000_000

    /// The row picked there, if any.
    var selectedEntry: WorktreeEntry? {
        guard let selection else { return nil }
        return entries.first { $0.id == selection }
    }

    /// Lists `main`'s work trees, the one picked staying picked while it is still there.
    func show(of main: Project) {
        // Another repository's list came before: it is not this one's to show while this one's is on its way.
        if self.main !== main {
            entries = []
            selection = nil
        }
        self.main = main
        loading = true
        focusToken += 1
        KeyCatcher.pending = (focusToken, CACurrentMediaTime())
        Task { @MainActor [weak self] in
            let found = await Git.worktrees(in: main.url)
            // The window has moved to another repository, or closed on this one: what came is not to be shown.
            guard let self, self.main === main else { return }
            self.entries = WorktreeEntry.list(found, of: main.url)
            self.loading = false
            if !self.entries.contains(where: { $0.id == self.selection }) {
                self.selection = self.entries.first?.id
            }
        }
    }
}

extension AppStore {
    /// The work tree the Worktrees window has picked.
    var selectedWorktree: WorktreeEntry? { worktrees.selectedEntry }

    /// What the Worktrees window may do with what is picked there.
    var worktreeOffers: WorktreeOffers {
        let entry = selectedWorktree
        return WorktreeOffers(entries: worktrees.entries,
                              selected: entry?.id,
                              isLocal: worktrees.main?.isRemote == false,
                              removable: entry.flatMap(project(ofWorktree:)) != nil)
    }

    /// The project a work tree git lists is in the window's list as, when it is one: a repository lists the work trees
    /// git knows of under it, so most are. Removing goes through that project, which knows what changes are in it.
    func project(ofWorktree entry: WorktreeEntry) -> Project? {
        guard let main = worktrees.main else { return nil }
        let folder = main.url.sibling(atPath: entry.path)
        return projects.first { Git.sameFolder($0.url, folder) }
    }

    /// Git ▸ Worktrees…: the repository of the project on screen.
    func showWorktrees() {
        guard let project = currentProject else { return }
        showWorktrees(of: project)
    }

    /// The work trees git lists of `project`'s repository, for the project clicked in the sidebar too, which need not be
    /// the one on screen.
    func showWorktrees(of project: Project) {
        // A work tree listed under its repository is that repository's: it is the one that lists the others.
        let main = project.worktreeOf.flatMap { id in projects.first { $0.id == id } } ?? project
        worktrees.show(of: main)
        present(.worktrees)
    }

    /// Asks git for the list again: a work tree locked, made or removed in a terminal shows up.
    func reloadWorktrees() {
        guard let main = worktrees.main else { return }
        worktrees.show(of: main)
    }

    /// New Worktree… of the repository the window lists. The question it asks takes the window's place, since it is
    /// asked in the shape the app asks every question in.
    func newWorktreeFromWindow() {
        guard let main = worktrees.main else { return }
        newWorktree(from: main)
    }

    /// Opens the work tree picked as a project of this window, as a folder dropped on it is.
    func openSelectedWorktree() {
        guard let entry = selectedWorktree, entry.isOpenable, let main = worktrees.main else { return }
        let folder = main.url.sibling(atPath: entry.path)
        dismissPopup(restoreFocus: false)
        addProjects([folder])
    }

    /// Copies the path of the work tree picked, as the rest of the app's copy commands do.
    func copySelectedWorktreePath() {
        guard let entry = selectedWorktree else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.path, forType: .string)
    }

    /// Removes the work tree picked: its folder goes and its branch stays, as a work tree's own menu does it. The window
    /// closes on it, since what it listed is about to be gone; the question that asks whether to throw the changes in it
    /// away comes in the window's place.
    func removeSelectedWorktree() {
        guard let entry = selectedWorktree, !entry.isMain, let project = project(ofWorktree: entry) else { return }
        dismissPopup(restoreFocus: false)
        removeWorktree(project)
    }

    /// Forgets the work trees whose folders have gone, as `git worktree prune` does, and lists them again.
    func pruneWorktrees() {
        guard let main = worktrees.main else { return }
        runActivity(L("Pruning work trees…", "正在清理 worktree…"), in: main) { [weak self] in
            do {
                _ = try await Git.run(["worktree", "prune"], in: main.url)
                guard let self else { return }
                self.worktrees.show(of: main)
                self.syncWorktrees(of: main, force: true)
                self.showToast(L("Pruned the work trees whose folders are gone", "已清理文件夹已不存在的 worktree"))
            } catch {
                self?.showFailure(L("Could not prune the work trees", "无法清理 worktree"), error)
            }
        }
    }
}
