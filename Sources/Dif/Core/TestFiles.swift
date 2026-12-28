import Foundation

/// Which files are tests, told by their paths alone: the folders and the file names tests go by in the common languages
/// and tools. For setting them apart in a list of changes, so a wrong guess costs a file its place in the list, no more.
///
/// The same rules are in `windows/crates/core/src/test_files.rs`; the cases of both are in `Tests/TestFiles/cases.txt`.
enum TestFiles {
    private typealias Bytes = Slice<UnsafeBufferPointer<UInt8>>

    /// Whether the file at `path`, from the repository's top, is a test or belongs to the tests.
    static func holds(_ path: String) -> Bool {
        var path = path
        return path.withUTF8 { holds($0[...]) }
    }

    /// Whether a change is one of those a list may set apart. A file in conflict is not: it waits for an answer.
    static func holds(_ change: FileChange) -> Bool { change.kind != .conflicted && holds(change.path) }

    /// Whether a list has tests among other files: with one kind alone there is nothing to set apart.
    static func areMixed(in changes: [FileChange]) -> Bool {
        guard let first = changes.first.map({ holds($0) }) else { return false }
        return changes.contains { holds($0) != first }
    }

    // MARK: Paths

    private static func holds(_ path: Bytes) -> Bool {
        let parts = path.split(separator: UInt8(ascii: "/"))
        guard let name = parts.last, let top = parts.first else { return false }
        // What the build service runs is not a test, though it may be named after them.
        if parts.count > 1, isOne(top, of: services) { return false }
        for (index, folder) in parts.dropLast().enumerated() {
            let parent = index > 0 ? parts[index - 1] : nil
            if isTestFolder(folder, in: parent) { return true }
            // What is under src/main is the program itself with the JVM's build tools, whatever its packages are called.
            if let parent, equal(parent, "src"), equal(folder, "main"), index + 2 < parts.count, isOne(parts[index + 1], of: mainSources) { return false }
        }
        return isTestFile(name, folders: parts.dropLast())
    }

    private static let services: [StaticString] = [".github", ".gitlab", ".circleci"]
    private static let mainSources: [StaticString] = ["java", "kotlin", "scala", "groovy", "resources", "res", "assets", "cpp", "jni", "aidl", "webapp"]

    private static func isTestFolder(_ name: Bytes, in parent: Bytes?) -> Bool {
        if isOne(name, of: testFolders) || endsInTest(name) { return true }
        for word in tests where begins(name, word) && name.count > word.utf8CodeUnitCount {
            let next = name[name.startIndex + word.utf8CodeUnitCount]
            if isSeparator(next), isOne(name.dropFirst(word.utf8CodeUnitCount + 1), of: helpers) { return true }
            // A build variant's: src/testDebug.
            if isUpper(next), let parent, equal(parent, "src") { return true }
        }
        return false
    }

    private static let tests: [StaticString] = ["test", "tests"]
    private static let testFolders: [StaticString] = [
        "test", "tests", "__tests__", "__test__", "__mocks__", "__snapshots__", "__fixtures__", "testdata", "testutil", "testutils",
        "testhelpers", "testsupport", "testfixtures", "e2e", "cypress",
    ]
    private static let helpers: [StaticString] = [
        "utils", "util", "helpers", "helper", "fixtures", "fixture", "data", "support", "resources", "lib", "common", "cases", "suite", "suites",
        "harness", "assets", "mocks",
    ]

    private static func isTestFile(_ name: Bytes, folders: ArraySlice<Bytes>) -> Bool {
        guard let dot = name.lastIndex(of: UInt8(ascii: ".")), dot > name.startIndex else { return endsInTest(name) }
        let stem = name[..<dot], ext = name[(dot + 1)...]
        if isOne(ext, of: documents) { return false }
        if isOne(stem, of: tests) || equal(stem, "conftest") || endsInTest(stem) { return true }
        // order.test.tsx.snap
        if stem.split(separator: UInt8(ascii: ".")).dropFirst().contains(where: { isOne($0, of: tests) }) { return true }
        if isOne(ext, of: scripts), endsInWord(stem, "cy") || endsInWord(stem, "e2e") { return true }
        // "Spec" alone is a name programs give their own things, so it counts where tests are called that.
        if isOne(ext, of: specLanguages), endsInWord(stem, "spec") || folders.contains(where: { equal($0, "spec") || equal($0, "specs") }) { return true }
        if isOne(ext, of: specNames), ends(stem, "Spec", exactly: true) { return true }
        if isOne(ext, of: jvm) {
            for word in integration where ends(stem, word, exactly: true) {
                if stem.dropLast(word.utf8CodeUnitCount).last.map({ !isUpper($0) }) == true { return true }
            }
        }
        if begins(stem, "test_"), isOne(ext, of: specLanguages) || isOne(ext, of: otherLanguages) { return true }
        return begins(stem, "test-") && (isOne(ext, of: scripts) || equal(ext, "r"))
    }

    private static let documents: [StaticString] = ["md", "mdx", "markdown", "txt", "rst", "adoc", "pdf", "doc", "docx"]
    private static let scripts: [StaticString] = ["js", "jsx", "ts", "tsx", "mjs", "cjs", "mts", "cts", "ets"]
    /// Where tests are called specs, and where they begin with "test_".
    private static let specLanguages: [StaticString] = [
        "js", "jsx", "ts", "tsx", "mjs", "cjs", "mts", "cts", "ets", "coffee", "vue", "rb", "py", "php", "lua", "ex", "exs", "cr", "dart", "go", "rs", "cs",
        "java", "kt", "kts", "groovy", "scala", "swift", "hs",
    ]

    private static let otherLanguages: [StaticString] = ["clj", "c", "cc", "cpp", "cxx", "h", "hpp", "m", "mm", "sh", "r", "jl", "pl", "zig"]
    /// Where a test's name ends in "Spec", and in "IT" for an integration test.
    private static let specNames: [StaticString] = ["groovy", "scala", "hs"]
    private static let jvm: [StaticString] = ["java", "kt", "groovy", "scala"]
    private static let integration: [StaticString] = ["IT", "ITCase"]

    // MARK: Words

    private static let endings: [StaticString] = ["test", "tests", "testcase"]
    private static let otherTests: [StaticString] = ["ab", "hit", "back", "speed"]

    /// "OrderTest", "OrderTests", "order_test", "order-tests", "Orders.Tests", "OrderTestCase"; not "latest", nor what is
    /// called a test and is none: an A/B test, a hit test, a back test, a speed test.
    private static func endsInTest(_ name: Bytes) -> Bool {
        for word in endings where ends(name, word) && name.count > word.utf8CodeUnitCount {
            let start = name.endIndex - word.utf8CodeUnitCount
            var before = name[..<start]
            if isSeparator(before[start - 1]) {
                before = before.dropLast()
            } else if name[start] != UInt8(ascii: "T") || name[start + 1] != UInt8(ascii: "e") {
                continue
            }
            return !otherTests.contains { ends(before, $0) && beginsWord(before, at: before.endIndex - $0.utf8CodeUnitCount) }
        }
        return false
    }

    /// Whether `word` ends `name` after a separator: "order.spec", "order_spec".
    private static func endsInWord(_ name: Bytes, _ word: StaticString) -> Bool {
        name.count > word.utf8CodeUnitCount && ends(name, word) && isSeparator(name[name.endIndex - word.utf8CodeUnitCount - 1])
    }

    private static func beginsWord(_ name: Bytes, at index: Int) -> Bool {
        index == name.startIndex || isUpper(name[index]) || isSeparator(name[index - 1])
    }

    private static func isSeparator(_ byte: UInt8) -> Bool { byte == 0x5F || byte == 0x2D || byte == 0x2E || byte == 0x20 } // _ - . and a space

    private static func isUpper(_ byte: UInt8) -> Bool { byte >= 0x41 && byte <= 0x5A }

    private static func isOne(_ name: Bytes, of words: [StaticString]) -> Bool { words.contains { equal(name, $0) } }

    private static func equal(_ name: Bytes, _ word: StaticString) -> Bool { name.count == word.utf8CodeUnitCount && begins(name, word) }

    private static func begins(_ name: Bytes, _ word: StaticString) -> Bool {
        name.count >= word.utf8CodeUnitCount && matches(name, from: name.startIndex, word, exactly: false)
    }

    private static func ends(_ name: Bytes, _ word: StaticString, exactly: Bool = false) -> Bool {
        name.count >= word.utf8CodeUnitCount && matches(name, from: name.endIndex - word.utf8CodeUnitCount, word, exactly: exactly)
    }

    /// `word` is in lower case, unless it is looked for `exactly`.
    private static func matches(_ name: Bytes, from start: Int, _ word: StaticString, exactly: Bool) -> Bool {
        for offset in 0..<word.utf8CodeUnitCount {
            let byte = name[start + offset]
            guard (!exactly && isUpper(byte) ? byte + 0x20 : byte) == word.utf8Start[offset] else { return false }
        }
        return true
    }
}
