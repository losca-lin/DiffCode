//! The numbers behind the file tree's details column: how big a file is, when it was last written, and when git last
//! committed it.
//!
//! Building rows never waits for the disk or git: `fill` puts on them what has been read, and asks for the rest on
//! threads of their own, which wake the window once when something new came of it.
//!
//! Two things keep the numbers true:
//! - `changed` reads again whatever is known of the files a refresh names. The old numbers stay until the new ones are
//!   there, so nothing blinks; one that changes while it is being read is read once more after that.
//! - a file that cannot be read (deleted in the work tree) is remembered as such, and asked for again only once it
//!   changes.

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use super::file_tree::{TreeDetail, TreeRow};
use crate::core::git::{self, FileChange};
use crate::core::util::local_time;
use crate::platform::Waker;

type Facts = (u64, SystemTime);

/// What is known of one repository. Paths are relative to it.
#[derive(Default)]
struct Repository {
    /// A file that was asked for and could not be read has `None`.
    facts: HashMap<String, Option<Facts>>,
    reading: HashSet<String>,
    /// Files that changed while they were being read.
    again: HashSet<String>,
    /// Path → its last commit; `None` until git's log has been read.
    commits: Option<Arc<HashMap<String, SystemTime>>>,
    walking: bool,
    /// HEAD moved while git's log was being read.
    walks_again: bool,
    version: u64,
    /// Whether a file watcher is running for this repository: without one, nothing can tell an ignored file changed.
    watched: bool,
}

/// By the repository's folder.
static REPOSITORIES: Mutex<Option<HashMap<PathBuf, Repository>>> = Mutex::new(None);

fn lock() -> MutexGuard<'static, Option<HashMap<PathBuf, Repository>>> {
    REPOSITORIES.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Seconds since 1970, as the date formatter counts.
fn seconds(time: SystemTime) -> i64 {
    time.duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs() as i64)
}

/// A size as the tree writes it: "820 B", "13.2 KB", "7.0 MB".
pub fn size_text(bytes: u64) -> String {
    const UNITS: [&str; 5] = ["B", "KB", "MB", "GB", "TB"];
    let mut value = bytes as f64;
    let mut unit = 0;
    while value >= 1000.0 && unit < UNITS.len() - 1 {
        value /= 1024.0;
        unit += 1;
    }
    // A tenth of a unit while the numbers are small: "13.2 KB", not "13 KB"; whole numbers when they are not.
    if unit > 0 && value < 100.0 {
        format!("{value:.1} {}", UNITS[unit])
    } else {
        format!("{} {}", value.round() as u64, UNITS[unit])
    }
}

/// A moment as the tree writes it: "2024/10/23 15:14", in local time.
pub fn date_text(time: SystemTime) -> String {
    let t = local_time(seconds(time));
    format!("{:04}/{:02}/{:02} {:02}:{:02}", t.year, t.month, t.day, t.hour, t.minute)
}

// MARK: For the rows

/// Puts what has been read on the rows of files, and asks for what has not. Ignored files get a size and a write time
/// too — they are files on this disk like any other — but never a commit time: git does not track them, so there is
/// none to show.
pub fn fill(rows: &mut [TreeRow], root: &Path, waker: Option<Waker>) {
    let mut missing = Vec::new();
    {
        let guard = lock();
        let known = guard.as_ref().and_then(|all| all.get(root));
        // Ignored files get their numbers whether or not a watcher runs: a repository looked at by polling is read again
        // on every poll (`forget`), so these are as fresh there as anything else in the list.
        for row in rows.iter_mut().filter(|r| !r.is_directory) {
            match known.and_then(|k| k.facts.get(&row.path)) {
                Some(Some((size, modified))) => {
                    let committed = known.and_then(|k| k.commits.as_ref()).and_then(|dates| dates.get(&row.path).copied());
                    row.detail = Some(TreeDetail { size: *size, modified: *modified, committed });
                }
                Some(None) => {}
                None => missing.push(row.path.clone()),
            }
        }
    }
    request(missing, root, waker);
}

/// Whether a watcher runs for this repository: it is the only way an ignored file's numbers can be kept true.
pub fn set_watched(root: &Path, watched: bool) {
    let mut guard = lock();
    let all = guard.get_or_insert_default();
    all.entry(root.to_path_buf()).or_default().watched = watched;
}

/// How many times there was something new of a repository: its rows are built again when it moves.
pub fn version(root: &Path) -> u64 {
    lock().as_ref().and_then(|all| all.get(root)).map_or(0, |r| r.version)
}

/// Reads whatever of `paths` is neither known nor being read and, once per repository, its commit times.
fn request(paths: Vec<String>, root: &Path, waker: Option<Waker>) {
    let (unread, walks) = {
        let mut guard = lock();
        let all = guard.get_or_insert_default();
        if paths.is_empty() && all.get(root).is_some_and(|r| r.walking || r.commits.is_some()) {
            return;
        }
        let repository = all.entry(root.to_path_buf()).or_default();
        let unread: Vec<String> =
            paths.into_iter().filter(|p| !repository.facts.contains_key(p) && repository.reading.insert(p.clone())).collect();
        let walks = repository.commits.is_none() && !repository.walking;
        repository.walking |= walks;
        (unread, walks)
    };
    read(unread, root, waker.clone());
    if walks {
        walk(root, waker);
    }
}

// MARK: Following the repository

/// A refresh found these files changed, or no longer changed: what is known of them is read again, whether or not git's
/// status is another one, since a file can be saved twice and be "modified, one line" both times. With HEAD moved (a
/// commit, a pull, a checkout) any file may be another one, and the commit times are.
pub fn changed<'a>(changes: impl Iterator<Item = &'a FileChange>, head_moved: bool, root: &Path, waker: Option<Waker>) {
    let paths: HashSet<String> = changes.map(|c| c.path.clone()).collect();
    invalidate(paths, head_moved, root, waker);
}

/// The files a change named, by path relative to the repository. What the file watcher reports, so a file git ignores —
/// which never turns up in a status — gets its numbers read again too.
pub fn paths_changed(paths: impl IntoIterator<Item = String>, root: &Path, waker: Option<Waker>) {
    let paths: Vec<String> = paths.into_iter().collect();
    // A build can name tens of thousands of files in one go: past a certain size the list is not worth filtering, and
    // forgetting what is known costs one re-read of the rows on screen.
    if paths.len() > 2_000 {
        forget(root);
        if let Some(wake) = waker {
            wake();
        }
        return;
    }
    invalidate(paths.into_iter().collect(), false, root, waker);
}

/// Everything the column holds for one repository may be old: the watcher knows that files of the working tree changed,
/// not which ones. What is on screen is read again — the ignored files among them, which no status ever names.
pub fn reread_known(root: &Path, waker: Option<Waker>) {
    invalidate(HashSet::new(), true, root, waker);
}

/// Drops the numbers of these paths, and asks for them again — each only if it was read before, so a build writing
/// thousands of files into `target/` costs a set lookup each and nothing more.
fn invalidate(paths: HashSet<String>, head_moved: bool, root: &Path, waker: Option<Waker>) {
    let (unread, walks) = {
        let mut guard = lock();
        let Some(repository) = guard.as_mut().and_then(|all| all.get_mut(root)) else { return };
        let paths: HashSet<String> = if head_moved {
            repository.facts.keys().chain(&repository.reading).cloned().collect()
        } else {
            paths
        };
        let mut unread = Vec::new();
        for path in paths {
            if repository.reading.contains(&path) {
                repository.again.insert(path);
            } else if repository.facts.contains_key(&path) {
                repository.reading.insert(path.clone());
                unread.push(path);
            }
        }
        let mut walks = false;
        if head_moved {
            if repository.walking {
                repository.walks_again = true;
            } else if repository.commits.is_some() {
                repository.walking = true;
                walks = true;
            }
        }
        (unread, walks)
    };
    read(unread, root, waker.clone());
    if walks {
        walk(root, waker);
    }
}

/// Lets go of all that is known of a repository: the column was switched off, or the project removed.
pub fn forget(root: &Path) {
    if let Some(all) = lock().as_mut() {
        all.remove(root);
    }
}

// MARK: Reading

fn wake(waker: &Option<Waker>) {
    if let Some(wake) = waker {
        wake();
    }
}

fn read(paths: Vec<String>, root: &Path, waker: Option<Waker>) {
    if paths.is_empty() {
        return;
    }
    let root = root.to_path_buf();
    std::thread::spawn(move || {
        let mut unread = paths;
        while !unread.is_empty() {
            let facts = unread.into_iter().map(|path| (facts_of(&root.join(&path)), path)).collect();
            let (again, is_news) = keep_facts(facts, &root);
            if is_news {
                wake(&waker);
            }
            unread = again;
        }
    });
}

fn facts_of(path: &Path) -> Option<Facts> {
    // A folder here is a submodule. A link is as big as what it says, not as what it points to.
    let metadata = std::fs::symlink_metadata(path).ok().filter(|m| !m.is_dir())?;
    Some((metadata.len(), metadata.modified().ok()?))
}

/// Keeps what was read; returns the files that changed meanwhile, to be read once more, and whether anything is new.
fn keep_facts(read: Vec<(Option<Facts>, String)>, root: &Path) -> (Vec<String>, bool) {
    let mut guard = lock();
    let Some(repository) = guard.as_mut().and_then(|all| all.get_mut(root)) else { return (Vec::new(), false) };
    let mut unread = Vec::new();
    let mut is_news = false;
    for (facts, path) in read {
        if repository.again.remove(&path) {
            unread.push(path.clone());
        } else {
            repository.reading.remove(&path);
        }
        if repository.facts.get(&path) != Some(&facts) {
            is_news = true;
            repository.facts.insert(path, facts);
        }
    }
    repository.version += u64::from(is_news);
    (unread, is_news)
}

fn walk(root: &Path, waker: Option<Waker>) {
    let root = root.to_path_buf();
    std::thread::spawn(move || loop {
        let (again, is_news) = keep_commits(commit_dates(&root), &root);
        if is_news {
            wake(&waker);
        }
        if !again {
            return;
        }
    });
}

/// Keeps the commit times; returns whether HEAD moved meanwhile, so git's log is read once more, and whether they are new.
fn keep_commits(commits: HashMap<String, SystemTime>, root: &Path) -> (bool, bool) {
    let mut guard = lock();
    let Some(repository) = guard.as_mut().and_then(|all| all.get_mut(root)) else { return (false, false) };
    let is_news = repository.commits.as_deref() != Some(&commits);
    if is_news {
        repository.commits = Some(Arc::new(commits));
        repository.version += 1;
    }
    repository.walking = std::mem::take(&mut repository.walks_again);
    (repository.walking, is_news)
}

/// One walk of git's log for the whole repository: newest commit first, so the first time a path is seen is its last.
fn commit_dates(root: &Path) -> HashMap<String, SystemTime> {
    let mut dates = HashMap::new();
    let args = ["-c", "core.quotepath=false", "log", "--no-renames", "--name-only", "--format=@@%ct", "-n", "3000"];
    let Ok(text) = git::run_string(root, args) else { return dates };
    if text.len() > 24_000_000 {
        return dates;
    }
    let mut current = UNIX_EPOCH;
    for line in text.lines().filter(|line| !line.is_empty()) {
        if let Some(at) = line.strip_prefix("@@").and_then(|s| s.parse().ok()) {
            current = UNIX_EPOCH + Duration::from_secs(at);
        } else if !dates.contains_key(line) {
            dates.insert(line.to_string(), current);
        }
    }
    dates
}

/// How many of the details fit beside a name that keeps `name_room` of the row: 2 for the size, the write time and the
/// commit's date; 1 for the size and the write time; 0 for the size alone. `available` is what the row has, left of the
/// change's mark.
///
/// A file with no commit has one date, and it is the one that matters — a build's long jar name is exactly that case, so
/// the name gives way and the write time stays.
pub fn columns_fitting(available: f32, date: f32, gap: f32, size: f32, name_room: f32, has_commit: bool) -> u8 {
    if !has_commit {
        return if available >= size + date + gap + name_room.min(20.0) { 1 } else { 0 };
    }
    let spare = available - size - name_room;
    if spare >= 2.0 * (date + gap) {
        2
    } else if spare >= date + gap {
        1
    } else {
        0
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::app::jobs::Jobs;
    use crate::app::project::Project;
    use crate::core::git::ChangeKind;
    use std::time::Instant;

    fn row(path: &str) -> TreeRow {
        let id = TreeRow::file_id(path);
        let (path, name) = (path.to_string(), path.to_string());
        TreeRow { id, path, name, depth: 0, is_directory: false, expanded: false, change: None, changed_below: 0, positions: Vec::new(), ignored: false, detail: None }
    }

    /// What the rows of these files show right now. Asks for what is missing, as drawing them does.
    fn shown(paths: &[&str], root: &Path) -> Vec<Option<TreeDetail>> {
        let mut rows: Vec<TreeRow> = paths.iter().map(|p| row(p)).collect();
        fill(&mut rows, root, None);
        rows.into_iter().map(|r| r.detail).collect()
    }

    fn size(path: &str, root: &Path) -> Option<u64> {
        shown(&[path], root)[0].map(|d| d.size)
    }

    fn wait(what: &str, mut is_there: impl FnMut() -> bool) {
        let start = Instant::now();
        while !is_there() {
            assert!(start.elapsed() < crate::PATIENCE, "waited in vain for {what}");
            std::thread::sleep(Duration::from_millis(5));
        }
    }

    fn git(root: &Path, args: &[&str]) {
        let who = ["-c", "user.name=Test Author", "-c", "user.email=test@example.com", "-c", "core.autocrlf=false"];
        git::run_string(root, who.iter().chain(args).copied()).unwrap();
    }

    fn commit(root: &Path) {
        git(root, &["add", "-A"]);
        git(root, &["commit", "-q", "-m", "Work"]);
    }

    fn changes(path: &str) -> [FileChange; 1] {
        [FileChange::new(path, None, ChangeKind::Modified)]
    }

    #[test]
    fn sizes_and_dates_are_written_compactly() {
        let sizes = [0, 820, 13_540, 7 << 20, 250 << 20].map(size_text);
        assert_eq!(sizes, ["0 B", "820 B", "13.2 KB", "7.0 MB", "250 MB"]);
        let text = date_text(UNIX_EPOCH + Duration::from_secs(1_709_629_440)); // 2024/03/05 09:04 in Greenwich
        assert!(text.starts_with("2024/03/0") && text.len() == "2024/03/05 09:04".len(), "{text}");
    }

    /// Drawing only asks; the numbers come from threads, which wake the window.
    #[test]
    fn the_numbers_arrive_from_threads() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        git(root, &["init", "-q", "-b", "main"]);
        std::fs::write(root.join("HELP.md"), "# help\n").unwrap();
        commit(root);
        std::fs::write(root.join("new.txt"), "new\n").unwrap();
        std::fs::write(root.join("debug.log"), "log\n").unwrap();
        let (sender, woken) = std::sync::mpsc::channel();
        let sender = Mutex::new(sender);
        let waker: Waker = Arc::new(move || {
            let _ = sender.lock().unwrap().send(());
        });
        set_watched(root, true);
        let mut rows = vec![row("HELP.md"), row("new.txt"), TreeRow { ignored: true, ..row("debug.log") }];
        fill(&mut rows, root, Some(waker.clone()));
        assert!(rows.iter().all(|r| r.detail.is_none()), "nothing is read while rows are made");
        while rows[0].detail.is_none_or(|d| d.committed.is_none()) || rows[1].detail.is_none() {
            woken.recv_timeout(crate::PATIENCE).expect("woken when there is something new");
            fill(&mut rows, root, Some(waker.clone()));
        }
        assert_eq!([0, 1].map(|i| rows[i].detail.unwrap().size), [7, 4]);
        assert!(rows[1].detail.unwrap().committed.is_none(), "not committed yet");
        assert_eq!(rows[2].detail.map(|d| d.size), Some(4), "an ignored file has a size like any other");
        assert!(rows[2].detail.unwrap().committed.is_none(), "git tracks no commit time for an ignored file");
        fill(&mut rows, root, Some(waker));
        assert!(woken.recv_timeout(Duration::from_millis(100)).is_err(), "all there: no more frames");
    }

    /// An ignored file is named by no status, so the watcher's word is what keeps its numbers true.
    #[test]
    fn an_ignored_file_is_read_again_when_the_watcher_says_it_changed() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        std::fs::write(root.join("debug.log"), "one\n").unwrap();
        set_watched(root, true);
        let mut rows = vec![TreeRow { ignored: true, ..row("debug.log") }];
        fill(&mut rows, root, None);
        let wait_for = |rows: &mut Vec<TreeRow>, size: u64| {
            for _ in 0..200 {
                fill(rows, root, None);
                if rows[0].detail.map(|d| d.size) == Some(size) {
                    return;
                }
                std::thread::sleep(Duration::from_millis(10));
            }
            panic!("the size never became {size}: {:?}", rows[0].detail.map(|d| d.size));
        };
        wait_for(&mut rows, 4);
        std::fs::write(root.join("debug.log"), "a longer line\n").unwrap();
        paths_changed(["debug.log".to_string()], root, None);
        wait_for(&mut rows, 14);
        assert!(rows[0].detail.unwrap().committed.is_none(), "still no commit time");
    }

    /// A file deleted in the work tree is still in the tree: asked for once, not with every row that is drawn.
    #[test]
    fn a_file_that_cannot_be_read_is_asked_for_once_until_it_changes() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        assert_eq!(size("gone.txt", root), None);
        wait("both answers", || version(root) == 2); // the file's, the log's
        assert_eq!(size("gone.txt", root), None);
        std::thread::sleep(Duration::from_millis(100));
        assert_eq!(version(root), 2, "not read again");

        std::fs::write(root.join("gone.txt"), "# back\n").unwrap();
        changed(changes("gone.txt").iter(), false, root, None);
        wait("the file that is back", || size("gone.txt", root) == Some(7));
    }

    /// Something changing while git's log and the files are read must not cost the others their numbers: nothing would
    /// ask for those again.
    #[test]
    fn a_change_while_reading_leaves_the_others_their_numbers() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        git(root, &["init", "-q", "-b", "main"]);
        let names: Vec<String> = (0..300).map(|i| format!("f{i}.txt")).collect();
        for name in &names {
            std::fs::write(root.join(name), "1\n").unwrap();
        }
        commit(root);
        request(names.clone(), root, None);
        std::fs::write(root.join("f0.txt"), "longer\n").unwrap();
        changed(changes("f0.txt").iter(), false, root, None);
        changed([].iter(), true, root, None);
        let names: Vec<&str> = names.iter().map(String::as_str).collect();
        wait("all numbers", || {
            let details = shown(&names, root);
            details[0].is_some_and(|d| d.size == 7) && details[1..].iter().all(|d| d.is_some_and(|d| d.size == 2 && d.committed.is_some()))
        });
    }

    /// The same, step by step: a file and git's log are read once more, and nothing is kept of a repository let go of.
    #[test]
    fn what_changes_while_it_is_read_is_read_again() {
        let root = Path::new("/nowhere/shop");
        {
            let mut guard = lock();
            let repository = guard.get_or_insert_default().entry(root.to_path_buf()).or_default();
            repository.reading.insert("a.txt".into());
            repository.walking = true;
        }
        changed([].iter(), true, root, None);
        let read = || vec![(Some((1, UNIX_EPOCH)), "a.txt".to_string())];
        assert_eq!(keep_facts(read(), root), (vec!["a.txt".to_string()], true));
        assert_eq!(keep_facts(read(), root), (vec![], false));
        assert_eq!(keep_commits(HashMap::new(), root), (true, true));
        assert_eq!(keep_commits(HashMap::new(), root), (false, false));
        forget(root);
        assert_eq!(keep_facts(read(), root), (vec![], false));
        assert_eq!(version(root), 0);
    }

    /// The old numbers stay in place until the new ones have been read, so the column does not blink with every save.
    #[test]
    fn the_old_numbers_stay_until_the_new_ones_are_there() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        std::fs::write(root.join("a.txt"), "one\n").unwrap();
        wait("the first size", || size("a.txt", root) == Some(4));
        std::fs::write(root.join("a.txt"), "one\ntwo\n").unwrap();
        // In both halves of the staging area, so named twice.
        changed(changes("a.txt").iter().chain(&changes("a.txt")), false, root, None);
        assert!(size("a.txt", root).is_some());
        wait("the second size", || size("a.txt", root) == Some(8));
        wait("an end to it", || lock().as_ref().unwrap()[root].reading.is_empty());
        assert!(lock().as_ref().unwrap()[root].again.is_empty());
        forget(root);
        assert_eq!(size("a.txt", root), None);
    }

    /// The whole way, through a project's refreshes: a file saved twice with the same status, rolled back, committed.
    #[test]
    fn a_projects_rows_follow_its_files() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        let write = |name: &str, text: &str| std::fs::write(root.join(name), text).unwrap();
        git(root, &["init", "-q", "-b", "main"]);
        git(root, &["config", "core.autocrlf", "false"]);
        write("a.txt", "one\ntwo\n");
        write("b.txt", "other\n");
        commit(root);
        let mut p = Project::new(1, root.to_path_buf());
        p.shows_file_details = true;
        let refresh = |p: &mut Project| {
            p.refresh();
            settle(p);
        };
        let detail = |p: &Project, name: &str| p.tree_rows().into_iter().find(|r| r.path == name).and_then(|r| r.detail);
        let has = |p: &Project, name: &str, size: u64| detail(p, name).is_some_and(|d| d.size == size);
        refresh(&mut p);
        p.load_tree();
        settle(&mut p);
        wait("the first numbers", || has(&p, "a.txt", 8) && detail(&p, "a.txt").is_some_and(|d| d.committed.is_some()));

        write("a.txt", "one\nTWO\n");
        refresh(&mut p);
        let status = p.status.clone();
        assert_eq!(status.changes.len(), 1);
        write("a.txt", "one\nTWO, and longer\n");
        refresh(&mut p);
        assert!(*p.status == *status, "one line changed, as before");
        wait("the second save", || has(&p, "a.txt", 20));

        git(root, &["checkout", "-q", "--", "a.txt"]);
        refresh(&mut p);
        wait("the rollback", || has(&p, "a.txt", 8));

        // Committed elsewhere: the status names nothing, only HEAD is another one.
        write("b.txt", "other, longer\n");
        commit(root);
        refresh(&mut p);
        wait("the commit", || has(&p, "b.txt", 14));
        assert!(detail(&p, "a.txt").unwrap().committed.is_some());
        p.shows_file_details = false;
        assert!(detail(&p, "a.txt").is_none());
    }

    fn settle(p: &mut Project) {
        wait("the project", || {
            Jobs::run(p, |p| &mut p.jobs);
            !p.jobs.busy()
        });
    }
    /// The jar a build leaves behind has a long name; the columns beside it are what the details are for, so the name is
    /// cut before they go.
    #[test]
    fn a_long_name_keeps_the_write_time() {
        let (date, gap, size, name_room) = (74.0, 7.0, 44.0, 70.0);
        assert_eq!(columns_fitting(470.0, date, gap, size, name_room, true), 2, "room for the name, the size and both dates");
        assert_eq!(columns_fitting(250.0, date, gap, size, name_room, true), 1, "the write time stays, the commit's date goes");
        assert_eq!(columns_fitting(120.0, date, gap, size, name_room, true), 0, "too narrow even for that");
        // A file git ignores has one date, and it is the one that matters: the name is cut instead.
        assert_eq!(columns_fitting(250.0, date, gap, size, name_room, false), 1);
        assert_eq!(columns_fitting(200.0, date, gap, size, name_room, false), 1, "a list 230 wide still says when the jar was written");
        assert_eq!(columns_fitting(100.0, date, gap, size, name_room, false), 0, "nothing fits in that");
    }

}

