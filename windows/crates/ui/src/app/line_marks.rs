//! Lines of files the user marked, to come back to them (#221): the number of a marked line stands on a patch in the marks'
//! colour, commands go from one to the next through all the project's files, and a list has them all, with the marked files.
//! Kept on this computer like those. A mark is of a line of the project's file; other versions of it show it where they have
//! that line.

use std::collections::{BTreeMap, BTreeSet};
use std::path::PathBuf;

use super::viewer::AskedMark;
use super::{project_tree, App, MenuItem, Popup, ProjectId};
use crate::core::diff::Source;
use crate::core::lang::l;
use crate::core::lf;
use crate::core::line_mark::LineMark;
use crate::core::util::natural_cmp;
use crate::markdown::MarkdownMode;

/// The marked lines of a project's files, by path.
pub type LineMarks = BTreeMap<String, Vec<LineMark>>;

/// "All Flags…": what is typed to narrow the list, and the row picked.
#[derive(Default)]
pub struct MarksPopup {
    pub field: crate::text_field::TextField,
    pub selected: usize,
    pub scroll: crate::widgets::Scroll,
    /// Scroll the picked row into view at the next draw.
    pub reveal: bool,
}

/// A line of the list of marks: a file, and below it each of its marked lines.
#[derive(Clone, Debug, PartialEq)]
pub struct MarkRow {
    pub project: ProjectId,
    pub path: String,
    /// None for the file.
    pub mark: Option<LineMark>,
    /// Of a file: it is marked itself.
    pub is_flagged: bool,
}

/// Whether a text has every word of `query`, in any case.
fn holds(text: &str, query: &str) -> bool {
    let text = text.to_lowercase();
    query.to_lowercase().split_whitespace().all(|word| text.contains(word))
}

/// A place among the marks: which project, which of its files, which line.
type Place = (usize, usize, usize);

impl App {
    /// The projects whose marks the list has and the commands go through: the current one, or a group's.
    pub fn marked_projects(&self) -> Vec<ProjectId> {
        match self.group_in_view() {
            Some(folder) => self.group_projects(&folder),
            None => self.current_project().map(|p| p.id).into_iter().collect(),
        }
    }

    pub fn has_marks(&self) -> bool {
        self.marked_projects().into_iter().any(|id| self.project(id).is_some_and(|p| !p.marks.is_empty()) || self.line_marks(id).is_some())
    }

    pub fn has_line_marks(&self) -> bool {
        self.marked_projects().into_iter().any(|id| self.line_marks(id).is_some())
    }

    /// None for a project without any.
    fn line_marks(&self, id: ProjectId) -> Option<&LineMarks> {
        self.settings.line_marks.get(&project_tree::key(&self.project(id)?.url)).filter(|files| !files.is_empty())
    }

    fn marks_in(&self, id: ProjectId, path: &str) -> Vec<LineMark> {
        self.line_marks(id).and_then(|files| files.get(path)).cloned().unwrap_or_default()
    }

    // MARK: On screen

    /// The project and path of the file on screen.
    fn file_on_screen(&self) -> Option<(ProjectId, String)> {
        let request = self.viewer.request.as_ref()?;
        self.projects.iter().find(|p| p.url == request.root).map(|p| (p.id, request.path.clone()))
    }

    /// The document on screen is a new one, or was typed in: its marks are found in it, or went along.
    pub(super) fn document_took_marks(&mut self) {
        if self.viewer.is_loading {
            return;
        }
        let marks = self.file_on_screen().map(|(id, path)| self.marks_in(id, &path)).unwrap_or_default();
        // A new document comes without.
        if marks.is_empty() || self.viewer.canvas.line_marks.len() != marks.len() || !self.viewer.marks_lines() {
            return self.place_line_marks();
        }
        // A line that was deleted, and is back by Ctrl+Z, has its mark again.
        let canvas = &mut self.viewer.canvas;
        let mut shown = std::mem::take(&mut canvas.line_marks);
        if let Some(doc) = canvas.document() {
            for (shown, mark) in shown.iter_mut().zip(&marks) {
                if shown.is_none() && mark.is_where_it_was(doc.right.lines()) {
                    *shown = Some(mark.clone());
                }
            }
        }
        canvas.line_marks = shown;
        self.line_marks_placed(true);
    }

    /// Finds the file's marks in the version on screen: after it was read, and after marks were set or taken off.
    fn place_line_marks(&mut self) {
        let shown = self.file_on_screen().filter(|_| self.viewer.marks_lines());
        let marks = shown.map(|(id, path)| self.marks_in(id, &path)).unwrap_or_default();
        let canvas = &mut self.viewer.canvas;
        canvas.line_marks = match canvas.document() {
            Some(doc) => {
                let lines = doc.right.lines();
                marks.iter().map(|mark| mark.place(lines).map(|line| LineMark::new(line, lines))).collect()
            }
            None => Vec::new(),
        };
        if !marks.is_empty() {
            self.line_marks_placed(false);
        }
    }

    /// Where the marks are in the version on screen. In the project's own file that is where they are from now on.
    fn line_marks_placed(&mut self, by_typing: bool) {
        if !self.viewer.request.as_ref().is_some_and(|r| matches!(r.source, Source::File | Source::Worktree { .. })) {
            return;
        }
        let Some((id, path)) = self.file_on_screen() else { return };
        let marks = self.marks_in(id, &path);
        let placed = &self.viewer.canvas.line_marks;
        if marks.len() != placed.len() {
            return;
        }
        let now: Vec<LineMark> = marks.iter().zip(placed).map(|(mark, placed)| placed.as_ref().unwrap_or(mark).clone()).collect();
        if now == marks {
            return;
        }
        self.set_line_marks(id, &path, now.clone());
        // Lines that changed places, or became one.
        if self.marks_in(id, &path) != now {
            self.place_line_marks();
        }
        // What was typed is not in the file yet: they are saved when it is.
        self.line_marks_unsaved = true;
        if !by_typing {
            self.save_line_marks();
        }
    }

    pub(super) fn save_line_marks(&mut self) {
        if std::mem::take(&mut self.line_marks_unsaved) {
            self.settings.save();
        }
    }

    /// From the top of the file down, and each once.
    fn set_line_marks(&mut self, id: ProjectId, path: &str, mut marks: Vec<LineMark>) {
        let Some(key) = self.project(id).map(|p| project_tree::key(&p.url)) else { return };
        marks.sort_by_key(|mark| mark.line);
        let mut kept: Vec<LineMark> = Vec::new();
        for mark in marks {
            if !kept.contains(&mark) {
                kept.push(mark);
            }
        }
        let files = self.settings.line_marks.entry(key.clone()).or_default();
        if kept.is_empty() {
            files.remove(path);
        } else {
            files.insert(path.to_string(), kept);
        }
        if files.is_empty() {
            self.settings.line_marks.remove(&key);
        }
    }

    // MARK: Marking

    /// The mark a line of the version on screen has.
    fn mark_of_line(&self, line: usize) -> Option<usize> {
        self.viewer.canvas.line_marks.iter().position(|mark| mark.as_ref().is_some_and(|mark| mark.line == line))
    }

    /// Marks a line of the version on screen (0-based), or takes its mark off.
    pub fn toggle_line_mark(&mut self, line: usize) {
        let Some((id, path)) = self.file_on_screen().filter(|_| self.viewer.marks_lines()) else { return };
        let Some(new) = self.viewer.document().filter(|d| line < d.right.len()).map(|d| LineMark::new(line, d.right.lines())) else { return };
        let mut marks = self.marks_in(id, &path);
        match self.mark_of_line(line).filter(|&index| index < marks.len()) {
            Some(index) => {
                marks.remove(index);
            }
            None => marks.push(new),
        }
        self.set_line_marks(id, &path, marks);
        self.settings.save();
        self.place_line_marks();
    }

    /// The line with the caret, or the one in view of a file that has none.
    pub fn toggle_mark_of_current_line(&mut self) {
        if self.can_mark_current_line() {
            self.toggle_line_mark(self.viewer.canvas.line_for_marks());
        }
    }

    /// Not in Markdown as it reads, where no line is to be seen.
    pub fn can_mark_current_line(&self) -> bool {
        self.viewer.marks_lines() && self.viewer.markdown_mode != Some(MarkdownMode::Rendered) && self.file_on_screen().is_some()
    }

    /// Files moved in DiffCode keep the marks of their lines.
    pub(super) fn move_line_marks(&mut self, id: ProjectId, moved: impl Fn(&str) -> Option<String>) {
        let Some(files) = self.line_marks(id).filter(|files| files.keys().any(|path| moved(path).is_some())).cloned() else { return };
        let Some(key) = self.project(id).map(|p| project_tree::key(&p.url)) else { return };
        let now = files.into_iter().map(|(path, marks)| (moved(&path).unwrap_or(path), marks)).collect();
        self.settings.line_marks.insert(key, now);
        self.settings.save();
    }

    pub fn remove_mark(&mut self, row: &MarkRow) {
        if let Some(mark) = &row.mark {
            let mut marks = self.marks_in(row.project, &row.path);
            let Some(index) = marks.iter().position(|m| m == mark) else { return };
            marks.remove(index);
            self.set_line_marks(row.project, &row.path, marks);
            self.settings.save();
            self.place_line_marks();
        } else if row.is_flagged {
            self.set_marked(false, &[(row.project, vec![row.path.clone()])]);
        }
    }

    /// Takes off every mark the list has, files' and lines'.
    pub fn clear_all_marks(&mut self) {
        let of = |app: &App, id: ProjectId| {
            let p = app.project(id)?;
            let files: Vec<String> = p.marks.iter().cloned().collect();
            Some((project_tree::key(&p.url), (id, files), app.line_marks(id).cloned()))
        };
        let kept: Vec<_> = self.marked_projects().into_iter().filter_map(|id| of(self, id)).collect();
        let count: usize = kept.iter().map(|(_, (_, files), lines)| files.len() + lines.iter().flat_map(|l| l.values()).map(Vec::len).sum::<usize>()).sum();
        if count == 0 {
            return;
        }
        for (key, _, _) in &kept {
            self.settings.line_marks.remove(key);
        }
        let files: Vec<_> = kept.iter().map(|(_, files, _)| files.clone()).collect();
        // Saves them all.
        self.set_marked(false, &files);
        self.place_line_marks();
        let text = if count == 1 { l("Removed 1 flag", "已取消 1 个标记") } else { lf!("Removed {count} flags", "已取消 {count} 个标记") };
        self.show_toast_action(text, l("Undo", "撤销"), move |app| {
            for (key, _, lines) in kept {
                if let Some(lines) = lines {
                    app.settings.line_marks.insert(key, lines);
                }
            }
            app.set_marked(true, &files);
            app.place_line_marks();
        });
    }

    // MARK: Going to them

    /// The list's rows: every file with marks and its lines, those that hold every word of `query`, in the path or in the line.
    pub fn mark_rows(&self, query: &str) -> Vec<MarkRow> {
        let holds = |text: &str| holds(text, query);
        let none = LineMarks::new();
        let mut rows = Vec::new();
        for p in self.marked_projects().into_iter().filter_map(|id| self.project(id)) {
            let lines = self.line_marks(p.id).unwrap_or(&none);
            let mut paths: Vec<&String> = p.marks.iter().chain(lines.keys()).collect::<BTreeSet<_>>().into_iter().collect();
            paths.sort_by(|a, b| natural_cmp(a, b));
            for path in paths {
                let whole = holds(path);
                let marks: Vec<&LineMark> = lines.get(path).into_iter().flatten().filter(|mark| whole || holds(&format!("{path} {}", mark.text))).collect();
                if !whole && marks.is_empty() {
                    continue;
                }
                let row = |mark: Option<&LineMark>| MarkRow {
                    project: p.id,
                    path: path.clone(),
                    is_flagged: mark.is_none() && p.marks.contains(path),
                    mark: mark.cloned(),
                };
                rows.push(row(None));
                rows.extend(marks.into_iter().map(|mark| row(Some(mark))));
            }
        }
        rows
    }

    /// The row typing goes to: the first file, or its first line where only that has the words.
    pub fn mark_row_found(&self, query: &str) -> usize {
        self.mark_rows(query).first().map_or(0, |row| usize::from(!holds(&row.path, query)))
    }

    /// The row the list opens on: the mark at the caret or the next one in the file on screen, else that file, else the first.
    pub fn mark_row_at_caret(&self, rows: &[MarkRow]) -> usize {
        let Some((id, path)) = self.file_on_screen() else { return 0 };
        let line = self.viewer.canvas.line_for_marks();
        let own = || rows.iter().enumerate().filter(|(_, row)| row.project == id && row.path == path);
        let next = own().find(|(_, row)| row.mark.as_ref().is_some_and(|mark| mark.line >= line));
        next.or_else(|| own().next_back()).map_or(0, |(index, _)| index)
    }

    pub fn show_marks(&mut self) {
        let selected = self.mark_row_at_caret(&self.mark_rows(""));
        self.marks = MarksPopup { selected, reveal: true, ..Default::default() };
        self.present(Popup::Marks);
    }

    /// Goes to a file or line of the list.
    pub fn go_to_mark(&mut self, row: MarkRow) {
        self.dismiss_popup(false);
        self.open_mark(row);
        self.focus_viewer();
    }

    fn open_mark(&mut self, row: MarkRow) {
        let Some(mark) = row.mark else { return self.open_file(row.project, row.path, None) };
        let Some(root) = self.project(row.project).map(|p| p.url.clone()) else { return };
        let line = mark.line + 1;
        self.viewer.asked_mark = Some(AskedMark { root, path: row.path.clone(), mark });
        self.open_file(row.project, row.path, Some(line));
        // On screen already: the number was where the line had been.
        if !self.viewer.is_loading {
            if let Some(line) = self.viewer.line_of_asked_mark() {
                self.viewer.reveal(line);
            }
        }
    }

    pub(super) fn say_mark_is_gone(&mut self, asked: AskedMark) {
        let text = l("The flagged line is not in the file any more", "现在的文件里找不到标记的那一行了");
        self.show_toast_action(text, l("Unflag", "取消标记"), move |app| {
            let id = |root: PathBuf| app.projects.iter().find(|p| p.url == root).map(|p| p.id);
            if let Some(project) = id(asked.root) {
                app.remove_mark(&MarkRow { project, path: asked.path, mark: Some(asked.mark), is_flagged: false });
            }
        });
    }

    /// The next marked line, or the one before, through all the files that have some, and round again at the end.
    pub fn step_line_mark(&mut self, delta: i32) {
        let shown = self.file_on_screen().filter(|_| self.viewer.marks_lines());
        let mut stops: Vec<(Place, ProjectId, String, LineMark)> = Vec::new();
        // Where the caret is among them; before them all while nothing shows.
        let mut caret: Option<Place> = None;
        for (number, id) in self.marked_projects().into_iter().enumerate() {
            let own = shown.as_ref().filter(|(shown, _)| *shown == id).map(|(_, path)| path);
            let mut paths: Vec<String> = self.line_marks(id).into_iter().flat_map(|files| files.keys()).chain(own).cloned().collect::<BTreeSet<_>>().into_iter().collect();
            paths.sort_by(|a, b| natural_cmp(a, b));
            for (index, path) in paths.into_iter().enumerate() {
                let marks = if Some(&path) == own {
                    caret = Some((number, index, self.viewer.canvas.line_for_marks()));
                    // Those that are in the version on screen, where they are in it.
                    self.viewer.canvas.line_marks.iter().flatten().cloned().collect()
                } else {
                    self.marks_in(id, &path)
                };
                stops.extend(marks.into_iter().map(|mark| ((number, index, mark.line), id, path.clone(), mark)));
            }
        }
        stops.sort_by_key(|stop| stop.0);
        let next = if delta > 0 {
            stops.iter().find(|stop| Some(stop.0) > caret).or(stops.first())
        } else {
            stops.iter().rfind(|stop| Some(stop.0) < caret).or(stops.last())
        };
        let Some((_, project, path, mark)) = next.cloned() else { return };
        if shown == Some((project, path.clone())) {
            self.viewer.reveal(mark.line + 1);
        } else {
            self.open_mark(MarkRow { project, path, mark: Some(mark), is_flagged: false });
        }
    }

    // MARK: The menu

    /// "Flag This Line" for the line the menu was opened on, and the list where there are marks. False when there is neither.
    pub(super) fn add_line_mark_items(&mut self, items: &mut Vec<MenuItem>) -> bool {
        let before = items.len();
        if let Some(line) = self.viewer.canvas.context_mark_line.take().filter(|_| self.can_mark_current_line()) {
            let title = if self.mark_of_line(line).is_some() { l("Unflag This Line", "取消标记这一行") } else { l("Flag This Line", "标记这一行") };
            items.push(MenuItem::new(title, move |app| app.toggle_line_mark(line)).shortcut("F11"));
        }
        if self.has_marks() {
            items.push(MenuItem::new(l("All Flags…", "所有标记…"), |app| app.show_marks()).shortcut("Shift+F11"));
        }
        items.len() > before
    }
}

/// The same cases as in `LineMarksInTheAppTests.swift`.
#[cfg(test)]
mod tests {
    use std::path::Path;
    use std::process::Command;
    use std::time::Duration;

    use super::*;
    use crate::app::ids;
    use crate::app::project::Project;
    use crate::app::settings::Settings;
    use crate::canvas::Mode;
    use crate::core::diff::{DiffRequest, Side};
    use crate::core::git::ChangeKind;
    use crate::core::text_editing::TextPosition;
    use crate::geom::{Point, Rect, Size};
    use crate::input::{Event, Key, Modifiers};
    use crate::text_field::Clipboard;
    use crate::ui::{Ui, UiState};

    const CART: [&str; 5] = ["class Cart {", "  val items = load()", "  fun total() = items.sum()", "  fun clear() = items.clear()", "}"];

    struct Board(&'static str);

    impl Clipboard for Board {
        fn get(&mut self) -> Option<String> {
            Some(self.0.to_string())
        }
        fn set(&mut self, _: &str) {}
    }

    /// DiffCode with one repository, and as much of a window as the text needs.
    struct Window {
        app: App,
        state: UiState,
        root: PathBuf,
        dir: tempfile::TempDir,
    }

    impl Window {
        fn new() -> Window {
            let dir = tempfile::tempdir().unwrap();
            let root = dir.path().join("shop");
            std::fs::create_dir_all(&root).unwrap();
            let git = |args: &[&str]| assert!(Command::new("git").args(args).current_dir(&root).status().unwrap().success(), "git {args:?}");
            for args in [&["init", "-q", "-b", "main"][..], &["config", "user.name", "Test Author"], &["config", "user.email", "test@example.com"],
                         &["config", "commit.gpgsign", "false"], &["config", "core.autocrlf", "false"]] {
                git(args);
            }
            write(&root, "Cart.kt", &CART);
            write(&root, "Order.kt", &["class Order {", "  val number = next()", "  val name = ask()", "}"]);
            write(&root, "Till.kt", &["class Till {", "  fun open() = check()", "}"]);
            git(&["add", "-A"]);
            git(&["commit", "-q", "-m", "first"]);
            // The working tree has a line more above the others, and one less.
            write(&root, "Cart.kt", &["import shop.Items", CART[0], CART[1], CART[2], CART[4]]);

            let mut app = App::new(Settings::load(&dir.path().join("settings.ini")));
            let mut project = Project::new(1, root.clone());
            project.refresh();
            app.projects = vec![project];
            app.next_project_id = 2;
            app.selected = Some(1);
            let mut window = Window { app, state: UiState::default(), root, dir };
            window.wait(|app| app.projects[0].has_loaded && !app.projects[0].is_refreshing);
            window
        }

        fn wait(&mut self, done: impl Fn(&App) -> bool) {
            for _ in crate::patience() {
                self.app.tick();
                self.app.drain_events();
                if done(&self.app) {
                    return;
                }
                std::thread::sleep(Duration::from_millis(20));
            }
            panic!("timed out");
        }

        fn frame(&mut self) {
            self.event(None);
        }

        fn event(&mut self, event: Option<Event>) {
            if let Some(event) = &event {
                self.state.observe(event);
            }
            let theme = crate::theme::Theme::new(crate::theme_file::builtin("default").unwrap(), false, 13.0, 13.0);
            let size = Size::new(900.0, 300.0);
            let mut painter = crate::markdown::export::NoPainter;
            let mut ui = Ui::begin(&mut self.state, &mut painter, &crate::markdown::layout::tests::FakeBackend, &theme, event, size);
            ui.focus(ids::canvas());
            self.app.viewer.canvas.handle_input(&mut ui, &mut Board(""));
            let actions = self.app.viewer.canvas.show(&mut ui, ids::canvas(), Rect::new(0.0, 0.0, size.w, size.h), true);
            ui.finish();
            self.app.viewer.handle_canvas_actions(actions, &mut 13.0);
            self.app.drain_events();
        }

        /// Until the file is on screen.
        fn shown(&mut self, path: &str) {
            self.wait(|app| app.viewer.request.as_ref().is_some_and(|r| r.path == path) && !app.viewer.is_loading && app.viewer.document().is_some());
            self.frame();
        }

        fn show(&mut self, path: &str) {
            self.app.open_file(1, path.into(), None);
            self.shown(path);
        }

        /// What was done to the text by hand is told to the viewer, as the window does.
        fn told(&mut self) {
            let actions = self.app.viewer.canvas.take_actions();
            self.app.viewer.handle_canvas_actions(actions, &mut 13.0);
            self.app.drain_events();
        }

        fn paste_at(&mut self, line: usize, text: &'static str) {
            self.app.viewer.canvas.place_caret(line, 0);
            self.app.viewer.canvas.paste(&mut Board(text));
            self.told();
        }

        /// The numbers of the marked lines on screen, "-" for a mark that is not in this version.
        fn on_screen(&self) -> String {
            let numbers = self.app.viewer.canvas.line_marks.iter().map(|mark| mark.as_ref().map_or("-".into(), |mark| (mark.line + 1).to_string()));
            numbers.collect::<Vec<_>>().join(" ")
        }

        fn rows(&self, query: &str) -> Vec<String> {
            let text = |row: MarkRow| match row.mark {
                Some(mark) => format!("{} {}", mark.line + 1, mark.text),
                None => format!("{}{}", row.path, if row.is_flagged { " *" } else { "" }),
            };
            self.app.mark_rows(query).into_iter().map(text).collect()
        }

        fn focus_line(&self) -> Option<usize> {
            self.app.viewer.canvas.focus_line.filter(|(side, _)| *side == Side::Right).map(|(_, line)| line + 1)
        }

        fn press_toast(&mut self) {
            let handler = self.app.toast.take().and_then(|toast| toast.action).expect("a button").handler;
            handler(&mut self.app);
        }

        fn saved(&self) -> BTreeMap<String, LineMarks> {
            Settings::load(&self.dir.path().join("settings.ini")).line_marks
        }
    }

    fn write(root: &Path, path: &str, lines: &[&str]) {
        std::fs::write(root.join(path), lines.join("\n") + "\n").unwrap();
    }

    #[test]
    fn marks_are_set_in_any_version_and_go_along_with_the_lines() {
        let mut w = Window::new();
        w.show("Cart.kt");
        assert!(w.app.can_mark_current_line() && !w.app.has_marks());
        // `total`, the fourth line of five.
        w.app.toggle_line_mark(3);
        assert_eq!(w.on_screen(), "4");
        assert_eq!(w.rows(""), ["Cart.kt", "4 fun total() = items.sum()"]);
        assert_eq!(w.saved(), w.app.settings.line_marks);

        // As the commit has it, it is a line higher; the line the working tree has lost can be marked there as well.
        let hash = w.app.projects[0].status.head_oid.clone().unwrap();
        w.app.viewer.open(
            DiffRequest {
                root: w.root.clone(),
                path: "Cart.kt".into(),
                old_path: None,
                kind: Some(ChangeKind::Added),
                source: Source::Commit { hash, parent: None },
                ignore_whitespace: false,
                index_version: None,
            },
            None,
            false,
        );
        w.shown("Cart.kt");
        assert_eq!(w.on_screen(), "3");
        assert_eq!(w.rows("").last().unwrap(), "4 fun total() = items.sum()", "the list keeps to the project's file");
        w.app.toggle_line_mark(3);
        assert_eq!(w.on_screen(), "3 4");

        // Back in the working tree that one is nowhere, and its mark is kept.
        w.show("Cart.kt");
        let mut numbers: Vec<String> = w.on_screen().split(' ').map(String::from).collect();
        numbers.sort();
        assert_eq!(numbers, ["-", "4"]);
        assert_eq!(w.rows("").len(), 3);

        // Taken off again, on the line itself.
        w.app.toggle_line_mark(3);
        assert_eq!(w.on_screen(), "-");
        assert_eq!(w.rows(""), ["Cart.kt", "4 fun clear() = items.clear()"]);
    }

    #[test]
    fn marks_follow_typing() {
        let mut w = Window::new();
        w.show("Cart.kt");
        w.app.toggle_line_mark(3);
        // A line above, then in the line.
        w.paste_at(0, "// Shop\n");
        assert_eq!(w.on_screen(), "5");
        w.paste_at(4, "final");
        assert_eq!(w.rows("").last().unwrap(), "5 final  fun total() = items.sum()");
        assert_eq!(w.saved()[&project_tree::key(&w.root)]["Cart.kt"][0].line, 3, "not before the text is");
        // The line deleted: the mark is in no line, until Ctrl+Z brings the line back.
        w.app.viewer.canvas.set_selection(TextPosition::new(4, 0), TextPosition::new(5, 0));
        w.event(Some(Event::Key { key: Key::Backspace, mods: Modifiers::NONE, repeat: false }));
        assert_eq!(w.on_screen(), "-");
        w.app.viewer.canvas.undo();
        w.told();
        assert_eq!(w.on_screen(), "5");
        assert!(w.app.viewer.save_edits());
        w.app.drain_events();
        let mark = &w.saved()[&project_tree::key(&w.root)]["Cart.kt"][0];
        assert_eq!((mark.line, mark.text.as_str()), (4, "final  fun total() = items.sum()"), "saved with the file");
    }

    #[test]
    fn two_lines_become_one() {
        let mut w = Window::new();
        write(&w.root, "Steps.kt", &["prepare()", "repeatIt()", "repeatIt()", "finish()"]);
        w.show("Steps.kt");
        w.app.toggle_line_mark(1);
        w.app.toggle_line_mark(2);
        assert_eq!(w.on_screen(), "2 3");
        w.show("Till.kt");
        write(&w.root, "Steps.kt", &["import shop", "prepare()", "repeatIt()", "finish()"]);
        w.show("Steps.kt");
        assert_eq!(w.on_screen(), "3");
        assert_eq!(w.rows(""), ["Steps.kt", "3 repeatIt()"], "one mark for one line");
        assert_eq!(w.saved(), w.app.settings.line_marks);
    }

    #[test]
    fn no_line_to_mark_in_a_page() {
        let mut w = Window::new();
        write(&w.root, "Notes.md", &["# Notes", "", "Some words."]);
        w.show("Notes.md");
        w.app.viewer.markdown_mode = Some(MarkdownMode::Rendered);
        assert!(!w.app.can_mark_current_line());
        w.app.toggle_mark_of_current_line();
        assert!(!w.app.has_marks());
        w.app.viewer.markdown_mode = Some(MarkdownMode::Source);
        assert!(w.app.can_mark_current_line());
        w.app.toggle_mark_of_current_line();
        assert!(w.app.has_marks());
    }

    #[test]
    fn changed_elsewhere_and_gone() {
        let mut w = Window::new();
        w.show("Order.kt");
        w.app.toggle_line_mark(2);
        w.show("Till.kt");
        // Another program adds lines meanwhile: the list's number is an old one, the line is found all the same.
        write(&w.root, "Order.kt", &["import a", "import b", "import c", "class Order {", "  val number = next()", "  val name = ask()", "}"]);
        let row = w.app.mark_rows("").pop().unwrap();
        assert_eq!(row.mark.as_ref().unwrap().line, 2);
        w.app.go_to_mark(row);
        w.shown("Order.kt");
        assert_eq!(w.focus_line(), Some(6));
        assert_eq!(w.rows("").last().unwrap(), "6 val name = ask()");
        assert_eq!(w.saved(), w.app.settings.line_marks);
        assert!(w.app.toast.is_none());

        // Now the line is gone: it says so, and takes the mark off on request.
        w.show("Till.kt");
        write(&w.root, "Order.kt", &["class Order {", "}"]);
        let row = w.app.mark_rows("").pop().unwrap();
        w.app.go_to_mark(row);
        w.shown("Order.kt");
        assert_eq!(w.on_screen(), "-");
        w.press_toast();
        assert!(!w.app.has_marks());
        assert!(w.app.settings.line_marks.is_empty(), "nothing left for a project without marks");
    }

    #[test]
    fn from_one_to_the_next() {
        let mut w = Window::new();
        w.app.step_line_mark(1);
        w.show("Cart.kt");
        w.app.toggle_line_mark(1);
        w.app.toggle_line_mark(3);
        w.show("Till.kt");
        w.app.toggle_line_mark(1);
        let step = |w: &mut Window, delta: i32, path: &str, line: usize| {
            w.app.step_line_mark(delta);
            w.shown(path);
            assert_eq!(w.focus_line(), Some(line), "{path}");
        };
        // A file without marks is among them in its place.
        w.show("Order.kt");
        for (delta, path, line) in [(1, "Till.kt", 2), (1, "Cart.kt", 2), (1, "Cart.kt", 4), (1, "Till.kt", 2), (-1, "Cart.kt", 4), (-1, "Cart.kt", 2), (-1, "Till.kt", 2)] {
            step(&mut w, delta, path, line);
        }
        w.show("Order.kt");
        step(&mut w, -1, "Cart.kt", 4);
    }

    #[test]
    fn the_list() {
        let mut w = Window::new();
        w.show("Till.kt");
        w.app.toggle_line_mark(1);
        w.show("Cart.kt");
        for line in [4, 1, 3] {
            w.app.toggle_line_mark(line);
        }
        w.app.set_marked(true, &[(1, vec!["Order.kt".into(), "Till.kt".into()])]);
        assert_eq!(w.rows(""), ["Cart.kt", "2 class Cart {", "4 fun total() = items.sum()", "5 }", "Order.kt *", "Till.kt *", "2 fun open() = check()"]);
        assert_eq!(w.rows("FUN"), ["Cart.kt", "4 fun total() = items.sum()", "Till.kt *", "2 fun open() = check()"]);
        assert_eq!(w.rows("till"), ["Till.kt *", "2 fun open() = check()"]);
        assert_eq!(w.rows("cart sum"), ["Cart.kt", "4 fun total() = items.sum()"]);
        assert!(w.rows("nothing").is_empty());
        assert_eq!(["", "FUN", "till", "nothing"].map(|query| w.app.mark_row_found(query)), [0, 1, 0, 0], "the row typing goes to");

        // It opens on the mark at the caret, or the next one in the file.
        for (line, row) in [(3, 2), (5, 3)] {
            w.app.viewer.reveal(line);
            w.frame();
            w.app.show_marks();
            assert_eq!(w.app.marks.selected, row, "at line {line}");
        }

        let row = w.app.mark_rows("").remove(1);
        w.app.remove_mark(&row);
        assert_eq!(w.on_screen(), "4 5");
        let row = w.app.mark_rows("").remove(3);
        w.app.remove_mark(&row);
        assert_eq!(w.app.projects[0].marks.iter().collect::<Vec<_>>(), ["Till.kt"]);
        w.app.clear_all_marks();
        assert!(!w.app.has_marks());
        assert_eq!(w.on_screen(), "");
        w.press_toast();
        assert_eq!(w.rows(""), ["Cart.kt", "4 fun total() = items.sum()", "5 }", "Till.kt *", "2 fun open() = check()"]);
        assert_eq!(w.on_screen(), "4 5");
        assert_eq!(w.saved(), w.app.settings.line_marks);

        // A file moved in DiffCode takes the marks along.
        w.app.move_line_marks(1, |path| (path == "Cart.kt").then(|| "Basket.kt".into()));
        assert_eq!(w.rows("")[0], "Basket.kt");
    }

    #[test]
    fn the_settings_keep_them() {
        let dir = tempfile::tempdir().unwrap();
        let ini = dir.path().join("settings.ini");
        let mut settings = Settings::load(&ini);
        assert!(settings.line_marks.is_empty());
        let lines = ["let a = 100", "", "  let b = \"\t|\"\t// 合计", "}"];
        let files = LineMarks::from([("src/Cart file.kt".to_string(), vec![LineMark::new(1, &lines), LineMark::new(2, &lines)])]);
        settings.line_marks = BTreeMap::from([("/work/shop".to_string(), files), ("/work/till".to_string(), LineMarks::new())]);
        settings.save();
        settings.line_marks.remove("/work/till");
        assert_eq!(Settings::load(&ini).line_marks, settings.line_marks);
        std::fs::write(&ini, "lineMark.61=x.61.61.61.61\nlineMark.61=3.61.61\nlineMark.61=-1.61.61.61.61\nlineMark.61=1..61.61.61\nlineMark.61=1.61.61.61.61.61\n").unwrap();
        assert!(Settings::load(&ini).line_marks.is_empty(), "what is no mark is left out");
    }

    #[test]
    fn the_line_under_the_pointer() {
        let mut w = Window::new();
        w.show("Cart.kt");
        let canvas = &mut w.app.viewer.canvas;
        canvas.set_mode(Mode::SideBySide);
        w.frame();
        let canvas = &w.app.viewer.canvas;
        let strip = canvas.pane_width_in(900.0);
        // The line for the row on either side of the strip between them, in the text and at its number.
        let line = |row: usize, left: bool| {
            let y = (row as f32 + 0.5) * canvas.lh();
            let xs = if left { [strip - 200.0, strip - 12.0] } else { [strip + crate::canvas::CONNECTOR + 16.0, strip + crate::canvas::CONNECTOR + 200.0] };
            xs.map(|x| canvas.mark_line_at(Point::new(x, y)))
        };
        assert_eq!(line(3, false), [Some(3); 2]);
        assert_eq!(line(2, true), [Some(3); 2], "an unchanged line on the left is the one on the right");
        assert_eq!(line(3, true), [None; 2], "only the left side has it");
    }
}
