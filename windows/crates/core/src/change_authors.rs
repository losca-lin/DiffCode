//! Who changed which files between the two ends of a comparison (#213). A commit's files are its author's, and those of whom
//! its message names as co-authors: of a squash, that is all git knows.

use std::collections::{HashMap, HashSet};
use std::path::Path;

use crate::git::{cmd, FileChange, LogAuthor};

#[derive(Clone, Debug, Default, PartialEq)]
struct Person {
    author: LogAuthor,
    paths: HashSet<String>,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct ChangeAuthors {
    people: Vec<Person>,
    /// One person may have several addresses, and an address several names: the same address or the same name is the same
    /// person. In lower case.
    by_email: HashMap<String, usize>,
    by_name: HashMap<String, usize>,
}

impl Person {
    fn changed(&self, change: &FileChange) -> bool {
        self.paths.contains(&change.path) || change.old_path.as_ref().is_some_and(|old| self.paths.contains(old))
    }
}

impl ChangeAuthors {
    fn index(&self, author: &LogAuthor) -> Option<usize> {
        let find = |known: &HashMap<String, usize>, key: &str| if key.is_empty() { None } else { known.get(&key.to_lowercase()).copied() };
        find(&self.by_email, &author.email).or_else(|| find(&self.by_name, &author.name))
    }

    pub fn add(&mut self, author: &LogAuthor, paths: impl IntoIterator<Item = String>) {
        if author.name.is_empty() && author.email.is_empty() {
            return;
        }
        let index = self.index(author).unwrap_or(self.people.len());
        if index == self.people.len() {
            self.people.push(Person { author: LogAuthor { commits: 0, ..author.clone() }, paths: HashSet::new() });
        }
        for (known, key) in [(&mut self.by_email, &author.email), (&mut self.by_name, &author.name)] {
            if !key.is_empty() {
                known.entry(key.to_lowercase()).or_insert(index);
            }
        }
        self.people[index].paths.extend(paths);
    }

    /// Those who changed any of `changes`, with how many of them (as `commits`), most files first. Those with as many stay
    /// in the order of their commits, newest first.
    pub fn authors(&self, changes: &[FileChange]) -> Vec<LogAuthor> {
        let count = |p: &Person| changes.iter().filter(|c| p.changed(c)).count();
        let mut found: Vec<LogAuthor> = self.people.iter().map(|p| LogAuthor { commits: count(p), ..p.author.clone() }).filter(|a| a.commits > 0).collect();
        found.sort_by_key(|a| std::cmp::Reverse(a.commits));
        found
    }

    /// The files of `changes` that `author` changed.
    pub fn files(&self, author: &LogAuthor, changes: &[FileChange]) -> Vec<FileChange> {
        let Some(index) = self.index(author) else { return Vec::new() };
        changes.iter().filter(|c| self.people[index].changed(c)).cloned().collect()
    }

    /// Whether they are the same person here.
    pub fn is_same(&self, a: &LogAuthor, b: &LogAuthor) -> bool {
        match (self.index(a), self.index(b)) {
            (Some(first), Some(second)) => first == second,
            _ => a.is_same(b),
        }
    }

    /// Reads a log written as `LOG_FORMAT` says.
    pub fn parse(log: &[u8]) -> ChangeAuthors {
        let text = |bytes: &[u8]| String::from_utf8_lossy(bytes).into_owned();
        let mut result = ChangeAuthors::default();
        // What a file is called at the newer end, by the name it had before: a file changed first and renamed later is the
        // one listed.
        let mut later: HashMap<String, String> = HashMap::new();
        for commit in log.split(|b| *b == 1).skip(1) {
            let Some(end) = commit.iter().position(|b| *b == 3) else { continue };
            let head: Vec<String> = commit[..end].splitn(3, |b| *b == 2).map(text).collect();
            let [name, email, body] = &head[..] else { continue };
            let now = |path: String| later.get(&path).cloned().unwrap_or(path);
            let (mut paths, mut renamed) = (HashSet::new(), Vec::new());
            let mut fields = commit[end + 1..].split(|b| *b == 0).map(text);
            while let Some(kind) = fields.next() {
                // git starts the list of files on a line of its own.
                let kind = kind.trim_matches('\n');
                if kind.is_empty() {
                    continue;
                }
                let Some(path) = fields.next() else { break };
                if !kind.starts_with(['R', 'C']) {
                    paths.insert(now(path));
                    continue;
                }
                let Some(new) = fields.next().map(now) else { break };
                if kind.starts_with('R') {
                    renamed.push((path, new.clone()));
                }
                paths.insert(new);
            }
            later.extend(renamed);
            let author = LogAuthor { name: name.clone(), email: email.clone(), commits: 0 };
            for author in std::iter::once(author).chain(co_authors(body)) {
                result.add(&author, paths.iter().cloned());
            }
        }
        result
    }
}

/// For each commit, newest first: its author, address and message, and then its files.
const LOG_FORMAT: &str = "%x01%aN%x02%aE%x02%b%x03";

/// Those a commit message names in lines of "Co-authored-by: Name <address>".
fn co_authors(message: &str) -> Vec<LogAuthor> {
    const KEY: &str = "co-authored-by:";
    let who = |line: &str| {
        let line = line.trim();
        let who = line.get(KEY.len()..).filter(|_| line[..KEY.len()].eq_ignore_ascii_case(KEY))?.trim();
        let (name, email) = who.strip_suffix('>').and_then(|w| w.rsplit_once('<')).unwrap_or((who, ""));
        (!who.is_empty()).then(|| LogAuthor { name: name.trim().to_string(), email: email.trim().to_string(), commits: 0 })
    };
    message.lines().filter_map(who).collect()
}

/// Who changed what in the commits `revisions` name. Merges are left out: what they bring in is in other commits.
pub fn change_authors(revisions: &[String], dir: &Path) -> Option<ChangeAuthors> {
    let format = format!("--format={LOG_FORMAT}");
    let mut args: Vec<&str> = vec!["log", "--topo-order", "--no-merges", "-z", "-M", "--name-status", &format];
    args.extend(revisions.iter().map(String::as_str));
    args.push("--");
    cmd(dir, args).run().ok().map(|log| ChangeAuthors::parse(&log))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::git::ChangeKind;

    fn who(name: &str, email: &str) -> LogAuthor {
        LogAuthor { name: name.into(), email: email.into(), commits: 0 }
    }

    fn files(paths: &[&str]) -> Vec<FileChange> {
        paths.iter().map(|p| FileChange::new(p.to_string(), None, ChangeKind::Modified)).collect()
    }

    fn listed(who: &ChangeAuthors, changes: &[FileChange]) -> Vec<String> {
        who.authors(changes).iter().map(|a| format!("{} <{}> {}", a.name, a.email, a.commits)).collect()
    }

    /// As git writes it, newest first: author, address, message, then the files.
    fn log(commits: &[(&str, &str, &str, &[&str])]) -> Vec<u8> {
        let mut out = Vec::new();
        for (name, email, body, fields) in commits {
            out.extend(format!("\x01{name}\x02{email}\x02{body}\x03\0").into_bytes());
            if !fields.is_empty() {
                out.extend(format!("\n{}\0", fields.join("\0")).into_bytes());
            }
        }
        out
    }

    #[test]
    fn a_commits_files_are_its_authors_and_its_co_authors() {
        let read = ChangeAuthors::parse(&log(&[
            ("Ada", "ada@example.com", "* cart\n\nCo-authored-by: Lin <LIN@work.example>\nco-Authored-By:  Max\n", &["M", "cart.txt", "A", "数据/new.txt"]),
            ("Lin", "lin@example.com", "", &["D", "old.txt"]),
            ("Ada", "ada@example.com", "", &[]),
        ]));
        let changes = files(&["cart.txt", "数据/new.txt", "old.txt", "other.txt"]);
        // One name with two addresses is one person.
        assert_eq!(listed(&read, &changes), ["Lin <LIN@work.example> 3", "Ada <ada@example.com> 2", "Max <> 2"]);
        let names = |a: &LogAuthor| read.files(a, &changes).into_iter().map(|c| c.path).collect::<Vec<_>>();
        assert_eq!(names(&who("Lin", "lin@example.com")), ["cart.txt", "数据/new.txt", "old.txt"]);
        assert_eq!(names(&who("somebody", "ADA@example.com")), ["cart.txt", "数据/new.txt"]);
        assert_eq!(names(&who("Nobody", "nobody@example.com")), Vec::<String>::new());
        assert!(read.is_same(&who("Lin", ""), &who("Else", "lin@example.com")) && !read.is_same(&who("Lin", ""), &who("Ada", "")));
        assert_eq!(listed(&read, &files(&["other.txt"])), Vec::<String>::new());
    }

    /// Changed under its old name, and renamed since: the file listed is the one it is now.
    #[test]
    fn a_file_is_followed_through_its_renames() {
        let read = ChangeAuthors::parse(&log(&[
            ("Ada", "ada@example.com", "", &["R100", "b.txt", "c.txt"]),
            ("Lin", "lin@example.com", "", &["R090", "a.txt", "b.txt", "C080", "base.txt", "copy.txt"]),
            ("Max", "max@example.com", "", &["M", "a.txt"]),
        ]));
        assert_eq!(listed(&read, &files(&["c.txt"])), ["Ada <ada@example.com> 1", "Lin <lin@example.com> 1", "Max <max@example.com> 1"]);
        assert_eq!(listed(&read, &files(&["copy.txt"])), ["Lin <lin@example.com> 1"]);
        assert_eq!(listed(&read, &files(&["base.txt", "a.txt"])), Vec::<String>::new());
        // The comparison itself may have the rename too.
        let renamed = [FileChange::new("z.txt", Some("c.txt".into()), ChangeKind::Renamed)];
        assert_eq!(listed(&read, &renamed).len(), 3);
    }

    #[test]
    fn co_authors_are_read_from_their_lines() {
        let read = |text: &str| co_authors(text).into_iter().map(|a| format!("{}|{}", a.name, a.email)).collect::<Vec<_>>();
        assert_eq!(read("Said by\r\nCo-authored-by: Ada Lovelace <ada@example.com>\r\n  CO-AUTHORED-BY:Lin<lin@example.com>"), ["Ada Lovelace|ada@example.com", "Lin|lin@example.com"]);
        assert_eq!(read("Co-authored-by:\nReviewed-by: Max <max@example.com>\nnot Co-authored-by: Max\n合并\u{3001}Co-authored-by"), Vec::<String>::new());
    }
}
