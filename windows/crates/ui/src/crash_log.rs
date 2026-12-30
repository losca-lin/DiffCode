//! `crash.log` beside the settings: what went wrong when DiffCode ended by a fault of its own. The release build ends at
//! once then and has nobody to tell, and Windows' own record names no place in the code (#217). It stays on the computer.

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::OnceLock;

/// The newest entries are kept, up to about this many bytes.
const MOST: usize = 64 * 1024;

pub const FILE: &str = "crash.log";

/// From here on a fault is written down in `folder`, before what happens then happens.
pub fn keep_in(folder: PathBuf) {
    static FOLDER: OnceLock<PathBuf> = OnceLock::new();
    if FOLDER.set(folder).is_err() {
        return;
    }
    let before = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |info| {
        if let Some(folder) = FOLDER.get() {
            let thread = std::thread::current();
            // "panicked at <file>:<line>:<column>:" and the message.
            add(folder, &entry(thread.name().unwrap_or("?"), &info.to_string()));
        }
        before(info);
    }));
}

fn entry(thread: &str, what: &str) -> String {
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_secs() as i64);
    let (version, system) = (env!("CARGO_PKG_VERSION"), std::env::consts::OS);
    format!("{} DiffCode {version} {system}, thread {thread}\n{what}\n\n", crate::core::util::date_time_text(now))
}

fn add(folder: &Path, entry: &str) {
    let file = folder.join(FILE);
    let mut text = fs::read(&file).map(|bytes| String::from_utf8_lossy(&bytes).into_owned()).unwrap_or_default();
    text.push_str(entry);
    if text.len() > MOST {
        // From the start of an entry on: they are parted by empty lines.
        let from = crate::core::text_editing::floor_boundary(&text, text.len() - MOST);
        let from = text[from..].find("\n\n").map_or(from, |i| from + i + 2);
        text.drain(..from);
    }
    let _ = fs::create_dir_all(folder);
    let _ = fs::write(&file, text);
}

#[cfg(test)]
mod tests {
    use super::*;

    /// In a process of its own, which ends by the fault.
    #[test]
    fn a_fault_is_written_down() {
        const WHERE: &str = "DIFFCODE_CRASH_LOG_TEST";
        if let Some(folder) = std::env::var_os(WHERE) {
            keep_in(PathBuf::from(folder));
            let lines: Vec<u8> = Vec::new();
            let _ = std::thread::Builder::new().name("reader".into()).spawn(move || lines[std::hint::black_box(3)]).unwrap().join();
            return;
        }
        let dir = tempfile::tempdir().unwrap();
        let of_its_own = std::process::Command::new(std::env::current_exe().unwrap())
            .args(["--exact", "crash_log::tests::a_fault_is_written_down"])
            .env(WHERE, dir.path())
            .output()
            .unwrap();
        let text = fs::read_to_string(dir.path().join(FILE)).unwrap_or_else(|e| panic!("{e}: {of_its_own:?}"));
        assert!(text.contains("thread reader\npanicked at ") && text.contains("crash_log.rs:"), "{text}");
        assert!(text.contains("index out of bounds: the len is 0 but the index is 3"), "{text}");
    }

    #[test]
    fn the_newest_entries_stay() {
        let dir = tempfile::tempdir().unwrap();
        let folder = dir.path().join("DiffCode");
        let read = || fs::read_to_string(folder.join(FILE)).unwrap();
        add(&folder, &entry("main", "panicked at src/a.rs:1:2:\nindex out of bounds"));
        let first = read();
        assert!(first.contains(&format!("DiffCode {}", env!("CARGO_PKG_VERSION"))) && first.contains("thread main\npanicked at src/a.rs:1:2:\nindex out of bounds\n\n"), "{first}");
        for i in 0..400 {
            add(&folder, &entry("读取", &format!("第 {i} 次 {}", "错".repeat(100))));
        }
        let text = read();
        assert!(text.len() <= MOST && text.len() > MOST / 2, "{}", text.len());
        assert!(!text.contains("a.rs") && text.contains("第 399 次") && text.ends_with("\n\n"));
        assert!(text.split("\n\n").filter(|e| !e.is_empty()).all(|e| e.contains(" DiffCode ") && e.contains("读取\n第 ")), "whole entries only");
    }
}
