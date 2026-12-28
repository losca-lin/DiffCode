import XCTest
@testable import DifKit

/// Which files are taken for tests: the cases both programs share.
final class TestFilesTests: XCTestCase {
    func testTheSharedCases() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("TestFiles/cases.txt")
        var counts = (tests: 0, others: 0)
        for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") where line.hasPrefix("+ ") || line.hasPrefix("- ") {
            let path = String(line.dropFirst(2)), isTest = line.hasPrefix("+")
            XCTAssertEqual(TestFiles.holds(path), isTest, "“\(path)”")
            if isTest { counts.tests += 1 } else { counts.others += 1 }
        }
        XCTAssertGreaterThan(counts.tests, 50)
        XCTAssertGreaterThan(counts.others, 35)
    }

    func testOnlyBothKindsTogetherAreMixed() {
        func mixed(_ paths: String...) -> Bool { TestFiles.areMixed(in: paths.map { FileChange(path: $0, kind: .modified) }) }
        XCTAssertFalse(mixed())
        XCTAssertFalse(mixed("a.swift", "b.swift"))
        XCTAssertFalse(mixed("ATests.swift", "Tests/b.swift"))
        XCTAssertTrue(mixed("a.swift", "Tests/b.swift"))
        XCTAssertTrue(mixed("Tests/b.swift", "c.swift"))
    }
}
