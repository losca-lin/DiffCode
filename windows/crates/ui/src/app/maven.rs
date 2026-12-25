//! The Maven tool window's state: the project's modules and their groups, what Maven printed, and the run in flight.

use std::collections::HashSet;
use std::path::{Path, PathBuf};

use crate::core::lf;
use crate::core::maven::{self, MavenProject, Run};
use crate::widgets::Scroll;

/// One line of the window's tree.
#[derive(Clone, Debug, PartialEq)]
pub struct MavenRow {
    /// What a fold remembers.
    pub key: String,
    pub depth: usize,
    pub label: String,
    /// The artifact's coordinate, or a dependency's group and scope.
    pub detail: String,
    pub kind: MavenKind,
    pub foldable: bool,
    pub open: bool,
    /// The goal a click runs, and on which pom.
    pub goal: Option<(PathBuf, String)>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MavenKind {
    Module,
    Group,
    Goal,
    Plugin,
    Dependency,
}

/// What the last goal run was, and how it ended — the row it was run from is underlined with the answer.
#[derive(Clone, Debug, PartialEq)]
pub struct LastRun {
    pub goal: String,
    /// The pom it was run on: the same goal in another module is another run.
    pub pom: PathBuf,
    /// None while it runs; the exit status (or -15 for a run stopped by hand) after.
    pub code: Option<i32>,
}

/// The window's state: opened for a project, reloadable, with one run at a time.
#[derive(Default)]
pub struct MavenState {
    /// Whether the panel is on screen. It stays where it was left, like the terminal's (#Maven as a panel).
    pub shown: bool,
    /// How wide the panel is, in points, dragged by its edge.
    pub width: f32,
    /// The goal last run from the tree, and how it ended.
    pub last_run: Option<LastRun>,
    /// The row a click picked, by its key: it stays lit while the panel is open.
    pub selected: Option<String>,
    pub root: Option<PathBuf>,
    pub tree: Option<MavenProject>,
    /// Folded keys, the other way round from the tree's own sets: what the user closed.
    pub closed: HashSet<String>,
    pub output: String,
    pub running: bool,
    pub skip_tests: bool,
    /// The goal the toolbar's Run button repeats.
    pub last_goal: Option<String>,
    pub scroll: Scroll,
    pub output_scroll: Scroll,
    /// The `$ mvn …` line the output pane starts with.
    header: String,
    run: Option<Run>,
}

impl MavenState {
    /// How wide the panel is: as wide as it was dragged to, or a third of a 1000-point window the first time.
    pub fn width_or_default(&self) -> f32 {
        if self.width > 0.0 { self.width } else { 400.0 }
    }

    /// Opens the window on a project: its poms read now, the groups above its modules open.
    pub fn open(&mut self, root: &Path) {
        self.root = Some(root.to_path_buf());
        self.reload();
        self.skip_tests = true;
    }

    /// Keeps the panel on the project that is on screen: another project means its own poms, read again.
    pub fn sync_to(&mut self, root: &Path) {
        if self.is_open_on(root) {
            return;
        }
        self.open(root);
    }

    pub fn reload(&mut self) {
        let Some(root) = self.root.clone() else { return };
        self.tree = maven::Reader::read_all(&root, 4);
    }

    /// Runs a goal on a pom, if nothing else is running.
    pub fn run_goal(&mut self, pom: &Path, goal: &str) {
        if self.running {
            return;
        }
        let goals: Vec<String> = goal.split_whitespace().map(str::to_string).collect();
        if goals.is_empty() {
            return;
        }
        self.last_goal = Some(goal.to_string());
        self.last_run = Some(LastRun { goal: goal.to_string(), pom: pom.to_path_buf(), code: None });
        let skip = if self.skip_tests { " -DskipTests" } else { "" };
        self.header = format!("$ mvn -B -f {} {}{}\n", pom.display(), goals.join(" "), skip);
        self.output = self.header.clone();
        match Run::start(pom, &goals, self.skip_tests) {
            Ok(run) => {
                self.run = Some(run);
                self.running = true;
            }
            Err(message) => {
                self.output.push_str(&format!("\n{message}\n"));
                self.running = false;
            }
        }
    }

    /// Runs the goal the toolbar last ran, or `validate` the first time.
    pub fn run_default(&mut self) {
        let Some(tree) = self.tree.clone() else { return };
        let goal = self.last_goal.clone().unwrap_or_else(|| "validate".to_string());
        self.run_goal(&tree.pom.path, &goal);
    }

    /// Takes what Maven printed since the last frame, and notices the end of the run.
    pub fn poll(&mut self) {
        let Some(run) = &self.run else { return };
        let text = run.output();
        if !text.is_empty() {
            self.output = format!("{}{}", self.header, text);
        }
        if run.is_finished() {
            let code = run.exit_code().unwrap_or(-1);
            if let Some(last) = self.last_run.as_mut() {
                last.code = Some(code);
            }
            let line = lf!("[finished with status {code}]\n", "[结束，退出码 {code}]\n");
            self.output.push_str(&line);
            self.running = false;
            self.run = None;
        }
    }

    /// Empties what Maven printed (and the `$ mvn …` line with it).
    pub fn clear_output(&mut self) {
        self.output.clear();
        self.header.clear();
    }

    /// Ends the run in flight, and says so in the output.
    pub fn stop(&mut self) {
        let Some(run) = self.run.take() else { return };
        let stopped = run.stop();
        if let Some(last) = self.last_run.as_mut() {
            last.code = Some(-15);
        }
        if stopped {
            self.output.push_str(&lf!("[stopped]\n", "[已停止]\n"));
        }
        self.running = false;
    }

    /// Whether a goal is one the skip-tests switch leaves nothing to do in.
    pub fn is_skipped(&self, goal: &str) -> bool {
        self.skip_tests && (goal == "test" || goal == "clean install" || goal.starts_with("verify"))
    }

    pub fn is_open_on(&self, root: &Path) -> bool {
        self.root.as_deref() == Some(root)
    }

    /// Every key a fold can be remembered under, open or not.
    fn all_fold_keys(&self) -> Vec<String> {
        let mut keys = Vec::new();
        fn walk(project: &MavenProject, keys: &mut Vec<String>) {
            keys.push(format!("m:{}", project.pom.path.display()));
            for group in ["lifecycle", "plugins", "dependencies"] {
                keys.push(format!("g:{}|{group}", project.pom.path.display()));
            }
            for child in &project.children {
                walk(child, keys);
            }
        }
        if let Some(tree) = &self.tree {
            walk(tree, &mut keys);
        }
        keys
    }

    /// Folds everything away, or opens everything: whichever the tree is not doing now.
    pub fn toggle_folds(&mut self) {
        let keys = self.all_fold_keys();
        let any_open = keys.iter().any(|k| !self.closed.contains(k));
        if any_open {
            self.closed.extend(keys);
        } else {
            self.closed.clear();
        }
    }

    /// Whether the tree still has something to fold away.
    pub fn has_open_folds(&self) -> bool {
        self.all_fold_keys().iter().any(|k| !self.closed.contains(k))
    }

    pub fn is_closed(&self, key: &str) -> bool {
        self.closed.contains(key)
    }

    pub fn toggle(&mut self, key: &str) {
        if !self.closed.remove(key) {
            self.closed.insert(key.to_string());
        }
    }

    /// The tree as lines, in the order the window shows them.
    pub fn rows(&self) -> Vec<MavenRow> {
        let Some(tree) = &self.tree else { return Vec::new() };
        let mut out = Vec::new();
        self.push_module(tree, 0, &mut out);
        out
    }

    fn push_module(&self, project: &MavenProject, depth: usize, out: &mut Vec<MavenRow>) {
        let pom = &project.pom;
        let key = format!("m:{}", pom.path.display());
        let open = !self.is_closed(&key);
        out.push(MavenRow {
            key: key.clone(),
            depth,
            label: pom.label(),
            detail: pom.coordinate(),
            kind: MavenKind::Module,
            foldable: true,
            open,
            goal: None,
        });
        if !open {
            return;
        }
        for (group, title) in [
            ("lifecycle", crate::core::lang::l("Lifecycle", "生命周期")),
            ("plugins", crate::core::lang::l("Plugins", "插件")),
            ("dependencies", crate::core::lang::l("Dependencies", "依赖项")),
        ] {
            let empty = match group {
                "plugins" => pom.plugins.is_empty(),
                "dependencies" => pom.dependencies.is_empty(),
                _ => false,
            };
            if empty {
                continue;
            }
            let group_key = format!("g:{}|{group}", pom.path.display());
            let group_open = !self.is_closed(&group_key);
            out.push(MavenRow {
                key: group_key.clone(),
                depth: depth + 1,
                label: title.to_string(),
                detail: String::new(),
                kind: MavenKind::Group,
                foldable: true,
                open: group_open,
                goal: None,
            });
            if !group_open {
                continue;
            }
            match group {
                "lifecycle" => {
                    for goal in maven::PHASES.iter().chain(maven::EXTRA_GOALS.iter()) {
                        out.push(MavenRow {
                            key: format!("{group_key}|{goal}"),
                            depth: depth + 2,
                            label: (*goal).to_string(),
                            detail: String::new(),
                            kind: MavenKind::Goal,
                            foldable: false,
                            open: false,
                            goal: Some((pom.path.clone(), (*goal).to_string())),
                        });
                    }
                }
                "plugins" => {
                    for (i, plugin) in pom.plugins.iter().enumerate() {
                        out.push(MavenRow {
                            key: format!("{group_key}|{i}"),
                            depth: depth + 2,
                            label: plugin.clone(),
                            detail: String::new(),
                            kind: MavenKind::Plugin,
                            foldable: false,
                            open: false,
                            goal: None,
                        });
                    }
                }
                _ => {
                    for (i, dependency) in pom.dependencies.iter().enumerate() {
                        out.push(MavenRow {
                            key: format!("{group_key}|{i}"),
                            depth: depth + 2,
                            label: dependency.label(),
                            detail: dependency.detail(),
                            kind: MavenKind::Dependency,
                            foldable: false,
                            open: false,
                            goal: None,
                        });
                    }
                }
            }
        }
        for child in &project.children {
            self.push_module(child, depth + 1, out);
        }
    }
}
