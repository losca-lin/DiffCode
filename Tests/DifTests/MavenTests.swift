import XCTest
@testable import DifKit

/// The Maven window's reading of `pom.xml`: coordinates, modules, dependencies, plugins, and where poms are found.
final class MavenTests: XCTestCase {
    private func write(_ text: String, to folder: URL, named name: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func temporaryFolder() throws -> URL {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("DifTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private static let parentPom = """
        <project xmlns="http://maven.apache.org/POM/4.0.0">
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
        """

    private static let modulePom = """
        <project xmlns="http://maven.apache.org/POM/4.0.0">
          <modelVersion>4.0.0</modelVersion>
          <parent>
            <groupId>com.example</groupId>
            <artifactId>linksight-5g</artifactId>
            <version>1.4.0</version>
          </parent>
          <artifactId>linksight5g-common</artifactId>
        </project>
        """

    /// The root's own coordinates, not its parent's; modules, dependencies with their scope, and plugin names.
    func testAPomIsReadForItsCoordinatesModulesDependenciesAndPlugins() throws {
        let folder = try temporaryFolder()
        try write(Self.parentPom, to: folder, named: "pom.xml")
        let pom = try XCTUnwrap(MavenReader.parse(folder.appendingPathComponent("pom.xml")))
        XCTAssertEqual(pom.groupId, "com.example")
        XCTAssertEqual(pom.artifactId, "linksight-5g")
        XCTAssertEqual(pom.version, "1.4.0")
        XCTAssertEqual(pom.packaging, "pom")
        XCTAssertEqual(pom.modules, ["linksight5g-common", "linksight5g-web"])
        XCTAssertEqual(pom.dependencies.map(\.artifactId), ["spring-boot-starter-web", "mysql-connector-java"])
        XCTAssertEqual(pom.dependencies.last?.scope, "runtime")
        XCTAssertEqual(pom.plugins, ["maven-compiler-plugin"])
        XCTAssertEqual(pom.label, "linksight-5g")
        XCTAssertEqual(pom.coordinate, "com.example:linksight-5g:1.4.0")
    }

    /// The module tree follows the `<modules>` it is given, and a module that leaves out its version takes the parent's.
    func testTheModuleTreeFollowsThePomsModules() throws {
        let folder = try temporaryFolder()
        try write(Self.parentPom, to: folder, named: "pom.xml")
        try write(Self.modulePom, to: folder.appendingPathComponent("linksight5g-common"), named: "pom.xml")
        try write(Self.modulePom.replacingOccurrences(of: "linksight5g-common", with: "linksight5g-web"),
                  to: folder.appendingPathComponent("linksight5g-web"), named: "pom.xml")
        let tree = try XCTUnwrap(MavenReader.read(projectRoot: folder))
        XCTAssertEqual(tree.pom.artifactId, "linksight-5g")
        XCTAssertEqual(tree.children.map(\.pom.artifactId), ["linksight5g-common", "linksight5g-web"])
        XCTAssertEqual(tree.all.count, 3)
        // A module that writes neither group nor version takes the parent's, as Maven resolves them.
        XCTAssertEqual(tree.children.first?.pom.coordinate, "com.example:linksight5g-common:1.4.0")
    }

    /// A pom one folder down is found when the project has none at its root, and `target/` is not walked.
    func testAPomBelowTheRootIsFoundAndBuildFoldersAreSkipped() throws {
        let folder = try temporaryFolder()
        try write(Self.parentPom, to: folder.appendingPathComponent("linksight-5g"), named: "pom.xml")
        try write(Self.parentPom, to: folder.appendingPathComponent("target/clone"), named: "pom.xml")
        let found = MavenReader.findPoms(in: folder, depth: 3)
        XCTAssertEqual(found.map { $0.deletingLastPathComponent().lastPathComponent }, ["linksight-5g"])
        XCTAssertEqual(try XCTUnwrap(MavenReader.readAll(projectRoot: folder)).pom.artifactId, "linksight-5g")
    }
}

/// ⌘⇧G takes a path inside the project on screen and nowhere else.
final class GoToPathTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("GoToPath-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("src/main/java"), withIntermediateDirectories: true)
        try "x".write(to: folder.appendingPathComponent("src/main/java/A.java"), atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// The same reading `goToPath` does: `~` expanded, a relative path taken from the project, everything else refused.
    private func relative(_ typed: String) -> String? {
        let expanded = (typed as NSString).expandingTildeInPath
        let url = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : folder.appendingPathComponent(expanded)
        let root = folder.standardizedFileURL.path
        let target = url.standardizedFileURL
        guard target.path == root || target.path.hasPrefix(root + "/") else { return nil }
        return target.path == root ? "" : String(target.path.dropFirst(root.count + 1))
    }

    func testAPathInsideTheProjectIsReadRelativeToIt() {
        XCTAssertEqual(relative("src/main/java/A.java"), "src/main/java/A.java")
        XCTAssertEqual(relative("./src/main/java/A.java"), "src/main/java/A.java")
        XCTAssertEqual(relative("."), "")
        XCTAssertEqual(relative(folder.appendingPathComponent("src").path), "src")
        // `~` names the home folder, which is not in this project.
        if !NSHomeDirectory().hasPrefix(folder.path) { XCTAssertNil(relative("~/Documents")) }
    }

    func testAPathOutsideTheProjectIsRefused() {
        XCTAssertNil(relative("/etc/hosts"))
        XCTAssertNil(relative("../next-door"))
        XCTAssertNil(relative(folder.path + "-sibling"))
    }
}
