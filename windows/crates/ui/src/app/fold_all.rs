//! One button over a list of changed files folds all of its folders, which leaves the top ones with their numbers of
//! files, and opens them all again. In a group's list it is the repositories that fold. The other headers stay as they are.

use std::collections::HashSet;
use std::path::Path;

use super::change_tree::{self, ChangeRow, RowKind};
use super::files_apart::FileList;
use super::git_graph::GitGraph;
use super::listing::ListingKey;
use super::project::{ProjectId, ProjectTab};
use super::settings::LogDetails;
use super::{App, Popup};
use crate::core::apart_kind::ApartKind;

/// What a click on that button does.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum FoldAll {
    Fold,
    Open,
}

impl FoldAll {
    /// None for a list without anything to fold: it needs no button.
    pub fn of(rows: &[ChangeRow]) -> Option<FoldAll> {
        let repositories = rows.iter().any(is_repository);
        let mut folds = rows.iter().filter(|r| if repositories { is_repository(r) } else { is_folder(r) || is_module(r) }).peekable();
        folds.peek()?;
        Some(if folds.any(|r| r.expanded) { FoldAll::Fold } else { FoldAll::Open })
    }

    /// `folders`: the ids of the list's folders, those in folded ones too.
    fn apply(self, folded: &mut HashSet<String>, folders: Vec<String>) {
        match self {
            FoldAll::Fold => folded.extend(folders),
            FoldAll::Open => folded.retain(|id| change_tree::directory_id(id).is_none() && change_tree::module_id(id).is_none()),
        }
    }
}

/// The rows folded in a list. A search opens them all: those folded meanwhile are folded for as long as it lasts.
#[derive(Default)]
pub struct SearchedFolds {
    kept: HashSet<String>,
    in_search: HashSet<String>,
}

impl SearchedFolds {
    pub fn rows(&self, searching: bool) -> &HashSet<String> {
        if searching { &self.in_search } else { &self.kept }
    }

    pub fn rows_mut(&mut self, searching: bool) -> &mut HashSet<String> {
        if searching { &mut self.in_search } else { &mut self.kept }
    }

    /// Nothing is typed over the list any more.
    pub fn end_search(&mut self) {
        self.in_search.clear();
    }
}

fn is_folder(row: &ChangeRow) -> bool {
    matches!(row.kind, RowKind::Directory { .. })
}

/// A module's row, in the layout that groups by modules: a header of the section it sits in.
fn is_module(row: &ChangeRow) -> bool {
    matches!(row.kind, RowKind::Group { .. }) && change_tree::module_id(&row.id).is_some()
}

fn is_repository(row: &ChangeRow) -> bool {
    matches!(row.kind, RowKind::Repository { .. })
}

fn folders(rows: &[ChangeRow]) -> Vec<String> {
    rows.iter().filter(|r| is_folder(r) || is_module(r)).map(|r| r.id.clone()).collect()
}

/// The same list with nothing folded.
fn unfolded(mut key: ListingKey) -> ListingKey {
    key.parts.iter_mut().for_each(|part| part.collapsed.clear());
    key
}

impl App {
    /// Tree or flat, for every list of changed files.
    pub fn toggle_flat_list(&mut self) {
        self.settings.set_flat_list(!self.settings.flat_list());
        self.settings.save();
    }

    /// The button over one of a project's lists; `all` is what it does.
    pub fn fold_or_open(&mut self, id: ProjectId, list: FileList, all: FoldAll) {
        let Some(key) = self.files_key(id, list) else { return };
        let folders = folders(&self.files_listing(id, list, &unfolded(key)).rows);
        if let Some(p) = self.project_mut(id) {
            let filter = p.filter_over(list);
            all.apply(p.folds(list, &filter), folders);
        }
    }

    /// The button over the files of the commit picked in the Git graph.
    pub fn fold_or_open_in_graph(&mut self, all: FoldAll) {
        let Some(key) = self.graph_files_key() else { return };
        let folders = folders(&self.graph_files_listing(&unfolded(key)).rows);
        all.apply(&mut self.git_graph.folded, folders);
    }

    /// The button over a group's list.
    pub fn fold_or_open_in_group(&mut self, folder: &Path, all: FoldAll) {
        match all {
            FoldAll::Fold => {
                let rows = self.group_listing(folder, &self.group_listing_key(folder)).rows;
                self.group_folded_mut().extend(rows.into_iter().filter(is_repository).map(|r| r.id));
            }
            FoldAll::Open => {
                self.group_folded_mut().clear();
                let filter = self.group_file_filter();
                for id in self.group_projects(folder) {
                    if let Some(p) = self.project_mut(id) {
                        FoldAll::Open.apply(p.folds(FileList::Changes, &filter), Vec::new());
                    }
                }
            }
        }
    }

    /// The button over two compared folders.
    pub fn fold_or_open_in_folders(&mut self, all: FoldAll) {
        let Some(key) = self.folders_key() else { return };
        let folders = folders(&self.folders_listing(&unfolded(key)).rows);
        if let Some(f) = &mut self.folders {
            all.apply(f.folded_mut(), folders);
        }
    }

    /// The command: the button over whichever list is on screen.
    pub fn fold_or_open_all_on_screen(&mut self) {
        if let Some(key) = self.folders_key() {
            if let Some(all) = self.folders_listing(&key).fold_all {
                self.fold_or_open_in_folders(all);
            }
            return;
        }
        if (self.popup == Some(Popup::GitGraph) || self.graph_is_open()) && self.shows_graph_details() {
            if let Some(all) = self.graph_files_key().and_then(|key| self.graph_files_listing(&key).fold_all) {
                self.fold_or_open_in_graph(all);
            }
            return;
        }
        if let Some(folder) = self.group_in_view() {
            if let Some(all) = self.group_listing(&folder, &self.group_listing_key(&folder)).fold_all {
                self.fold_or_open_in_group(&folder, all);
            }
            return;
        }
        let Some(id) = self.selected else { return };
        let list = match self.tab_on_top(id) {
            Some(ProjectTab::Changes) if self.project(id).is_some_and(|p| p.comparison.is_some()) => FileList::Compared,
            Some(ProjectTab::Changes) => FileList::Changes,
            Some(ProjectTab::Log) if self.settings.log_details != LogDetails::Message => FileList::Commit,
            _ => return,
        };
        if let Some(all) = self.files_key(id, list).and_then(|key| self.files_listing(id, list, &key).fold_all) {
            self.fold_or_open(id, list, all);
        }
    }
}

impl GitGraph {
    // MARK: The files of the picked commit

    /// The file whose diff is on screen beside the commits. Another one is the one picked, and what hides it opens.
    pub fn show_on_screen(&mut self, id: Option<String>, files_apart: bool) {
        if self.file_on_screen == id {
            return;
        }
        self.file_on_screen = id;
        self.picked_row = None;
        let (Some(details), Some(id)) = (&self.details, &self.file_on_screen) else { return };
        let Some(change) = details.files.iter().find(|c| ChangeRow::is_for(id, c)) else { return };
        let kind = if files_apart && details.is_mixed { ApartKind::of(change) } else { None };
        for row in change_tree::ancestors(&change.path, &self.folded, kind) {
            self.folded.remove(&row);
        }
    }
}

/// The same cases as in `FoldAllTests.swift`.
#[cfg(test)]
mod tests {
    use std::path::PathBuf;

    use super::*;
    use crate::app::git_graph::GraphDetails;
    use crate::app::project::{Comparison, Project};
    use crate::app::settings::Settings;
    use crate::core::apart_kind::ApartMix;
    use crate::core::git::{ChangeKind, FileChange, RepoStatus};
    use crate::core::diff::Side;

    fn changes() -> Vec<FileChange> {
        let modified = ["src/shop/Order.swift", "src/shop/cart/Cart.swift", "docs/guide.md", "Tests/Helpers/OrderTests.swift"];
        let mut all: Vec<FileChange> = modified.iter().map(|p| FileChange::new(*p, None, ChangeKind::Modified)).collect();
        all.push(FileChange::new("tools/run.sh", None, ChangeKind::Untracked));
        all.push(FileChange::new("readme.md", None, ChangeKind::Modified));
        all
    }

    /// The rows without their words, which are in the language of the run.
    fn describe(rows: &[ChangeRow]) -> Vec<String> {
        let text = |row: &ChangeRow| {
            let mark = if row.expanded { "v" } else { ">" };
            match &row.kind {
                RowKind::Repository { title, .. } => format!("{mark} @{title}"),
                RowKind::Group { count, .. } => format!("{mark} {} {count}", row.id.rsplit("g:").next().unwrap()),
                RowKind::Directory { name, count } => format!("{mark} {name}/ {count}"),
                RowKind::File(c) => c.name().to_string(),
            }
        };
        rows.iter().map(|row| "  ".repeat(row.depth) + &text(row)).collect()
    }

    fn app_with(dir: &Path, names: &[&str], apart: bool) -> App {
        let mut app = App::new(Settings::load(&dir.join("settings.ini")));
        for (i, name) in names.iter().enumerate() {
            let mut p = Project::new(i as ProjectId + 1, PathBuf::from("/nonexistent-dif").join(name));
            p.status = RepoStatus { changes: changes(), ..Default::default() }.into();
            p.sets_files_apart = apart;
            app.projects.push(p);
        }
        app.selected = app.projects.first().map(|p| p.id);
        app
    }

    fn listing(app: &App, list: FileList) -> (Vec<String>, Option<FoldAll>) {
        let listing = app.files_listing(1, list, &app.files_key(1, list).unwrap());
        (describe(&listing.rows), listing.fold_all)
    }

    #[test]
    fn the_button_folds_while_a_folder_in_sight_is_open() {
        let all = |folded: &[&str], flat: bool| {
            let folded = folded.iter().map(|id| id.to_string()).collect();
            let grouping = if flat { change_tree::Grouping::Flat } else { change_tree::Grouping::Directory };
            FoldAll::of(&change_tree::rows_from("", &changes(), grouping, &folded, &"".into(), true, change_tree::ListHeaders::default()))
        };
        assert_eq!(all(&[], false), Some(FoldAll::Fold));
        assert_eq!(all(&["d:changes:docs", "d:changes:Tests/Helpers", "d:unversioned:tools"], false), Some(FoldAll::Fold), "src is still open");
        // What is open inside a folded folder is not in sight.
        let top = ["d:changes:docs", "d:changes:Tests/Helpers", "d:changes:src/shop", "d:unversioned:tools"];
        assert_eq!(all(&top, false), Some(FoldAll::Open));
        assert_eq!(all(&[], true), None, "no folder, no button");
        assert_eq!(all(&["g:changes", "g:unversioned"], false), None, "nor one in sight");
        assert_eq!(FoldAll::of(&[]), None);
    }

    #[test]
    fn the_changes_fold_to_their_top_folders_and_open_again() {
        let dir = tempfile::tempdir().unwrap();
        let mut app = app_with(dir.path(), &["shop"], true);
        let rows = |app: &App| listing(app, FileList::Changes);
        app.fold_or_open_all_on_screen();
        let folded = ["v changes 4", "  > docs/ 1", "  > src/shop/ 2", "  readme.md", "v unversioned 1", "  > tools/ 1", "> tests 1"];
        assert_eq!(rows(&app), (folded.map(String::from).to_vec(), Some(FoldAll::Open)));
        // One opened by hand shows its own folders folded, and the button folds again.
        app.projects[0].fold("d:changes:src/shop", false, FileList::Changes);
        let (open, all) = rows(&app);
        assert_eq!((&open[2..5], all), (&["  v src/shop/ 2", "    > cart/ 1", "    Order.swift"].map(String::from)[..], Some(FoldAll::Fold)));
        app.fold_or_open_all_on_screen();
        app.fold_or_open_all_on_screen();
        let wanted = [
            "v changes 4",
            "  v docs/ 1",
            "    guide.md",
            "  v src/shop/ 2",
            "    v cart/ 1",
            "      Cart.swift",
            "    Order.swift",
            "  readme.md",
            "v unversioned 1",
            "  v tools/ 1",
            "    run.sh",
            "> tests 1",
        ];
        assert_eq!(rows(&app).0, wanted);
        assert_eq!(app.projects[0].collapsed, change_tree::apart_headers(), "the tests stay folded away");
        // Their folders fold with the others, for when they are opened.
        app.fold_or_open_all_on_screen();
        app.projects[0].fold("g:tests", false, FileList::Changes);
        assert_eq!(rows(&app).0[6..], ["v tests 1", "  > Tests/Helpers/ 1"]);
        app.settings.set_flat_list(true);
        assert_eq!(rows(&app).1, None);
        let folded = app.projects[0].collapsed.clone();
        app.fold_or_open_all_on_screen();
        assert_eq!(app.projects[0].collapsed, folded, "nothing to fold in a flat list");
    }

    #[test]
    fn a_search_opens_what_it_finds_and_leaves_the_rest_as_it_was() {
        let dir = tempfile::tempdir().unwrap();
        let mut app = app_with(dir.path(), &["shop"], false);
        for list in [FileList::Changes, FileList::Compared] {
            if list == FileList::Compared {
                // It has the same filter over it, and folds of its own.
                let (target, title) = ("main".into(), "main".into());
                app.projects[0].comparison = Some(Comparison { target, title, fork_point: false, base: "0000000".into(), other: None, stash: None });
                app.projects[0].compare_changes = changes().into();
            }
            let rows = |app: &App| listing(app, list).0;
            app.projects[0].fold("g:unversioned", true, list);
            app.fold_or_open_all_on_screen();
            let folded = rows(&app);
            assert_eq!(folded.len(), 6);
            app.projects[0].filter.set_text("r");
            assert!(rows(&app).iter().all(|r| !r.contains('>')), "what is looked for is in sight");
            app.projects[0].filter.set_text("cart");
            assert_eq!(rows(&app), ["v changes 1", "  v src/shop/cart/ 1", "    Cart.swift"]);
            // Folded meanwhile, for as long as something is typed.
            app.fold_or_open_all_on_screen();
            assert_eq!(rows(&app), ["v changes 1", "  > src/shop/cart/ 1"]);
            app.projects[0].filter.set_text("car");
            assert_eq!(rows(&app), ["v changes 1", "  > src/shop/cart/ 1"]);
            app.projects[0].filter.set_text(" ");
            assert_eq!(rows(&app), folded, "nothing is typed");
            // The next file is in sight with the search and after it.
            app.projects[0].filter.set_text("cart");
            assert_eq!(rows(&app).len(), 2);
            app.projects[0].unfold(&changes()[1], list);
            assert_eq!(rows(&app).len(), 3);
            app.projects[0].filter.set_text("");
            assert_eq!(rows(&app)[2..5], ["  v src/shop/ 2", "    v cart/ 1", "      Cart.swift"]);
        }
    }

    #[test]
    fn a_comparison_and_a_commit_have_their_own() {
        let dir = tempfile::tempdir().unwrap();
        let mut app = app_with(dir.path(), &["shop"], false);
        let (target, title) = ("main".into(), "main".into());
        app.projects[0].comparison = Some(Comparison { target, title, fork_point: false, base: "0000000".into(), other: None, stash: None });
        app.projects[0].compare_changes = changes().into();
        app.projects[0].commit_files = changes().into();
        app.fold_or_open_all_on_screen();
        let folded = ["v changes 5", "  > docs/ 1", "  > src/shop/ 2", "  > Tests/Helpers/ 1", "  readme.md", "v unversioned 1", "  > tools/ 1"];
        assert_eq!(listing(&app, FileList::Compared).0, folded);
        assert_eq!(app.projects[0].collapsed, change_tree::apart_headers());
        app.projects[0].tab = ProjectTab::Log;
        app.settings.log_details = LogDetails::Message;
        app.fold_or_open_all_on_screen();
        assert_eq!(listing(&app, FileList::Commit).1, Some(FoldAll::Fold), "no files on screen, nothing folds");
        app.settings.log_details = LogDetails::Files;
        app.fold_or_open_all_on_screen();
        assert_eq!(listing(&app, FileList::Commit).0, ["> docs/ 1", "> src/shop/ 2", "> Tests/Helpers/ 1", "> tools/ 1", "readme.md"]);
        app.fold_or_open_all_on_screen();
        assert_eq!(app.projects[0].commit_collapsed, change_tree::apart_headers());
    }

    #[test]
    fn a_group_folds_to_its_repositories() {
        let dir = tempfile::tempdir().unwrap();
        let mut app = app_with(dir.path(), &["shop", "web"], true);
        let folder = PathBuf::from("/nonexistent-dif");
        app.settings.groups.push(folder.clone());
        app.selected_group = Some(folder.clone());
        let rows = |app: &App| {
            let listing = app.group_listing(&folder, &app.group_listing_key(&folder));
            (describe(&listing.rows), listing.fold_all)
        };
        app.projects[0].fold("d:changes:docs", true, FileList::Changes);
        app.fold_or_open_all_on_screen();
        assert_eq!(rows(&app), (vec!["> @shop".to_string(), "> @web".to_string()], Some(FoldAll::Open)));
        app.fold_or_open_all_on_screen();
        assert_eq!(app.projects[0].collapsed, change_tree::apart_headers(), "its folders open too, the tests stay away");
        assert_eq!(rows(&app).0[..3], ["v @shop", "  v docs/ 1", "    guide.md"]);
        // A search opens the repositories, and theirs: what is folded meanwhile is so for as long as it lasts.
        app.fold_or_open_all_on_screen();
        app.group_filter.set_text("cart");
        assert_eq!(rows(&app).0, ["v @shop", "  v src/shop/cart/ 1", "    Cart.swift", "v @web", "  v src/shop/cart/ 1", "    Cart.swift"]);
        app.projects[0].fold_under("d:changes:src/shop/cart", true, FileList::Changes, &"cart".into());
        app.fold_or_open_all_on_screen();
        assert_eq!(rows(&app).0, ["> @shop", "> @web"]);
        app.fold_or_open_all_on_screen();
        assert_eq!(rows(&app).0.len(), 6);
        assert_eq!(app.projects[0].collapsed, change_tree::apart_headers());
        app.group_filter.set_text("");
        assert_eq!(rows(&app).0, ["> @shop", "> @web"], "as they were");
        app.fold_or_open_all_on_screen();
        // In a flat list there are the repositories still.
        app.settings.set_flat_list(true);
        app.fold_or_open_all_on_screen();
        assert_eq!(rows(&app).0, ["> @shop", "> @web"]);
    }

    // MARK: The Git graph

    fn show_in_graph(app: &mut App, hash: &str, files: Vec<FileChange>) {
        let is_mixed = ApartMix::of(&files).is_mixed();
        app.git_graph.project = app.selected;
        app.git_graph.details = Some(GraphDetails { hash: hash.into(), message: "Checkout".into(), files: files.into(), branches: None, is_mixed });
    }

    #[test]
    fn the_graphs_files_are_a_tree_or_flat_as_the_others() {
        let dir = tempfile::tempdir().unwrap();
        let mut app = app_with(dir.path(), &["shop"], false);
        assert!(app.graph_files_key().is_none());
        show_in_graph(&mut app, "abc", changes());
        let rows = |app: &App| {
            let listing = app.graph_files_listing(&app.graph_files_key().unwrap());
            (describe(&listing.rows), listing.fold_all)
        };
        let tree = ["v docs/ 1", "  guide.md", "v src/shop/ 2", "  v cart/ 1", "    Cart.swift", "  Order.swift", "v Tests/Helpers/ 1", "  OrderTests.swift"];
        assert_eq!(rows(&app).0[..8], tree);
        // The command goes to what is on screen.
        app.fold_or_open_all_on_screen();
        assert_eq!(app.git_graph.folded, change_tree::apart_headers());
        app.popup = Some(Popup::GitGraph);
        app.fold_or_open_all_on_screen();
        let top = ["> docs/ 1", "> src/shop/ 2", "> Tests/Helpers/ 1", "> tools/ 1", "readme.md"].map(String::from).to_vec();
        assert_eq!(rows(&app), (top, Some(FoldAll::Open)));
        app.settings.files_apart = true;
        assert_eq!(rows(&app).0.last().unwrap(), "> tests 1");
        app.fold_or_open_in_graph(FoldAll::Open);
        assert_eq!(app.git_graph.folded, change_tree::apart_headers());
        app.toggle_flat_list();
        let flat = ["Cart.swift", "guide.md", "Order.swift", "readme.md", "run.sh", "> tests 1"].map(String::from).to_vec();
        assert_eq!(rows(&app), (flat, None));
        assert!(Settings::load(&dir.path().join("settings.ini")).flat_list(), "and it is remembered");
    }

    #[test]
    fn a_file_on_screen_is_in_sight_in_the_graph() {
        let dir = tempfile::tempdir().unwrap();
        let mut app = app_with(dir.path(), &["shop"], false);
        app.settings.files_apart = true;
        show_in_graph(&mut app, "abc", changes());
        app.fold_or_open_in_graph(FoldAll::Fold);
        let g = &mut app.git_graph;
        g.picked_row = Some("d:c:docs".into());
        g.show_on_screen(Some("f:src/shop/cart/Cart.swift".into()), true);
        assert_eq!(g.picked_row, None);
        assert!(!g.folded.contains("d:c:src/shop") && !g.folded.contains("d:c:src/shop/cart"));
        assert!(g.folded.contains("d:c:docs") && g.folded.contains("g:tests"), "the others stay");
        // Drawn again with the same file, what was picked and folded since stays.
        g.picked_row = Some("d:c:docs".into());
        g.folded.insert("d:c:src/shop".into());
        g.show_on_screen(Some("f:src/shop/cart/Cart.swift".into()), true);
        assert!(g.picked_row.is_some() && g.folded.contains("d:c:src/shop"));
        g.show_on_screen(Some("f:Tests/Helpers/OrderTests.swift".into()), true);
        assert!(!g.folded.contains("g:tests"));
    }

    // MARK: Two folders

    #[test]
    fn two_compared_folders_fold_too() {
        let dir = tempfile::tempdir().unwrap();
        let sides = [dir.path().join("left"), dir.path().join("right")];
        for (side, text) in sides.iter().zip(["one\n", "two\n"]) {
            for path in ["src/a/one.txt", "src/b/two.txt", "top.txt"] {
                let file = side.join(path);
                std::fs::create_dir_all(file.parent().unwrap()).unwrap();
                std::fs::write(file, text).unwrap();
            }
        }
        let mut app = App::new(Settings::load(&dir.path().join("settings.ini")));
        app.open_folder_comparison(Vec::new());
        app.drop_folders(sides.to_vec(), Side::Left);
        for _ in crate::patience() {
            crate::app::Jobs::run(&mut app, |a| &mut a.jobs);
            if app.folders.as_ref().is_some_and(|f| f.outcome.is_some()) {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        app.fold_or_open_all_on_screen();
        let ids = |app: &App| -> Vec<String> { app.folders_listing(&app.folders_key().unwrap()).rows.into_iter().map(|r| r.id).collect() };
        assert_eq!(ids(&app), ["g:differ", "d:differ:src", "f:top.txt"]);
        app.folders.as_mut().unwrap().filter.set_text("one");
        assert_eq!(ids(&app), ["g:differ", "d:differ:src/a", "f:src/a/one.txt"], "a search opens them");
        app.fold_or_open_all_on_screen();
        assert_eq!(ids(&app), ["g:differ", "d:differ:src/a"]);
        app.folders.as_mut().unwrap().filter.set_text("");
        assert_eq!(ids(&app), ["g:differ", "d:differ:src", "f:top.txt"], "as they were");
        app.fold_or_open_all_on_screen();
        assert!(app.folders.as_ref().unwrap().folded().is_empty());
    }
}
