import AppKit
import UniformTypeIdentifiers

/// F4: the file on screen, opened in the user's own editor or IDE at the line they are on.
extension AppStore {
    /// Opens the file the viewer shows at the caret's line (or the line in view), on its current side.
    func openInEditor() {
        guard let request = viewer.request else { return }
        let place = viewer.container?.canvas.editorLocation() ?? (line: 1, column: 1)
        openInEditor(root: request.root, path: request.path, line: place.line, column: place.column)
    }

    /// Opens `path` of the repository at `root` in `other`, or in the chosen editor, asking which one first if none is
    /// chosen.
    func openInEditor(root: URL, path: String, line: Int = 1, column: Int = 1, with other: ExternalEditor? = nil) {
        guard !root.isSSH else {
            showToast(L("A file on another computer can't be opened in an editor here", "另一台电脑上的文件不能在这里用编辑器打开"))
            return
        }
        let file = root.appendingPathComponent(path)
        guard FileManager.default.fileExists(atPath: file.path) else {
            showToast(L("\(file.lastPathComponent) is not in the working tree", "工作区里没有 \(file.lastPathComponent)"))
            return
        }
        guard let editor = other ?? settings.editors.first else {
            chooseEditor { [weak self] in self?.openInEditor(root: root, path: path, line: line, column: column) }
            return
        }
        EditorLauncher.open(file.path, line: line, column: column, with: editor, in: root) { [weak self] output in
            self?.editorFailed(editor, output: output)
        }
    }

    /// ⇧F4: the selected project's folder, opened in the chosen editor; a JetBrains IDE opens it as a project.
    func openProjectInEditor() {
        guard let project = currentProject else { return }
        openProjectInEditor(project)
    }

    /// Opens the folder of `project` in the chosen editor, asking which one first if none is chosen.
    func openProjectInEditor(_ project: Project) {
        guard !project.isRemote else {
            showToast(L("A folder on another computer can't be opened in an editor here", "另一台电脑上的文件夹不能在这里用编辑器打开"))
            return
        }
        let folder = project.url
        guard FileManager.default.fileExists(atPath: folder.path) else {
            showToast(L("The folder \(folder.lastPathComponent) is gone", "文件夹 \(folder.lastPathComponent) 不存在了"))
            return
        }
        guard let editor = settings.editors.first else {
            chooseEditor { [weak self] in self?.openProjectInEditor(project) }
            return
        }
        EditorLauncher.open(folder: folder, with: editor) { [weak self] output in
            self?.editorFailed(editor, output: output, project: true)
        }
    }

    /// Asks which editor F4 opens files in: one of those installed or kept, or a command. Then runs `then`.
    func chooseEditor(then: (() -> Void)? = nil) {
        let editors = EditorCommand.together(EditorDetection.installed(), settings.editors.all)
        guard !editors.isEmpty else { return editEditorCommand(then: then) }
        var request = DialogRequest(
            style: .info, symbol: "square.and.pencil",
            title: L("Open files in which editor?", "用哪个编辑器打开文件？"),
            message: L("F4 opens the file on screen there, at the line you are on. You can change it in Settings.",
                       "按 F4 会在这里选的编辑器中打开当前文件，并跳到你所在的行。之后可以在设置里更改。"),
            confirmTitle: then == nil ? L("Choose", "选择") : L("Open", "打开"))
        request.choices = editors.map { DialogRequest.Choice(title: $0.name, detail: EditorCommand.location(of: $0.command)) }
            + [DialogRequest.Choice(title: L("Custom Command…", "自定义命令…"),
                                    detail: L("For any editor that opens a file at a line from the command line",
                                              "适用于任何能用命令行打开文件并跳到指定行的编辑器"))]
        request.choice = editors.firstIndex { $0.command == settings.editors.first?.command } ?? 0
        request.onAnswer = { [weak self] answer in
            guard let self else { return }
            if answer.choice < editors.count {
                self.setEditor(editors[answer.choice])
                then?()
            } else {
                self.editEditorCommand(then: then)
            }
        }
        ask(request)
    }

    /// Asks for the command that opens a file at a line, starting from the one in use.
    func editEditorCommand(then: (() -> Void)? = nil) {
        let current = settings.editors.first
        var request = DialogRequest(
            style: .info, symbol: "terminal",
            title: L("Editor command", "编辑器命令"),
            message: Self.editorCommandNote,
            confirmTitle: then == nil ? L("Save", "保存") : L("Open", "打开"))
        request.input = .init(placeholder: EditorCommand.example, text: current?.command ?? "", problem: EditorCommand.problem)
        request.onSubmit = { [weak self] command in
            let name = command == current?.command ? current?.name : nil
            self?.setEditor(ExternalEditor(name: name ?? EditorCommand.name(of: command), command: command))
            then?()
        }
        ask(request)
    }

    private static var editorCommandNote: String {
        L("The command that opens a file at a line. DiffCode fills in {file}, {line} and {column}; a program that is not in a standard place is looked up in your shell's PATH.",
          "用来打开文件并跳到指定行的命令。DiffCode 会把 {file}、{line} 和 {column} 换成文件路径、行号和列号；不在常用位置的程序会按你的 shell 的 PATH 查找。")
    }

    func setEditor(_ editor: ExternalEditor?) {
        settings.editors.choose(editor)
        settings.save()
    }

    // MARK: Several editors (#215)

    /// The editors kept, with buttons to make one the first choice, to edit or remove it, and to add another.
    func manageEditors() {
        let editors = settings.editors, keys = shortcutLabel("file.openInEditor")
        var request = DialogRequest(style: .info, symbol: "square.and.pencil", title: L("External editors", "外部编辑器"),
                                    confirmTitle: L("Done", "完成"), cancelTitle: nil)
        request.message = editors.all.isEmpty ? L("None yet. Add the ones you open files in.", "还没有编辑器。添加你平时用的编辑器。")
            : keys.isEmpty ? L("Files open in the default one. The others are in a file's context menu.", "平时用默认的编辑器打开文件，其他的在文件的右键菜单里选。")
            : L("\(keys) opens the file in the default one. The others are in a file's context menu.", "按 \(keys) 用默认的编辑器打开文件，其他的在文件的右键菜单里选。")
        request.width = 560
        for editor in editors.all {
            let isFirst = editor == editors.first
            var actions = [DialogRequest.ItemAction(symbol: "pencil", help: L("Edit…", "编辑…")),
                           DialogRequest.ItemAction(symbol: "minus.circle", help: L("Remove", "移除"), destructive: true)]
            if !isFirst { actions.insert(.init(symbol: "star", help: L("Make Default", "设为默认")), at: 0) }
            request.items.append(.init(title: isFirst ? L("\(editor.name) (default)", "\(editor.name)（默认）") : editor.name,
                                       detail: editors.detail(of: editor), symbol: "square.and.pencil", truncatesMiddle: true, actions: actions))
        }
        request.onItemAction = { [weak self] index, action in
            guard let self, editors.all.indices.contains(index) else { return }
            let editor = editors.all[index]
            // The first choice has no button to make it that.
            switch action + (editor == editors.first ? 1 : 0) {
            case 0:
                self.setEditor(editor)
                self.manageEditors()
            case 1: self.askEditorCommand(editor)
            default: self.removeEditor(editor)
            }
        }
        request.alternateTitle = L("Add…", "添加…")
        request.onAlternate = { [weak self] in self?.askAddEditor() }
        ask(request)
    }

    /// One of those installed and not kept yet, or a command.
    private func askAddEditor() {
        let kept = settings.editors.all
        let editors = EditorDetection.installed().filter { editor in !kept.contains { $0.command == editor.command } }
        guard !editors.isEmpty else { return askEditorCommand(nil) }
        var request = DialogRequest(style: .info, symbol: "square.and.pencil", title: L("Add an editor", "添加编辑器"), confirmTitle: L("Add", "添加"))
        request.choices = editors.map { DialogRequest.Choice(title: $0.name, detail: EditorCommand.location(of: $0.command)) }
            + [DialogRequest.Choice(title: L("Custom Command…", "自定义命令…"),
                                    detail: L("For any editor that opens a file at a line from the command line",
                                              "适用于任何能用命令行打开文件并跳到指定行的编辑器"))]
        request.onAnswer = { [weak self] answer in
            guard let self else { return }
            guard editors.indices.contains(answer.choice) else { return self.askEditorCommand(nil) }
            self.settings.editors.add(editors[answer.choice])
            self.settings.save()
            self.manageEditors()
        }
        request.onCancel = { [weak self] in self?.manageEditors() }
        ask(request)
    }

    /// Asks for an editor's name and command: for `editor` changed ones, or for another one.
    private func askEditorCommand(_ editor: ExternalEditor?) {
        let others = settings.editors.all.filter { $0.command != editor?.command }
        var request = DialogRequest(style: .info, symbol: "terminal", title: editor.map { L("Edit “\($0.name)”", "编辑“\($0.name)”") } ?? L("Add an editor", "添加编辑器"),
                                    message: Self.editorCommandNote, confirmTitle: editor == nil ? L("Add", "添加") : L("Save", "保存"))
        request.input = .init(placeholder: L("The program's name", "不填则用程序的名字"), text: editor?.name ?? "", label: L("Name", "名称"))
        request.secondInput = .init(placeholder: EditorCommand.example, text: editor?.command ?? "", label: L("Command", "命令"), problem: { command in
            EditorCommand.problem(command) ?? others.first { $0.command == command }.map { L("\($0.name) has this command already", "\($0.name) 已经用了这条命令") }
        })
        request.width = 560
        request.onAnswer = { [weak self] answer in
            guard let self else { return }
            let changed = ExternalEditor(name: answer.text.isEmpty ? EditorCommand.name(of: answer.secondText) : answer.text, command: answer.secondText)
            if let editor { self.settings.editors.change(editor, to: changed) } else { self.settings.editors.add(changed) }
            self.settings.save()
            self.manageEditors()
        }
        request.onCancel = { [weak self] in self?.manageEditors() }
        ask(request)
    }

    private func removeEditor(_ editor: ExternalEditor) {
        let before = settings.editors
        settings.editors.remove(editor)
        settings.save()
        showToast(L("Removed \(editor.name)", "已移除 \(editor.name)"), action: ToastAction(title: L("Undo", "撤销")) { [weak self] in
            self?.settings.editors = before
            self?.settings.save()
        })
        manageEditors()
    }

    /// "Open in GoLand" for a file in a list: at the line the viewer is on when it shows that file, else at the top.
    func addOpenInEditorItem(to menu: NSMenu, root: URL, path: String) {
        guard AppEnvironment.canOpenEditors, !root.isSSH else { return }
        addOpenInEditorItems(to: menu, root: root, path: path) { [weak self] in
            guard let viewer = self?.viewer, let request = viewer.request, request.root == root, request.path == path else { return nil }
            return viewer.container?.canvas.editorLocation()
        }
    }

    /// The command for a file, and with several editors kept, the others. `place`: the line and column, at the click.
    func addOpenInEditorItems(to menu: NSMenu, root: URL, path: String, place: @escaping () -> (line: Int, column: Int)?) {
        func item(_ title: String, _ editor: ExternalEditor?) -> NSMenuItem {
            ClosureMenuItem(title) { [weak self] in
                let at = place() ?? (line: 1, column: 1)
                self?.openInEditor(root: root, path: path, line: at.line, column: at.column, with: editor)
            }
        }
        menu.addItem(item(openInEditorTitle, nil))
        let others = settings.editors.others
        guard !others.isEmpty else { return }
        let more = NSMenuItem(title: L("Open in Another Editor", "用其他编辑器打开"), action: nil, keyEquivalent: "")
        let list = NSMenu()
        others.forEach { list.addItem(item($0.name, $0)) }
        more.submenu = list
        menu.addItem(more)
    }

    /// What the menus call the command: the editor's own name once there is one.
    var openInEditorTitle: String {
        guard let name = settings.editors.first?.name, !name.isEmpty else { return L("Open in Editor…", "在编辑器中打开…") }
        return L("Open in \(name)", "在 \(name) 中打开")
    }

    /// What the menus call opening the whole project (⇧F4): the editor's own name once there is one.
    var openProjectInEditorTitle: String {
        guard let name = settings.editors.first?.name, !name.isEmpty else { return L("Open Project in Editor…", "在编辑器中打开项目…") }
        return L("Open Project in \(name)", "在 \(name) 中打开项目")
    }

    private func editorFailed(_ editor: ExternalEditor, output: String, project: Bool = false) {
        let title = project ? L("Could not open the project in \(editor.name)", "没能在 \(editor.name) 中打开项目")
                            : L("Could not open the file in \(editor.name)", "没能在 \(editor.name) 中打开文件")
        var request = DialogRequest(style: .caution, symbol: "exclamationmark.triangle", title: title,
                                    message: L("The editor command failed:", "编辑器命令失败了："),
                                    confirmTitle: L("Change Editor…", "更换编辑器…"))
        request.output = output
        request.cancelTitle = L("Close", "关闭")
        request.onConfirm = { [weak self] in
            guard let self else { return }
            if self.settings.editors.all.count > 1 { self.manageEditors() } else { self.chooseEditor() }
        }
        ask(request)
    }
}

/// Runs an editor's command for a file and a line, or for a whole folder.
enum EditorLauncher {
    /// Starts `editor` on `file`. `failed` gets what the editor said when it could not start or ended in failure.
    @MainActor
    static func open(_ file: String, line: Int, column: Int, with editor: ExternalEditor, in directory: URL,
                     failed: @escaping @MainActor @Sendable (String) -> Void) {
        run(EditorCommand.arguments(editor.command, file: file, line: line, column: column), of: editor, in: directory, failed: failed)
    }

    /// Starts `editor` on a whole folder, a project's.
    @MainActor
    static func open(folder: URL, with editor: ExternalEditor, failed: @escaping @MainActor @Sendable (String) -> Void) {
        run(EditorCommand.folderArguments(editor.command, folder: folder.path), of: editor, in: folder, failed: failed)
    }

    @MainActor
    private static func run(_ words: [String]?, of editor: ExternalEditor, in directory: URL,
                            failed: @escaping @MainActor @Sendable (String) -> Void) {
        guard var arguments = words else { return failed(editor.command) }
        let program = arguments.removeFirst()
        let process = Process()
        if let path = locate(program) {
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
        } else {
            // Somewhere only the user's shell knows about, as `goland` is once the Toolbox App put it on the PATH.
            process.executableURL = URL(fileURLWithPath: Shell.path)
            process.arguments = ["-l", "-i", "-c", "exec \"$0\" \"$@\"", program] + arguments
        }
        process.currentDirectoryURL = directory
        process.environment = AppEnvironment.childEnvironment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        do {
            try process.run()
        } catch {
            return failed("\(program): \(error.localizedDescription)")
        }
        let report: @Sendable (String) -> Void = { text in Task { @MainActor in failed(text) } }
        let running = Running(process: process, errors: errors.fileHandleForReading)
        let exited = L("\(program) exited with status", "\(program) 退出，状态码")
        // An IDE that was not running may live on in this process for hours, talking on stderr all the while: read
        // it to the end on a thread of its own, so the pipe never fills, and keep only the last of it.
        Thread.detachNewThread {
            var tail = Data()
            while true {
                let chunk = running.errors.availableData
                if chunk.isEmpty { break }
                tail.append(chunk)
                if tail.count > 8192 { tail = tail.suffix(4096) }
            }
            running.process.waitUntilExit()
            let status = running.process.terminationStatus
            guard status != 0 else { return }
            let text = String(decoding: tail, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            report(text.isEmpty ? "\(exited) \(status)." : text)
        }
    }

    /// A started editor, handed to the thread that waits for it.
    private final class Running: @unchecked Sendable {
        let process: Process
        let errors: FileHandle

        init(process: Process, errors: FileHandle) {
            self.process = process
            self.errors = errors
        }
    }

    /// Where `program` is: as written when it has a path, else in the PATH DiffCode was started with or in the
    /// places editors put their command-line tools. Nil when it is in none of them.
    static func locate(_ program: String, environment: [String: String] = AppEnvironment.childEnvironment) -> String? {
        let fm = FileManager.default
        if program.contains("/") {
            let path = (program as NSString).expandingTildeInPath
            return fm.isExecutableFile(atPath: path) ? path : nil
        }
        let home = fm.homeDirectoryForCurrentUser.path
        let folders = (environment["PATH"] ?? "").split(separator: ":").map(String.init) + [
            "/usr/local/bin", "/opt/homebrew/bin", home + "/.local/bin", home + "/bin",
            home + "/Library/Application Support/JetBrains/Toolbox/scripts",
        ]
        return folders.lazy.map { ($0 as NSString).appendingPathComponent(program) }.first { fm.isExecutableFile(atPath: $0) }
    }
}

/// Double-click in the file tree (#104): the file opened in an app the user chose, instead of shown here.
extension AppStore {
    /// Settings: picks the app, in a panel that starts in Applications.
    func chooseTreeOpenApp() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.message = L("Choose the app a double-click in the file tree opens files in", "选择双击文件树里的文件时用来打开它的应用")
        panel.prompt = L("Choose", "选择")
        guard panel.runModal() == .OK, let app = panel.url else { return }
        settings.treeOpenApp = app.path
        settings.save()
    }

    /// The app's name, as Finder shows it without ".app".
    static func openAppName(_ path: String) -> String {
        FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")
    }

    /// Opens `file` in the app chosen for double-clicks in the file tree; false when none is chosen, or it is gone and
    /// the file is better shown here.
    func openInTreeApp(_ file: URL) -> Bool {
        guard let path = settings.treeOpenApp else { return false }
        let name = Self.openAppName(path)
        guard FileManager.default.fileExists(atPath: path) else {
            showToast(L("\(name) is not there any more: choose another app in Settings", "找不到 \(name)，请在设置里重新选择应用"))
            return false
        }
        if let opener = treeAppOpener {
            opener(file, URL(fileURLWithPath: path))
            return true
        }
        NSWorkspace.shared.open([file], withApplicationAt: URL(fileURLWithPath: path), configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            guard error != nil else { return }
            Task { @MainActor [weak self] in
                self?.showToast(L("\(name) could not open \(file.lastPathComponent)", "\(name) 无法打开 \(file.lastPathComponent)"))
            }
        }
        return true
    }

    /// A file of the tree opened (Return, a double-click, the menu's Open): on screen, with the keyboard, or in the
    /// app chosen for it in Settings (#104). `keep`: a double-click, which keeps its tab open (#120), unless that app
    /// took the file.
    func openFromTree(_ path: String, in project: Project, keep: Bool) {
        project.treeSelectedID = TreeRow.fileID(path)
        treeSelectionChanged(project)
        if !project.isRemote, openInTreeApp(project.url.appendingPathComponent(path)) { return }
        if keep { pinPreview() }
        focusViewer()
    }
}
