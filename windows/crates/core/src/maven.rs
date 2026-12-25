//! A Maven project as the tool window shows it: the pom files, the modules they name, and the goals that run on them.
//!
//! The parser is a small scanner rather than an XML crate: the tool window reads a handful of elements, and the
//! installer stays small. It follows the same rules Maven does for what it shows — a module inherits the group and the
//! version it does not write from its `<parent>`, and a project without a pom at its root is searched a few folders
//! down, skipping the folders a build writes into.

use std::collections::VecDeque;
use std::io::{BufRead, BufReader};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

/// A dependency as the `<dependencies>` of a pom writes it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Dependency {
    pub group_id: String,
    pub artifact_id: String,
    pub version: String,
    pub scope: String,
}

impl Dependency {
    /// "spring-boot-starter-web 3.2.0".
    pub fn label(&self) -> String {
        if self.version.is_empty() {
            self.artifact_id.clone()
        } else {
            format!("{} {}", self.artifact_id, self.version)
        }
    }

    /// "org.springframework.boot", with the scope after it when it is not the default one.
    pub fn detail(&self) -> String {
        if self.scope.is_empty() || self.scope == "compile" {
            self.group_id.clone()
        } else {
            format!("{}  ({})", self.group_id, self.scope)
        }
    }
}

/// One pom, as far as the window needs it.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Pom {
    pub path: PathBuf,
    pub group_id: String,
    pub artifact_id: String,
    pub version: String,
    pub packaging: String,
    pub name: Option<String>,
    pub modules: Vec<String>,
    pub dependencies: Vec<Dependency>,
    pub plugins: Vec<String>,
    /// The `<parent>` block's coordinates, which a module takes for its own where it writes none.
    pub parent_group_id: String,
    pub parent_version: String,
}

impl Pom {
    /// What the tree calls it: the artifactId, or the folder it sits in when the pom leaves it out.
    pub fn label(&self) -> String {
        if self.artifact_id.is_empty() {
            self.path.parent().and_then(|p| p.file_name()).map(|n| n.to_string_lossy().into_owned()).unwrap_or_default()
        } else {
            self.artifact_id.clone()
        }
    }

    /// "com.example:linksight-5g:1.4.0", with whatever of it the pom says.
    pub fn coordinate(&self) -> String {
        [self.group_id.as_str(), self.artifact_id.as_str(), self.version.as_str()]
            .iter()
            .filter(|s| !s.is_empty())
            .copied()
            .collect::<Vec<_>>()
            .join(":")
    }

    pub fn packaging(&self) -> &str {
        if self.packaging.is_empty() {
            "jar"
        } else {
            &self.packaging
        }
    }
}

/// A pom and the modules it names, as deep as the poms go.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct MavenProject {
    pub pom: Pom,
    pub children: Vec<MavenProject>,
}

impl MavenProject {
    /// Every pom of the tree, the root first.
    pub fn all(&self) -> Vec<&MavenProject> {
        let mut out = vec![self];
        for child in &self.children {
            out.extend(child.all());
        }
        out
    }
}

/// The goals the window lists under “Lifecycle”.
pub const PHASES: [&str; 8] = ["clean", "validate", "compile", "test", "package", "verify", "install", "deploy"];

/// The goals worth a click that are not phases.
pub const EXTRA_GOALS: [&str; 4] = ["dependency:tree", "dependency:resolve", "versions:display-dependency-updates", "clean install"];

/// Reads pom files and finds them in a project.
pub struct Reader;

impl Reader {
    /// The module tree of a project: its root pom and everything under it.
    pub fn read(project_root: &Path, depth: usize) -> Option<MavenProject> {
        let root_pom = project_root.join("pom.xml");
        if !root_pom.is_file() {
            return None;
        }
        let pom = parse(&root_pom)?;
        Some(MavenProject { pom: pom.clone(), children: Self::children_of(&pom, depth) })
    }

    /// Every pom in a project, however it is arranged: the ones a root pom names, or the ones found on disk when
    /// there is no pom at the top.
    pub fn read_all(project_root: &Path, depth: usize) -> Option<MavenProject> {
        if let Some(tree) = Self::read(project_root, depth) {
            return Some(tree);
        }
        let found = Self::find_poms(project_root, depth);
        let (first, rest) = found.split_first()?;
        let pom = parse(first)?;
        let children = rest.iter().filter_map(|p| parse(p).map(|pom| MavenProject { pom, children: Vec::new() })).collect();
        Some(MavenProject { pom, children })
    }

    /// The poms in a folder, or up to `depth` folders down; a build's own folders are not walked.
    pub fn find_poms(root: &Path, depth: usize) -> Vec<PathBuf> {
        let skipped = ["node_modules", ".git", "target", "build", ".build", "out", "dist"];
        let mut found = Vec::new();
        let mut queue: VecDeque<(PathBuf, usize)> = VecDeque::from([(root.to_path_buf(), 0)]);
        while let Some((folder, level)) = queue.pop_front() {
            let pom = folder.join("pom.xml");
            if pom.is_file() {
                found.push(pom);
            }
            if level >= depth {
                continue;
            }
            let Ok(entries) = std::fs::read_dir(&folder) else { continue };
            let mut folders: Vec<_> = entries
                .flatten()
                .filter(|e| e.file_type().map(|t| t.is_dir()).unwrap_or(false))
                .map(|e| e.path())
                .filter(|p| {
                    let name = p.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
                    !name.starts_with('.') && !skipped.contains(&name.as_str())
                })
                .collect();
            folders.sort();
            for folder in folders {
                queue.push_back((folder, level + 1));
            }
        }
        found
    }

    fn children_of(pom: &Pom, depth: usize) -> Vec<MavenProject> {
        if depth == 0 {
            return Vec::new();
        }
        let folder = pom.path.parent().map(Path::to_path_buf).unwrap_or_default();
        let mut out = Vec::new();
        for module in &pom.modules {
            let path = folder.join(module).join("pom.xml");
            let Some(parsed) = parse(&path) else { continue };
            out.push(MavenProject { pom: parsed.clone(), children: Self::children_of(&parsed, depth - 1) });
        }
        out
    }
}

/// One pom, read with a small scanner: only the elements the window shows, and only where they can mean it.
pub fn parse(path: &Path) -> Option<Pom> {
    let text = std::fs::read_to_string(path).ok()?;
    Some(parse_text(path, &text))
}

/// The scanner behind `parse`, over the pom's text: every tag in order, and the text of the ones that hold no other.
pub fn parse_text(path: &Path, text: &str) -> Pom {
    let mut pom = Pom { path: path.to_path_buf(), ..Pom::default() };
    let mut stack: Vec<String> = Vec::new();
    let mut dependency: Option<Dependency> = None;
    let mut i = 0usize;
    while let Some(offset) = text[i..].find('<') {
        let lt = i + offset;
        let Some(close) = text[lt..].find('>') else { break };
        let gt = lt + close;
        let tag = &text[lt + 1..gt];
        i = gt + 1;
        if tag.starts_with('!') || tag.starts_with('?') {
            if tag.starts_with("!--") {
                match text[i..].find("-->") {
                    Some(end) => i += end + 3,
                    None => break,
                }
            }
            continue;
        }
        let closing = tag.starts_with('/');
        let self_closing = tag.ends_with('/');
        let name = tag
            .trim_start_matches('/')
            .trim_end_matches('/')
            .split_whitespace()
            .next()
            .unwrap_or("")
            .to_string();
        if closing {
            if stack.last().map(|n| n == &name).unwrap_or(false) {
                stack.pop();
            }
            if name == "dependency" {
                if let Some(dep) = dependency.take() {
                    if !dep.artifact_id.is_empty() {
                        pom.dependencies.push(dep);
                    }
                }
            }
            continue;
        }
        stack.push(name.clone());
        let depth = stack.len();
        // A leaf's text: from here to its own closing tag, when it holds no other element.
        let mut value = "";
        if !self_closing {
            let end_tag = format!("</{name}>");
            if let Some(end) = text[i..].find(&end_tag) {
                let inner = &text[i..i + end];
                if !inner.contains('<') {
                    value = inner.trim();
                }
            }
        }
        match depth {
            2 => match name.as_str() {
                "groupId" => pom.group_id = value.to_string(),
                "artifactId" => pom.artifact_id = value.to_string(),
                "version" => pom.version = value.to_string(),
                "packaging" => pom.packaging = value.to_string(),
                "name" if !value.is_empty() => pom.name = Some(value.to_string()),
                _ => {}
            },
            3 => {
                let parent = stack.get(1).map(String::as_str).unwrap_or("");
                match (parent, name.as_str()) {
                    ("modules", "module") if !value.is_empty() => pom.modules.push(value.to_string()),
                    ("parent", "groupId") => pom.parent_group_id = value.to_string(),
                    ("parent", "version") => pom.parent_version = value.to_string(),
                    ("dependencies", "dependency") => {
                        dependency = Some(Dependency {
                            group_id: String::new(),
                            artifact_id: String::new(),
                            version: String::new(),
                            scope: String::new(),
                        })
                    }
                    _ => {}
                }
            }
            _ if depth >= 4 => {
                let grandparent = stack.get(stack.len() - 3).map(String::as_str).unwrap_or("");
                if grandparent == "dependencies" && name != "dependency" {
                    if let Some(dep) = dependency.as_mut() {
                        match name.as_str() {
                            "groupId" => dep.group_id = value.to_string(),
                            "artifactId" => dep.artifact_id = value.to_string(),
                            "version" => dep.version = value.to_string(),
                            "scope" => dep.scope = value.to_string(),
                            _ => {}
                        }
                    }
                } else if name == "artifactId"
                    && !value.is_empty()
                    && stack.iter().any(|n| n == "plugins")
                    && stack.iter().any(|n| n == "plugin")
                {
                    pom.plugins.push(value.to_string());
                }
            }
            _ => {}
        }
        if self_closing {
            stack.pop();
        }
    }
    // A module inherits what it leaves out from its `<parent>`, as Maven resolves it.
    if pom.group_id.is_empty() {
        pom.group_id = pom.parent_group_id.clone();
    }
    if pom.version.is_empty() {
        pom.version = pom.parent_version.clone();
    }
    pom
}

/// Where Maven is: the usual folders, then `PATH`.
pub fn maven_location() -> Option<PathBuf> {
    let names: &[&str] = if cfg!(windows) { &["mvn.cmd", "mvn.bat", "mvn"] } else { &["mvn"] };
    let mut folders: Vec<PathBuf> = Vec::new();
    if cfg!(windows) {
        for var in ["MAVEN_HOME", "M2_HOME"] {
            if let Ok(home) = std::env::var(var) {
                folders.push(PathBuf::from(home).join("bin"));
            }
        }
        for var in ["ProgramFiles", "ProgramData"] {
            if let Ok(base) = std::env::var(var) {
                folders.push(PathBuf::from(base).join("apache-maven").join("bin"));
            }
        }
    } else {
        folders.extend(["/opt/homebrew/bin", "/usr/local/bin", "/usr/share/maven/bin", "/opt/local/bin"].map(PathBuf::from));
    }
    if let Ok(path) = std::env::var("PATH") {
        folders.extend(std::env::split_paths(&path));
    }
    for folder in folders {
        for name in names {
            let candidate = folder.join(name);
            if candidate.is_file() {
                return Some(candidate);
            }
        }
    }
    None
}

/// A Maven run: its lines arriving as it prints them, and the exit status once it is over.
pub struct Run {
    pub lines: Arc<Mutex<String>>,
    /// Set when the run is over, with how it went.
    pub finished: Arc<AtomicBool>,
    pub status: Arc<Mutex<Option<i32>>>,
    /// The child, handed to the thread that waits for it — and kept reachable so Stop can end it.
    child: Arc<Mutex<Option<Child>>>,
}

impl Run {
    /// `mvn -B -f <pom> <goals>` in the pom's folder, its output read on a thread of its own.
    pub fn start(pom: &Path, goals: &[String], skip_tests: bool) -> Result<Run, String> {
        let mvn = maven_location().ok_or_else(|| "Maven not found: install it and try again".to_string())?;
        let mut command = Command::new(&mvn);
        command.arg("-B").arg("-f").arg(pom);
        for goal in goals {
            command.arg(goal);
        }
        if skip_tests {
            command.arg("-DskipTests");
        }
        if let Some(folder) = pom.parent() {
            command.current_dir(folder);
        }
        let mut env_opts = std::env::var("MAVEN_OPTS").unwrap_or_default();
        env_opts.push_str(" -Dstyle.color=never");
        command.env("MAVEN_OPTS", env_opts);
        command.stdout(Stdio::piped()).stderr(Stdio::piped()).stdin(Stdio::null());
        #[cfg(windows)]
        {
            // A console window must not flash up for a build started from a GUI.
            use std::os::windows::process::CommandExt;
            const CREATE_NO_WINDOW: u32 = 0x0800_0000;
            command.creation_flags(CREATE_NO_WINDOW);
        }
        #[cfg(unix)]
        {
            // Its own process group, so Stop ends Maven's children with it: `mvn` is a shell script that starts java.
            use std::os::unix::process::CommandExt;
            command.process_group(0);
        }
        let mut child = command.spawn().map_err(|e| format!("Maven did not start: {e}"))?;
        let lines = Arc::new(Mutex::new(String::new()));
        let finished = Arc::new(AtomicBool::new(false));
        let status = Arc::new(Mutex::new(None));
        for stream in [child.stdout.take().map(|s| Box::new(s) as Box<dyn std::io::Read + Send>), child.stderr.take().map(|s| Box::new(s) as Box<dyn std::io::Read + Send>)].into_iter().flatten() {
            let lines = Arc::clone(&lines);
            std::thread::spawn(move || {
                let reader = BufReader::new(stream);
                for line in reader.split(b'\n') {
                    let Ok(mut line) = line else { break };
                    line.push(b'\n');
                    let text = String::from_utf8_lossy(&line).into_owned();
                    if let Ok(mut buffer) = lines.lock() {
                        buffer.push_str(&text);
                        // A runaway build must not grow the window's text without end.
                        if buffer.len() > 400_000 {
                            let keep = buffer.len() - 200_000;
                            buffer.drain(..keep);
                        }
                    }
                }
            });
        }
        let status_clone = Arc::clone(&status);
        let finished_clone = Arc::clone(&finished);
        let shared = Arc::new(Mutex::new(Some(child)));
        let waiter = Arc::clone(&shared);
        std::thread::spawn(move || {
            let taken = waiter.lock().ok().and_then(|mut slot| slot.take());
            let code = taken.and_then(|mut waited| waited.wait().ok()).and_then(|s| s.code());
            if let Ok(mut slot) = status_clone.lock() {
                *slot = code;
            }
            finished_clone.store(true, Ordering::SeqCst);
        });
        Ok(Run { lines, finished, status, child: shared })
    }

    /// What Maven has printed so far.
    pub fn output(&self) -> String {
        self.lines.lock().map(|b| b.clone()).unwrap_or_default()
    }

    pub fn is_finished(&self) -> bool {
        self.finished.load(Ordering::SeqCst)
    }

    pub fn exit_code(&self) -> Option<i32> {
        self.status.lock().ok().and_then(|s| *s)
    }

    /// Ends the run: the whole process group where there is one, so Maven's java does not outlive it.
    pub fn stop(&self) -> bool {
        let Some(mut child) = self.child.lock().ok().and_then(|mut slot| slot.take()) else { return false };
        let pid = child.id();
        #[cfg(windows)]
        {
            // `mvn.cmd` starts java as a child of its own: taskkill /T takes the tree.
            let _ = Command::new("taskkill")
                .args(["/PID", &pid.to_string(), "/T", "/F"])
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .status();
        }
        #[cfg(unix)]
        {
            let _ = Command::new("kill")
                .args(["-TERM", &format!("-{pid}")])
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .status();
        }
        let _ = child.kill();
        if let Ok(mut slot) = self.status.lock() {
            *slot = Some(-15);
        }
        self.finished.store(true, Ordering::SeqCst);
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    fn write(dir: &Path, name: &str, text: &str) -> PathBuf {
        std::fs::create_dir_all(dir).unwrap();
        let path = dir.join(name);
        let mut file = std::fs::File::create(&path).unwrap();
        file.write_all(text.as_bytes()).unwrap();
        path
    }

    const PARENT: &str = r#"<project xmlns="http://maven.apache.org/POM/4.0.0">
  <modelVersion>4.0.0</modelVersion>
  <parent>
    <groupId>com.example</groupId>
    <artifactId>parent</artifactId>
    <version>9.9.9</version>
  </parent>
  <groupId>com.example</groupId>
  <artifactId>linksight-5g</artifactId>
  <version>1.4.0</version>
  <packaging>pom</packaging>
  <name>LinkSight 5G</name>
  <modules>
    <module>linksight5g-common</module>
    <module>linksight5g-web</module>
  </modules>
  <dependencies>
    <dependency>
      <groupId>org.springframework.boot</groupId>
      <artifactId>spring-boot-starter-web</artifactId>
      <version>3.2.0</version>
    </dependency>
    <dependency>
      <groupId>mysql</groupId>
      <artifactId>mysql-connector-java</artifactId>
      <version>8.0.33</version>
      <scope>runtime</scope>
    </dependency>
  </dependencies>
  <build>
    <plugins>
      <plugin>
        <groupId>org.apache.maven.plugins</groupId>
        <artifactId>maven-compiler-plugin</artifactId>
      </plugin>
    </plugins>
  </build>
</project>
"#;

    const MODULE: &str = r#"<project xmlns="http://maven.apache.org/POM/4.0.0">
  <modelVersion>4.0.0</modelVersion>
  <parent>
    <groupId>com.example</groupId>
    <artifactId>linksight-5g</artifactId>
    <version>1.4.0</version>
  </parent>
  <artifactId>linksight5g-common</artifactId>
</project>
"#;

    /// The root's own coordinates, not its parent's; modules, dependencies with their scope, and plugin names.
    #[test]
    fn a_pom_is_read_for_its_coordinates_modules_dependencies_and_plugins() {
        let pom = parse_text(Path::new("/tmp/x/pom.xml"), PARENT);
        assert_eq!(pom.group_id, "com.example");
        assert_eq!(pom.artifact_id, "linksight-5g");
        assert_eq!(pom.version, "1.4.0");
        assert_eq!(pom.packaging(), "pom");
        assert_eq!(pom.modules, vec!["linksight5g-common", "linksight5g-web"]);
        assert_eq!(pom.dependencies.len(), 2);
        assert_eq!(pom.dependencies[0].artifact_id, "spring-boot-starter-web");
        assert_eq!(pom.dependencies[0].version, "3.2.0");
        assert_eq!(pom.dependencies[1].scope, "runtime");
        assert_eq!(pom.plugins, vec!["maven-compiler-plugin"]);
        assert_eq!(pom.label(), "linksight-5g");
        assert_eq!(pom.coordinate(), "com.example:linksight-5g:1.4.0");
    }

    /// A module that writes neither group nor version takes the parent's, as Maven resolves them.
    #[test]
    fn a_module_inherits_the_group_and_version_it_does_not_write() {
        let pom = parse_text(Path::new("/tmp/x/linksight5g-common/pom.xml"), MODULE);
        assert_eq!(pom.artifact_id, "linksight5g-common");
        assert_eq!(pom.group_id, "com.example");
        assert_eq!(pom.version, "1.4.0");
        assert_eq!(pom.coordinate(), "com.example:linksight5g-common:1.4.0");
    }

    /// The module tree follows the `<modules>` it is given.
    #[test]
    fn the_module_tree_follows_the_poms_modules() {
        let dir = tempfile::tempdir().unwrap();
        write(dir.path(), "pom.xml", PARENT);
        write(&dir.path().join("linksight5g-common"), "pom.xml", MODULE);
        write(&dir.path().join("linksight5g-web"), "pom.xml", &MODULE.replace("linksight5g-common", "linksight5g-web"));
        let tree = Reader::read(dir.path(), 4).unwrap();
        assert_eq!(tree.pom.artifact_id, "linksight-5g");
        assert_eq!(tree.children.len(), 2);
        assert_eq!(tree.children[0].pom.artifact_id, "linksight5g-common");
        assert_eq!(tree.all().len(), 3);
    }

    /// A pom one folder down is found when the project has none at its root, and `target/` is not walked.
    #[test]
    fn a_pom_below_the_root_is_found_and_build_folders_are_skipped() {
        let dir = tempfile::tempdir().unwrap();
        write(&dir.path().join("linksight-5g"), "pom.xml", PARENT);
        write(&dir.path().join("target/clone"), "pom.xml", PARENT);
        let found = Reader::find_poms(dir.path(), 3);
        assert_eq!(found.len(), 1);
        assert!(found[0].ends_with("linksight-5g/pom.xml"));
        assert_eq!(Reader::read_all(dir.path(), 3).unwrap().pom.artifact_id, "linksight-5g");
    }

    /// Comments, self-closing elements and properties choose nothing wrongly.
    #[test]
    fn a_comment_and_a_property_do_not_become_coordinates() {
        let text = r#"<project>
  <!-- <artifactId>not-this</artifactId> -->
  <groupId>${project.groupId}</groupId>
  <artifactId>real</artifactId>
  <properties><version>9.9</version></properties>
</project>"#;
        let pom = parse_text(Path::new("/tmp/x/pom.xml"), text);
        assert_eq!(pom.artifact_id, "real");
        assert!(pom.dependencies.is_empty());
        assert!(pom.modules.is_empty());
    }
}
