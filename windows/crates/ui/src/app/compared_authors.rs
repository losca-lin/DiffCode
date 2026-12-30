//! The files of a branch or commit comparison that one person changed (#213).

use std::borrow::Cow;
use std::path::Path;

use super::change_tree::ChangeRow;
use super::files_apart::FileList;
use super::listing::Versioned;
use super::project::{CompareCounts, Comparison, Project, ProjectId};
use super::App;
use crate::core::change_authors::{change_authors, ChangeAuthors};
use crate::core::git::{self, FileChange, LogAuthor};

/// With more commits than this between the two sides, who changed what is read once the button for it is clicked: git has to
/// look into each of them.
const COMMITS_READ_UNASKED: usize = 3000;

/// Who changed what in a comparison.
#[derive(Default)]
pub struct ComparedAuthors {
    /// None until it is read, and for a stash.
    who: Option<ChangeAuthors>,
    /// The commits read last, and what was found in them.
    read: Option<CommitsRead>,
    /// The one whose files alone are listed; None for everyone's.
    author: Option<LogAuthor>,
    /// Those files.
    files: Versioned<Vec<FileChange>>,
    authors: Vec<LogAuthor>,
    /// Too many commits to read their files unasked.
    pub waits: bool,
    /// The commits being read.
    reading: Option<Vec<String>>,
}

#[derive(Clone)]
pub(super) struct CommitsRead {
    revisions: Vec<String>,
    who: ChangeAuthors,
    me: Option<LogAuthor>,
}

/// The commits that make the difference between the two sides of `comparison`; None for a stash.
fn revisions(comparison: &Comparison, head: Option<&str>) -> Option<Vec<String>> {
    if comparison.stash.is_some() {
        return None;
    }
    let newer = comparison.head().or(head).unwrap_or("HEAD");
    // Where the left side is not what the right one forked from, its own commits make a difference too.
    Some(if comparison.fork_point { vec![newer.to_string(), format!("^{}", comparison.base)] } else { vec![format!("{}...{newer}", comparison.base)] })
}

impl CommitsRead {
    /// Reads who changed what between the two sides of `comparison`, unless `known` is that already.
    pub(super) fn of(comparison: &Comparison, head: Option<&str>, known: Option<CommitsRead>, dir: &Path) -> Option<CommitsRead> {
        let revisions = revisions(comparison, head)?;
        if let Some(known) = known.filter(|k| k.revisions == revisions) {
            return Some(known);
        }
        Some(CommitsRead { who: change_authors(&revisions, dir)?, revisions, me: git::identity(dir) })
    }
}

impl Project {
    /// What the comparison lists: every file that differs, or those one person changed.
    pub fn compared_listed(&self) -> &Versioned<Vec<FileChange>> {
        if self.compared_by.author.is_some() {
            &self.compared_by.files
        } else {
            &self.compare_changes
        }
    }

    /// The files the list has rows for: all of them, or the marked ones alone (#221).
    pub fn compared_shown(&self) -> Cow<'_, [FileChange]> {
        self.marked_of(Cow::Borrowed(self.compared_listed()), self.shows_only_marked())
    }

    pub fn compared_author(&self) -> Option<&LogAuthor> {
        self.compared_by.author.as_ref()
    }

    /// Who changed the files that differ, with how many of them, most first.
    pub fn compared_authors(&self) -> &[LogAuthor] {
        &self.compared_by.authors
    }

    /// Whether there is a choice: not with one person's changes alone.
    pub fn offers_compared_authors(&self) -> bool {
        self.compared_by.author.is_some() || self.compared_by.waits || self.compared_by.authors.len() > 1
    }

    /// The user, where they are one of them.
    pub fn me_in_comparison(&self) -> Option<&LogAuthor> {
        let me = self.me.as_ref()?;
        self.compared_by.authors.iter().find(|a| self.is_same_in_comparison(a, me))
    }

    pub fn is_same_in_comparison(&self, a: &LogAuthor, b: &LogAuthor) -> bool {
        self.compared_by.who.as_ref().map_or_else(|| a.is_same(b), |who| who.is_same(a, b))
    }

    /// Whose files are listed is worked out again, after the files that differ or who changed them were read.
    pub(super) fn sort_out_compared(&mut self) {
        let by = &mut self.compared_by;
        by.authors = by.who.as_ref().map_or_else(Vec::new, |who| who.authors(&self.compare_changes));
        let files = match (&by.author, &by.who) {
            (Some(author), Some(who)) => who.files(author, &self.compare_changes),
            _ => Vec::new(),
        };
        // Written only when they are others, so that the rows made from them are kept.
        if *by.files != files {
            by.files = files.into();
        }
    }

    pub(super) fn set_compared_author(&mut self, author: Option<LogAuthor>) {
        self.compared_by.author = author;
        self.sort_out_compared();
    }

    /// Nothing is compared, or something else.
    pub(super) fn forget_who_changed(&mut self) {
        (self.compared_by.who, self.compared_by.waits) = (None, false);
        self.sort_out_compared();
    }

    /// The commits read last, to be asked for again only when they are others.
    pub(super) fn commits_read(&self) -> Option<CommitsRead> {
        self.compared_by.read.clone()
    }

    /// Takes over what was read of the commits. With the working tree on the right, what is not committed yet is the
    /// user's own.
    pub(super) fn set_who_changed(&mut self, read: Option<CommitsRead>) {
        let Some(read) = read else { return self.forget_who_changed() };
        if read.me.is_some() {
            self.me = read.me.clone();
        }
        let mut who = read.who.clone();
        if let Some(me) = self.me.as_ref().filter(|_| self.comparison.as_ref().is_some_and(|c| c.other.is_none())) {
            who.add(me, self.status.changes.iter().flat_map(|c| [Some(c.path.clone()), c.old_path.clone()]).flatten());
        }
        (self.compared_by.read, self.compared_by.who, self.compared_by.waits) = (Some(read), Some(who), false);
        self.sort_out_compared();
    }

    /// Reads who changed the files between the two sides, once those are listed.
    pub(super) fn load_who_changed(&mut self, asked: bool) {
        let Some(comparison) = self.comparison.clone() else { return };
        let head = self.status.head_oid.clone();
        let Some(wanted) = revisions(&comparison, head.as_deref()) else { return self.forget_who_changed() };
        let known = self.commits_read();
        let commits = self.compare_counts.map_or(0, |CompareCounts { newer, older }| if comparison.fork_point { newer } else { newer + older });
        if !asked && commits > COMMITS_READ_UNASKED && known.as_ref().is_none_or(|k| k.revisions != wanted) {
            self.forget_who_changed();
            self.compared_by.waits = true;
            return;
        }
        if known.as_ref().is_some_and(|k| k.revisions == wanted) {
            return self.set_who_changed(known);
        }
        // The list is read again at every change of a file: the same commits are not asked for twice meanwhile.
        if self.compared_by.reading.as_ref() == Some(&wanted) {
            return;
        }
        self.compared_by.reading = Some(wanted.clone());
        let url = self.url.clone();
        self.jobs.spawn(
            move || CommitsRead::of(&comparison, head.as_deref(), None, &url),
            move |p: &mut Project, read: Option<CommitsRead>| {
                if p.compared_by.reading.as_ref() != Some(&wanted) {
                    return;
                }
                p.compared_by.reading = None;
                let now = p.comparison.as_ref().and_then(|c| revisions(c, p.status.head_oid.as_deref()));
                if now.as_ref() == Some(&wanted) {
                    p.set_who_changed(read);
                }
            },
        );
    }
}

impl App {
    /// Lists only the files `author` changed, with one of them picked, or every file again.
    pub fn show_compared_by(&mut self, author: Option<LogAuthor>, id: ProjectId) {
        let flat = self.settings.flat_list();
        let Some(p) = self.project_mut(id) else { return };
        let narrows = author.is_some();
        p.set_compared_author(author);
        let files = p.in_order(FileList::Compared, flat);
        let is_listed = files.iter().any(|c| Some(ChangeRow::change_id(c)) == p.compare_selected_id);
        let Some(first) = files.first().filter(|_| narrows && !is_listed) else { return };
        p.unfold(first, FileList::Compared);
        p.compare_selected_id = Some(ChangeRow::change_id(first));
        self.compare_selection_changed(id);
    }

    /// Reads who changed what where that waited to be asked for.
    pub fn ask_who_changed(&mut self, id: ProjectId) {
        if let Some(p) = self.project_mut(id).filter(|p| p.compared_by.waits) {
            p.load_who_changed(true);
        }
    }
}

/// The same cases as in `ChangeAuthorsTests.swift`.
#[cfg(test)]
mod tests {
    use super::*;
    use crate::app::settings::Settings;
    use crate::core::lang::l;
    use crate::core::lf;
    use crate::views::project_panel::compared_author_menu;
    use std::path::PathBuf;
    use std::time::Duration;

    fn git(root: &Path, args: &[&str]) {
        let out = std::process::Command::new("git").args(args).current_dir(root).output().unwrap();
        assert!(out.status.success(), "git {args:?}: {}", String::from_utf8_lossy(&out.stderr));
    }

    fn write(root: &Path, path: &str, text: &str) {
        std::fs::write(root.join(path), text).unwrap();
    }

    fn commit(root: &Path, author: &str, message: &str) {
        git(root, &["add", "-A"]);
        git(root, &["commit", "-q", &format!("--author={author}"), "-m", message]);
    }

    /// "feature" forked from main: Lin changed two files, one of them renamed by Ada since; a squash of Ada's names Lin and
    /// Grace; what Grace added alone was taken out again. main went on with a commit of Max's.
    fn shop(dir: &Path) -> (App, ProjectId, PathBuf) {
        let root = dir.join("shop");
        std::fs::create_dir_all(&root).unwrap();
        git(&root, &["init", "-q", "-b", "main"]);
        for (key, value) in [("user.name", "Test Author"), ("user.email", "test@example.com"), ("commit.gpgsign", "false"), ("core.autocrlf", "false")] {
            git(&root, &["config", key, value]);
        }
        let long: String = (1..=30).map(|i| format!("line {i}\n")).collect();
        for name in ["cart.txt", "old.txt", "search.txt", "main.txt", "价格 表.txt"] {
            write(&root, name, &long);
        }
        commit(&root, "Ada <ada@example.com>", "base");
        git(&root, &["checkout", "-q", "-b", "feature"]);
        write(&root, "cart.txt", &format!("{long}lin\n"));
        write(&root, "old.txt", &format!("{long}lin\n"));
        commit(&root, "Lin <lin@example.com>", "Cart");
        git(&root, &["mv", "old.txt", "new.txt"]);
        commit(&root, "Ada <ada@example.com>", "Rename");
        write(&root, "gone.txt", "grace\n");
        commit(&root, "Grace <grace@example.com>", "Try");
        git(&root, &["rm", "-q", "gone.txt"]);
        commit(&root, "Ada <ada@example.com>", "Drop");
        write(&root, "search.txt", &format!("{long}all\n"));
        write(&root, "价格 表.txt", &format!("{long}all\n"));
        commit(&root, "Ada <ada@example.com>", "Search (#7)\n\n* one\n\nCo-authored-by: Lin <LIN@work.example>\nco-authored-by: Grace <grace@example.com>");
        git(&root, &["checkout", "-q", "main"]);
        write(&root, "main.txt", &format!("{long}max\n"));
        commit(&root, "Max <max@example.com>", "On main");
        git(&root, &["checkout", "-q", "feature"]);
        let mut app = App::new(Settings::load(&dir.join("settings.ini")));
        app.settings.set_flat_list(true);
        app.add_projects(vec![root.clone()]);
        settle(&mut app);
        let id = app.projects[0].id;
        (app, id, root)
    }

    fn settle(app: &mut App) {
        let mut quiet = 0;
        for _ in crate::patience() {
            app.tick();
            app.drain_events();
            let busy = app.jobs.busy() || app.tracking_busy || app.projects.iter().any(|p| p.jobs.busy() || p.is_refreshing);
            quiet = if busy { 0 } else { quiet + 1 };
            if quiet > 2 {
                return;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        panic!("still busy");
    }

    fn compare(app: &mut App, id: ProjectId, left: &str, right: &str, fork: bool) {
        let refs = crate::core::history::refs(&app.projects[0].url).unwrap();
        let of = |name: &str| refs.iter().find(|r| r.name == format!("refs/heads/{name}")).unwrap().clone();
        app.compare_refs(of(left), of(right), fork, id);
        settle(app);
    }

    fn who(app: &App) -> Vec<String> {
        app.projects[0].compared_authors().iter().map(|a| format!("{} {}", a.name, a.commits)).collect()
    }

    fn shown(app: &App) -> Vec<String> {
        app.projects[0].in_order(FileList::Compared, true).into_iter().map(|c| c.path).collect()
    }

    fn menu(app: &App, id: ProjectId) -> Vec<(String, bool)> {
        compared_author_menu(app, id).into_iter().map(|m| (m.title, m.checked)).collect()
    }

    fn on_screen(app: &App) -> Option<&str> {
        app.viewer.request.as_ref().map(|r| r.path.as_str())
    }

    #[test]
    fn one_persons_files_alone_are_listed() {
        let dir = tempfile::tempdir().unwrap();
        let (mut app, id, _) = shop(dir.path());
        compare(&mut app, id, "main", "feature", true);
        assert_eq!(who(&app), ["Lin 4", "Ada 3", "Grace 2"]);
        assert!(app.projects[0].offers_compared_authors());
        assert_eq!(app.projects[0].me_in_comparison(), None, "none of the commits is mine");
        let titles = [l("All Authors", "所有作者"), String::new(), "Lin  ·  4".into(), "Ada  ·  3".into(), "Grace  ·  2".into()];
        assert_eq!(menu(&app, id), titles.clone().into_iter().zip([true, false, false, false, false]).collect::<Vec<_>>());

        // The file on screen is not one of Grace's: the first of those is shown.
        app.projects[0].compare_selected_id = Some("f:cart.txt".into());
        app.compare_selection_changed(id);
        let version = app.projects[0].compared_listed().version();
        let pick = compared_author_menu(&app, id).remove(4);
        pick.action.unwrap()(&mut app);
        assert_eq!(shown(&app), ["search.txt", "价格 表.txt"]);
        assert_eq!((app.projects[0].compare_selected_id.as_deref(), on_screen(&app)), (Some("f:search.txt"), Some("search.txt")));
        assert_ne!(app.projects[0].compared_listed().version(), version, "the rows are made again");
        assert_eq!(menu(&app, id), titles.into_iter().zip([false, false, false, false, true]).collect::<Vec<_>>());
        assert_eq!(app.projects[0].compare_changes.len(), 4, "the comparison itself is whole");
        // Next File stays among them, and so does what is typed over the list.
        assert_eq!((app.peek_file(1).as_deref(), app.peek_file(-1)), (Some("价格 表.txt"), None));
        app.projects[0].filter.set_text("价格");
        assert_eq!(shown(&app), ["价格 表.txt"]);
        app.projects[0].filter.set_text("");
        // Read again, the rows stay as they are.
        let version = app.projects[0].compared_listed().version();
        app.projects[0].load_comparison();
        settle(&mut app);
        assert_eq!((app.projects[0].compared_listed().version(), shown(&app).len()), (version, 2));
        // Ada's have the file on screen.
        let ada = app.projects[0].compared_authors()[1].clone();
        app.show_compared_by(Some(ada.clone()), id);
        assert_eq!((shown(&app), on_screen(&app)), (["new.txt", "search.txt", "价格 表.txt"].map(String::from).to_vec(), Some("search.txt")));
        app.show_compared_by(None, id);
        assert_eq!(shown(&app).len(), 4);

        // Another comparison starts with everyone's.
        app.show_compared_by(Some(ada), id);
        compare(&mut app, id, "feature", "main", true);
        assert_eq!((app.projects[0].compared_author(), who(&app)), (None, vec!["Max 1".to_string()]));
        assert!(!app.projects[0].offers_compared_authors(), "there is no choice");
        app.end_comparison_in(id);
        assert!(app.projects[0].compared_authors().is_empty() && app.projects[0].compared_shown().is_empty());
    }

    /// Both branches' own commits make a difference where they are compared as they are.
    #[test]
    fn the_other_sides_commits_count_where_they_make_a_difference() {
        let dir = tempfile::tempdir().unwrap();
        let (mut app, id, _) = shop(dir.path());
        compare(&mut app, id, "main", "feature", false);
        assert_eq!(who(&app), ["Lin 4", "Ada 3", "Grace 2", "Max 1"]);
        let max = app.projects[0].compared_authors()[3].clone();
        app.show_compared_by(Some(max), id);
        assert_eq!(shown(&app), ["main.txt"]);
        // The other way round they are the same files, of the same person.
        app.swap_comparison(id);
        settle(&mut app);
        assert_eq!((app.projects[0].comparison.as_ref().unwrap().title.as_str(), shown(&app)), ("feature", vec!["main.txt".to_string()]));
    }

    /// What is not committed is of whoever commits here.
    #[test]
    fn changes_not_committed_are_mine() {
        let dir = tempfile::tempdir().unwrap();
        let (mut app, id, root) = shop(dir.path());
        write(&root, "cart.txt", "mine\n");
        write(&root, "mine.txt", "mine\n");
        app.projects[0].refresh();
        settle(&mut app);
        app.compare_in("refs/heads/main".into(), "main".into(), true, id);
        settle(&mut app);
        assert_eq!(who(&app), ["Lin 4", "Ada 3", "Grace 2", "Test Author 2"]);
        let me = app.projects[0].me_in_comparison().cloned();
        assert_eq!(me.as_ref().map(|m| m.name.as_str()), Some("Test Author"));
        let name = "Test Author";
        assert_eq!(menu(&app, id)[2], (lf!("Me ({name})", "我（{name}）"), false));
        app.show_compared_by(me, id);
        assert_eq!(shown(&app), ["cart.txt", "mine.txt"]);
        // One more, while mine alone are listed: the list follows.
        write(&root, "search.txt", "mine too\n");
        app.projects[0].refresh();
        settle(&mut app);
        assert_eq!(shown(&app), ["cart.txt", "search.txt", "mine.txt"]);
    }

    #[test]
    fn with_very_many_commits_it_is_read_once_asked_for() {
        let dir = tempfile::tempdir().unwrap();
        let (mut app, id, _) = shop(dir.path());
        compare(&mut app, id, "main", "feature", true);
        let many = COMMITS_READ_UNASKED + 1;
        let p = &mut app.projects[0];
        p.compare_counts = Some(CompareCounts { newer: many, older: 0 });
        p.load_who_changed(false);
        assert!(!p.compared_by.waits && p.compared_authors().len() == 3, "these were read already");
        p.compared_by.read = None;
        p.load_who_changed(false);
        assert!(p.compared_by.waits && p.compared_authors().is_empty());
        assert!(p.offers_compared_authors(), "the button is there to ask");
        assert_eq!(menu(&app, id).last().unwrap().0, l("Reading the authors…", "正在读取作者…"));
        app.ask_who_changed(id);
        settle(&mut app);
        assert!(!app.projects[0].compared_by.waits && who(&app).len() == 3);
        // The other side's commits do not count from where the two forked.
        let p = &mut app.projects[0];
        p.compared_by.read = None;
        p.compare_counts = Some(CompareCounts { newer: 2, older: many });
        p.load_who_changed(false);
        assert!(!p.compared_by.waits);
        settle(&mut app);
        assert_eq!(who(&app).len(), 3);
    }

    #[test]
    fn a_stash_has_no_authors_to_pick() {
        let dir = tempfile::tempdir().unwrap();
        let (mut app, id, root) = shop(dir.path());
        compare(&mut app, id, "main", "feature", true);
        write(&root, "cart.txt", "mine\n");
        git(&root, &["stash", "-q"]);
        app.show_stash(crate::core::history_edits::stashes(&app.projects[0].url).remove(0));
        settle(&mut app);
        assert_eq!(shown(&app), ["cart.txt"]);
        assert!(!app.projects[0].offers_compared_authors());
    }
}
