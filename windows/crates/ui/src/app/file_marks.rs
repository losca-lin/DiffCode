//! Files the user marked, to find them again among many (#221): a flag beside the name wherever a list of the project's
//! files has them, and a button that leaves them alone in the changes, a comparison or a group's changes. Kept by project on
//! this computer; the repository knows nothing of them. Only the list is shorter: a commit still takes what it takes.

use std::borrow::Cow;
use std::cell::Cell;
use std::collections::{BTreeSet, HashSet};
use std::path::Path;

use super::change_tree::ChangeRow;
use super::files_apart::FileList;
use super::group_changes::{ordered_files, row_id};
use super::project::{Project, ProjectTab};
use super::{project_tree, App, MenuItem, ProjectId};
use crate::core::git::FileChange;
use crate::core::lang::l;
use crate::core::lf;

/// Whether a list has marked files, for as long as neither the list nor the marks were written to.
#[derive(Default)]
pub struct MarkedKept(Cell<(u64, u64, bool)>);

impl Project {
    /// Whether the changes, or the comparison in their place, have marked files: the button is there only then.
    pub fn lists_marked_files(&self) -> bool {
        if self.marks.is_empty() {
            return false;
        }
        let compared = self.comparison.is_some();
        let version = if compared { self.compared_listed().version() } else { self.listed_version() };
        let (of, marks, any) = self.marked_kept.0.get();
        if (of, marks) == (version, self.marks.version()) {
            return any;
        }
        let files: &[FileChange] = if compared { self.compared_listed() } else { self.listed() };
        let any = files.iter().any(|c| self.marks.contains(&c.path));
        self.marked_kept.0.set((version, self.marks.version(), any));
        any
    }

    /// Whether they have the marked files alone. Never with none of them left: the list is whole again then.
    pub fn shows_only_marked(&self) -> bool {
        self.only_marked && self.lists_marked_files()
    }

    /// `files`, or the marked ones among them while the list has those alone.
    pub(super) fn marked_of<'a>(&self, files: Cow<'a, [FileChange]>, only: bool) -> Cow<'a, [FileChange]> {
        if only {
            Cow::Owned(files.iter().filter(|c| self.marks.contains(&c.path)).cloned().collect())
        } else {
            files
        }
    }
}

/// The list on screen while it has the marked files alone: its files' rows and the one picked.
struct MarkedList {
    rows: Vec<String>,
    picked: Option<String>,
}

impl App {
    /// The marks kept for a project that comes to the list.
    pub(super) fn apply_marks(&self, project: &mut Project) {
        if let Some(marks) = self.settings.file_marks.get(&project_tree::key(&project.url)) {
            project.marks = marks.iter().cloned().collect::<HashSet<_>>().into();
        }
    }

    /// A group's repositories have marked files among their changes.
    pub fn group_lists_marked_files(&self, folder: &Path) -> bool {
        self.group_projects(folder).into_iter().any(|id| self.project(id).is_some_and(|p| p.lists_marked_files()))
    }

    pub fn group_shows_only_marked(&self) -> bool {
        self.group_only_marked && self.selected_group.as_ref().is_some_and(|folder| self.group_lists_marked_files(folder))
    }

    // MARK: The marked files alone

    /// The changes or a comparison with the marked files alone, one of them picked, or whole again.
    pub fn show_only_marked(&mut self, on: bool, id: ProjectId) {
        if let Some(p) = self.project_mut(id) {
            p.only_marked = on;
            // One of the two at a time: together they could leave nothing.
            p.only_conflicts &= !on;
        }
        self.pick_marked();
    }

    pub fn show_only_marked_in_group(&mut self, on: bool) {
        self.group_only_marked = on;
        self.pick_marked();
    }

    fn pick_marked(&mut self) {
        let Some(list) = self.marked_list() else { return };
        if !list.rows.iter().any(|r| Some(r) == list.picked.as_ref()) {
            if let Some(first) = list.rows.first() {
                self.pick_in_marked_list(first.clone());
            }
        }
    }

    fn marked_list(&self) -> Option<MarkedList> {
        let flat = self.settings.flat_list();
        if let Some(folder) = self.group_in_view() {
            if !self.group_shows_only_marked() {
                return None;
            }
            let picked = self.group_selection.clone();
            let files = ordered_files(&self.group_members(&folder), flat, &self.group_file_filter(), picked.as_deref());
            return Some(MarkedList { rows: files.iter().map(|(id, c)| row_id(*id, &ChangeRow::change_id(c))).collect(), picked });
        }
        let p = self.current_project().filter(|p| p.tab == ProjectTab::Changes && p.shows_only_marked())?;
        let (list, picked) = if p.comparison.is_some() { (FileList::Compared, &p.compare_selected_id) } else { (FileList::Changes, &p.selected_change_id) };
        Some(MarkedList { rows: p.in_order(list, flat).iter().map(ChangeRow::change_id).collect(), picked: picked.clone() })
    }

    fn pick_in_marked_list(&mut self, row: String) {
        if self.group_in_view().is_some() {
            self.group_selected_ids = [row.clone()].into_iter().collect();
            return self.pick_in_group(Some(row));
        }
        let Some(p) = self.current_project_mut() else { return };
        let (id, follows) = (p.id, p.follows_list);
        let compares = p.comparison.is_some();
        if compares {
            p.compare_selected_id = Some(row);
        } else {
            p.selected_change_ids = [row.clone()].into_iter().collect();
            p.selected_change_id = Some(row);
        }
        // Not while a tab chosen on its own is on screen (#120): it stays.
        if follows && compares {
            self.compare_selection_changed(id);
        } else if follows {
            self.change_selection_changed(id);
        }
    }

    // MARK: Marking

    /// Marks files, or takes their marks off. In a list of the marked files alone those leave it, and the highlight goes on
    /// to the next one, as it does from a conflict that is resolved.
    pub fn set_marked(&mut self, on: bool, files: &[(ProjectId, Vec<String>)]) {
        // Asked for in a list that has had none since, it is not to come back with the next mark.
        for p in &mut self.projects {
            p.only_marked = p.shows_only_marked();
        }
        self.group_only_marked = self.group_shows_only_marked();
        let before = self.marked_list();
        for (id, paths) in files {
            let Some(p) = self.project_mut(*id) else { continue };
            if on {
                p.marks.extend(paths.iter().cloned());
            } else {
                p.marks.retain(|m| !paths.contains(m));
            }
            self.keep_marks(*id);
        }
        self.settings.save();
        let Some((before, after)) = before.zip(self.marked_list()) else { return };
        let Some(place) = before.rows.iter().position(|r| Some(r) == before.picked.as_ref()) else { return };
        let left: HashSet<&String> = after.rows.iter().collect();
        if left.contains(&before.rows[place]) {
            return;
        }
        let next = before.rows[place..].iter().find(|r| left.contains(r)).or_else(|| before.rows[..place].iter().rfind(|r| left.contains(r)));
        if let Some(next) = next.cloned() {
            self.pick_in_marked_list(next);
        }
    }

    fn keep_marks(&mut self, id: ProjectId) {
        let Some(p) = self.project(id) else { return };
        let (key, marks) = (project_tree::key(&p.url), p.marks.iter().cloned().collect::<BTreeSet<_>>());
        if marks.is_empty() {
            self.settings.file_marks.remove(&key);
        } else {
            self.settings.file_marks.insert(key, marks);
        }
    }

    /// Takes every mark of the project off, those on files no list has now too.
    pub fn clear_marks(&mut self, id: ProjectId) {
        let marks: Vec<String> = self.project(id).map(|p| p.marks.iter().cloned().collect()).unwrap_or_default();
        if marks.is_empty() {
            return;
        }
        let count = marks.len();
        let files = vec![(id, marks)];
        self.set_marked(false, &files);
        self.show_toast_action(lf!("Removed {count} flags", "已取消 {count} 个标记"), l("Undo", "撤销"), move |app| app.set_marked(true, &files));
    }

    /// The file on screen: marked, or not any more. Without its list in sight, a word says which.
    pub fn toggle_mark_of_current_file(&mut self) {
        let Some((root, path)) = self.viewer.request.as_ref().map(|r| (r.root.clone(), r.path.clone())) else { return };
        let Some(p) = self.current_project().filter(|p| p.url == root) else { return };
        let (id, on) = (p.id, !p.marks.contains(&path));
        let name = path.rsplit('/').next().unwrap_or(&path).to_string();
        self.set_marked(on, &[(id, vec![path])]);
        self.show_toast(if on { lf!("Flagged {name}", "已标记 {name}") } else { lf!("Unflagged {name}", "已取消标记 {name}") });
    }

    /// Files moved in DiffCode keep their marks.
    pub(super) fn move_marks(&mut self, id: ProjectId, moved: impl Fn(&str) -> Option<String>) {
        let Some(p) = self.project_mut(id).filter(|p| p.marks.iter().any(|m| moved(m).is_some())) else { return };
        let now: HashSet<String> = p.marks.iter().map(|m| moved(m).unwrap_or_else(|| m.clone())).collect();
        p.marks = now.into();
        self.keep_marks(id);
        self.settings.save();
    }

    // MARK: The menu

    /// "Flag", or "Unflag" where all of `files` are, for the files a menu is about.
    pub fn mark_items(&self, files: Vec<(ProjectId, Vec<String>)>) -> Vec<MenuItem> {
        let count: usize = files.iter().map(|(_, paths)| paths.len()).sum();
        if count == 0 {
            return Vec::new();
        }
        let marked = files.iter().all(|(id, paths)| self.project(*id).is_some_and(|p| paths.iter().all(|path| p.marks.contains(path))));
        let title = match (marked, count) {
            (true, 1) => l("Unflag", "取消标记"),
            (true, _) => lf!("Unflag {count} Files", "取消标记 {count} 个文件"),
            (false, 1) => l("Flag", "标记"),
            (false, _) => lf!("Flag {count} Files", "标记 {count} 个文件"),
        };
        // One project's, and only where the item above leaves some.
        let all = match &files[..] {
            [(id, _)] if marked => self.project(*id).map(|p| (*id, p.marks.len())).filter(|(_, all)| *all > count),
            _ => None,
        };
        let mut items = vec![MenuItem::new(title, move |app| app.set_marked(!marked, &files))];
        if let Some((id, all)) = all {
            items.push(MenuItem::new(lf!("Unflag All {all} Files of This Project", "取消这个项目的全部文件标记（{all} 个）"), move |app| app.clear_marks(id)));
        }
        items
    }

    /// The same for changes, each file once where the staging-area mode lists both its halves.
    pub fn mark_items_of(&self, changes: &[(ProjectId, Vec<FileChange>)]) -> Vec<MenuItem> {
        let paths = |files: &[FileChange]| files.iter().map(|c| c.path.clone()).collect::<BTreeSet<_>>().into_iter().collect();
        self.mark_items(changes.iter().map(|(id, files)| (*id, paths(files))).collect())
    }
}

/// The same cases as in `FileMarksTests.swift`.
#[cfg(test)]
mod tests {
    use std::path::PathBuf;

    use super::*;
    use crate::app::settings::Settings;
    use crate::app::project::Comparison;
    use crate::canvas::Inclusion;
    use crate::core::git::{ChangeKind, RepoStatus};

    const FILES: [(&str, ChangeKind); 6] = [
        ("src/shop/Order.swift", ChangeKind::Modified),
        ("src/shop/cart/Cart.swift", ChangeKind::Modified),
        ("docs/guide.md", ChangeKind::Modified),
        ("Tests/Helpers/OrderTests.swift", ChangeKind::Modified),
        ("tools/run.sh", ChangeKind::Untracked),
        ("readme.md", ChangeKind::Modified),
    ];

    fn changes() -> Vec<FileChange> {
        FILES.iter().map(|(path, kind)| FileChange::new(*path, None, *kind)).collect()
    }

    fn app(ini: &Path, names: &[&str], apart: bool) -> App {
        let mut app = App::new(Settings::load(ini));
        app.settings.files_apart = apart;
        for (index, name) in names.iter().enumerate() {
            let mut p = Project::new(index as u64 + 1, PathBuf::from(format!("/nonexistent-dif/{name}")));
            p.status = RepoStatus { changes: changes(), ..Default::default() }.into();
            p.sets_files_apart = apart;
            app.apply_marks(&mut p);
            app.projects.push(p);
        }
        app.next_project_id = names.len() as u64 + 1;
        app.selected = Some(1);
        app
    }

    fn rows(app: &App, id: ProjectId, list: FileList) -> Vec<String> {
        let key = app.files_key(id, list).unwrap();
        app.files_listing(id, list, &key).rows.iter().filter_map(|r| r.file().map(|c| c.name().to_string())).collect()
    }

    fn mark(app: &mut App, on: bool, id: ProjectId, paths: &[&str]) {
        app.set_marked(on, &[(id, paths.iter().map(|p| p.to_string()).collect())]);
    }

    fn picked(app: &App) -> Option<&str> {
        app.projects[0].selected_change_id.as_deref()
    }

    #[test]
    fn the_changes_hold_the_marked_files_alone() {
        let dir = tempfile::tempdir().unwrap();
        let ini = dir.path().join("settings.ini");
        let mut app = app(&ini, &["shop"], false);
        assert!(!app.projects[0].lists_marked_files(), "no button before the first mark");
        app.projects[0].selected_change_id = Some(ChangeRow::file_id("readme.md"));
        app.projects[0].collapsed.insert("d:changes:src/shop".into());
        mark(&mut app, true, 1, &["src/shop/cart/Cart.swift", "tools/run.sh", "docs/guide.md"]);
        assert!(app.projects[0].lists_marked_files());
        let all = ["guide.md", "OrderTests.swift", "readme.md", "run.sh"];
        assert_eq!(rows(&app, 1, FileList::Changes), all, "a mark leaves the list as it is");
        let ticked = app.projects[0].included_changes();

        app.show_only_marked(true, 1);
        assert_eq!(rows(&app, 1, FileList::Changes), ["guide.md", "Cart.swift", "run.sh"], "out of a folded folder");
        assert_eq!(picked(&app), Some("f:docs/guide.md"), "the one picked is not among them");
        assert_eq!(app.projects[0].selected_change_ids, HashSet::from(["f:docs/guide.md".to_string()]));
        assert_eq!(app.projects[0].included_changes(), ticked, "a commit takes what it took");
        assert_eq!(app.visible_changes(1).count(), 3, "a tick of the list's heading takes no more");
        // The words typed over the list look among them.
        app.projects[0].filter.set_text("sh");
        assert_eq!(rows(&app, 1, FileList::Changes), ["Cart.swift", "run.sh"]);
        app.projects[0].filter.set_text("");

        // A mark taken off: the file leaves the list, and the highlight goes on to the next one, or back from the last.
        app.projects[0].selected_change_id = Some(ChangeRow::file_id("src/shop/cart/Cart.swift"));
        mark(&mut app, false, 1, &["src/shop/cart/Cart.swift"]);
        assert_eq!(rows(&app, 1, FileList::Changes), ["guide.md", "run.sh"]);
        assert_eq!(picked(&app), Some("f:tools/run.sh"));
        mark(&mut app, false, 1, &["tools/run.sh"]);
        assert_eq!(picked(&app), Some("f:docs/guide.md"));
        // The last one: every file is back, folded as they were, and the next mark leaves them there.
        mark(&mut app, false, 1, &["docs/guide.md"]);
        assert_eq!(rows(&app, 1, FileList::Changes), all);
        assert_eq!(picked(&app), Some("f:docs/guide.md"));
        mark(&mut app, true, 1, &["readme.md"]);
        assert_eq!(rows(&app, 1, FileList::Changes).len(), 4);
        assert!(!app.projects[0].only_marked);
        let kept = Settings::load(&ini).file_marks;
        assert_eq!(kept.values().collect::<Vec<_>>(), [&BTreeSet::from(["readme.md".to_string()])]);
        mark(&mut app, false, 1, &["readme.md"]);
        assert!(Settings::load(&ini).file_marks.is_empty(), "no line left for a project without marks");
    }

    #[test]
    fn files_set_apart_are_shown_too() {
        let dir = tempfile::tempdir().unwrap();
        let mut app = app(&dir.path().join("settings.ini"), &["shop"], true);
        mark(&mut app, true, 1, &["Tests/Helpers/OrderTests.swift"]);
        assert!(!rows(&app, 1, FileList::Changes).contains(&"OrderTests.swift".to_string()));
        app.show_only_marked(true, 1);
        assert_eq!(rows(&app, 1, FileList::Changes), ["OrderTests.swift"]);
        assert_eq!(picked(&app), Some("f:Tests/Helpers/OrderTests.swift"));
        app.show_only_marked(false, 1);
        assert!(!rows(&app, 1, FileList::Changes).contains(&"OrderTests.swift".to_string()), "folded away again");
    }

    #[test]
    fn a_comparison_has_its_own_files() {
        let dir = tempfile::tempdir().unwrap();
        let mut app = app(&dir.path().join("settings.ini"), &["shop"], false);
        mark(&mut app, true, 1, &["docs/guide.md"]);
        app.show_only_marked(true, 1);
        app.projects[0].comparison = Some(Comparison {
            target: "main".into(),
            title: "main".into(),
            fork_point: false,
            base: "0000000".into(),
            other: None,
            stash: None,
        });
        app.projects[0].compare_changes = [0, 1, 5].map(|i| changes()[i].clone()).to_vec().into();
        assert!(!app.projects[0].lists_marked_files() && !app.projects[0].shows_only_marked(), "none of its files is marked");
        assert_eq!(rows(&app, 1, FileList::Compared).len(), 3);
        mark(&mut app, true, 1, &["readme.md"]);
        assert_eq!(rows(&app, 1, FileList::Compared).len(), 3, "only the button leaves files out");
        app.show_only_marked(true, 1);
        assert_eq!(rows(&app, 1, FileList::Compared), ["readme.md"]);
        assert_eq!(app.projects[0].compare_selected_id.as_deref(), Some("f:readme.md"));
        assert_eq!(app.projects[0].in_order(FileList::Compared, false).len(), 1, "the next file is looked for among them too");
        app.show_only_marked(false, 1);
        assert_eq!(rows(&app, 1, FileList::Compared).len(), 3);
    }

    #[test]
    fn a_group_has_those_of_each_repository() {
        let dir = tempfile::tempdir().unwrap();
        let mut app = app(&dir.path().join("settings.ini"), &["shop", "web"], false);
        let folder = PathBuf::from("/nonexistent-dif");
        app.settings.groups.push(folder.clone());
        app.selected_group = Some(folder.clone());
        let rows = |app: &App| -> Vec<String> {
            let key = app.group_listing_key(&folder);
            app.group_listing(&folder, &key).rows.iter().filter_map(|r| r.file().map(|c| c.name().to_string())).collect()
        };
        mark(&mut app, true, 2, &["readme.md", "docs/guide.md"]);
        assert!(app.group_lists_marked_files(&folder));
        app.show_only_marked_in_group(true);
        assert_eq!(rows(&app), ["guide.md", "readme.md"], "the same files of the other one are not marked");
        // The ticks of its folders and headings are those of the files under them, one of the two left out here.
        app.projects[1].commit_overrides.insert("readme.md".into(), false);
        let key = app.group_listing_key(&folder);
        let (listing, shown) = (app.group_listing(&folder, &key), app.group_shown(&folder));
        let ticks: Vec<Inclusion> = listing.rows.iter().map(|r| app.group_inclusion(r, &shown, &listing)).collect();
        assert_eq!(ticks, [Inclusion::Mixed, Inclusion::On, Inclusion::On, Inclusion::Off], "the repository, docs, guide.md, readme.md");
        assert_eq!(app.group_selection.as_deref(), Some("2|f:docs/guide.md"));
        assert_eq!(app.selected, Some(2));
        mark(&mut app, true, 1, &["tools/run.sh"]);
        assert_eq!(rows(&app), ["run.sh", "guide.md", "readme.md"]);
        mark(&mut app, false, 2, &["readme.md", "docs/guide.md"]);
        assert_eq!(app.group_selection.as_deref(), Some("1|f:tools/run.sh"));
        mark(&mut app, false, 1, &["tools/run.sh"]);
        assert_eq!(rows(&app).len(), 12);
        mark(&mut app, true, 1, &["tools/run.sh"]);
        assert_eq!(rows(&app).len(), 12);
    }

    #[test]
    fn the_marked_files_and_the_conflicts_take_turns() {
        let dir = tempfile::tempdir().unwrap();
        let mut app = app(&dir.path().join("settings.ini"), &["shop"], false);
        app.projects[0].status.changes.push(FileChange::new("src/shop/Price.swift", None, ChangeKind::Conflicted));
        mark(&mut app, true, 1, &["readme.md"]);
        app.show_only_marked(true, 1);
        assert_eq!(rows(&app, 1, FileList::Changes), ["readme.md"]);
        app.show_only_conflicts(true, 1);
        assert_eq!(rows(&app, 1, FileList::Changes), ["Price.swift"], "together they would leave nothing");
        assert_eq!(picked(&app), Some("f:src/shop/Price.swift"));
        app.show_only_marked(true, 1);
        assert_eq!(rows(&app, 1, FileList::Changes), ["readme.md"]);
        app.show_only_marked(false, 1);
        assert_eq!(rows(&app, 1, FileList::Changes).len(), 7);
    }

    #[test]
    fn marks_are_kept_and_follow_files_that_move() {
        let dir = tempfile::tempdir().unwrap();
        let ini = dir.path().join("settings.ini");
        let mut app = app(&ini, &["shop"], false);
        mark(&mut app, true, 1, &["src/shop/Order.swift", "src/shop/cart/Cart.swift", "数据 = 1.txt"]);
        app.move_marks(1, |path| path.strip_prefix("src/shop/").map(|rest| format!("src/pay/{rest}")));
        let now = HashSet::from(["src/pay/Order.swift", "src/pay/cart/Cart.swift", "数据 = 1.txt"].map(String::from));
        assert_eq!(*app.projects[0].marks, now);
        // As the next launch reads them.
        assert_eq!(*self::app(&ini, &["other", "shop"], false).projects[1].marks, now, "by the project, not by its place in the list");

        app.clear_marks(1);
        assert!(Settings::load(&ini).file_marks.is_empty() && app.projects[0].marks.is_empty());
        let undo = app.toast.take().and_then(|t| t.action).unwrap();
        (undo.handler)(&mut app);
        assert_eq!(*app.projects[0].marks, now, "undone");
    }

    #[test]
    fn the_menu_says_what_it_will_do() {
        let dir = tempfile::tempdir().unwrap();
        let mut app = app(&dir.path().join("settings.ini"), &["shop"], false);
        let titles = |app: &App, paths: &[&str]| -> Vec<String> {
            app.mark_items(vec![(1, paths.iter().map(|p| p.to_string()).collect())]).into_iter().map(|i| i.title).collect()
        };
        assert!(titles(&app, &[]).is_empty());
        assert_eq!(titles(&app, &["readme.md"]), [l("Flag", "标记")]);
        mark(&mut app, true, 1, &["readme.md"]);
        assert_eq!(titles(&app, &["readme.md"]), [l("Unflag", "取消标记")]);
        assert_eq!(titles(&app, &["readme.md", "docs/guide.md"]), [l("Flag 2 Files", "标记 2 个文件")], "until all of them are");
        mark(&mut app, true, 1, &["docs/guide.md"]);
        assert_eq!(titles(&app, &["readme.md", "docs/guide.md"]), [l("Unflag 2 Files", "取消标记 2 个文件")]);
        assert_eq!(titles(&app, &["readme.md"]), [l("Unflag", "取消标记"), l("Unflag All 2 Files of This Project", "取消这个项目的全部文件标记（2 个）")]);
        // Both halves of a file in the staging-area mode are one file.
        let halves = vec![(1, vec![changes()[5].clone(), changes()[5].clone()])];
        assert_eq!(app.mark_items_of(&halves)[0].title, l("Unflag", "取消标记"));
    }
}
