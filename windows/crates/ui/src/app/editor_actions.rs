//! F4: the file on screen, opened in the user's own editor or IDE at the line they are on; Shift+F4: the project.

use std::path::{Path, PathBuf};

use super::dialog::{DialogChoice, DialogItem, DialogItemAction, DialogRequest, DialogStyle};
use super::project::ProjectId;
use super::{App, AppCallback, MenuItem};
use crate::core::diff::join_repo_path;
use crate::core::external_editor::{self, ExternalEditor};
use crate::core::lang::l;
use crate::icons::Icon;
use crate::core::lf;

impl App {
    /// Opens the file the viewer shows at the caret's line (or the line in view), on its current side.
    pub fn open_in_editor(&mut self) {
        let Some(request) = &self.viewer.request else { return };
        let (root, path) = (request.root.clone(), request.path.clone());
        let (line, column) = self.viewer.canvas.editor_location();
        self.open_file_in_editor(root, path, line, column);
    }

    /// Opens `path` of the repository at `root` in the chosen editor, asking which one first if none is chosen.
    pub fn open_file_in_editor(&mut self, root: PathBuf, path: String, line: usize, column: usize) {
        self.open_file_with(None, root, path, line, column);
    }

    /// The same in `other`, one of the editors kept, or without one in the chosen editor.
    pub fn open_file_with(&mut self, other: Option<ExternalEditor>, root: PathBuf, path: String, line: usize, column: usize) {
        if crate::core::ssh::is_remote(&root) {
            self.show_toast(l("The file is on another computer: open it from a terminal there", "这个文件在另一台电脑上：请在那里的终端里打开"));
            return;
        }
        let file = join_repo_path(&root, &path);
        if !file.is_file() {
            let name = file.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or(path);
            self.show_toast(lf!("{name} is not in the working tree", "工作区里没有 {name}"));
            return;
        }
        let Some(editor) = other.or_else(|| self.settings.editors.first().cloned()) else {
            self.choose_editor(Some(Box::new(move |app: &mut App| app.open_file_in_editor(root, path, line, column))));
            return;
        };
        if cfg!(test) {
            // A test run starts no program: which it would have been is noted.
            return OPENED_IN_TESTS.with(|opened| opened.borrow_mut().push(PathBuf::from(format!("{}:{line}:{column} {}", file.display(), editor.name))));
        }
        let poster = self.jobs.poster();
        let failed = {
            let editor = editor.clone();
            move |output: String| poster.post(move |app: &mut App| app.editor_failed(&editor, output, false))
        };
        if let Err(output) = external_editor::open(&editor, &file, line, column, &root, failed) {
            self.editor_failed(&editor, output, false);
        }
    }

    /// Shift+F4: the selected project's folder, opened in the chosen editor; a JetBrains IDE opens it as a project.
    pub fn open_project_in_editor(&mut self) {
        if let Some(id) = self.selected {
            self.open_project_in_editor_for(id);
        }
    }

    /// Opens the folder of project `id` in the chosen editor, asking which one first if none is chosen.
    pub fn open_project_in_editor_for(&mut self, id: ProjectId) {
        let Some(folder) = self.project(id).map(|p| p.url.clone()) else { return };
        if crate::core::ssh::is_remote(&folder) {
            self.show_toast(l("The project is on another computer: open it from a terminal there", "这个项目在另一台电脑上：请在那里的终端里打开"));
            return;
        }
        if !folder.is_dir() {
            let name = folder.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
            self.show_toast(lf!("The folder {name} is gone", "文件夹 {name} 不存在了"));
            return;
        }
        let Some(editor) = self.settings.editors.first().cloned() else {
            self.choose_editor(Some(Box::new(move |app: &mut App| app.open_project_in_editor_for(id))));
            return;
        };
        let poster = self.jobs.poster();
        let failed = {
            let editor = editor.clone();
            move |output: String| poster.post(move |app: &mut App| app.editor_failed(&editor, output, true))
        };
        if let Err(output) = external_editor::open_folder(&editor, &folder, failed) {
            self.editor_failed(&editor, output, true);
        }
    }

    /// Asks which editor F4 opens files in: one of those installed or kept, or a command. Then runs `then`.
    pub fn choose_editor(&mut self, then: Option<AppCallback>) {
        // Looking through the installed programs touches the disk; it happens only now, never at launch.
        self.jobs.spawn(external_editor::installed, move |app: &mut App, editors| app.present_editor_choice(editors, then));
    }

    fn present_editor_choice(&mut self, editors: Vec<ExternalEditor>, then: Option<AppCallback>) {
        let editors = external_editor::together(editors, self.settings.editors.all());
        if editors.is_empty() {
            return self.edit_editor_command(then);
        }
        let confirm = if then.is_some() { l("Open", "打开") } else { l("Choose", "选择") };
        let mut request = DialogRequest::new(DialogStyle::Info, Icon::Edit, l("Open files in which editor?", "用哪个编辑器打开文件？"), confirm)
            .message(l(
                "F4 opens the file on screen there, at the line you are on. You can change it in Settings.",
                "按 F4 会在这里选的编辑器中打开当前文件，并跳到你所在的行。之后可以在设置里更改。",
            ));
        request.choices = editor_choices(&editors);
        request.choice = editors.iter().position(|e| self.settings.editors.is_first(e)).unwrap_or(0);
        self.ask(request.answer(move |app, answer| {
            if let Some(editor) = editors.get(answer.choice) {
                app.set_editor(Some(editor.clone()));
                if let Some(then) = then {
                    then(app);
                }
            } else {
                app.edit_editor_command(then);
            }
        }));
    }

    /// Asks for the command that opens a file at a line, starting from the one in use.
    pub fn edit_editor_command(&mut self, then: Option<AppCallback>) {
        let current = self.settings.editors.first().cloned();
        let confirm = if then.is_some() { l("Open", "打开") } else { l("Save", "保存") };
        let text = current.as_ref().map_or("", |e| e.command.as_str());
        let request = DialogRequest::new(DialogStyle::Info, Icon::WindowConsole, l("Editor command", "编辑器命令"), confirm)
            .message(command_note())
            .with_input(external_editor::EXAMPLE, text, external_editor::problem)
            .answer(move |app, answer| {
                let command = answer.text;
                let name = current.filter(|e| e.command == command).map(|e| e.name).unwrap_or_else(|| external_editor::name_of(&command));
                app.set_editor(Some(ExternalEditor { name, command }));
                if let Some(then) = then {
                    then(app);
                }
            });
        self.ask(request);
    }

    pub fn set_editor(&mut self, editor: Option<ExternalEditor>) {
        self.settings.editors.choose(editor);
        self.settings.save();
    }

    // MARK: Several editors (#215)

    /// The editors kept, with buttons to make one the first choice, to edit or remove it, and to add another.
    pub fn manage_editors(&mut self) {
        let editors = self.settings.editors.clone();
        let keys = self.shortcut_label("file.openInEditor");
        let message = if editors.all().is_empty() {
            l("None yet. Add the ones you open files in.", "还没有编辑器。添加你平时用的编辑器。")
        } else if keys.is_empty() {
            l("Files open in the default one. The others are in a file's context menu.", "平时用默认的编辑器打开文件，其他的在文件的右键菜单里选。")
        } else {
            lf!("{keys} opens the file in the default one. The others are in a file's context menu.", "按 {keys} 用默认的编辑器打开文件，其他的在文件的右键菜单里选。")
        };
        let mut request =
            DialogRequest::new(DialogStyle::Info, Icon::Edit, l("External editors", "外部编辑器"), l("Done", "完成")).notice().message(message);
        request.width = Some(560.0);
        let action = |icon: Icon, help: String, destructive: bool| DialogItemAction { icon, help, destructive, enabled: true };
        for editor in editors.all() {
            let name = &editor.name;
            let is_first = editors.is_first(editor);
            let mut actions = vec![action(Icon::Edit, l("Edit…", "编辑…"), false), action(Icon::SubtractCircle, l("Remove", "移除"), true)];
            if !is_first {
                actions.insert(0, action(Icon::Star, l("Make Default", "设为默认"), false));
            }
            request.items.push(DialogItem {
                title: if is_first { lf!("{name} (default)", "{name}（默认）") } else { name.clone() },
                detail: editors.detail(editor),
                icon: Some(Icon::Edit),
                actions,
                ..Default::default()
            });
        }
        request.alternate_title = Some(l("Add…", "添加…"));
        request.on_alternate = Some(Box::new(|app| {
            app.jobs.spawn(external_editor::installed, |app: &mut App, editors| app.ask_add_editor(editors));
        }));
        self.ask(request.item_action(move |app, item, action| {
            let Some(editor) = editors.all().get(item).cloned() else { return };
            // The first choice has no button to make it that.
            match action + usize::from(editors.is_first(&editor)) {
                0 => {
                    app.set_editor(Some(editor));
                    app.manage_editors();
                }
                1 => app.ask_editor_command(Some(editor)),
                _ => app.remove_editor(&editor),
            }
        }));
    }

    /// One of those installed and not kept yet, or a command.
    fn ask_add_editor(&mut self, installed: Vec<ExternalEditor>) {
        let kept = self.settings.editors.all();
        let editors: Vec<ExternalEditor> = installed.into_iter().filter(|e| !kept.iter().any(|k| k.command == e.command)).collect();
        if editors.is_empty() {
            return self.ask_editor_command(None);
        }
        let mut request = DialogRequest::new(DialogStyle::Info, Icon::Edit, l("Add an editor", "添加编辑器"), l("Add", "添加")).cancel(|app| app.manage_editors());
        request.choices = editor_choices(&editors);
        self.ask(request.answer(move |app, answer| {
            let Some(editor) = editors.get(answer.choice) else { return app.ask_editor_command(None) };
            app.settings.editors.add(editor.clone());
            app.settings.save();
            app.manage_editors();
        }));
    }

    /// Asks for an editor's name and command: for `editor` changed ones, or for another one.
    fn ask_editor_command(&mut self, editor: Option<ExternalEditor>) {
        let others: Vec<ExternalEditor> =
            self.settings.editors.all().iter().filter(|e| editor.as_ref().is_none_or(|editor| editor.command != e.command)).cloned().collect();
        let (title, confirm) = match editor.as_ref().map(|e| &e.name) {
            Some(name) => (lf!("Edit “{name}”", "编辑“{name}”"), l("Save", "保存")),
            None => (l("Add an editor", "添加编辑器"), l("Add", "添加")),
        };
        let (name, command) = editor.as_ref().map_or(("", ""), |e| (&e.name, &e.command));
        let mut request = DialogRequest::new(DialogStyle::Info, Icon::WindowConsole, title, confirm)
            .message(command_note())
            .with_two_inputs(
                (&l("Name", "名称"), &l("The program's name", "不填则用程序的名字"), name),
                (&l("Command", "命令"), external_editor::EXAMPLE, command),
                |_| None,
                move |command| {
                    external_editor::problem(command).or_else(|| {
                        let name = &others.iter().find(|e| e.command == command)?.name;
                        Some(lf!("{name} has this command already", "{name} 已经用了这条命令"))
                    })
                },
            )
            .cancel(|app| app.manage_editors());
        request.width = Some(560.0);
        self.ask(request.answer(move |app, answer| {
            let command = answer.second_text;
            let changed = ExternalEditor { name: if answer.text.is_empty() { external_editor::name_of(&command) } else { answer.text }, command };
            match &editor {
                Some(editor) => app.settings.editors.change(editor, changed),
                None => app.settings.editors.add(changed),
            }
            app.settings.save();
            app.manage_editors();
        }));
    }

    fn remove_editor(&mut self, editor: &ExternalEditor) {
        let before = self.settings.editors.clone();
        self.settings.editors.remove(editor);
        self.settings.save();
        let name = &editor.name;
        self.show_toast_action(lf!("Removed {name}", "已移除 {name}"), l("Undo", "撤销"), move |app| {
            app.settings.editors = before;
            app.settings.save();
        });
        self.manage_editors();
    }

    /// The command for a file, and with several editors kept, the others. `place`: the line and column, at the click.
    pub fn open_in_editor_items(&self, root: &Path, path: &str, place: impl Fn(&App) -> (usize, usize) + Clone + 'static) -> Vec<MenuItem> {
        let item = {
            let (root, path) = (root.to_path_buf(), path.to_string());
            move |title: String, editor: Option<ExternalEditor>| {
                let (root, path, place) = (root.clone(), path.clone(), place.clone());
                MenuItem::new(title, move |app| {
                    let (line, column) = place(app);
                    app.open_file_with(editor, root, path, line, column);
                })
            }
        };
        let mut items = vec![item(self.open_in_editor_title(), None)];
        let others = self.settings.editors.others();
        if !others.is_empty() {
            items.push(MenuItem::with_menu(l("Open in Another Editor", "用其他编辑器打开"), move |_| {
                others.iter().map(|e| item(e.name.clone(), Some(e.clone()))).collect()
            }));
        }
        items
    }

    /// What the menus call the command: the editor's own name once there is one.
    pub fn open_in_editor_title(&self) -> String {
        match self.settings.editors.first().map(|e| e.name.as_str()).filter(|n| !n.is_empty()) {
            Some(name) => lf!("Open in {name}", "在 {name} 中打开"),
            None => l("Open in Editor…", "在编辑器中打开…"),
        }
    }

    /// What the menus call opening the whole project (Shift+F4): the editor's own name once there is one.
    pub fn open_project_in_editor_title(&self) -> String {
        match self.settings.editors.first().map(|e| e.name.as_str()).filter(|n| !n.is_empty()) {
            Some(name) => lf!("Open Project in {name}", "在 {name} 中打开项目"),
            None => l("Open Project in Editor…", "在编辑器中打开项目…"),
        }
    }

    /// "Open Project in GoLand" for project `id`, in its menus.
    pub fn open_project_in_editor_item(&self, id: ProjectId) -> MenuItem {
        MenuItem::new(self.open_project_in_editor_title(), move |app| app.open_project_in_editor_for(id))
    }

    /// "Open in GoLand" for a file in a list: at the line the viewer is on when it shows that file, else at the top.
    pub fn open_listed_in_editor_items(&self, root: &Path, path: &str) -> Vec<MenuItem> {
        let of = (root.to_path_buf(), path.to_string());
        self.open_in_editor_items(root, path, move |app| {
            let shown = app.viewer.request.as_ref().is_some_and(|r| r.root == of.0 && r.path == of.1);
            if shown { app.viewer.canvas.editor_location() } else { (1, 1) }
        })
    }

    fn editor_failed(&mut self, editor: &ExternalEditor, output: String, project: bool) {
        let name = &editor.name;
        let title = if project {
            lf!("Could not open the project in {name}", "没能在 {name} 中打开项目")
        } else {
            lf!("Could not open the file in {name}", "没能在 {name} 中打开文件")
        };
        let mut request = DialogRequest::new(DialogStyle::Caution, Icon::Warning, title, l("Change Editor…", "更换编辑器…"))
        .message(l("The editor command failed:", "编辑器命令失败了："))
        .confirm(|app| if app.settings.editors.all().len() > 1 { app.manage_editors() } else { app.choose_editor(None) });
        request.output = Some(output);
        request.cancel_title = Some(l("Close", "关闭"));
        self.ask(request);
    }
}

fn editor_choices(editors: &[ExternalEditor]) -> Vec<DialogChoice> {
    editors
        .iter()
        .map(|e| DialogChoice { title: e.name.clone(), detail: external_editor::location_of(&e.command), destructive: false })
        .chain(std::iter::once(DialogChoice {
            title: l("Custom Command…", "自定义命令…"),
            detail: l("For any editor that opens a file at a line from the command line", "适用于任何能用命令行打开文件并跳到指定行的编辑器"),
            destructive: false,
        }))
        .collect()
}

fn command_note() -> String {
    if cfg!(windows) {
        l(
            "The command that opens a file at a line. DiffCode fills in {file}, {line} and {column}; put a path with spaces in double quotes.",
            "用来打开文件并跳到指定行的命令。DiffCode 会把 {file}、{line} 和 {column} 换成文件路径、行号和列号；带空格的路径请用双引号括起来。",
        )
    } else {
        l(
            "The command that opens a file at a line. DiffCode fills in {file}, {line} and {column}; a program that is not in a standard place is looked up in your shell's PATH.",
            "用来打开文件并跳到指定行的命令。DiffCode 会把 {file}、{line} 和 {column} 换成文件路径、行号和列号；不在常用位置的程序会按你的 shell 的 PATH 查找。",
        )
    }
}

/// The name a program the file tree's files open in goes by: its file's, without ".exe".
pub fn tree_app_name(program: &Path) -> String {
    program.file_stem().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default()
}

impl App {
    /// Settings: picks the program a double-click in the file tree opens files in (#104).
    pub fn choose_tree_open_app(&mut self) {
        let kind = crate::platform::FileKind { name: l("Programs", "程序"), extension: if cfg!(windows) { "exe".into() } else { String::new() } };
        self.requests.push(super::PlatformRequest::PickFile {
            title: l("Choose the program a double-click in the file tree opens files in", "选择双击文件树里的文件时用来打开它的程序"),
            folder: None,
            kind,
            then: Box::new(|app, program| {
                app.settings.tree_open_app = Some(program);
                app.settings.save();
            }),
        });
    }

    /// Opens `path` of the project in the program chosen for double-clicks in the file tree (#104); false when none
    /// is chosen, or it is gone and the file is better shown here.
    pub fn open_in_tree_app(&mut self, id: ProjectId, path: &str) -> bool {
        let Some(program) = self.settings.tree_open_app.clone() else { return false };
        let Some(root) = self.project(id).map(|p| p.url.clone()).filter(|u| !crate::core::ssh::is_remote(u)) else { return false };
        let name = tree_app_name(&program);
        if !program.is_file() {
            self.show_toast(lf!("{name} is not there any more: choose another program in Settings", "找不到 {name}，请在设置里重新选择程序"));
            return false;
        }
        let file = join_repo_path(&root, path);
        if cfg!(test) {
            // A test run starts no program: what it would have opened is noted.
            OPENED_IN_TESTS.with(|opened| opened.borrow_mut().push(file));
        } else if let Err(message) = external_editor::open_with(&program, &file) {
            self.show_toast(message);
        }
        true
    }

    /// A file of the tree opened (Enter, a double-click, the menu's Open): on screen, with the keyboard, or in the
    /// program chosen for it in Settings (#104). `keep`: a double-click, which keeps its tab open (#120), unless that
    /// program took the file.
    pub fn open_from_tree(&mut self, id: ProjectId, path: &str, keep: bool) {
        if let Some(p) = self.project_mut(id) {
            p.tree_selected_id = Some(super::file_tree::TreeRow::file_id(path));
        }
        self.tree_selection_changed(id);
        if self.open_in_tree_app(id, path) {
            return;
        }
        if keep {
            self.pin_preview();
        }
        self.focus_viewer();
    }
}

thread_local! {
    /// What the tree's program or an editor would have opened in a test run, which starts none.
    pub static OPENED_IN_TESTS: std::cell::RefCell<Vec<std::path::PathBuf>> = const { std::cell::RefCell::new(Vec::new()) };
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::app::settings::Settings;

    /// The same cases are in `SeveralEditorsTests.swift` (#215).
    fn window(dir: &Path) -> App {
        std::fs::write(dir.join("a file.txt"), "one\ntwo\n").unwrap();
        OPENED_IN_TESTS.with(|o| o.borrow_mut().clear());
        App::new(Settings::load(&dir.join("settings.ini")))
    }

    fn editor(name: &str) -> ExternalEditor {
        ExternalEditor { name: name.into(), command: format!("{name} {{file}}") }
    }

    fn titles(items: &[MenuItem]) -> Vec<&str> {
        items.iter().map(|i| i.title.as_str()).collect()
    }

    fn click(app: &mut App, item: MenuItem) {
        (item.action.unwrap())(app);
    }

    fn opened() -> Vec<String> {
        OPENED_IN_TESTS.with(|o| o.borrow_mut().drain(..).map(|p| p.display().to_string()).collect())
    }

    #[test]
    fn a_files_menu_offers_the_others() {
        let dir = tempfile::tempdir().unwrap();
        let mut app = window(dir.path());
        let menu = |app: &App| app.open_in_editor_items(dir.path(), "a file.txt", |_| (2, 3));
        assert_eq!(titles(&menu(&app)), ["Open in Editor…"]);
        app.settings.editors.add(editor("one"));
        assert_eq!(titles(&menu(&app)), ["Open in one"], "with one editor the menu is as it was");
        app.settings.editors.add(editor("two"));
        app.settings.editors.add(editor("three"));
        let mut items = menu(&app);
        assert_eq!(titles(&items), ["Open in one", "Open in Another Editor"]);
        let others = items.pop().unwrap().submenu.unwrap();
        assert_eq!(titles(&others(&mut app)), ["two", "three"]);
        let file = dir.path().join("a file.txt").display().to_string();
        click(&mut app, items.pop().unwrap());
        let last = others(&mut app).pop().unwrap();
        click(&mut app, last);
        assert_eq!(opened(), [format!("{file}:2:3 one"), format!("{file}:2:3 three")]);
        assert_eq!(app.settings.editors.first(), Some(&editor("one")), "still F4's");
        // The same in the lists, at the top of a file that is not shown.
        let mut items = app.open_listed_in_editor_items(dir.path(), "a file.txt");
        assert_eq!(items.len(), 2);
        click(&mut app, items.remove(0));
        assert_eq!(opened(), [format!("{file}:1:1 one")]);
    }

    fn lines(app: &App) -> Vec<(String, usize)> {
        app.dialog.as_ref().map(|d| d.items.iter().map(|i| (i.title.clone(), i.actions.len())).collect()).unwrap_or_default()
    }

    fn listed(all: &[(&str, usize)]) -> Vec<(String, usize)> {
        all.iter().map(|(t, n)| (t.to_string(), *n)).collect()
    }

    /// Fills in the dialog that asks for a name and a command, and answers it.
    fn type_in(app: &mut App, name: &str, command: &str) {
        let dialog = app.dialog.as_mut().unwrap();
        dialog.input_at(0).unwrap().field.set_text(name);
        dialog.input_at(1).unwrap().field.set_text(command);
        app.answer_dialog(true);
    }

    #[test]
    fn they_are_managed_in_a_dialog() {
        let dir = tempfile::tempdir().unwrap();
        let mut app = window(dir.path());
        app.manage_editors();
        assert_eq!(lines(&app), []);
        // One of those installed, then two by their commands.
        app.ask_add_editor(vec![editor("vim"), editor("nano")]);
        assert_eq!(app.dialog.as_ref().unwrap().choices.len(), 3);
        app.answer_dialog(true);
        assert_eq!(lines(&app), listed(&[("vim (default)", 2)]));
        app.ask_add_editor(vec![editor("vim"), editor("nano")]);
        assert_eq!(app.dialog.as_ref().unwrap().choices.len(), 2, "not the one kept already");
        app.dialog.as_mut().unwrap().choice = 1;
        app.answer_dialog(true);
        type_in(&mut app, "Second", "two");
        assert!(app.dialog.as_ref().unwrap().second_input.is_some(), "it has to say where the file goes");
        type_in(&mut app, "Second", "two {file}");
        app.ask_add_editor(vec![editor("vim")]);
        type_in(&mut app, "", "vim {file}");
        assert!(app.dialog.as_ref().unwrap().second_input.is_some(), "another has this command");
        type_in(&mut app, "", "three {file}");
        assert_eq!(lines(&app), listed(&[("vim (default)", 2), ("Second", 3), ("three", 3)]), "named after its program");

        app.answer_dialog_item_action(1, 0);
        assert_eq!(lines(&app), listed(&[("vim", 3), ("Second (default)", 2), ("three", 3)]));
        // Changed: the default one has a button less.
        app.answer_dialog_item_action(1, 0);
        type_in(&mut app, "2nd", "two {file}");
        assert_eq!(app.settings.editors.first(), Some(&ExternalEditor { name: "2nd".into(), command: "two {file}".into() }));
        // Left as it is, the list comes back.
        app.answer_dialog_item_action(0, 1);
        app.answer_dialog(false);
        assert_eq!(lines(&app), listed(&[("vim", 3), ("2nd (default)", 2), ("three", 3)]));

        let before = app.settings.editors.clone();
        app.answer_dialog_item_action(1, 1);
        assert_eq!(lines(&app), listed(&[("vim (default)", 2), ("three", 3)]));
        assert_eq!(Settings::load(&dir.path().join("settings.ini")).editors, app.settings.editors);
        let undo = app.toast.take().unwrap().action.unwrap().handler;
        undo(&mut app);
        assert_eq!(app.settings.editors, before);
    }
}
