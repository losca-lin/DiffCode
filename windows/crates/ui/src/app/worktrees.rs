//! New Worktree… and Remove Worktree in a repository's menu (#104). The worktrees git lists already show under their
//! repository; these make and delete them, and that list follows.

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};

use super::dialog::{DialogRequest, DialogStyle};
use super::project::ProjectId;
use super::same_path;
use super::App;
use crate::core::git;
use crate::core::history::{self, RefKind};
use crate::core::lang::l;
use crate::core::lf;
use crate::core::remote;
use crate::core::util::home_dir;
use crate::icons::Icon;

/// The folder a new worktree of `branch` goes in by default: beside the repository, named after the branch, its
/// slashes made dashes ("feature/cart" → "feature-cart"), as git's own examples put them.
pub fn worktree_folder(branch: &str, beside: &Path) -> String {
    let name = branch.trim().replace('/', "-");
    if name.is_empty() {
        String::new()
    } else {
        beside.join(name).to_string_lossy().into_owned()
    }
}

/// Why a new worktree cannot go in `path`: git makes the folder, or takes an empty one.
pub fn worktree_folder_problem(path: &str) -> Option<String> {
    if path.is_empty() {
        return Some(l("Type a folder", "请填写位置"));
    }
    let p = Path::new(path);
    if !p.is_absolute() {
        return Some(l("Type the whole path", "请填写完整路径"));
    }
    if p.is_file() {
        return Some(l("A file of that name is there", "那里已有同名文件"));
    }
    let filled = std::fs::read_dir(p).is_ok_and(|mut entries| entries.next().is_some());
    filled.then(|| l("That folder is there and not empty", "这个文件夹已存在，而且不是空的"))
}

impl App {
    /// Asks for a branch and a folder, then checks the branch out there as a new worktree: a local branch already
    /// there as it is, a new name made first from the current branch.
    pub fn new_worktree(&mut self, id: ProjectId) {
        let Some(p) = self.project(id) else { return };
        let url = p.url.clone();
        let current = p.status.branch.clone().unwrap_or_else(|| "HEAD".into());
        let main = p.worktree_of.unwrap_or(id);
        let parent = self.project(main).map_or(url.clone(), |m| m.url.clone()).parent().map(Path::to_path_buf).unwrap_or_default();
        self.jobs.spawn(
            move || {
                let locals: HashSet<String> =
                    history::refs(&url).unwrap_or_default().into_iter().filter(|r| r.kind == RefKind::Local).map(|r| r.short_name).collect();
                // Each branch checked out somewhere already, and where: git checks a branch out in one worktree only.
                let checked_out: HashMap<String, PathBuf> = git::worktrees(&url)
                    .into_iter()
                    .filter_map(|w| Some((w.branch?.strip_prefix("refs/heads/")?.to_string(), w.path)))
                    .collect();
                (locals, checked_out)
            },
            move |app: &mut App, (locals, checked_out): (HashSet<String>, HashMap<String, PathBuf>)| {
                let existing = locals.clone();
                let request = DialogRequest::new(DialogStyle::Info, Icon::Branch, l("New Worktree", "新建 worktree"), l("Create", "创建"))
                    .message(lf!(
                        "A new name makes the branch from {current}; a local branch already there is checked out as it is.",
                        "输入新的分支名会从 {current} 新建分支；输入已有的本地分支会直接检出它。"
                    ))
                    .with_two_inputs(
                        (&l("Branch", "分支"), &l("Branch name", "分支名"), ""),
                        (&l("Folder", "位置"), &l("Folder", "文件夹"), ""),
                        move |name| {
                            if let Some(path) = checked_out.get(name) {
                                let path = path.display();
                                return Some(lf!("“{name}” is checked out in {path}", "“{name}” 已在 {path} 检出"));
                            }
                            if existing.contains(name) {
                                None
                            } else {
                                remote::branch_name_problem(name, &HashSet::new())
                            }
                        },
                        worktree_folder_problem,
                    )
                    .second_follows(move |branch| worktree_folder(branch, &parent), l("Choose the folder the worktree goes in", "选择 worktree 放在哪个文件夹里"))
                    .answer(move |app, answer| {
                        let branch = answer.text;
                        let path = PathBuf::from(answer.second_text);
                        let create = !locals.contains(&branch);
                        let (b, at) = (branch.clone(), path.clone());
                        app.run_activity(
                            lf!("Creating worktree {branch}…", "正在新建 worktree {branch}…"),
                            false,
                            id,
                            move |dir, _| git::add_worktree(dir, &at, &b, create).map_err(|e| e.message()),
                            move |app, result: Result<(), String>| match result {
                                Ok(()) => {
                                    app.awaited_selection = Some(path.clone());
                                    app.sync_worktrees(main, true);
                                    app.after_branches_changed(id);
                                    app.reload_worktrees();
                                    let name = path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
                                    app.show_toast(lf!("Created worktree {name}", "已新建 worktree {name}"));
                                }
                                Err(message) => app.show_failure(l("Could not create the worktree", "无法新建 worktree"), &message, None),
                            },
                        );
                    });
                let mut request = request;
                request.width = Some(520.0);
                app.ask(request);
            },
        );
    }

    /// Deletes a linked worktree's folder; its branch stays. Changes not committed there go too, so then it asks.
    pub fn remove_worktree(&mut self, id: ProjectId) {
        let Some(p) = self.project(id) else { return };
        let Some(owner) = p.worktree_of.and_then(|m| self.project(m)) else { return };
        let root = owner.url.clone();
        let name = p.url.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
        let changes = p.status.changes.clone();
        if !self.viewer.save_edits() {
            return;
        }
        if changes.is_empty() {
            self.remove_worktree_in(id, root, false);
            return;
        }
        let request = DialogRequest::new(
            DialogStyle::Destructive,
            Icon::Delete,
            lf!("Remove worktree {name} and its changes?", "删除 worktree {name} 和其中的改动？"),
            l("Remove", "删除"),
        )
        .message(l(
            "Its folder is deleted with the changes not committed there. The branch stays.",
            "会删除它的文件夹，里面没有提交的改动也会一起丢掉。分支仍会保留。",
        ))
        .with_files(&changes, 6)
        .confirm(move |app| app.remove_worktree_in(id, root, true));
        self.ask(request);
    }

    /// Deletes the folder of the work tree the project `id` stands for — `force` throws away the changes in it — and
    /// its branch stays. Git is asked in `root`, the repository's own work tree: asking it in the folder being deleted
    /// would delete it from under the git that was asked.
    fn remove_worktree_in(&mut self, id: ProjectId, root: PathBuf, force: bool) {
        let Some(p) = self.project(id) else { return };
        let path = p.url.clone();
        let name = path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
        let branch = p.status.branch.clone();
        // The list the work tree is counted in: its repository's, or its own when it was opened on its own.
        let list_of = p.worktree_of.filter(|m| self.project(*m).is_some()).unwrap_or(id);
        let (at, title) = (path, name);
        self.run_activity(
            lf!("Removing worktree {title}…", "正在删除 worktree {title}…"),
            false,
            list_of,
            move |_, _| git::remove_worktree(&root, &at, force).map_err(|e| e.message()),
            move |app, result: Result<(), String>| match result {
                Ok(()) => {
                    // One the user added to the list goes from it too: its folder is gone.
                    if app.project(id).is_some() {
                        app.remove_project(id);
                    }
                    app.sync_worktrees(list_of, true);
                    app.after_branches_changed(list_of);
                    app.reload_worktrees();
                    app.show_toast(match branch {
                        Some(b) => lf!("Removed worktree {title}; branch {b} stays", "已删除 worktree {title}，分支 {b} 仍保留"),
                        None => lf!("Removed worktree {title}", "已删除 worktree {title}"),
                    });
                }
                Err(message) => app.show_failure(lf!("Could not remove worktree {title}", "无法删除 worktree {title}"), &message, None),
            },
        );
    }
}

// MARK: - The Worktrees window

/// Git ▸ Worktrees: every work tree of the repository on screen in one window, with what can be done to them. It
/// stays open while one is made, removed or pruned, and lists them again after, as IntelliJ's dialog does.
#[derive(Clone, Debug, Default)]
pub struct WorktreesWindow {
    /// The project it was opened from. Git is asked in that folder, which answers for the whole repository.
    pub project: ProjectId,
    /// What git listed, as the window reads it.
    pub rows: Vec<WorktreeRow>,
    /// The row the keyboard and the buttons are on, into `rows`.
    pub selected: usize,
    /// A listing is on its way: the list shows what it had, and the buttons wait a moment.
    pub loading: bool,
    /// The repository is on this computer, not on another one over ssh: git is given a work tree's folder as a path,
    /// which there would be this computer's own.
    pub local: bool,
    pub scroll: crate::widgets::Scroll,
}

/// One row of it: a work tree as git lists it, and what the window makes of it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct WorktreeRow {
    pub worktree: git::Worktree,
    /// The repository's own work tree, which git lists first and which is no work tree to take away.
    pub is_main: bool,
    /// The project the app lists this folder as, when it lists it: what Remove takes out of the projects with it.
    pub project: Option<ProjectId>,
}

/// The rows of a listing: git's own order, the repository's work tree first, each with the project that has its folder.
pub fn worktree_rows(list: &[git::Worktree], project_of: impl Fn(&Path) -> Option<ProjectId>) -> Vec<WorktreeRow> {
    list.iter()
        .enumerate()
        .map(|(at, worktree)| WorktreeRow { worktree: worktree.clone(), is_main: at == 0, project: project_of(&worktree.path) })
        .collect()
}

/// What the window's buttons are for, where the row picked and the list as a whole decide it.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct WorktreeActions {
    pub remove: bool,
    pub prune: bool,
    pub open: bool,
}

impl WorktreesWindow {
    /// The row picked, when the list has one.
    pub fn picked(&self) -> Option<&WorktreeRow> {
        self.rows.get(self.selected)
    }

    /// What its buttons offer: what the row picked allows, and what the list as a whole has for Prune.
    pub fn actions(&self) -> WorktreeActions {
        let row = self.picked();
        WorktreeActions {
            // The repository's own work tree stays. Git refuses to remove a bare one. One whose folder is gone has
            // nothing left to remove but git's note of it, which is Prune's. One the app does not list among the
            // projects has none to take out with it. And one on another computer is not for git here, which takes the
            // folder as a path, to be handed: work trees there are made and removed there.
            remove: self.local && row.is_some_and(|r| !r.is_main && !r.worktree.is_bare && !r.worktree.is_prunable && r.project.is_some()),
            // Pruning is the list's, not a row's: there is something to prune whenever git calls one prunable.
            prune: self.rows.iter().any(|r| r.worktree.is_prunable),
            // A folder that is gone is nothing to open, and a bare repository has no work tree to open.
            open: row.is_some_and(|r| !r.worktree.is_prunable && !r.worktree.is_bare),
        }
    }
}

/// The first seven of a commit's sha, as the app writes hashes everywhere.
pub fn short_hash(head: &str) -> String {
    head.chars().take(7).collect()
}

/// The commit a work tree has checked out, shortened; "" when git gave none, as for a bare repository.
pub fn head_text(row: &WorktreeRow) -> String {
    row.worktree.head.as_deref().map(short_hash).unwrap_or_default()
}

/// What a work tree holds: its branch as people write it ("refs/heads/feature/cart" is "feature/cart"), or, on no
/// branch, that its HEAD is detached and the commit it is at.
pub fn branch_text(row: &WorktreeRow) -> String {
    if row.worktree.is_bare {
        return String::new();
    }
    match row.worktree.branch.as_deref() {
        Some(branch) => branch.strip_prefix("refs/heads/").unwrap_or(branch).to_string(),
        None => {
            let head = head_text(row);
            if head.is_empty() {
                l("detached", "游离")
            } else {
                lf!("detached at {head}", "游离于 {head}")
            }
        }
    }
}

/// What the work tree is to the repository — its own, or one linked to it — and why git calls it locked or prunable,
/// with git's own words when it gave any.
pub fn state_text(row: &WorktreeRow) -> String {
    let w = &row.worktree;
    let mut parts: Vec<String> = Vec::new();
    if w.is_bare {
        parts.push(l("bare repository", "裸仓库"));
    } else if row.is_main {
        parts.push(l("Main work tree", "主 worktree"));
    } else {
        parts.push(l("Linked work tree", "链接的 worktree"));
    }
    if let Some(why) = &w.locked {
        // Git writes the line alone when it was given no reason.
        parts.push(if why.is_empty() { l("locked", "已锁定") } else { lf!("locked: {why}", "已锁定：{why}") });
    }
    if w.is_prunable {
        parts.push(match &w.prunable_why {
            Some(why) => lf!("prunable: {why}", "可清理：{why}"),
            None => l("prunable", "可清理"),
        });
    }
    parts.join(" · ")
}

/// The folder as the window writes it, with `~` for one under the home folder, which is where work trees usually go.
pub fn path_text(path: &Path) -> String {
    let shown = path.to_string_lossy();
    let home = home_dir().to_string_lossy().into_owned();
    match shown.strip_prefix(&home).filter(|rest| rest.starts_with(['/', '\\'])) {
        Some(rest) => format!("~{rest}"),
        None => shown.into_owned(),
    }
}

impl App {
    /// Git ▸ Worktrees: the repository's work trees in a window of their own, over everything else.
    pub fn show_worktrees(&mut self, id: ProjectId) {
        let Some(local) = self.project(id).map(|p| !crate::core::ssh::is_remote(&p.url)) else { return };
        self.worktrees_window = Some(WorktreesWindow { project: id, local, loading: true, ..Default::default() });
        self.reload_worktrees();
    }

    pub fn dismiss_worktrees(&mut self) {
        self.worktrees_window = None;
    }

    /// Asks git for the list again, keeping the row the window was on when it is still one of them.
    pub fn reload_worktrees(&mut self) {
        let Some(project) = self.worktrees_window.as_ref().map(|w| w.project) else { return };
        let Some(url) = self.project(project).map(|p| p.url.clone()) else {
            // The project it was opened from is gone: there is no repository left to list.
            self.dismiss_worktrees();
            return;
        };
        if let Some(window) = self.worktrees_window.as_mut() {
            window.loading = true;
        }
        self.jobs.spawn(
            move || git::worktrees(&url),
            move |app: &mut App, list: Vec<git::Worktree>| {
                if app.worktrees_window.as_ref().is_none_or(|w| w.project != project) {
                    return;
                }
                let picked = app.worktrees_window.as_ref().and_then(|w| w.picked()).map(|r| r.worktree.path.clone());
                // The projects as they are now: one made a moment ago is among them by the time this arrives, so
                // Remove knows which of them the row is.
                let rows = worktree_rows(&list, |path| app.projects.iter().find(|p| same_path(&p.url, path)).map(|p| p.id));
                let Some(window) = app.worktrees_window.as_mut() else { return };
                window.selected = picked
                    .and_then(|path| rows.iter().position(|r| same_path(&r.worktree.path, &path)))
                    .unwrap_or_else(|| window.selected.min(rows.len().saturating_sub(1)));
                window.rows = rows;
                window.loading = false;
            },
        );
    }

    /// Up and Down in the window.
    pub fn step_worktree(&mut self, delta: isize) {
        let Some(window) = self.worktrees_window.as_mut() else { return };
        if window.rows.is_empty() {
            return;
        }
        let last = window.rows.len() as isize - 1;
        window.selected = (window.selected as isize + delta).clamp(0, last) as usize;
    }

    /// A click on a row.
    pub fn pick_worktree(&mut self, row: usize) {
        let Some(window) = self.worktrees_window.as_mut() else { return };
        if row < window.rows.len() {
            window.selected = row;
        }
    }

    /// New Worktree… from the window: it asks for a branch and a folder over the list, and the list follows. A work
    /// tree on another computer is made there, as the sidebar's menu has it.
    pub fn worktree_new(&mut self) {
        let Some(window) = self.worktrees_window.as_ref() else { return };
        if !window.local {
            return;
        }
        let project = window.project;
        self.new_worktree(project);
    }

    /// Remove from the window: it asks first, with the files that would go, since a list puts every work tree one
    /// keystroke from its folder's deletion.
    pub fn worktree_remove(&mut self) {
        let Some(window) = self.worktrees_window.as_ref() else { return };
        let allows = window.actions().remove;
        let Some(row) = window.picked().filter(|_| allows) else { return };
        let Some(id) = row.project else { return };
        let name = row.worktree.path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_else(|| path_text(&row.worktree.path));
        // Git is asked in the repository's own work tree, which git lists first: never in the folder this is about to
        // delete.
        let Some(root) = window.rows.first().map(|r| r.worktree.path.clone()) else { return };
        // What the app knows is in there goes on the question; git is told to take the rest with it. A work tree out of
        // sight is not watched, so its status may be older than its folder — and the question, asked every time here,
        // is what the user answered.
        let changes = self.project(id).map(|p| p.status.changes.clone()).unwrap_or_default();
        if !self.viewer.save_edits() {
            return;
        }
        let mut request = DialogRequest::new(
            DialogStyle::Destructive,
            Icon::Delete,
            lf!("Remove worktree {name}?", "删除 worktree {name}？"),
            l("Remove", "删除"),
        )
        .message(l(
            "Its folder is deleted, with whatever is not committed there. The branch stays, and so does every other work tree.",
            "会删除它的文件夹，里面没有提交的改动也会一起丢掉。分支仍会保留，其他 work tree 不受影响。",
        ))
        .with_files(&changes, 6)
        .confirm(move |app| app.remove_worktree_in(id, root, true));
        request.width = Some(520.0);
        self.ask(request);
    }

    /// Prune from the window: git drops its notes of the work trees whose folders went, and the list says what is left.
    pub fn worktree_prune(&mut self) {
        let Some(window) = self.worktrees_window.as_ref() else { return };
        if !window.actions().prune {
            return;
        }
        let project = window.project;
        self.run_activity(
            l("Pruning work trees…", "正在清理 work tree…"),
            false,
            project,
            move |dir, _| git::prune_worktrees(dir).map_err(|e| e.message()),
            move |app, result: Result<(), String>| match result {
                Ok(()) => {
                    app.reload_worktrees();
                    app.show_toast(l("Pruned the work trees whose folders are gone", "已清理文件夹已不存在的 work tree"));
                }
                Err(message) => app.show_failure(l("Could not prune the work trees", "无法清理 work tree"), &message, None),
            },
        );
    }

    /// Open from the window: the picked work tree's folder becomes a project, as a folder dropped on the window does.
    pub fn worktree_open(&mut self) {
        let Some(window) = self.worktrees_window.as_ref() else { return };
        let allows = window.actions().open;
        let Some(path) = window.picked().filter(|_| allows).map(|r| r.worktree.path.clone()) else { return };
        // The window belongs to the project that was on screen; the one this opens takes its place.
        self.dismiss_worktrees();
        self.add_projects(vec![path]);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The folder suggested: beside the repository, after the branch; and the folders git cannot take.
    #[test]
    fn the_folder_for_a_new_worktree() {
        let base = tempfile::tempdir().unwrap();
        assert_eq!(worktree_folder("feature/cart", base.path()), base.path().join("feature-cart").to_string_lossy());
        assert_eq!(worktree_folder(" ", base.path()), "");
        assert_eq!(worktree_folder_problem(&base.path().join("not-there/yet").to_string_lossy()), None);
        let empty = base.path().join("empty");
        std::fs::create_dir(&empty).unwrap();
        assert_eq!(worktree_folder_problem(&empty.to_string_lossy()), None);
        std::fs::write(empty.join("a.txt"), "x").unwrap();
        assert!(worktree_folder_problem(&empty.to_string_lossy()).is_some(), "a folder with files");
        assert!(worktree_folder_problem(&empty.join("a.txt").to_string_lossy()).is_some(), "a file");
        assert!(worktree_folder_problem("relative/path").is_some());
        assert!(worktree_folder_problem("").is_some());
    }

    /// A work tree as `git worktree list --porcelain` writes one, for the lists the window reads.
    fn worktree(path: &str, branch: Option<&str>, head: &str) -> git::Worktree {
        git::Worktree { path: PathBuf::from(path), branch: branch.map(str::to_string), head: Some(head.to_string()), ..git::Worktree::default() }
    }

    /// The window's list: what each work tree holds, what it is to the repository, and which of them is the
    /// repository's own — git lists that one first, and it is never one to remove.
    #[test]
    fn the_list_says_what_each_work_tree_holds() {
        let text = "worktree /w/shop\nHEAD 4d15a3f9c8b7a6e5d4c3b2a109876543210fedcb\nbranch refs/heads/main\n\n\
worktree /w/shop-cart\nHEAD 9e8d7c6b5a4f3e2d1c0b9a8f7e6d5c4b3a291807\nbranch refs/heads/feature/cart\n\n\
worktree /w/detached\nHEAD 1122334455667788\ndetached\n\n\
worktree /w/locked\nHEAD 1122334455667788\nbranch refs/heads/fix\nlocked in use by another\n\n\
worktree /w/held\nHEAD 1122334455667788\nbranch refs/heads/held\nlocked\n\n\
worktree /w/gone\nHEAD 1122334455667788\nbranch refs/heads/old\nprunable gitdir file points to non-existent location\n";
        let rows = worktree_rows(&git::parse_worktrees(text, |p: &str| PathBuf::from(p)), |path| (path == Path::new("/w/shop-cart")).then_some(7));
        assert_eq!(rows.len(), 6);
        assert!(rows[0].is_main && rows[1..].iter().all(|r| !r.is_main), "the repository's own work tree is git's first");
        assert_eq!(rows[0].project, None);
        assert_eq!(rows[1].project, Some(7), "the project that has its folder, where the app lists one");

        // The branch as people write it, the commit's first seven, and where a HEAD on no branch is.
        assert_eq!(branch_text(&rows[0]), "main");
        assert_eq!(branch_text(&rows[1]), "feature/cart");
        assert_eq!(head_text(&rows[1]), "9e8d7c6");
        assert_eq!(short_hash("4d15a3f9c8b7a6e5"), "4d15a3f");
        assert_eq!(branch_text(&rows[2]), lf!("detached at 1122334", "游离于 1122334"));

        // What each is to the repository, and why git calls it locked or prunable, in git's own words.
        assert_eq!(state_text(&rows[0]), l("Main work tree", "主 worktree"));
        assert_eq!(state_text(&rows[1]), l("Linked work tree", "链接的 worktree"));
        assert_eq!(state_text(&rows[3]), format!("{} · {}", l("Linked work tree", "链接的 worktree"), lf!("locked: in use by another", "已锁定：in use by another")));
        assert_eq!(state_text(&rows[4]), format!("{} · {}", l("Linked work tree", "链接的 worktree"), l("locked", "已锁定")), "locked with no reason");
        assert_eq!(
            state_text(&rows[5]),
            format!(
                "{} · {}",
                l("Linked work tree", "链接的 worktree"),
                lf!("prunable: gitdir file points to non-existent location", "可清理：gitdir file points to non-existent location")
            )
        );

        // A bare repository has nothing checked out, and says so once.
        let bare = worktree_rows(&[git::Worktree { is_bare: true, ..worktree("/w/bare.git", None, "") }], |_| None);
        assert_eq!(branch_text(&bare[0]), "");
        assert_eq!(head_text(&bare[0]), "");
        assert_eq!(state_text(&bare[0]), l("bare repository", "裸仓库"));
    }

    /// Which buttons a row allows: the repository's own work tree is never one to remove, a work tree whose folder went
    /// is Prune's, a bare repository is nothing to open, and one the app does not list has no project to take with it.
    #[test]
    fn the_buttons_a_row_allows() {
        let list = [worktree("/w/shop", Some("refs/heads/main"), "4d15a3f"), worktree("/w/shop-cart", Some("refs/heads/cart"), "9e8d7c6")];
        let listed = |path: &Path| (path != Path::new("/w/shop")).then_some(3);
        let rows = worktree_rows(&list, listed);
        let window = |selected| WorktreesWindow { rows: rows.clone(), selected, local: true, ..Default::default() };
        assert_eq!(window(0).actions(), WorktreeActions { remove: false, prune: false, open: true }, "the repository's own");
        assert_eq!(window(1).actions(), WorktreeActions { remove: true, prune: false, open: true });
        // Nothing picked: an empty list, or a pick past its end.
        assert_eq!(WorktreesWindow { local: true, ..Default::default() }.actions(), WorktreeActions::default());
        assert_eq!(WorktreesWindow { rows: rows.clone(), selected: 9, local: true, ..Default::default() }.actions(), WorktreeActions::default());
        // A repository on another computer: git here is given a path, which would be this computer's.
        assert!(!WorktreesWindow { rows: rows.clone(), selected: 1, ..Default::default() }.actions().remove);

        // One the app does not list in the projects: Remove has nothing to take out with it.
        let alone = worktree_rows(&list, |_| None);
        assert!(!WorktreesWindow { rows: alone, selected: 1, local: true, ..Default::default() }.actions().remove);

        // With one whose folder is gone: Prune is on for every row, and that row is neither to remove nor to open.
        let messy = worktree_rows(
            &[list[0].clone(), git::Worktree { is_prunable: true, ..list[1].clone() }],
            |path| (path != Path::new("/w/shop")).then_some(3),
        );
        assert!(WorktreesWindow { rows: messy.clone(), selected: 0, local: true, ..Default::default() }.actions().prune);
        assert_eq!(
            WorktreesWindow { rows: messy, selected: 1, local: true, ..Default::default() }.actions(),
            WorktreeActions { remove: false, prune: true, open: false }
        );

        // A bare repository: nothing to open, nothing to remove.
        let bare = worktree_rows(&[git::Worktree { is_bare: true, ..list[0].clone() }], |_| Some(1));
        assert_eq!(
            WorktreesWindow { rows: bare, selected: 0, local: true, ..Default::default() }.actions(),
            WorktreeActions { remove: false, prune: false, open: false }
        );
    }

    /// A folder under the home folder is written with `~`, as the window has it; one elsewhere is written whole.
    #[test]
    fn a_folder_under_home_is_shortened() {
        let home = home_dir();
        let shown = path_text(&home.join("work").join("shop"));
        assert!(shown.starts_with('~') && shown.ends_with("shop"), "{shown}");
        assert!(!shown.contains(&home.to_string_lossy().into_owned()), "the home folder is not written out: {shown}");
        let elsewhere = if cfg!(windows) { PathBuf::from("D:/repos/shop") } else { PathBuf::from("/repos/shop") };
        assert_eq!(path_text(&elsewhere), elsewhere.to_string_lossy());
    }

    /// Ticks the app until git's answer has landed, as the other tests that wait on a job do.
    fn settle(app: &mut App, what: &str, done: impl Fn(&App) -> bool) {
        for _ in crate::patience() {
            app.tick();
            app.drain_events();
            if done(app) {
                return;
            }
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        panic!(
            "timed out: {what} (projects {}, window {:?})",
            app.projects.len(),
            app.worktrees_window.as_ref().map(|w| (w.loading, w.rows.len()))
        );
    }

    /// A repository `shop` in `dir` with a commit of one file, and a work tree of it `shop-cart` beside it.
    fn a_repository_with_a_work_tree(dir: &Path) -> (PathBuf, PathBuf) {
        let shop = dir.join("shop");
        std::fs::create_dir(&shop).unwrap();
        let run = |at: &Path, args: &[&str]| {
            let identity = ["-c", "user.name=Test Author", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"];
            git::cmd(at, identity.iter().copied().chain(args.iter().copied())).run().unwrap();
        };
        run(&shop, &["init", "-q", "-b", "main"]);
        std::fs::write(shop.join("a.txt"), "one\n").unwrap();
        run(&shop, &["add", "-A"]);
        run(&shop, &["commit", "-q", "-m", "Start"]);
        run(&shop, &["worktree", "add", "-q", "-b", "cart", "../shop-cart"]);
        (shop, dir.join("shop-cart"))
    }

    /// The window on a repository here: git's own list, the project that owns each folder, the buttons each row
    /// allows — then the same list after a work tree's folder was deleted by hand, and pruned.
    #[test]
    fn the_window_lists_a_repository_work_trees() {
        if !git::is_available() {
            return;
        }
        let folder = tempfile::tempdir().unwrap();
        // Resolved, and without the `\\?\` Windows prefixes a canonical path there: git writes neither in its list,
        // and the folders are compared as they are written.
        let dir = PathBuf::from(folder.path().canonicalize().unwrap().to_string_lossy().trim_start_matches(r"\\?\").to_string());
        let (shop, cart) = a_repository_with_a_work_tree(&dir);

        let mut app = App::new(crate::app::settings::Settings::load(&dir.join("settings.ini")));
        let main = app.install(shop.clone());
        app.select(main);
        app.sync_worktrees(main, true);
        settle(&mut app, "the work tree listed under its repository", |a| a.projects.len() == 2);
        app.show_worktrees(main);
        settle(&mut app, "the window's list", |a| a.worktrees_window.as_ref().is_some_and(|w| !w.loading && w.rows.len() == 2));

        let beside = app.projects.iter().find(|p| p.worktree_of == Some(main)).map(|p| p.id);
        let window = app.worktrees_window.as_ref().unwrap();
        assert!(window.rows[0].is_main && !window.rows[1].is_main);
        assert_eq!((branch_text(&window.rows[0]), branch_text(&window.rows[1])), ("main".into(), "cart".into()));
        assert_eq!(window.rows[0].project, Some(main));
        assert_eq!(window.rows[1].project, beside, "the project of the folder beside the repository");
        assert_eq!(head_text(&window.rows[0]).len(), 7);

        // The repository's own work tree cannot be removed; the one beside it can, and nothing is prunable yet.
        app.pick_worktree(0);
        assert_eq!(app.worktrees_window.as_ref().unwrap().actions(), WorktreeActions { remove: false, prune: false, open: true });
        app.step_worktree(1);
        assert_eq!(app.worktrees_window.as_ref().unwrap().actions(), WorktreeActions { remove: true, prune: false, open: true });

        // Its folder deleted by hand: git calls it prunable, the list follows, and Prune drops what is left of it.
        // The window's app lists that folder as a project and so watches it; Windows will not let a watched folder be
        // deleted, and the watch takes a moment to go. The folder is still deleted behind the app's back, as a person
        // could find it after moving the folder away.
        for p in app.projects.iter_mut().filter(|p| p.url == cart) {
            p.stop_watching();
        }
        let mut failed = None;
        for _ in 0..50 {
            match std::fs::remove_dir_all(&cart) {
                Ok(()) => { failed = None; break; }
                Err(error) => { failed = Some(error); std::thread::sleep(std::time::Duration::from_millis(20)); }
            }
        }
        assert!(failed.is_none(), "the folder goes: {failed:?}");
        app.reload_worktrees();
        settle(&mut app, "the work tree whose folder went", |a| {
            a.worktrees_window.as_ref().is_some_and(|w| !w.loading && w.rows.len() == 2 && w.rows[1].worktree.is_prunable)
        });
        assert_eq!(app.worktrees_window.as_ref().unwrap().actions(), WorktreeActions { remove: false, prune: true, open: false });
        app.worktree_prune();
        settle(&mut app, "the list after pruning", |a| a.worktrees_window.as_ref().is_some_and(|w| !w.loading && w.rows.len() == 1));
        assert_eq!(state_text(&app.worktrees_window.as_ref().unwrap().rows[0]), l("Main work tree", "主 worktree"));
    }

    /// Remove, from the window: it asks first, and git is asked in the repository's own work tree rather than in the
    /// folder being deleted. The work tree's list and the projects follow it out.
    #[test]
    fn removing_a_work_tree_from_the_window_asks_first() {
        if !git::is_available() {
            return;
        }
        let folder = tempfile::tempdir().unwrap();
        // Resolved, and without the `\\?\` Windows prefixes a canonical path there: git writes neither in its list,
        // and the folders are compared as they are written.
        let dir = PathBuf::from(folder.path().canonicalize().unwrap().to_string_lossy().trim_start_matches(r"\\?\").to_string());
        let (shop, cart) = a_repository_with_a_work_tree(&dir);

        // The work tree's folder added on its own, and the window opened on it: its repository is not among the
        // projects, so the list knows the repository's own work tree by git alone.
        let mut app = App::new(crate::app::settings::Settings::load(&dir.join("settings.ini")));
        let linked = app.install(cart.clone());
        app.select(linked);
        app.show_worktrees(linked);
        settle(&mut app, "the window's list", |a| a.worktrees_window.as_ref().is_some_and(|w| !w.loading && w.rows.len() == 2));
        app.pick_worktree(1);
        assert_eq!(app.worktrees_window.as_ref().unwrap().actions(), WorktreeActions { remove: true, prune: false, open: true });
        app.worktree_remove();
        assert!(app.dialog.is_some(), "it asks first");
        assert!(cart.exists(), "nothing of it goes before the answer");

        app.answer_dialog(true);
        settle(&mut app, "the work tree gone", |a| a.worktrees_window.is_none() && a.projects.is_empty());
        assert!(!cart.exists(), "its folder is deleted");
        assert!(shop.join("a.txt").exists(), "the repository stays");
    }

    /// Repositories "on another computer" (folders here, reached through a local shell in the place of ssh) and an app
    /// that lists them (#166).
    #[cfg(unix)]
    mod there {
        use super::super::super::settings::Settings;
        use super::super::super::{App, ProjectId};
        use crate::core::{git, ssh};
        use std::path::{Path, PathBuf};
        use std::time::Duration;

        fn git(dir: &Path, args: &[&str]) {
            let config = ["-c", "user.name=Test Author", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"];
            git::cmd(dir, config.iter().copied().chain(args.iter().copied())).run().unwrap();
        }

        fn there(path: &Path) -> PathBuf {
            ssh::Location { target: ssh::Target::parse("test@stand-in").unwrap(), path: path.to_string_lossy().into_owned() }.to_path()
        }

        /// A repository `shop` in `dir`, whose commit has a file, and an app without projects.
        fn start(dir: &Path) -> (PathBuf, App) {
            crate::app::ssh_projects::stand_in();
            let shop = dir.join("shop");
            std::fs::create_dir(&shop).unwrap();
            git(&shop, &["init", "-q", "-b", "main"]);
            std::fs::write(shop.join("a.txt"), "one\n").unwrap();
            git(&shop, &["add", "-A"]);
            git(&shop, &["commit", "-q", "-m", "Start"]);
            (shop, App::new(Settings::load(&dir.join("settings.ini"))))
        }

        fn add(app: &mut App, path: &Path) -> ProjectId {
            let id = app.install(there(path));
            app.select(id);
            id
        }

        fn wait(app: &mut App, what: &str, done: impl Fn(&App) -> bool) {
            for _ in crate::patience() {
                app.tick();
                app.drain_events();
                if done(app) {
                    return;
                }
                std::thread::sleep(Duration::from_millis(5));
            }
            let listed: Vec<String> = app.projects.iter().map(|p| format!("{} of {:?} {:?}", p.url.display(), p.worktree_of, p.error_message)).collect();
            panic!("timed out: {what}; {listed:?}");
        }

        /// The listed projects: their folder's path below `dir`, and whether git listed them.
        fn listed(app: &App, dir: &Path) -> Vec<(String, bool)> {
            let path = |p: &Path| ssh::location(p).unwrap().path.strip_prefix(&format!("{}/", dir.display())).unwrap().to_string();
            app.projects.iter().map(|p| (path(&p.url), p.is_derived)).collect()
        }

        #[test]
        fn work_trees_there_are_listed_as_those_here() {
            let folder = tempfile::tempdir().unwrap();
            let dir = folder.path().canonicalize().unwrap();
            let (shop, mut app) = start(&dir);
            git(&shop, &["worktree", "add", "-q", "-b", "fix", "../.worktrees/fix/shop"]);
            let main = add(&mut app, &shop);
            wait(&mut app, "the one there is", |a| a.projects.len() == 2 && a.projects[1].has_loaded);
            let fix = app.projects[1].id;
            assert_eq!(listed(&app, &dir), [("shop".into(), false), (".worktrees/fix/shop".into(), true)]);
            assert_eq!((app.projects[1].worktree_of, app.projects[1].status.branch.as_deref()), (Some(main), Some("fix")));
            assert_eq!(app.settings.projects, [there(&shop)], "not one the user added");

            // Its changes count, and it can be selected, as one here.
            std::fs::write(dir.join(".worktrees/fix/shop/a.txt"), "two\n").unwrap();
            app.select(fix);
            wait(&mut app, "its change", |a| a.projects[1].status.changes.len() == 1);
            assert_eq!(app.projects[0].status.changes.len(), 0);

            // One made there meanwhile comes at the next look, with no Refresh asked for; a folder deleted goes.
            wait(&mut app, "the last look", |a| a.projects.iter().all(|p| !p.is_being_read()));
            git(&shop, &["worktree", "add", "-q", "-b", "cart", "../cart"]);
            app.project_mut(main).unwrap().poll_soon();
            wait(&mut app, "the new one", |a| a.projects.len() == 3);
            assert_eq!(listed(&app, &dir)[2], ("cart".into(), true));
            std::fs::remove_dir_all(dir.join(".worktrees")).unwrap();
            app.project_mut(main).unwrap().refresh();
            wait(&mut app, "the deleted one gone", |a| a.projects.len() == 2);
            assert_eq!(listed(&app, &dir), [("shop".into(), false), ("cart".into(), true)]);
            assert_eq!(app.selected, Some(main), "back to its repository");

            // Removed the way git does it, the last one goes too.
            git(&shop, &["worktree", "remove", "../cart"]);
            app.project_mut(main).unwrap().refresh();
            wait(&mut app, "the last one gone", |a| a.projects.len() == 1);
        }

        /// One the user added stays theirs and goes under its repository, whichever of the two came first.
        #[test]
        fn a_work_tree_there_added_by_hand_goes_under_its_repository() {
            let folder = tempfile::tempdir().unwrap();
            let dir = folder.path().canonicalize().unwrap();
            let (shop, mut app) = start(&dir);
            git(&shop, &["worktree", "add", "-q", "-b", "fix", "../fix"]);
            let fix = add(&mut app, &dir.join("fix"));
            wait(&mut app, "the work tree on its own", |a| a.projects[0].worktrees_stamp.is_some() && !a.jobs.busy());
            assert_eq!((app.projects.len(), app.projects[0].worktree_of), (1, None), "its repository is not listed");
            let main = add(&mut app, &shop);
            wait(&mut app, "its repository", |a| a.project(fix).unwrap().worktree_of == Some(main));
            assert_eq!(listed(&app, &dir), [("fix".into(), false), ("shop".into(), false)]);

            // Made and added between two looks at the repository: asked for itself, it finds its place.
            git(&shop, &["worktree", "add", "-q", "-b", "cart", "../cart"]);
            app.project_mut(main).unwrap().stop_watching();
            let cart = add(&mut app, &dir.join("cart"));
            wait(&mut app, "the new one", |a| a.project(cart).unwrap().worktree_of == Some(main));
            assert!(!app.project(cart).unwrap().is_derived);

            // One git listed, then typed as an address: kept in the user's list from then on.
            git(&shop, &["worktree", "add", "-q", "-b", "search", "../search"]);
            app.project_mut(main).unwrap().refresh();
            wait(&mut app, "the one git lists", |a| a.projects.len() == 4);
            assert!(app.projects[3].is_derived && !app.settings.projects.contains(&there(&dir.join("search"))));
            app.add_ssh_project(&format!("test@stand-in:{}", dir.join("search").display()));
            wait(&mut app, "the user's own", |a| !a.projects[3].is_derived);
            assert_eq!((app.projects.len(), app.selected), (4, Some(app.projects[3].id)));
            assert!(app.settings.projects.contains(&there(&dir.join("search"))));
        }

        /// A branch checked out in a work tree there that is not listed (yet): added and shown, as the toast says.
        #[test]
        fn a_branch_checked_out_there_opens_its_work_tree() {
            let folder = tempfile::tempdir().unwrap();
            let dir = folder.path().canonicalize().unwrap();
            let (shop, mut app) = start(&dir);
            let main = add(&mut app, &shop);
            wait(&mut app, "the repository", |a| a.projects[0].worktrees_stamp.is_some());
            git(&shop, &["worktree", "add", "-q", "-b", "fix", "../fix"]);
            app.project_mut(main).unwrap().stop_watching();
            let branch = crate::core::history::refs(&shop).unwrap().into_iter().find(|r| r.short_name == "fix").unwrap();
            app.checkout(branch.clone(), main);
            wait(&mut app, "its work tree", |a| a.projects.len() == 2 && a.projects[1].worktree_of == Some(main));
            assert_eq!(app.selected, Some(app.projects[1].id));
            assert_eq!(app.projects[1].url, there(&dir.join("fix")));
            // Listed: the same one again.
            app.select(main);
            app.checkout(branch, main);
            wait(&mut app, "the same one", |a| a.selected == Some(a.projects[1].id));
            assert_eq!(app.projects.len(), 2);
        }

        /// The work tree selected at the last launch is selected again once it is listed, unless something was picked
        /// in the meantime: another computer takes its time.
        #[test]
        fn the_one_selected_last_time_comes_back_unless_another_was_picked() {
            for picked in [false, true] {
                let folder = tempfile::tempdir().unwrap();
                let dir = folder.path().canonicalize().unwrap();
                let (shop, mut app) = start(&dir);
                git(&shop, &["worktree", "add", "-q", "-b", "fix", "../fix"]);
                let main = app.install(there(&shop));
                app.selected = Some(main);
                app.awaited_selection = Some(there(&dir.join("fix")));
                if picked {
                    app.select(main);
                } else {
                    app.project_mut(main).unwrap().refresh();
                }
                wait(&mut app, "the work tree", |a| a.projects.len() == 2);
                let expected = if picked { main } else { app.projects[1].id };
                assert_eq!(app.selected, Some(expected), "picked: {picked}");
            }
        }
    }
}
