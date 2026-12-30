//! The file lists as they are drawn, kept from one frame to the next. A repository can have tens of thousands of new
//! files (#121): sorting them into folders again at every frame would hold the window up for seconds.

use std::collections::HashSet;
use std::ops::{Deref, DerefMut, Range};
use std::sync::atomic::{AtomicU64, Ordering};

use super::change_tree::{self, ChangeRow, ListHeaders};
use super::file_filter::FileFilter;
use super::files_apart::FileList;
use super::fold_all::FoldAll;
use super::project::ProjectId;
use super::App;
use crate::canvas::Inclusion;
use crate::core::apart_kind::ApartKind;
use crate::core::git::FileChange;

/// A value that knows whether it was written to: each write gives it a number no other value has had, so what was
/// worked out from it can be kept for as long as the number stays the same.
#[derive(Clone, Debug)]
pub struct Versioned<T> {
    value: T,
    version: u64,
}

fn next_version() -> u64 {
    static LAST: AtomicU64 = AtomicU64::new(0);
    LAST.fetch_add(1, Ordering::Relaxed) + 1
}

impl<T> Versioned<T> {
    pub fn version(&self) -> u64 {
        self.version
    }
}

impl<T> From<T> for Versioned<T> {
    fn from(value: T) -> Self {
        Versioned { value, version: next_version() }
    }
}

impl<T: Default> Default for Versioned<T> {
    fn default() -> Self {
        T::default().into()
    }
}

impl<T> Deref for Versioned<T> {
    type Target = T;
    fn deref(&self) -> &T {
        &self.value
    }
}

impl<T> DerefMut for Versioned<T> {
    fn deref_mut(&mut self) -> &mut T {
        self.version = next_version();
        &mut self.value
    }
}

/// What a list was made from: while all of it is the same, so are the rows.
#[derive(Clone, Debug, PartialEq)]
pub struct ListingKey {
    pub parts: Vec<ListingPart>,
    pub flat: bool,
    /// Folder tree, one row each, or the repository's modules.
    pub grouping: crate::app::change_tree::Grouping,
    pub filter: FileFilter,
    /// The headers of repositories folded in a group's list (#32).
    pub folded: HashSet<String>,
    /// The headers' words are part of the rows.
    pub chinese: bool,
}

/// One repository's files in a list.
#[derive(Clone, Debug, PartialEq)]
pub struct ListingPart {
    pub project: ProjectId,
    /// Of the value the files are in.
    pub version: u64,
    pub staging: bool,
    pub title: String,
    pub collapsed: HashSet<String>,
    /// The folder the rows start at, "" for the repository's top.
    pub from: String,
    pub only_conflicts: bool,
    /// The marks, while the marked files alone are listed (#221).
    pub marked: Option<u64>,
    pub headers: ListHeaders,
}

/// A list's rows, and which files are under each.
pub struct Listing {
    pub rows: Vec<ChangeRow>,
    pub ids: Vec<String>,
    /// In the order of the key's parts.
    pub files: Vec<FilesByPlace>,
    /// What the button that folds them all does now.
    pub fold_all: Option<FoldAll>,
}

impl Listing {
    pub fn new(rows: Vec<ChangeRow>, files: Vec<FilesByPlace>) -> Self {
        let ids = rows.iter().map(|r| r.id.clone()).collect();
        let fold_all = FoldAll::of(&rows);
        Listing { rows, ids, files, fold_all }
    }
}

impl App {
    // MARK: One of a project's lists

    pub fn files_key(&self, id: ProjectId, list: FileList) -> Option<ListingKey> {
        let p = self.project(id)?;
        let apart = p.apart_in(list);
        let (version, from) = match list {
            FileList::Changes => (p.listed_version(), p.listed_from()),
            FileList::Compared => (p.compared_listed().version(), p.compared_from()),
            FileList::Commit => (p.commit_files.version(), p.commit_files_from()),
        };
        let part = ListingPart {
            project: id,
            version,
            staging: p.staging(),
            title: String::new(),
            headers: apart.headers(),
            collapsed: apart.collapsed,
            from: from.to_string(),
            only_conflicts: list == FileList::Changes && p.shows_only_conflicts(),
            marked: (list != FileList::Commit && p.shows_only_marked()).then(|| p.marks.version()),
        };
        Some(self.key_of_one(part, p.filter_over(list)))
    }

    pub fn files_listing(&self, id: ProjectId, list: FileList, key: &ListingKey) -> Listing {
        let part = &key.parts[0];
        let make = |changes: &[FileChange], split: bool| {
            let rows = change_tree::rows_from(&part.from, changes, key.grouping, &part.collapsed, &key.filter, split, part.headers);
            Listing::new(rows, vec![FilesByPlace::new(changes, &key.filter, split, &part.from, part.headers)])
        };
        match (self.project(id), list) {
            (Some(p), FileList::Changes) => make(&p.shown(), true),
            (Some(p), FileList::Compared) => make(&p.compared_shown(), true),
            (Some(p), FileList::Commit) => make(&p.commit_files, false),
            (None, _) => Listing::new(Vec::new(), Vec::new()),
        }
    }

    // MARK: The files of the commit picked in the Git graph

    /// `is_mixed`: the commit has files to set apart, among others.
    pub(super) fn graph_headers(&self, is_mixed: bool) -> ListHeaders {
        ListHeaders { files_apart: self.settings.files_apart && is_mixed, new_among: false }
    }

    pub fn graph_files_key(&self) -> Option<ListingKey> {
        let g = &self.git_graph;
        let (details, project) = g.details.as_ref().zip(g.project)?;
        let part = ListingPart {
            project,
            version: details.files.version(),
            staging: false,
            title: String::new(),
            collapsed: g.folded.clone(),
            from: String::new(),
            only_conflicts: false,
            marked: None,
            headers: self.graph_headers(details.is_mixed),
        };
        Some(self.key_of_one(part, FileFilter::default()))
    }

    pub fn graph_files_listing(&self, key: &ListingKey) -> Listing {
        let (part, files) = (&key.parts[0], self.git_graph.details.as_ref().map(|d| &d.files[..]).unwrap_or_default());
        Listing::new(change_tree::rows_from("", files, key.grouping, &part.collapsed, &key.filter, false, part.headers), Vec::new())
    }

    // MARK: Two folders

    pub fn folders_key(&self) -> Option<ListingKey> {
        let folders = self.folders.as_ref()?;
        let part = ListingPart {
            project: 0,
            version: folders.outcome.version(),
            staging: false,
            title: String::new(),
            collapsed: folders.folded().clone(),
            from: String::new(),
            only_conflicts: false,
            marked: None,
            headers: ListHeaders::default(),
        };
        Some(self.key_of_one(part, folders.file_filter()))
    }

    pub fn folders_listing(&self, key: &ListingKey) -> Listing {
        let changes = self.folders.as_ref().map(|f| f.changes()).unwrap_or_default();
        Listing::new(change_tree::side_rows(changes, key.flat, &key.parts[0].collapsed, &key.filter), Vec::new())
    }

    fn key_of_one(&self, part: ListingPart, filter: FileFilter) -> ListingKey {
        let grouping = self.settings.grouping;
        ListingKey { parts: vec![part], flat: grouping.is_flat(), grouping, filter, folded: HashSet::new(), chinese: crate::core::lang::is_chinese() }
    }
}

/// The files a list shows, by group and then by path, so that those under a folder are next to each other and found
/// without going through all of them.
pub struct FilesByPlace {
    /// Places in the list of changes this was made from.
    order: Vec<u32>,
    /// The rank of each change's group.
    ranks: Vec<u8>,
}

/// Where a group is in `order`: what is set apart at the end of a list of the staging-area mode right after its other files.
fn rank(group: &str) -> u8 {
    let list = match group.split('.').next() {
        Some("staged" | "c") => 0,
        Some("changes") => 1,
        Some("unversioned") => 2,
        _ => 3,
    };
    let kind = change_tree::apart_kind(group).and_then(|kind| ApartKind::ALL.iter().position(|k| *k == kind));
    list * RANKS_OF_LIST + kind.map_or(0, |place| place as u8 + 1)
}

/// A list has its files, and then those of each kind set apart.
const RANKS_OF_LIST: u8 = ApartKind::ALL.len() as u8 + 1;

impl FilesByPlace {
    /// `split`: the list has its files under group headers, as `change_tree::rows_from` takes it, `from` and `headers` too.
    pub fn new(changes: &[FileChange], filter: &FileFilter, split: bool, from: &str, headers: ListHeaders) -> Self {
        let finder = filter.finder();
        let group = |c: &FileChange| match change_tree::group_of(c, headers) {
            group if split || change_tree::apart_kind(group).is_some() => rank(group),
            _ => rank("c"),
        };
        let ranks: Vec<u8> = changes.iter().map(group).collect();
        let mut order: Vec<u32> = (0..changes.len() as u32).filter(|&i| change_tree::passes(&changes[i as usize], &finder, from)).collect();
        order.sort_by(|&a, &b| (ranks[a as usize], &changes[a as usize].path).cmp(&(ranks[b as usize], &changes[b as usize].path)));
        FilesByPlace { order, ranks }
    }

    /// The files under a folder's or a group's row, or all of them for None (a repository's header).
    fn under(&self, row: Option<&str>, changes: &[FileChange]) -> &[u32] {
        let Some(row) = row else { return &self.order };
        let change = |i: &u32| &changes[*i as usize];
        let within = |first: u8, last: u8| -> Range<usize> {
            let start = self.order.partition_point(|i| self.ranks[*i as usize] < first);
            start..self.order.partition_point(|i| self.ranks[*i as usize] <= last)
        };
        if let Some(group) = row.strip_prefix("g:") {
            // A list has what is set apart from it too.
            let rank = rank(group);
            return &self.order[within(rank, if rank.is_multiple_of(RANKS_OF_LIST) { rank + RANKS_OF_LIST - 1 } else { rank })];
        }
        let Some((group, dir)) = change_tree::directory_id(row) else { return &[] };
        let files = &self.order[within(rank(group), rank(group))];
        let prefix = format!("{dir}/");
        let start = files.partition_point(|i| change(i).path.as_str() < prefix.as_str());
        let end = start + files[start..].partition_point(|i| change(i).path.starts_with(&prefix));
        &files[start..end]
    }

    /// A folder's or a group's tick: whether all, some or none of the files under it go in.
    pub fn inclusion(&self, row: Option<&str>, changes: &[FileChange], of: impl Fn(&FileChange) -> Inclusion) -> Inclusion {
        let mut files = self.under(row, changes).iter().map(|i| of(&changes[*i as usize]));
        let Some(first) = files.next() else { return Inclusion::Off };
        if files.all(|other| other == first) {
            first
        } else {
            Inclusion::Mixed
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::core::git::{ChangeKind, Stage};

    fn change(path: &str, kind: ChangeKind) -> FileChange {
        FileChange::new(path.to_string(), None, kind)
    }

    #[test]
    fn a_write_changes_the_version_and_a_read_does_not() {
        let mut files: Versioned<Vec<i32>> = Vec::new().into();
        let first = files.version();
        assert!(files.is_empty());
        assert_eq!(files.version(), first);
        files.push(1);
        let second = files.version();
        assert_ne!(second, first);
        files = vec![1].into();
        assert_ne!(files.version(), second, "the same content, read again, is a new value");
        assert_ne!(Versioned::<Vec<i32>>::default().version(), Versioned::<Vec<i32>>::default().version());
    }

    /// The files found for every folder and group are those `files_for` picks by looking at each file.
    #[test]
    fn the_files_under_a_row_are_those_the_commands_take() {
        use ChangeKind::{Added, Modified, Untracked};
        let mut changes = vec![
            change("src/app.rs", Modified),
            change("src/app/mod.rs", Added),
            change("src/app-old/mod.rs", Modified),
            change("src/app/views/list.rs", Untracked),
            change("src/数据/表.rs", Untracked),
            change("src0/a.rs", Untracked),
            change("readme.md", Modified),
        ];
        let check = |changes: &[FileChange]| {
            for filter in ["", "mod", "nothing"] {
                for split in [true, false] {
                    let rows = change_tree::rows(changes, false, &HashSet::new(), &filter.into(), split);
                    let files = FilesByPlace::new(changes, &filter.into(), split, "", ListHeaders::default());
                    let shown: Vec<FileChange> = changes.iter().filter(|c| c.path.contains(filter)).cloned().collect();
                    for row in rows.iter().filter(|r| r.file().is_none()) {
                        let mut found: Vec<FileChange> = files.under(Some(&row.id), changes).iter().map(|i| changes[*i as usize].clone()).collect();
                        let mut wanted = change_tree::files_for(&HashSet::from([row.id.clone()]), &shown, ListHeaders::default());
                        let by_place = |a: &FileChange, b: &FileChange| (&a.path, a.is_staged()).cmp(&(&b.path, b.is_staged()));
                        found.sort_by(by_place);
                        wanted.sort_by(by_place);
                        assert_eq!(found, wanted, "{} with {filter:?}", row.id);
                    }
                    assert_eq!(files.under(None, changes).len(), shown.len());
                }
            }
        };
        check(&changes);
        // The staging-area mode's halves (#35), one file in both.
        changes[0].stage = Some(Stage::Staged);
        changes[1].stage = Some(Stage::Staged);
        changes.push(FileChange { stage: Some(Stage::Unstaged), ..change("src/app.rs", Modified) });
        check(&changes);
    }

    #[test]
    fn a_folders_tick_says_whether_all_some_or_none_go_in() {
        let changes = [change("a/1", ChangeKind::Modified), change("a/2", ChangeKind::Modified), change("b/1", ChangeKind::Modified)];
        let files = FilesByPlace::new(&changes, &"".into(), true, "", ListHeaders::default());
        let tick = |row: Option<&str>, on: &[&str], mixed: &[&str]| {
            files.inclusion(row, &changes, |c| match c.path.as_str() {
                p if on.contains(&p) => Inclusion::On,
                p if mixed.contains(&p) => Inclusion::Mixed,
                _ => Inclusion::Off,
            })
        };
        assert_eq!(tick(Some("d:changes:a"), &["a/1", "a/2"], &[]), Inclusion::On);
        assert_eq!(tick(Some("d:changes:a"), &["a/1"], &[]), Inclusion::Mixed);
        assert_eq!(tick(Some("d:changes:b"), &["a/1"], &[]), Inclusion::Off);
        assert_eq!(tick(Some("d:changes:b"), &[], &["b/1"]), Inclusion::Mixed);
        assert_eq!(tick(Some("g:changes"), &["a/1", "a/2", "b/1"], &[]), Inclusion::On);
        assert_eq!(tick(Some("g:unversioned"), &["a/1"], &[]), Inclusion::Off);
        assert_eq!(tick(None, &["a/1"], &[]), Inclusion::Mixed);
    }
}
