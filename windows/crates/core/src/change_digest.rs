//! What an AI gets of the changes it writes a commit message for: a small diff as it is, a large one as a digest made here.
//! The start of a large diff says nothing of the files after it, and all of it is slow, costs tokens, and buries what
//! matters. The digest has every file with how much changed in it, the functions the changes are in, and the lines that say
//! most, with the room shared between the files.
//!
//! The same rules are in `Sources/Dif/Core/ChangeDigest.swift`; the cases of both are in `Tests/ChangeDigest`.

use std::collections::HashMap;

use crate::image_files::is_image;
use crate::test_files::is_test;

/// The most of the changes a prompt carries, in bytes. A diff up to this size goes whole.
pub const LIMIT: usize = 14_000;

/// The diff of an index that goes to an AI, `git diff --cached --stat --patch`, with what `read` relies on whatever the
/// user's own git settings say.
pub const GIT_DIFF: [&str; 10] =
    ["-c", FUNCTION_NAMES, "diff", "--cached", "--no-ext-diff", "--stat", "--patch", "-M", "--src-prefix=a/", "--dst-prefix=b/"];

/// Has git name the function above each change, whatever the language; an attribute the repository gives a file comes
/// before it. Without a backslash, for WSL's sake.
const FUNCTION_NAMES: &str = concat!(
    "diff.default.xfuncname=^(",
    // At the left edge: anything but a statement. A heading, or a table of a settings file.
    "[A-Za-z_$].*[^;]|##+ .*|[[][A-Za-z].*",
    // Further in: what is declared with a word for it,
    "|[[:space:]]+(@[A-Za-z]+([(][^)]*[)])?[[:space:]]+|pub[(][a-z]+[)][[:space:]]+|[a-z]+[[:space:]]+)*",
    "(func|function|fn|fun|def|defp|class|struct|enum|union|trait|impl|interface|protocol|extension|actor|object|module|mod|namespace",
    "|record|init|deinit|subscript|constructor)([[:space:]<(?!].*)?",
    // or with who may use it, or with its type.
    "|[[:space:]]+((public|private|protected|internal|static|final|abstract|virtual|override|async|synchronized|native|sealed|unsafe",
    "|extern|inline|get|set)[[:space:]]+)+[A-Za-z_$].*[(].*",
    "|[[:space:]]+[A-Za-z_][A-Za-z0-9_<>?,.]*[[:space:]]+[*&]?[A-Za-z_][A-Za-z0-9_]*[(][^;=]*[)][^;=]*[{][[:space:]]*",
    ")$"
);

/// The changes as a prompt has them.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Changes {
    pub text: String,
    /// A digest rather than the diff.
    pub is_digest: bool,
}

/// `diffs`, each of a repository with its name when there are several: as they are up to `limit` bytes, else a digest of
/// them no longer than that.
pub fn changes(diffs: &[(Option<String>, String)], limit: usize) -> Changes {
    let whole: usize = diffs.iter().map(|(name, diff)| diff.len() + name.as_ref().map_or(0, |n| n.len() + 14)).sum();
    if whole <= limit {
        let parts: Vec<String> = diffs
            .iter()
            .map(|(name, diff)| match name {
                Some(name) => format!("Repository {name}:\n\n{diff}"),
                None => diff.clone(),
            })
            .collect();
        return Changes { text: parts.join("\n"), is_digest: false };
    }
    Changes { text: digest(diffs, limit), is_digest: true }
}

/// The most lines of one file that are looked at for what they say; the rest is only counted.
const LINES_READ: usize = 4000;
/// The most of a line that is shown, and of a function's name, in characters.
const LINE_SHOWN: usize = 120;
const NAME_SHOWN: usize = 60;

// MARK: The digest

fn digest(diffs: &[(Option<String>, String)], limit: usize) -> String {
    let mut files: Vec<File> = Vec::new();
    for (part, (_, diff)) in diffs.iter().enumerate() {
        read(diff, part, &mut files);
    }
    weigh(&mut files);
    let names: usize = diffs.iter().map(|(name, _)| name.as_ref().map_or(0, |n| n.len() + 14)).sum();
    let budget = limit.saturating_sub(names);

    // Every file with a line of its own, as long as they leave more than half of the room; the rest by their folders.
    let heads: Vec<String> = files.iter().map(File::head).collect();
    let mut own = vec![true; files.len()];
    let mut taken: usize = heads.iter().map(|h| h.len() + 1).sum();
    if taken > budget * 9 / 20 {
        let mut order: Vec<usize> = (0..files.len()).collect();
        order.sort_by_key(|&i| (std::cmp::Reverse(files[i].weight), i));
        taken = 0;
        let room = budget * 7 / 20;
        for i in order {
            own[i] = taken + heads[i].len() < room;
            if own[i] {
                taken += heads[i].len() + 1;
            }
        }
        taken = budget * 9 / 20;
    }

    let needs: Vec<usize> = files.iter().zip(&own).map(|(f, own)| if *own { f.need() } else { 0 }).collect();
    let weights: Vec<usize> = files.iter().map(|f| f.weight).collect();
    let shares = shared(&needs, &weights, budget.saturating_sub(taken));

    let mut out = String::new();
    for (part, (name, _)) in diffs.iter().enumerate() {
        if let Some(name) = name {
            out.push_str(&format!("{}Repository {name}:\n", if part == 0 { "" } else { "\n" }));
        }
        for (i, file) in files.iter().enumerate().filter(|(i, f)| own[*i] && f.part == part) {
            out.push_str(&heads[i]);
            out.push('\n');
            file.write(shares[i], needs[i] <= shares[i], &mut out);
        }
    }
    let others: Vec<&File> = files.iter().zip(&own).filter(|(_, own)| !**own).map(|(f, _)| f).collect();
    if !others.is_empty() {
        out.push_str(&by_folder(&others, budget / 10));
    }
    out
}

/// "Another 340 files: 300 A, 40 M. By folder: assets/icons 300, docs 40": the files there was no room for, within `room` bytes.
fn by_folder(files: &[&File], room: usize) -> String {
    let mut kinds: Vec<String> = Vec::new();
    for status in ['A', 'M', 'D', 'R', 'C', 'S'] {
        let count = files.iter().filter(|f| f.status == status).count();
        if count > 0 {
            kinds.push(format!("{count} {status}"));
        }
    }
    let mut folders: Vec<(&str, usize)> = Vec::new();
    let mut places: HashMap<&str, usize> = HashMap::new();
    for file in files {
        let folder = folder_of(&file.path);
        let at = *places.entry(folder).or_insert_with(|| {
            folders.push((folder, 0));
            folders.len() - 1
        });
        folders[at].1 += 1;
    }
    // The fullest first; of the same size as they come.
    folders.sort_by_key(|f| std::cmp::Reverse(f.1));
    let mut text = format!("Another {} files: {}. By folder: ", files.len(), kinds.join(", "));
    let mut shown = 0;
    for (folder, count) in &folders {
        let one = format!("{}{folder} {count}", if shown == 0 { "" } else { ", " });
        if shown > 0 && text.len() + one.len() > room {
            break;
        }
        text.push_str(&one);
        shown += 1;
    }
    if shown < folders.len() {
        text.push_str(&format!(" and {} more folders", folders.len() - shown));
    }
    text + "\n"
}

/// The first two folders of a path; "." for a file at the top.
fn folder_of(path: &str) -> &str {
    let mut slashes = path.match_indices('/').map(|(at, _)| at);
    match (slashes.next(), slashes.next()) {
        (_, Some(second)) => &path[..second],
        (Some(first), None) => &path[..first],
        _ => ".",
    }
}

/// `total` shared out by weight, to none more than it needs.
fn shared(needs: &[usize], weights: &[usize], total: usize) -> Vec<usize> {
    let mut shares = vec![0; needs.len()];
    let mut open: Vec<usize> = (0..needs.len()).filter(|&i| needs[i] > 0 && weights[i] > 0).collect();
    let mut rest = total;
    while !open.is_empty() {
        let sum: usize = open.iter().map(|&i| weights[i]).sum();
        let (full, left): (Vec<usize>, Vec<usize>) = open.iter().partition(|&&i| needs[i] <= rest * weights[i] / sum);
        if full.is_empty() {
            for &i in &open {
                shares[i] = rest * weights[i] / sum;
            }
            break;
        }
        for &i in &full {
            shares[i] = needs[i];
            rest -= needs[i];
        }
        open = left;
    }
    shares
}

// MARK: Files

#[derive(Clone, Copy, PartialEq, Eq)]
enum Language {
    /// Prose: Markdown and the like.
    Text,
    /// Nothing is declared in it: JSON, YAML, style sheets…
    Data,
    /// JavaScript and its kin: a method has no word that says so.
    Script,
    /// C, Java and theirs: a function starts with its type.
    Typed,
    /// Functions and types have a word that says so.
    Worded,
}

struct Line<'a> {
    text: &'a str,
    /// The line starts before `text`.
    is_cut: bool,
    is_added: bool,
    kind: Kind,
    /// Which of the file's `names` it belongs to.
    function: Option<usize>,
    /// How many lines of comment in a row are before it.
    nth_comment: usize,
    /// Of a test, which may stand in the file it tests.
    is_test: bool,
    score: i32,
}

struct File<'a> {
    part: usize,
    /// A, M, D, R, C, or S for a submodule.
    status: char,
    path: String,
    old_path: Option<String>,
    note: Option<String>,
    added: usize,
    removed: usize,
    language: Language,
    names: Vec<String>,
    places: HashMap<String, usize>,
    /// Its lines belong to tests from here on.
    in_tests: bool,
    lines: Vec<Line<'a>>,
    /// The lines with something to read in them, those past `LINES_READ` too.
    telling: usize,
    is_moved: bool,
    weight: usize,
}

impl<'a> File<'a> {
    fn new(part: usize, status: char, path: String) -> File<'a> {
        let language = language_of(&path);
        File {
            part,
            status,
            in_tests: is_test(&path),
            path,
            old_path: None,
            note: None,
            added: 0,
            removed: 0,
            language,
            names: Vec::new(),
            places: HashMap::new(),
            lines: Vec::new(),
            telling: 0,
            is_moved: false,
            weight: 0,
        }
    }

    /// "M src/login.rs +12 -3", "R old.rs → new.rs", "A logo.png (binary)".
    fn head(&self) -> String {
        let mut text = format!("{} ", self.status);
        if let Some(old) = &self.old_path {
            text.push_str(&format!("{old} → "));
        }
        text.push_str(&self.path);
        if self.added > 0 || self.removed > 0 {
            text.push_str(&format!(" +{} -{}", self.added, self.removed));
        }
        if let Some(note) = &self.note {
            text.push_str(&format!(" ({note})"));
        } else if self.is_moved {
            text.push_str(" (mostly moved or indented)");
        }
        text
    }

    /// The bytes all of its lines take, each function named once.
    fn need(&self) -> usize {
        let named: Vec<bool> = self.touched();
        self.lines.iter().map(cost).sum::<usize>()
            + self.names.iter().zip(&named).filter(|(_, named)| **named).map(|(name, _)| name.len() + 4).sum::<usize>()
            // What says that there are more of them.
            + if self.telling > self.lines.len() { 20 } else { 0 }
    }

    /// Which of its names have a changed line.
    fn touched(&self) -> Vec<bool> {
        let mut touched = vec![false; self.names.len()];
        for name in self.lines.iter().filter_map(|l| l.function) {
            touched[name] = true;
        }
        touched
    }

    /// Its lines that say most, within `share` bytes, in the order they stand in the file.
    fn write(&self, share: usize, is_whole: bool, out: &mut String) {
        if self.lines.is_empty() || !is_whole && share < 24 {
            return;
        }
        // How much of each line is shown, in bytes; none of one that is left out.
        let mut picked: Vec<usize> = self.lines.iter().map(|l| if is_whole { shown(l.text, LINE_SHOWN).len() } else { 0 }).collect();
        let mut named = vec![is_whole; self.names.len()];
        let mut used = 0;
        if !is_whole {
            // What is left over goes to the names of the other functions.
            let room = share * 4 / 5;
            // The first line of each function comes before the second of any.
            let mut nth = vec![0; self.names.len() + 1];
            let mut order: Vec<(i32, usize, usize)> = Vec::with_capacity(self.lines.len());
            for (i, line) in self.lines.iter().enumerate() {
                let count = &mut nth[line.function.map_or(0, |f| f + 1)];
                order.push((-line.score, *count, i));
                *count += 1;
            }
            order.sort_unstable();
            for (_, _, i) in order {
                let line = &self.lines[i];
                let name = line.function.filter(|f| !named[*f]);
                let size = cost(line) + name.map_or(0, |f| if matches!(line.kind, Kind::Declaration(_)) { 0 } else { self.names[f].len() + 4 });
                // The first one is cut to fit rather than left out.
                let over = (used + size).saturating_sub(room);
                let text = shown(line.text, LINE_SHOWN);
                let fits = if over == 0 { text.len() } else if used == 0 { start_of(text, text.len().saturating_sub(over + 3)).len() } else { 0 };
                if over == 0 || fits >= 24 {
                    used += size - over;
                    picked[i] = fits;
                    if let Some(name) = name {
                        named[name] = true;
                    }
                }
                if room - used < 12 {
                    break;
                }
            }
        }
        // Where a function is shown being declared, it needs no other word of whose the lines are.
        let mut declared: Vec<Option<usize>> = vec![None; self.names.len()];
        for (i, line) in self.lines.iter().enumerate() {
            if let (true, Kind::Declaration(_), Some(name)) = (picked[i] > 0, &line.kind, line.function) {
                declared[name] = Some(i);
            }
        }
        let mut last: Option<usize> = None;
        let mut count = 0;
        for (i, line) in self.lines.iter().enumerate().filter(|(i, _)| picked[*i] > 0) {
            if line.function != last {
                match line.function {
                    Some(name) if declared[name].is_some_and(|at| at >= i) => {}
                    Some(name) => out.push_str(&format!("@@ {}\n", self.names[name])),
                    None => out.push_str("@@\n"),
                }
                last = line.function;
            }
            out.push(if line.is_added { '+' } else { '-' });
            out.push_str(if line.is_cut { " …" } else { " " });
            out.push_str(&line.text[..picked[i]]);
            if picked[i] < line.text.len() {
                out.push('…');
            }
            out.push('\n');
            count += 1;
        }
        if count == self.telling {
            return;
        }
        let mut more = format!("… {} more lines", self.telling - count);
        let others: Vec<&String> = self.names.iter().zip(self.touched()).zip(&named).filter(|((_, t), n)| *t && !**n).map(|((name, _), _)| name).collect();
        let mut listed = 0;
        for name in &others {
            let before = if listed == 0 { ", also in " } else { ", " };
            if used + more.len() + before.len() + name.len() + 14 > share {
                break;
            }
            more.push_str(before);
            more.push_str(name);
            listed += 1;
        }
        if listed > 0 && listed < others.len() {
            more.push_str(&format!(" and {} more", others.len() - listed));
        }
        if used + more.len() < share {
            out.push_str(&more);
            out.push('\n');
        }
    }
}

/// The bytes a line takes: its sign, a blank, and the break after it.
fn cost(line: &Line) -> usize {
    let text = shown(line.text, LINE_SHOWN);
    text.len() + 3 + if text.len() < line.text.len() { 3 } else { 0 } + if line.is_cut { 3 } else { 0 }
}

/// The first `count` characters of `text`.
fn shown(text: &str, count: usize) -> &str {
    if text.len() <= count {
        return text;
    }
    text.char_indices().nth(count).map_or(text, |(at, _)| &text[..at])
}

/// The most whole characters of `text` in `bytes`.
fn start_of(text: &str, bytes: usize) -> &str {
    let end = (0..=bytes.min(text.len())).rev().find(|&at| text.is_char_boundary(at)).unwrap_or(0);
    &text[..end]
}

fn ending_of(path: &str) -> String {
    let name = path.rsplit('/').next().unwrap_or(path);
    name.rsplit_once('.').map(|(_, ending)| ending.to_ascii_lowercase()).unwrap_or_default()
}

fn language_of(path: &str) -> Language {
    match ending_of(path).as_str() {
        "md" | "markdown" | "mdx" | "txt" | "rst" | "adoc" | "tex" => Language::Text,
        "json" | "jsonc" | "yml" | "yaml" | "toml" | "ini" | "conf" | "cfg" | "properties" | "xml" | "plist" | "csv" | "html" | "htm" | "css" | "scss"
        | "less" | "svg" | "strings" | "xcstrings" | "po" | "arb" | "resx" | "lock" | "pbxproj" | "map" | "snap" => Language::Data,
        "js" | "jsx" | "mjs" | "cjs" | "ts" | "tsx" | "mts" | "cts" | "vue" | "svelte" | "ets" | "dart" => Language::Script,
        "c" | "h" | "cc" | "cpp" | "cxx" | "hh" | "hpp" | "m" | "mm" | "java" | "cs" | "php" | "groovy" => Language::Typed,
        _ => Language::Worded,
    }
}

/// How much room a file's lines are worth, in tenths: what a program writes says little, tests and tables less than code,
/// and a text, which says in words what is new, more.
fn worth(path: &str) -> usize {
    let lower = path.to_ascii_lowercase();
    if is_image(path) || [".map", ".snap", ".pbxproj", ".min.js", ".min.css"].iter().any(|e| lower.ends_with(e)) {
        return 1;
    }
    let is_table = matches!(ending_of(path).as_str(), "json" | "csv" | "strings" | "xcstrings" | "po" | "arb" | "resx");
    if is_table || is_test(path) {
        4
    } else if language_of(path) == Language::Text {
        15
    } else {
        10
    }
}

// MARK: Reading a diff

fn read<'a>(diff: &'a str, part: usize, files: &mut Vec<File<'a>>) {
    let first = files.len();
    let mut in_hunk = false;
    let mut reader = HunkReader::default();
    for line in diff.split('\n') {
        let line = line.strip_suffix('\r').unwrap_or(line);
        let mark = line.as_bytes().first().copied();
        if in_hunk && !matches!(mark, None | Some(b' ' | b'+' | b'-' | b'\\' | b'@')) {
            in_hunk = false;
        }
        if !in_hunk {
            if let Some(names) = line.strip_prefix("diff --git ").or_else(|| line.strip_prefix("diff --cc ")) {
                files.push(File::new(part, 'M', path_in_header(names)));
                continue;
            }
            if let Some(rest) = line.strip_prefix("Submodule ") {
                // With `diff.submodule` set, git lists its commits instead of a diff.
                let mut file = File::new(part, 'S', rest.trim_end_matches(':').to_string());
                file.language = Language::Text;
                files.push(file);
                continue;
            }
        }
        if files.len() == first {
            // What git counts before the first file.
            continue;
        }
        let Some(file) = files.last_mut() else { continue };
        if mark == Some(b'@') {
            in_hunk = true;
            reader.start(line, file);
        } else if in_hunk {
            reader.take(line, file);
        } else {
            read_header(line, file);
        }
    }
}

/// A line git writes between a file's name and its first change.
fn read_header<'a>(line: &'a str, file: &mut File<'a>) {
    let path = |text: &str| {
        let text = text.trim_end_matches('\t').trim_matches('"');
        (text != "/dev/null").then(|| text.strip_prefix("a/").or_else(|| text.strip_prefix("b/")).unwrap_or(text).to_string())
    };
    if file.status == 'S' {
        if let Some(subject) = line.strip_prefix("  > ").or_else(|| line.strip_prefix("  < ")) {
            let is_added = line.starts_with("  >");
            if is_added { file.added += 1 } else { file.removed += 1 }
            file.telling += 1;
            if file.lines.len() < LINES_READ {
                file.lines.push(Line { text: subject.trim_ascii(), is_cut: false, is_added, kind: Kind::Other, function: None, nth_comment: 0, is_test: false, score: 0 });
            }
        }
    } else if line.starts_with("new file ") {
        file.status = 'A';
    } else if line.starts_with("deleted file ") {
        file.status = 'D';
    } else if let Some(from) = line.strip_prefix("rename from ") {
        (file.status, file.old_path) = ('R', path(from));
    } else if let Some(from) = line.strip_prefix("copy from ") {
        (file.status, file.old_path) = ('C', path(from));
    } else if let Some(new) = line.strip_prefix("rename to ").or_else(|| line.strip_prefix("copy to ")).or_else(|| line.strip_prefix("+++ ")) {
        file.rename(path(new));
    } else if let Some(old) = line.strip_prefix("--- ") {
        file.rename(path(old));
    } else if line.starts_with("Binary files ") || line.starts_with("GIT binary patch") {
        file.note = Some("binary".to_string());
    } else if let Some(mode) = line.strip_prefix("new mode ") {
        file.note = Some(format!("mode {mode}"));
    } else if let Some((counts, why)) = line.strip_prefix("[+").and_then(|l| l.split_once(" lines left out: ")) {
        // What `withheld` puts in the place of the lines of a file that holds keys, or of a lock file.
        if let Some((added, removed)) = counts.split_once(" -") {
            file.added = added.parse().unwrap_or(0);
            file.removed = removed.parse().unwrap_or(0);
        }
        file.note = Some(why.trim_end_matches(']').to_string());
    }
}

impl File<'_> {
    fn rename(&mut self, path: Option<String>) {
        let Some(path) = path else { return };
        self.language = language_of(&path);
        self.in_tests = is_test(&path);
        self.path = path;
    }
}

/// The name in `a/x b/x`: the only word on a file that has neither a change nor a new name.
fn path_in_header(names: &str) -> String {
    let plain = names.replace('"', "");
    let name = plain.rfind(" b/").map_or(plain.as_str(), |at| &plain[at + 3..]);
    name.to_string()
}

/// Goes through the lines of a file's hunks, and knows which function it is in.
#[derive(Default)]
struct HunkReader<'a> {
    function: Option<usize>,
    /// Where the comment starts that may belong to what is declared next.
    pending: Option<usize>,
    comments: usize,
    /// The removed lines right before this one, to show where a long line differs from the one it replaces.
    removed: Vec<&'a str>,
    replaced: usize,
}

impl<'a> HunkReader<'a> {
    fn start(&mut self, line: &str, file: &mut File) {
        *self = HunkReader::default();
        let heading = line.trim_start_matches('@').split_once("@@").map_or("", |(_, rest)| rest.trim_start_matches('@').trim_ascii());
        self.function = heading_name(heading, file.language).map(|name| file.name(name));
    }

    fn take(&mut self, line: &'a str, file: &mut File<'a>) {
        let mark = line.as_bytes().first().copied().unwrap_or(b' ');
        if mark == b'\\' {
            return;
        }
        let is_added = mark == b'+';
        let is_changed = is_added || mark == b'-';
        let whole = line.get(1..).unwrap_or("").trim_ascii();
        if is_added {
            file.added += 1;
        } else if is_changed {
            file.removed += 1;
        }
        let mut text = whole;
        if is_added {
            // The line this one stands for, when as many went as came.
            if let Some(old) = self.removed.get(self.replaced) {
                text = from_difference(whole, old);
            }
            self.replaced += 1;
        } else if is_changed {
            if self.replaced > 0 {
                self.removed.clear();
                self.replaced = 0;
            }
            self.removed.push(whole);
        } else {
            self.removed.clear();
            self.replaced = 0;
        }
        if whole.is_empty() {
            self.comments = 0;
            return;
        }
        let kind = kind_of(whole, file.language);
        if file.lines.len() == LINES_READ {
            file.telling += usize::from(is_changed && kind != Kind::Noise);
            return;
        }
        if whole.starts_with("mod tests ") || whole == "#[cfg(test)]" {
            file.in_tests = true;
        }
        match &kind {
            Kind::Declaration(name) => {
                let name = file.name(name.clone());
                if let Some(start) = self.pending.take() {
                    for line in &mut file.lines[start..] {
                        line.function = Some(name);
                    }
                }
                self.function = Some(name);
            }
            Kind::Comment | Kind::Documentation | Kind::Attribute => {
                self.pending.get_or_insert(file.lines.len());
            }
            // The start and the end of a comment are not the end of it.
            Kind::Noise if ["/*", "*", "//", "#"].iter().any(|c| whole.starts_with(c)) => {}
            Kind::Noise | Kind::Other | Kind::Heading => self.pending = None,
        }
        let is_comment = matches!(kind, Kind::Comment | Kind::Documentation);
        if is_changed && kind != Kind::Noise {
            file.telling += 1;
            let line = Line {
                text,
                is_cut: text.len() < whole.len(),
                is_added,
                kind,
                function: self.function,
                nth_comment: self.comments,
                is_test: file.in_tests,
                score: 0,
            };
            file.lines.push(line);
        }
        self.comments = if is_comment { self.comments + 1 } else { 0 };
    }
}

impl File<'_> {
    /// The place of a function's name among the file's, put there when it is new.
    fn name(&mut self, name: String) -> usize {
        *self.places.entry(name).or_insert_with_key(|name| {
            self.names.push(name.clone());
            self.names.len() - 1
        })
    }
}

/// `text` from a little before where it starts to differ from `old`, when that is far into a long line.
fn from_difference<'a>(text: &'a str, old: &str) -> &'a str {
    if text.len() <= LINE_SHOWN {
        return text;
    }
    let mut same = 0;
    let mut starts: Vec<usize> = Vec::new();
    for ((at, a), b) in text.char_indices().zip(old.chars()) {
        if a != b {
            break;
        }
        starts.push(at);
        same += 1;
    }
    // Seen all the same when the line is shown from its start.
    if same < LINE_SHOWN * 3 / 4 {
        return text;
    }
    &text[starts[same - 30]..]
}

// MARK: What a line says

#[derive(Clone, Debug, PartialEq, Eq)]
enum Kind {
    /// Declares a function or a type, by this name.
    Declaration(String),
    /// Heads a part of a text.
    Heading,
    Documentation,
    Comment,
    /// `@Override`, `#[test]`: belongs to what is declared next.
    Attribute,
    Other,
    /// Brackets, imports, `else`.
    Noise,
}

fn kind_of(line: &str, language: Language) -> Kind {
    if !line.chars().any(|c| c.is_ascii_alphanumeric() || !c.is_ascii()) {
        return Kind::Noise;
    }
    if language == Language::Text {
        return if line.starts_with('#') { Kind::Heading } else { Kind::Other };
    }
    if ["///", "//!", "/**", "\"\"\""].iter().any(|d| line.starts_with(d)) {
        return Kind::Documentation;
    }
    if line.starts_with("* @") {
        // `@param name the name`: about what is declared next, and mostly said there again.
        return Kind::Attribute;
    }
    if ["//", "/*", "* ", "# ", "## ", "-- ", "<!--", ";; "].iter().any(|c| line.starts_with(c)) {
        return Kind::Comment;
    }
    if is_noise(line) {
        return Kind::Noise;
    }
    if language == Language::Data {
        return Kind::Other;
    }
    if let Some(name) = declaration(line, language) {
        return Kind::Declaration(name);
    }
    if (line.starts_with('@') || line.starts_with("#[")) && without_attributes(line).is_empty() {
        return Kind::Attribute;
    }
    Kind::Other
}

/// What stands in every program and says nothing of this one.
fn is_noise(line: &str) -> bool {
    if ["import ", "#include", "package ", "@import ", "@testable import ", "mod tests "].iter().any(|w| line.starts_with(w)) || line == "#[cfg(test)]" {
        return true;
    }
    if (line.starts_with("use ") || line.starts_with("using ")) && line.ends_with([';', '{', ',']) {
        return true;
    }
    if line.starts_with("from ") && line.contains(" import") {
        return true;
    }
    let word = line.trim_matches(|c: char| !c.is_ascii_alphabetic());
    word.len() <= 8
        && !line.chars().any(|c| c.is_ascii_digit() || !c.is_ascii())
        && ["else", "end", "break", "continue", "return", "default", "try", "do", "begin", "finally", "then", "fi", "done", "pass"].contains(&word)
}

const MODIFIERS: &[&str] = &[
    "public", "private", "protected", "internal", "fileprivate", "open", "static", "final", "abstract", "virtual", "override", "async", "export",
    "default", "sealed", "partial", "unsafe", "extern", "const", "inline", "mutating", "nonmutating", "nonisolated", "convenience", "required",
    "suspend", "data", "inner", "companion", "operator", "infix", "tailrec", "external", "expect", "actual", "annotation", "synchronized", "native",
    "explicit", "friend", "constexpr", "readonly", "declare", "indirect", "distributed", "get", "set", "factory", "pub",
];
/// Words that say a type or a function follows.
const TYPES: &[&str] = &[
    "class", "struct", "enum", "union", "trait", "impl", "interface", "protocol", "extension", "actor", "object", "module", "mod", "namespace",
    "record", "type", "typealias", "defmodule",
];
const FUNCTIONS: &[&str] = &["func", "function", "fn", "fun", "def", "defp"];
/// Functions without a name of their own.
const UNNAMED: &[&str] = &["init", "deinit", "subscript", "constructor"];
/// Words a statement starts with, where a type would stand.
const STATEMENTS: &[&str] = &[
    "if", "for", "while", "switch", "return", "else", "catch", "await", "throw", "new", "delete", "try", "do", "case", "goto", "sizeof", "using",
    "assert", "yield", "in", "of", "typeof", "not", "and", "or", "with", "when", "echo", "print", "guard", "function",
];

/// The name of what a line declares, a function or a type; None when it declares neither.
fn declaration(line: &str, language: Language) -> Option<String> {
    for word in ["@interface ", "@implementation ", "@protocol "] {
        if let Some(rest) = line.strip_prefix(word) {
            return name_at(rest.trim_ascii_start(), false);
        }
    }
    let mut rest = without_attributes(line);
    if language == Language::Typed && rest.starts_with(['-', '+']) {
        // Objective-C: `- (void)close:(id)sender {`
        let after = rest[1..].trim_ascii_start();
        return after.starts_with('(').then(|| name_at(after_brackets(after).trim_ascii_start(), false)).flatten();
    }
    let mut modifiers = 0;
    loop {
        let word = word_at(rest);
        let after = &rest[word.len()..];
        if word.is_empty() {
            return None;
        }
        if language == Language::Script && ["const", "let", "var"].contains(&word) {
            return function_value(after.trim_ascii_start());
        }
        if word == "pub" && after.starts_with('(') {
            rest = after_brackets(after).trim_ascii_start();
            modifiers += 1;
            continue;
        }
        if MODIFIERS.contains(&word) && after.starts_with(|c: char| c.is_ascii_whitespace()) {
            rest = after.trim_ascii_start();
            modifiers += 1;
            continue;
        }
        if UNNAMED.contains(&word) && after.trim_ascii_start().starts_with(['(', '?', '!', '<', '{']) && language != Language::Typed {
            return Some(word.to_string());
        }
        let is_type = TYPES.contains(&word);
        // In C a variable's type may start with `struct`, and so may a function's.
        let is_use = language == Language::Typed && is_type && (after.contains('(') && word != "record" || after.ends_with(';'));
        if (is_type && !is_use) || FUNCTIONS.contains(&word) {
            if !after.starts_with([' ', '\t', '<', '(']) {
                return None;
            }
            let mut next = after.trim_ascii_start();
            if next.starts_with('<') {
                next = after_brackets(next).trim_ascii_start();
            }
            // Go says whose method it is first.
            if word == "func" && next.starts_with('(') {
                next = after_brackets(next).trim_ascii_start();
            }
            if word == "impl" {
                let head = next.split(" {").next().unwrap_or(next).split(" where ").next().unwrap_or(next);
                return name_at(head.rsplit(" for ").next().unwrap_or(head).trim_ascii_start(), false);
            }
            let second = word_at(next);
            if !next[second.len()..].starts_with('(')
                && next[second.len()..].starts_with(|c: char| c.is_ascii_whitespace())
                && (TYPES.contains(&second) || FUNCTIONS.contains(&second) || MODIFIERS.contains(&second))
            {
                // `class func`, `enum class`, `fun interface`
                rest = next;
                continue;
            }
            return name_at(next, !is_type);
        }
        break;
    }
    match language {
        Language::Script => method(rest),
        Language::Typed => typed_function(rest, modifiers),
        _ => None,
    }
}

/// `line` without the `@Override`, `@available(…)` and `#[test]` it starts with.
fn without_attributes(line: &str) -> &str {
    let mut rest = line;
    loop {
        if rest.starts_with("#[") {
            rest = after_brackets(&rest[1..]).trim_ascii_start();
        } else if rest.starts_with('@') && rest[1..].starts_with(is_name) {
            let name = rest[1..].find(|c| !is_name(c) && c != '.').map_or(rest.len(), |at| at + 1);
            rest = &rest[name..];
            if rest.starts_with('(') {
                rest = after_brackets(rest);
            }
            rest = rest.trim_ascii_start();
        } else {
            return rest;
        }
    }
}

/// What follows the bracket `text` starts with and all it holds; nothing when it does not close.
fn after_brackets(text: &str) -> &str {
    let mut depth = 0;
    let mut before = ' ';
    for (at, c) in text.char_indices() {
        match c {
            '(' | '[' | '<' | '{' => depth += 1,
            // Not the one of an arrow.
            '>' if before == '-' || before == '=' => {}
            ')' | ']' | '>' | '}' => depth -= 1,
            _ => {}
        }
        before = c;
        if depth == 0 {
            return &text[at + c.len_utf8()..];
        }
    }
    ""
}

/// A character of a name; any letter outside ASCII is one.
fn is_name(c: char) -> bool {
    c.is_ascii_alphanumeric() || c == '_' || c == '$' || !c.is_ascii()
}

fn word_at(text: &str) -> &str {
    &text[..text.find(|c| !is_name(c)).unwrap_or(text.len())]
}

/// The name `text` starts with. A function's is without the type it belongs to, and may be an operator.
fn name_at(text: &str, is_function: bool) -> Option<String> {
    let end = text.find(|c| !is_name(c) && c != '.' && c != ':').unwrap_or(text.len());
    let mut name = text[..end].trim_end_matches(['.', ':']);
    if is_function {
        if text[end..].starts_with('<') {
            // Kotlin: `fun List<Order>.total()`
            if let Some(rest) = after_brackets(&text[end..]).strip_prefix('.') {
                return name_at(rest, true);
            }
        }
        name = name.rsplit(['.', ':']).next().unwrap_or(name);
        if name.is_empty() && !text.starts_with(['(', '{', ' ']) {
            name = text.split(|c: char| c == '(' || c.is_ascii_whitespace()).next().unwrap_or("");
        }
    }
    (!name.is_empty()).then(|| shown(name, NAME_SHOWN).to_string())
}

/// `name = (a, b) => {`, `name = async function () {`: what follows `const` in JavaScript, when it is a function.
fn function_value(text: &str) -> Option<String> {
    let name = word_at(text);
    let (_, value) = text[name.len()..].split_once('=')?;
    let value = value.trim_ascii_start();
    let value = value.strip_prefix("async").map_or(value, str::trim_ascii_start);
    let is_function = word_at(value) == "function"
        || value == "("
        || value.starts_with('(') && {
            let after = after_brackets(value).trim_ascii_start();
            after.starts_with("=>") || after.starts_with(':') && after.contains("=>")
        }
        || !word_at(value).is_empty() && value[word_at(value).len()..].trim_ascii_start().starts_with("=>");
    if is_function { name_at(name, false) } else { None }
}

/// JavaScript: `render(items) {` in a class, and `it("does this", …` in a test.
fn method(rest: &str) -> Option<String> {
    let word = word_at(rest);
    let after = &rest[word.len()..];
    if ["it", "test", "describe", "context"].contains(&word) && (after.starts_with("(\"") || after.starts_with("('") || after.starts_with("(`")) {
        let quote = after.as_bytes()[1] as char;
        let title = after[2..].split(quote).next().unwrap_or("");
        return (!title.is_empty()).then(|| shown(title, NAME_SHOWN).to_string());
    }
    let is_method = !word.is_empty()
        && after.starts_with('(')
        && rest.ends_with('{')
        && !STATEMENTS.contains(&word)
        && !after.contains(['"', '\'', '`'])
        && !after.contains("=>")
        && !after.contains("function");
    if is_method { name_at(word, false) } else { None }
}

/// C, Java and theirs: `static int run(char *line) {`, `public Login(String name) {`, `void Window::close()`
fn typed_function(rest: &str, modifiers: usize) -> Option<String> {
    let head = rest[..rest.find('(')?].trim_ascii_end();
    if STATEMENTS.contains(&word_at(rest)) || head.contains(['=', '"', ';', '|', '+', '-', '/', '!', '%', '\'', '{', '}', ')', '#']) || head.contains("&&") {
        return None;
    }
    let start = head.rfind(|c| !is_name(c) && c != ':' && c != '~').map_or(0, |at| at + head[at..].chars().next().map_or(1, char::len_utf8));
    let (kind, name) = (head[..start].trim_ascii_end(), &head[start..]);
    let has_type = kind.ends_with(|c| is_name(c) || matches!(c, '>' | ']' | '*' | '&' | '?'));
    // Without a type, `Window::Window() {` is one and `Window::close();` calls one.
    let is_own = modifiers > 0 || name.contains("::") && !rest.ends_with(';');
    if name.is_empty() || !(has_type || kind.is_empty() && is_own) {
        return None;
    }
    Some(shown(name.rsplit(':').next().unwrap_or(name), NAME_SHOWN).to_string())
}

/// The function git names over a hunk, or the part of a text or of a settings file.
fn heading_name(heading: &str, language: Language) -> Option<String> {
    // Git cuts it at eighty bytes, inside a character too.
    let heading = heading.trim_end_matches('\u{FFFD}').trim_ascii();
    match language {
        // Any line of a text looks like a heading to git.
        Language::Text if !heading.starts_with('#') => None,
        Language::Text | Language::Data => {
            let name = heading.trim_matches(|c: char| c.is_ascii() && !c.is_ascii_alphanumeric());
            (!name.is_empty()).then(|| shown(name, NAME_SHOWN).to_string())
        }
        _ => declaration(heading, language),
    }
}

// MARK: Which lines say most

/// Gives each line its score and each file its weight.
fn weigh(files: &mut [File]) {
    // How often a line went and came, wherever: what did both was moved, and what came often tells nothing any more.
    let mut counts: HashMap<&str, (u32, u32)> = HashMap::new();
    for line in files.iter().flat_map(|f| &f.lines).filter(|l| l.text.len() >= 8) {
        let count = counts.entry(line.text).or_default();
        if line.is_added { count.1 += 1 } else { count.0 += 1 }
    }
    let mut seen: HashMap<&str, u32> = HashMap::new();
    for file in files.iter_mut() {
        // That a file is gone says it all.
        let worth = if file.status == 'D' { 1 } else { worth(&file.path) };
        let mut moved = 0;
        let is_new = file.status == 'A';
        for (i, line) in file.lines.iter_mut().enumerate() {
            let (gone, come) = counts.get(line.text).copied().unwrap_or_default();
            line.score = if gone > 0 && come > 0 {
                moved += 1;
                if matches!(line.kind, Kind::Declaration(_)) { 12 } else { 3 }
            } else {
                let times = seen.entry(line.text).or_default();
                *times += 1;
                if *times > 2 && line.text.len() >= 8 { 4 } else { score(line, is_new && i == 0, file.language) }
            };
        }
        file.is_moved = file.lines.len() >= 5 && moved * 2 >= file.lines.len();
        // More room for more lines, but by the root: one large file does not take it all, nor do a few lines get nothing.
        let count = if file.lines.is_empty() { 0 } else { file.lines.len().clamp(12, 400) };
        file.weight = ((count * 10_000) as f64).sqrt() as usize * worth;
    }
}

fn score(line: &Line, is_opening: bool, language: Language) -> i32 {
    let is_test = line.is_test;
    let mut score = match &line.kind {
        // What a new file is for, in its first line.
        Kind::Documentation | Kind::Comment if is_opening => 60,
        // A test's long name says what holds now; a short one is a helper's.
        Kind::Declaration(name) if is_test && name.len() < 15 => 30,
        Kind::Declaration(_) | Kind::Heading => 50,
        Kind::Documentation if !is_test => 40 - 5 * line.nth_comment.min(4) as i32,
        Kind::Comment if !is_test => 30 - 5 * line.nth_comment.min(4) as i32,
        Kind::Documentation | Kind::Comment => 15,
        // A route or a name in it says something.
        Kind::Attribute => if line.text.contains('"') { 25 } else { 10 },
        _ if is_test => 10,
        _ if language == Language::Text => 25,
        // Words for people.
        _ => if has_phrase(line.text) { 25 } else { 20 },
    };
    if !line.is_added {
        score -= 15;
    }
    score.max(1)
}

/// Whether a line has a text with more than one word in quotes, or one that is not in ASCII.
fn has_phrase(text: &str) -> bool {
    let Some(start) = text.find('"') else { return !text.is_ascii() };
    let end = text.rfind('"').unwrap_or(start);
    !text.is_ascii() || text[start..end].contains(' ')
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The cases both programs share, with the ends of lines git may have changed for Windows.
    macro_rules! shared {
        ($name:literal) => {
            include_str!(concat!("../../../../Tests/ChangeDigest/", $name)).replace("\r\n", "\n")
        };
    }

    #[test]
    fn the_names_of_what_lines_declare() {
        let (mut named, mut others) = (0, 0);
        for case in shared!("names.txt").lines().filter(|l| !l.starts_with('#')) {
            let (ending, rest) = case.split_once('|').unwrap();
            let (line, name) = rest.rsplit_once('|').unwrap();
            let found = match kind_of(line.trim(), language_of(&format!("a.{ending}"))) {
                Kind::Declaration(name) => name,
                _ => "-".to_string(),
            };
            assert_eq!(found, name, "{case}");
            if name == "-" { others += 1 } else { named += 1 }
        }
        assert!(named > 50 && others > 30, "{named} and {others}");
    }

    fn one(diff: &str, limit: usize) -> String {
        changes(&[(None, diff.to_string())], limit).text
    }

    /// A digest of `diff` with room for all of it: a long comment at the end of a file of its own makes it one.
    fn all_of(diff: &str) -> String {
        let filler = format!("{diff}diff --git a/z.txt b/z.txt\n--- a/z.txt\n+++ b/z.txt\n@@ -1 +1 @@\n{}", " \n".repeat(20_000));
        let text = one(&filler, LIMIT);
        text.strip_suffix("M z.txt\n").unwrap_or_else(|| panic!("{text}")).to_string()
    }

    #[test]
    fn changes_of_a_shop_in_several_sizes() {
        let (diff, till) = (shared!("shop.diff"), shared!("till.diff"));
        for (diff, limit, digest) in [
            (&diff, 3500, shared!("shop.3500.txt")),
            (&diff, 1500, shared!("shop.1500.txt")),
            (&diff, 600, shared!("shop.600.txt")),
            (&till, 1800, shared!("till.1800.txt")),
            (&till, 1050, shared!("till.1050.txt")),
            (&till, 700, shared!("till.700.txt")),
        ] {
            assert_eq!(one(diff, limit), digest, "{limit}");
            assert!(digest.len() <= limit, "{limit}");
            // The ends of lines of Windows make no difference.
            assert_eq!(one(&diff.replace('\n', "\r\n"), limit), digest, "{limit}");
        }
        // A small one goes as it is.
        assert_eq!(changes(&[(None, diff.clone())], diff.len()), Changes { text: diff.clone(), is_digest: false });
        assert!(changes(&[(None, diff.clone())], diff.len() - 1).is_digest);
    }

    #[test]
    fn what_is_no_change_of_lines_is_told_too() {
        let diff = "\
diff --git a/old name.txt b/new name.txt
similarity index 100%
rename from old name.txt
rename to new name.txt
diff --git a/a.rs b/b.rs
similarity index 90%
copy from a.rs
copy to b.rs
--- a/a.rs
+++ b/b.rs
@@ -3 +3 @@ fn total() {
-    1
+    2
\\ No newline at end of file
diff --git a/run.sh b/run.sh
old mode 100644
new mode 100755
diff --git a/empty b/empty
new file mode 100644
index 0000000..e69de29
diff --git \"a/a\\tb.png\" \"b/a\\tb.png\"
Binary files \"a/a\\tb.png\" and \"b/a\\tb.png\" differ
diff --git a/Cargo.lock b/Cargo.lock
--- a/Cargo.lock
+++ b/Cargo.lock
[+12 -3 lines left out: a lock file]
Submodule libs/tea 1234567..89abcde:
  > Add the green one
  < Drop the black one
";
        assert_eq!(
            all_of(diff),
            "R old name.txt → new name.txt\n\
             C a.rs → b.rs +1 -1\n@@ total\n- 1\n+ 2\n\
             M run.sh (mode 100755)\n\
             A empty\n\
             M a\\tb.png (binary)\n\
             M Cargo.lock +12 -3 (a lock file)\n\
             S libs/tea 1234567..89abcde +1 -1\n+ Add the green one\n- Drop the black one\n"
        );
    }

    /// Lines that look like git's own inside a hunk, and blank lines git may be told to write without their mark.
    #[test]
    fn only_what_stands_before_the_hunks_is_gits() {
        let diff = "diff --git a/q.sql b/q.sql\n--- a/q.sql\n+++ b/q.sql\n@@ -1,4 +1,4 @@\n--- drop it\n+++ keep it\n\n-select 1\n+select 2\n";
        assert_eq!(all_of(diff), "M q.sql +2 -2\n- -- drop it\n+ ++ keep it\n- select 1\n+ select 2\n");
    }

    #[test]
    fn a_comment_belongs_to_what_is_declared_under_it() {
        let diff = "\
diff --git a/cart.rs b/cart.rs
--- a/cart.rs
+++ b/cart.rs
@@ -10,3 +10,12 @@ fn add(item: Item) {
     items.push(item);
 }
 
+/// All of them, in cents.
+#[inline]
+fn total() -> u32 {
+    items.iter().sum()
+}
+
 fn empty() {
+    items.clear();
 }
@@ -40,2 +49,2 @@ mod tests {
-    use super::*;
+    use super::{Cart, Item};
";
        // Neither `add` before it nor a heading of its own: the line that declares it says whose they are. Imports are left out.
        assert_eq!(
            all_of(diff),
            "M cart.rs +8 -1\n+ /// All of them, in cents.\n+ #[inline]\n+ fn total() -> u32 {\n+ items.iter().sum()\n@@ empty\n+ items.clear();\n"
        );
    }

    /// A paragraph on one line: what is shown of it is where it changed.
    #[test]
    fn a_long_line_is_shown_where_it_changed() {
        let same = "一条很长的说明，".repeat(20);
        let diff = format!("diff --git a/a.md b/a.md\n--- a/a.md\n+++ b/a.md\n@@ -1 +1 @@\n-{same}旧的\n+{same}新的结尾\n");
        let text = all_of(&diff);
        let lines: Vec<&str> = text.lines().collect();
        assert!(lines[1].starts_with("- 一条") && lines[1].ends_with('…'), "{text}");
        assert!(lines[2].starts_with("+ …") && lines[2].ends_with("说明，新的结尾") && lines[2].chars().count() < 45, "{text}");
        // An early difference is seen from the start of the line.
        let words = "one more word ".repeat(5);
        assert_eq!(from_difference(&format!("{words}b{same}"), &format!("{words}a{same}")), format!("{words}b{same}"));
    }

    /// The first lines of a comment say what the others explain; and a line outside any function says so.
    #[test]
    fn the_end_of_a_long_comment_gives_way_to_code() {
        let comment: String = (0..8).map(|i| format!("+    // {i} is a line of a comment\n")).collect();
        let diff = format!(
            "diff --git a/a.go b/a.go\n--- a/a.go\n+++ b/a.go\n@@ -3 +3,9 @@ func total() int {{\n{comment}+    sum := count * price(item)\n@@ -90 +99 @@\n+total()\n"
        );
        let first: String = (0..3).map(|i| format!("+ // {i} is a line of a comment\n")).collect();
        let wanted = format!("M a.go +10 -0\n@@ total\n{first}+ sum := count * price(item)\n@@\n+ total()\n… 5 more lines\n");
        assert_eq!(one(&diff, 222), wanted);
        // What is written for whoever calls it goes a little further, but not before words for people.
        let comment: String = (0..8).map(|i| format!("+/// {i} is a line of a comment\n")).collect();
        let diff = format!("diff --git a/a.rs b/a.rs\n--- a/a.rs\n+++ b/a.rs\n@@ -3 +3,9 @@\n{comment}+print(\"that is it\")\n");
        let first: String = (0..4).map(|i| format!("+ /// {i} is a line of a comment\n")).collect();
        assert_eq!(one(&diff, 227), format!("M a.rs +9 -0\n{first}+ print(\"that is it\")\n… 4 more lines\n"));
    }

    #[test]
    fn many_files_are_told_by_their_folders() {
        let mut diff = String::new();
        for i in 0..900 {
            diff.push_str(&format!("diff --git a/assets/icons/{i}.png b/assets/icons/{i}.png\nnew file mode 100644\nBinary files /dev/null and b/assets/icons/{i}.png differ\n"));
        }
        diff.push_str("diff --git a/src/icons.rs b/src/icons.rs\n--- a/src/icons.rs\n+++ b/src/icons.rs\n@@ -1 +1,2 @@\n+pub fn icon(name: &str) -> Icon {\n");
        let text = one(&diff, LIMIT);
        assert!(text.len() <= LIMIT, "{}", text.len());
        // The code is there although the pictures come first and are more.
        assert!(text.contains("\nM src/icons.rs +1 -0\n+ pub fn icon(name: &str) -> Icon {\n"), "{text}");
        assert!(text.starts_with("A assets/icons/0.png (binary)\n"));
        let own = text.matches("A assets/icons/").count();
        assert!(text.ends_with(&format!("Another {} files: {} A. By folder: assets/icons {}\n", 900 - own, 900 - own, 900 - own)), "{text}");
    }

    /// What goes on everywhere is said twice, then room is left for the rest.
    #[test]
    fn what_comes_again_and_again_gives_way() {
        let mut diff = String::new();
        for i in 0..40 {
            diff.push_str(&format!(
                "diff --git a/src/p{i}.ts b/src/p{i}.ts\n--- a/src/p{i}.ts\n+++ b/src/p{i}.ts\n@@ -1 +1,2 @@\n+registerThePageWithTheShop();\n+title = \"Page number {i}\";\n"
            ));
        }
        let text = one(&diff, 3000);
        assert!(text.len() <= 3000);
        assert!(text.matches("registerThePage").count() < 5 && text.matches("Page number").count() > 30, "{text}");
    }

    #[test]
    fn several_repositories_share_the_room() {
        let diff = shared!("shop.diff");
        let parts = [(Some("shop".to_string()), diff.clone()), (Some("blog".to_string()), diff.clone())];
        let small = changes(&parts, 100_000);
        assert_eq!(small, Changes { text: format!("Repository shop:\n\n{diff}\nRepository blog:\n\n{diff}"), is_digest: false });
        let text = changes(&parts, 5000).text;
        assert!(text.len() <= 5000 && text.starts_with("Repository shop:\nM .env") && text.contains("\n\nRepository blog:\nM .env"), "{text}");
        // Their names count too.
        let parts: Vec<_> = (0..20).map(|i| (Some(format!("{i:-<200}")), diff.clone())).collect();
        assert!(changes(&parts, 9000).text.len() <= 9000);
    }

    /// Whatever is in it, a digest keeps to its size and is made at once.
    #[test]
    fn a_digest_keeps_to_its_size() {
        let shop = shared!("shop.diff");
        let odd = format!("diff --git a/a.js b/a.js\n--- a/a.js\n+++ b/a.js\n@@ -1 +1 @@\n+{}\n", "var a=\"é\";".repeat(100_000));
        let long = format!(
            "diff --git a/a.py b/a.py\nnew file mode 100644\n--- /dev/null\n+++ b/a.py\n@@ -0,0 +1,200000 @@\n{}",
            (0..200_000).map(|i| format!("+def step_{i}(a): return a\n")).collect::<String>()
        );
        for diff in [shop.as_str(), &odd, &long, "", "\n", "@@", "diff --git ", "diff --git a/x b/x\n@@\n+", "no diff at all\n"] {
            for limit in [0, 40, 100, 300, 1000, 2500, LIMIT] {
                let text = one(diff, limit);
                // Folders' names may take a little more of next to no room.
                assert!(text.len() <= limit.max(200), "{limit}: {} of {}", text.len(), &diff[..diff.len().min(40)]);
            }
        }
        let text = one(&long, LIMIT);
        assert!(text.starts_with("A a.py +200000 -0\n+ def step_0(a): return a\n"));
        let left = 200_000 - text.matches("\n+ ").count();
        assert!(text.contains(&format!("\n… {left} more lines, also in step_")));
    }
}
