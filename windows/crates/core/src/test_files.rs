//! Which files are tests, told by their paths alone: the folders and the file names tests go by in the common languages
//! and tools. For setting them apart in a list of changes, so a wrong guess costs a file its place in the list, no more.
//!
//! The same rules are in `Sources/Dif/Core/TestFiles.swift`; the cases of both are in `Tests/TestFiles/cases.txt`.

use crate::git::{ChangeKind, FileChange};

/// Whether a change is one of those a list may set apart. A file in conflict is not: it waits for an answer.
pub fn holds(change: &FileChange) -> bool {
    change.kind != ChangeKind::Conflicted && is_test(&change.path)
}

/// Whether a list has tests among other files: with one kind alone there is nothing to set apart.
pub fn are_mixed(changes: &[FileChange]) -> bool {
    let Some(first) = changes.first().map(holds) else { return false };
    changes.iter().any(|c| holds(c) != first)
}

/// Whether the file at `path`, from the repository's top, is a test or belongs to the tests.
pub fn is_test(path: &str) -> bool {
    let parts: Vec<&[u8]> = path.as_bytes().split(|b| *b == b'/').filter(|p| !p.is_empty()).collect();
    let Some((name, folders)) = parts.split_last() else { return false };
    // What the build service runs is not a test, though it may be named after them.
    if folders.first().is_some_and(|top| is_one(top, &SERVICES)) {
        return false;
    }
    for (i, folder) in folders.iter().enumerate() {
        let parent = i.checked_sub(1).map(|above| folders[above]);
        if is_test_folder(folder, parent) {
            return true;
        }
        // What is under src/main is the program itself with the JVM's build tools, whatever its packages are called.
        let in_main = parent.is_some_and(|p| equal(p, "src")) && equal(folder, "main");
        if in_main && folders.get(i + 1).is_some_and(|kind| is_one(kind, &MAIN_SOURCES)) {
            return false;
        }
    }
    is_test_file(name, folders)
}

const SERVICES: [&str; 3] = [".github", ".gitlab", ".circleci"];
const MAIN_SOURCES: [&str; 11] = ["java", "kotlin", "scala", "groovy", "resources", "res", "assets", "cpp", "jni", "aidl", "webapp"];

fn is_test_folder(name: &[u8], parent: Option<&[u8]>) -> bool {
    if is_one(name, &TEST_FOLDERS) || ends_in_test(name) {
        return true;
    }
    TESTS.iter().filter(|word| starts(name, word) && name.len() > word.len()).any(|word| {
        let next = name[word.len()];
        // A build variant's: src/testDebug.
        is_separator(next) && is_one(&name[word.len() + 1..], &HELPERS) || next.is_ascii_uppercase() && parent.is_some_and(|p| equal(p, "src"))
    })
}

const TESTS: [&str; 2] = ["test", "tests"];
const TEST_FOLDERS: [&str; 15] = [
    "test", "tests", "__tests__", "__test__", "__mocks__", "__snapshots__", "__fixtures__", "testdata", "testutil", "testutils", "testhelpers",
    "testsupport", "testfixtures", "e2e", "cypress",
];
const HELPERS: [&str; 17] = [
    "utils", "util", "helpers", "helper", "fixtures", "fixture", "data", "support", "resources", "lib", "common", "cases", "suite", "suites",
    "harness", "assets", "mocks",
];

fn is_test_file(name: &[u8], folders: &[&[u8]]) -> bool {
    let Some(dot) = name.iter().rposition(|b| *b == b'.').filter(|dot| *dot > 0) else { return ends_in_test(name) };
    let (stem, ext) = (&name[..dot], &name[dot + 1..]);
    if is_one(ext, &DOCUMENTS) {
        return false;
    }
    if is_one(stem, &TESTS) || equal(stem, "conftest") || ends_in_test(stem) {
        return true;
    }
    // order.test.tsx.snap
    if stem.split(|b| *b == b'.').filter(|p| !p.is_empty()).skip(1).any(|part| is_one(part, &TESTS)) {
        return true;
    }
    if is_one(ext, &SCRIPTS) && (ends_in_word(stem, "cy") || ends_in_word(stem, "e2e")) {
        return true;
    }
    // "Spec" alone is a name programs give their own things, so it counts where tests are called that.
    let among_specs = || folders.iter().any(|f| equal(f, "spec") || equal(f, "specs"));
    if is_one(ext, &SPEC_LANGUAGES) && (ends_in_word(stem, "spec") || among_specs()) {
        return true;
    }
    if is_one(ext, &SPEC_NAMES) && stem.ends_with(b"Spec") {
        return true;
    }
    let integration = |word: &&str| stem.strip_suffix(word.as_bytes()).and_then(|before| before.last()).is_some_and(|b| !b.is_ascii_uppercase());
    if is_one(ext, &JVM) && INTEGRATION.iter().any(integration) {
        return true;
    }
    if starts(stem, "test_") && (is_one(ext, &SPEC_LANGUAGES) || is_one(ext, &OTHER_LANGUAGES)) {
        return true;
    }
    starts(stem, "test-") && (is_one(ext, &SCRIPTS) || equal(ext, "r"))
}

const DOCUMENTS: [&str; 9] = ["md", "mdx", "markdown", "txt", "rst", "adoc", "pdf", "doc", "docx"];
const SCRIPTS: [&str; 9] = ["js", "jsx", "ts", "tsx", "mjs", "cjs", "mts", "cts", "ets"];
/// Where tests are called specs, and where they begin with "test_".
const SPEC_LANGUAGES: [&str; 29] = [
    "js", "jsx", "ts", "tsx", "mjs", "cjs", "mts", "cts", "ets", "coffee", "vue", "rb", "py", "php", "lua", "ex", "exs", "cr", "dart", "go", "rs", "cs",
    "java", "kt", "kts", "groovy", "scala", "swift", "hs",
];
const OTHER_LANGUAGES: [&str; 14] = ["clj", "c", "cc", "cpp", "cxx", "h", "hpp", "m", "mm", "sh", "r", "jl", "pl", "zig"];
/// Where a test's name ends in "Spec", and in "IT" for an integration test.
const SPEC_NAMES: [&str; 3] = ["groovy", "scala", "hs"];
const JVM: [&str; 4] = ["java", "kt", "groovy", "scala"];
const INTEGRATION: [&str; 2] = ["IT", "ITCase"];

// MARK: Words

/// "OrderTest", "OrderTests", "order_test", "order-tests", "Orders.Tests", "OrderTestCase"; not "latest", nor what is called
/// a test and is none: an A/B test, a hit test, a back test, a speed test.
fn ends_in_test(name: &[u8]) -> bool {
    for word in ENDINGS.iter().filter(|word| ends(name, word) && name.len() > word.len()) {
        let start = name.len() - word.len();
        let mut before = &name[..start];
        if is_separator(before[start - 1]) {
            before = &before[..start - 1];
        } else if &name[start..start + 2] != b"Te" {
            continue;
        }
        return !OTHER_TESTS.iter().any(|kind| ends(before, kind) && begins_word(before, before.len() - kind.len()));
    }
    false
}

const ENDINGS: [&str; 3] = ["test", "tests", "testcase"];
const OTHER_TESTS: [&str; 4] = ["ab", "hit", "back", "speed"];

/// Whether `word` ends `name` after a separator: "order.spec", "order_spec".
fn ends_in_word(name: &[u8], word: &str) -> bool {
    name.len() > word.len() && ends(name, word) && is_separator(name[name.len() - word.len() - 1])
}

fn begins_word(name: &[u8], at: usize) -> bool {
    at == 0 || name[at].is_ascii_uppercase() || is_separator(name[at - 1])
}

fn is_separator(byte: u8) -> bool {
    matches!(byte, b'_' | b'-' | b'.' | b' ')
}

fn is_one(name: &[u8], words: &[&str]) -> bool {
    words.iter().any(|word| equal(name, word))
}

fn equal(name: &[u8], word: &str) -> bool {
    name.eq_ignore_ascii_case(word.as_bytes())
}

fn starts(name: &[u8], word: &str) -> bool {
    name.len() >= word.len() && equal(&name[..word.len()], word)
}

fn ends(name: &[u8], word: &str) -> bool {
    name.len() >= word.len() && equal(&name[name.len() - word.len()..], word)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_shared_cases() {
        let cases = include_str!("../../../../Tests/TestFiles/cases.txt");
        let (mut tests, mut others) = (0, 0);
        for line in cases.lines() {
            let (path, wanted) = match (line.strip_prefix("+ "), line.strip_prefix("- ")) {
                (Some(path), _) => (path, true),
                (_, Some(path)) => (path, false),
                _ => continue,
            };
            assert_eq!(is_test(path), wanted, "“{path}”");
            *(if wanted { &mut tests } else { &mut others }) += 1;
        }
        assert!(tests > 50 && others > 35, "{tests} and {others}");
    }

    #[test]
    fn only_both_kinds_together_are_mixed() {
        let mixed = |paths: &[&str]| are_mixed(&paths.iter().map(|p| FileChange::new(*p, None, ChangeKind::Modified)).collect::<Vec<_>>());
        assert!(!mixed(&[]));
        assert!(!mixed(&["a.rs", "b.rs"]));
        assert!(!mixed(&["a_test.rs", "tests/b.rs"]));
        assert!(mixed(&["a.rs", "tests/b.rs"]));
        assert!(mixed(&["tests/b.rs", "c.rs"]));
    }
}
