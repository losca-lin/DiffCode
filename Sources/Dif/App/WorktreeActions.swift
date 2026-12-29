import AppKit

/// New Worktree… and Remove Worktree in a repository's menu (#104). The worktrees git lists already show under their
/// repository; these make and delete them, and that list follows.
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
