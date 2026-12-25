import Foundation

/// One `pom.xml`, as far as the Maven tool window needs it: what the project is called, how it is packaged, and the
/// modules, dependencies and plugins written in it.
struct MavenPom {
    struct Dependency: Identifiable, Hashable {
        var groupId: String
        var artifactId: String
        var version: String
        var scope: String

        var id: String { groupId + ":" + artifactId + ":" + version + ":" + scope }
        var label: String { artifactId + (version.isEmpty ? "" : " " + version) }
        var detail: String { groupId + (scope.isEmpty || scope == "compile" ? "" : "  (" + scope + ")") }
    }

    var url: URL
    var groupId = ""
    var artifactId = ""
    var version = ""
    var packaging = "jar"
    var name: String?
    var modules: [String] = []
    var dependencies: [Dependency] = []
    var plugins: [String] = []

    /// What the tree calls it: the artifactId, or the folder it sits in when the pom leaves it out.
    var label: String {
        artifactId.isEmpty ? url.deletingLastPathComponent().lastPathComponent : artifactId
    }

    var coordinate: String {
        [groupId, artifactId, version].filter { !$0.isEmpty }.joined(separator: ":")
    }
}

/// A pom and the modules it names, read as deep as the poms go.
struct MavenProject {
    var pom: MavenPom
    var children: [MavenProject] = []

    /// Every pom in the tree, the root first.
    var all: [MavenProject] {
        [self] + children.flatMap(\.all)
    }
}

/// The goals IntelliJ lists under "Lifecycle".
enum MavenLifecycle {
    static let phases = ["clean", "validate", "compile", "test", "package", "verify", "install", "deploy"]

    /// The goals worth a one-click run that are not phases.
    static let extras = ["dependency:tree", "dependency:resolve", "versions:display-dependency-updates", "clean install"]
}

/// Reads `pom.xml` files, and finds them in a project.
enum MavenReader {
    /// The module tree of a project: its root pom and everything under it.
    static func read(projectRoot: URL, depth: Int = 4) -> MavenProject? {
        let rootPom = projectRoot.appendingPathComponent("pom.xml")
        guard FileManager.default.fileExists(atPath: rootPom.path), let pom = parse(rootPom) else { return nil }
        return MavenProject(pom: pom, children: children(of: pom, depth: depth))
    }

    /// Every pom in a project, however it is arranged: the ones a root pom names, or the ones found on disk when
    /// there is no pom at the top.
    static func readAll(projectRoot: URL, depth: Int = 4) -> MavenProject? {
        if let tree = read(projectRoot: projectRoot, depth: depth) { return tree }
        let found = findPoms(in: projectRoot, depth: depth)
        guard let first = found.first, let pom = parse(first) else { return nil }
        return MavenProject(pom: pom, children: found.dropFirst().compactMap { url in parse(url).map { MavenProject(pom: $0) } })
    }

    /// The pom in a folder, or the first one up to `depth` folders down.
    static func findPoms(in root: URL, depth: Int = 3) -> [URL] {
        var found: [URL] = []
        var queue: [(URL, Int)] = [(root, 0)]
        let skipped: Set<String> = ["node_modules", ".git", "target", "build", ".build", "out", "dist"]
        while let (folder, level) = queue.first {
            queue.removeFirst()
            let pom = folder.appendingPathComponent("pom.xml")
            if FileManager.default.fileExists(atPath: pom.path) { found.append(pom) }
            guard level < depth else { continue }
            let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                                        options: [.skipsHiddenFiles])) ?? []
            for entry in entries {
                var isFolder: ObjCBool = false
                guard FileManager.default.fileExists(atPath: entry.path, isDirectory: &isFolder), isFolder.boolValue,
                      !skipped.contains(entry.lastPathComponent) else { continue }
                queue.append((entry, level + 1))
            }
        }
        return found
    }

    /// The poms a pom names as modules, and those they name in turn.
    static func children(of pom: MavenPom, depth: Int) -> [MavenProject] {
        guard depth > 0 else { return [] }
        let folder = pom.url.deletingLastPathComponent()
        return pom.modules.compactMap { module in
            let modulePom = folder.appendingPathComponent(module).appendingPathComponent("pom.xml")
            guard let parsed = parse(modulePom) else { return nil }
            return MavenProject(pom: parsed, children: children(of: parsed, depth: depth - 1))
        }
    }

    /// One pom, read with a streaming XML parser: only the fields the tool window shows.
    static func parse(_ url: URL) -> MavenPom? {
        guard let parser = XMLParser(contentsOf: url) else { return nil }
        let delegate = PomDelegate(url: url)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        guard parser.parse() else { return delegate.pom.artifactId.isEmpty ? nil : delegate.pom }
        var pom = delegate.pom
        // A module inherits the group and version it does not write itself from its `<parent>`, as Maven resolves them.
        if pom.groupId.isEmpty { pom.groupId = delegate.parentGroupId }
        if pom.version.isEmpty { pom.version = delegate.parentVersion }
        return pom.artifactId.isEmpty ? nil : pom
    }
}

/// The XML callbacks behind `MavenReader.parse`.
private final class PomDelegate: NSObject, XMLParserDelegate {
    var pom: MavenPom
    /// The `<parent>` block's coordinates, which a module takes for its own where it leaves them out.
    private(set) var parentGroupId = ""
    private(set) var parentVersion = ""
    private var path: [String] = []
    private var text = ""
    private var dependency: MavenPom.Dependency?

    init(url: URL) {
        pom = MavenPom(url: url)
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        path.append(elementName)
        text = ""
        if path.count >= 2, path[path.count - 2] == "dependencies", elementName == "dependency" {
            dependency = MavenPom.Dependency(groupId: "", artifactId: "", version: "", scope: "")
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let depth = path.count
        // `project/artifactId`, not a parent's or a plugin's: the depth keeps those out.
        if depth == 2 {
            switch elementName {
            case "groupId": pom.groupId = value
            case "artifactId": pom.artifactId = value
            case "version": pom.version = value
            case "packaging": if !value.isEmpty { pom.packaging = value }
            case "name": pom.name = value.isEmpty ? nil : value
            default: break
            }
        } else if depth == 3, path[1] == "modules", elementName == "module" {
            if !value.isEmpty { pom.modules.append(value) }
        } else if depth == 3, path[1] == "parent" {
            switch elementName {
            case "groupId": parentGroupId = value
            case "version": parentVersion = value
            default: break
            }
        } else if depth >= 4, path[path.count - 3] == "dependencies", elementName != "dependency" {
            switch elementName {
            case "groupId": dependency?.groupId = value
            case "artifactId": dependency?.artifactId = value
            case "version": dependency?.version = value
            case "scope": dependency?.scope = value
            default: break
            }
        } else if elementName == "artifactId", path.contains("plugins"), path.contains("plugin") {
            if !value.isEmpty { pom.plugins.append(value) }
        }
        if elementName == "dependency", let finished = dependency, !finished.artifactId.isEmpty {
            pom.dependencies.append(finished)
            dependency = nil
        }
        if !path.isEmpty { path.removeLast() }
        text = ""
    }
}

/// Runs Maven for the tool window and keeps what it printed.
@MainActor
@Observable
final class MavenRunner {
    /// Everything Maven has printed so far, oldest first.
    var output = ""
    var running = false
    /// Skip the tests of every goal that runs them.
    var skipTests = true
    /// The goal last run, and on which pom: the row it came from keeps a tint and a line while it runs and after.
    var lastGoal: String?
    var lastPom: URL?
    /// Nil while it runs; the exit status once it is over (or -15 when it was stopped by hand).
    var lastStatus: Int32?

    /// Whether a goal of this pom is the one last run.
    func isLastRun(goal: String, pom: URL) -> Bool {
        lastGoal == goal && lastPom?.path == pom.path
    }

    /// A goal that the skip-tests switch leaves nothing to do in.
    func isSkipped(_ goal: String) -> Bool {
        skipTests && (goal == "test" || goal == "clean install" || goal.hasPrefix("verify"))
    }

    private var process: Process?

    /// Where Maven is, if it is where it usually is: Homebrew's folders, then `/usr/local`, then `PATH` at launch.
    static func location() -> String? {
        let known = ["/opt/homebrew/bin/mvn", "/usr/local/bin/mvn", "/usr/share/maven/bin/mvn", "/opt/local/bin/mvn"]
        if let found = known.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return found }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for folder in path.split(separator: ":") {
            let candidate = String(folder) + "/mvn"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    /// `mvn -f <pom> <goal>`, in the pom's folder, printing as it goes.
    func run(pom: URL, goals: [String], projectRoot: URL) {
        guard !running else { return }
        let folder = pom.deletingLastPathComponent()
        var arguments = ["-B", "-f", pom.path] + goals
        if skipTests { arguments.append("-DskipTests") }
        output = ""
        running = true
        lastGoal = goals.joined(separator: " ")
        lastPom = pom
        lastStatus = nil
        let task = Process()
        if let mvn = Self.location() {
            task.executableURL = URL(fileURLWithPath: mvn)
            task.arguments = arguments
        } else {
            // Not where Maven usually is: let the login shell find it, so a version manager's Maven works here too.
            let quoted = arguments.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
            task.executableURL = URL(fileURLWithPath: "/bin/bash")
            task.arguments = ["-lc", "mvn " + quoted]
        }
        task.currentDirectoryURL = FileManager.default.fileExists(atPath: folder.path) ? folder : projectRoot
        // The shell's own environment, so JAVA_HOME and a version manager's Maven behave as they do in a terminal.
        var environment = ProcessInfo.processInfo.environment
        environment["MAVEN_OPTS"] = (environment["MAVEN_OPTS"] ?? "") + " -Dstyle.color=never"
        task.environment = environment
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor [weak self] in self?.append(text) }
        }
        task.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            Task { @MainActor in
                guard let self else { return }
                self.append(L("\n[finished with status \(status)]\n", "\n[结束，退出码 \(status)]\n"))
                self.lastStatus = status
                self.running = false
                self.process = nil
            }
        }
        do {
            try task.run()
            process = task
        } catch {
            output += L("Could not start Maven: \(error.localizedDescription)\n", "启动 Maven 失败：\(error.localizedDescription)\n")
            running = false
        }
    }

    func stop() {
        lastStatus = -15
        process?.terminate()
    }

    /// Empties what Maven printed.
    func clearOutput() {
        output = ""
    }

    private func append(_ text: String) {
        output += text
        // A runaway build must not grow the window's text without end.
        if output.count > 400_000 { output = String(output.suffix(200_000)) }
    }
}
