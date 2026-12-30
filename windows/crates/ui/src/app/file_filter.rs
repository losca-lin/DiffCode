//! What is typed over a list of files: words looked for in their paths, or a regular expression (#213).

use std::ops::Range;

use super::App;
use crate::core::fuzzy::{self, Ranked};

#[derive(Clone, Debug, Default, PartialEq, Eq, Hash)]
pub struct FileFilter {
    text: String,
    is_pattern: bool,
    /// The list has the marked files alone (#221): they are picked out where it gets its files from, and shown as a search
    /// shows what it found, whatever is folded.
    only_marked: bool,
}

/// Words, as a test types them. What the app has typed goes through `new`, by the setting.
#[cfg(test)]
impl From<&str> for FileFilter {
    fn from(text: &str) -> Self {
        FileFilter::new(text, false)
    }
}

impl FileFilter {
    pub fn new(text: &str, is_pattern: bool) -> Self {
        // A space at either end may be part of a pattern.
        let text = if is_pattern && !text.trim().is_empty() { text } else { text.trim() };
        FileFilter { text: text.to_string(), is_pattern, only_marked: false }
    }

    pub fn of_marked(self, only_marked: bool) -> Self {
        FileFilter { only_marked, ..self }
    }

    pub fn only_marked(&self) -> bool {
        self.only_marked
    }

    pub fn is_empty(&self) -> bool {
        self.text.is_empty() && !self.only_marked
    }

    /// A regular expression that is none, as while it is typed: nothing matches it.
    pub fn is_broken(&self) -> bool {
        self.is_pattern && !self.is_empty() && self.expression().is_none()
    }

    fn expression(&self) -> Option<regex_lite::Regex> {
        regex_lite::RegexBuilder::new(&self.text).case_insensitive(true).build().ok()
    }

    /// The filter made ready, for all the files of a list.
    pub fn finder(&self) -> Finder {
        if self.text.is_empty() {
            Finder::Everything
        } else if self.is_pattern {
            self.expression().map_or(Finder::Nothing, Finder::Pattern)
        } else {
            Finder::Text(self.text.to_lowercase())
        }
    }

    /// The files of the tree the filter finds: fuzzily, best first, or those whose path a pattern matches, in their order.
    pub fn rank(&self, paths: &[String], limit: usize) -> Vec<Ranked> {
        if !self.is_pattern {
            return fuzzy::rank(&self.text, paths, limit, || false);
        }
        let Finder::Pattern(pattern) = self.finder() else { return Vec::new() };
        let ranked = |path: &String| {
            let found: Range<usize> = pattern.find(path)?.range();
            Some(Ranked { path: path.clone(), score: 0, positions: found.collect() })
        };
        paths.iter().filter_map(ranked).take(limit).collect()
    }
}

pub enum Finder {
    Everything,
    Nothing,
    /// In lower case.
    Text(String),
    Pattern(regex_lite::Regex),
}

impl Finder {
    pub fn keeps(&self, path: &str) -> bool {
        match self {
            Finder::Everything => true,
            Finder::Nothing => false,
            Finder::Text(text) => path.to_lowercase().contains(text),
            Finder::Pattern(pattern) => pattern.is_match(path),
        }
    }
}

impl App {
    /// What is typed over every list of files is a regular expression, or words again.
    pub fn toggle_pattern_filter(&mut self) {
        let on = !self.settings.filters_by_pattern;
        self.settings.filters_by_pattern = on;
        self.settings.save();
        for p in &mut self.projects {
            p.filters_by_pattern = on;
            if !p.tree_filter.text.is_empty() {
                p.update_tree_filter();
            }
        }
        if let Some(folders) = self.folders.as_mut() {
            folders.filters_by_pattern = on;
        }
    }

    pub fn group_file_filter(&self) -> FileFilter {
        FileFilter::new(&self.group_filter.text, self.settings.filters_by_pattern).of_marked(self.group_shows_only_marked())
    }
}

/// The same cases as in `FileFilterTests.swift`.
#[cfg(test)]
mod tests {
    use super::*;
    use crate::app::one_folder::rank_under;
    use crate::app::settings::Settings;

    const PATHS: [&str; 5] = ["app/build.gradle", "app/src/Cart.kt", "app/src/CartTest.kt", "docs/a b.md", "web/cart.ts"];

    fn kept(filter: FileFilter) -> Vec<&'static str> {
        let finder = filter.finder();
        PATHS.into_iter().filter(|p| finder.keeps(p)).collect()
    }

    fn pattern(text: &str) -> FileFilter {
        FileFilter::new(text, true)
    }

    #[test]
    fn words_are_looked_for_anywhere_in_the_path() {
        assert_eq!(kept("".into()), PATHS);
        assert_eq!(kept("  ".into()), PATHS);
        assert_eq!(kept(" cart ".into()), ["app/src/Cart.kt", "app/src/CartTest.kt", "web/cart.ts"]);
        assert_eq!(kept(".kt".into()), ["app/src/Cart.kt", "app/src/CartTest.kt"], "a dot is a dot");
        assert_eq!(kept("cart.*".into()), Vec::<&str>::new(), "and a star a star");
        assert!(!FileFilter::from("(").is_broken());
    }

    #[test]
    fn a_pattern_is_matched_against_the_path() {
        assert_eq!(kept(pattern(r"cart\.(kt|ts)$")), ["app/src/Cart.kt", "web/cart.ts"], "in upper and lower case alike");
        assert_eq!(kept(pattern("^app/[^s]")), ["app/build.gradle"]);
        assert_eq!(kept(pattern("a b")), ["docs/a b.md"]);
        assert_eq!(kept(pattern(" b")), ["docs/a b.md"], "a space at its start is part of it");
        assert_eq!(kept(pattern("  ")), PATHS, "but nothing else than spaces is no pattern");
    }

    #[test]
    fn a_pattern_not_typed_to_its_end_finds_nothing_and_says_so() {
        assert!(pattern("(cart").is_broken());
        assert_eq!(kept(pattern("(cart")), Vec::<&str>::new());
        assert!(!pattern("(cart)").is_broken() && !pattern("").is_broken());
        assert!(pattern("(cart").rank(&PATHS.map(String::from), 9).is_empty());
    }

    /// On the Mac one such pattern has to be given up; here none takes for ever.
    #[test]
    fn no_pattern_takes_for_ever() {
        let (slow, start) = ("a".repeat(60) + "!", std::time::Instant::now());
        let finder = pattern("^(a+)+$").finder();
        assert!(!(0..500).any(|i| finder.keeps(&format!("{slow}{i}"))));
        assert!(start.elapsed().as_secs() < 5);
    }

    #[test]
    fn the_tree_finds_by_a_pattern_in_the_order_of_the_paths() {
        let paths = PATHS.map(String::from);
        let names = |found: &[Ranked]| found.iter().map(|r| r.path.clone()).collect::<Vec<_>>();
        let found = pattern("cart").rank(&paths, 2);
        assert_eq!((names(&found), &found[0].positions[..]), (paths[1..3].to_vec(), &[8, 9, 10, 11][..]));
        assert_eq!(pattern("^").rank(&["数据/表.rs".into()], 9)[0].positions, Vec::<usize>::new(), "a place is no text");
        assert_eq!(pattern("表").rank(&["数据/表.rs".into()], 9)[0].positions, [7, 8, 9], "in bytes, as the fuzzy search has them");
        // Fuzzily without: the best first.
        assert_eq!(FileFilter::from("crt").rank(&paths, 9)[0].path, "web/cart.ts");
        // From the folder the project is narrowed to, and marked in the whole path.
        let inside = rank_under("app/src", &pattern("^cart"), &paths);
        assert_eq!((names(&inside), &inside[0].positions[..]), (paths[1..3].to_vec(), &[8, 9, 10, 11][..]));
    }

    #[test]
    fn every_list_of_files_takes_the_pattern() {
        let dir = tempfile::tempdir().unwrap();
        let ini = dir.path().join("settings.ini");
        let mut app = App::new(Settings::load(&ini));
        let id = app.install(dir.path().to_path_buf());
        app.open_folder_comparison(Vec::new());
        let p = app.project_mut(id).unwrap();
        p.filter.set_text("a.c");
        p.tree_filter.set_text("a.c");
        app.group_filter.set_text("a.c");
        app.folders.as_mut().unwrap().filter.set_text("a.c");
        let all = |app: &App| {
            let p = app.project(id).unwrap();
            [p.file_filter(), p.tree_file_filter(), app.group_file_filter(), app.folders.as_ref().unwrap().file_filter()]
        };
        assert_eq!(all(&app), [(); 4].map(|_| FileFilter::from("a.c")));
        app.toggle_pattern_filter();
        assert_eq!(all(&app), [(); 4].map(|_| pattern("a.c")));
        // Kept for the next launch, and for a project opened later.
        let mut next = App::new(Settings::load(&ini));
        let later = next.install(dir.path().to_path_buf());
        assert!(next.settings.filters_by_pattern && next.project(later).unwrap().filters_by_pattern);
        next.open_folder_comparison(Vec::new());
        assert!(next.folders.as_ref().unwrap().filters_by_pattern);
        app.toggle_pattern_filter();
        assert!(!Settings::load(&ini).filters_by_pattern);
    }
}
