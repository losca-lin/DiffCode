import XCTest
@testable import DifKit

/// Which files are taken for tests and for images: the cases both programs share.
final class TestFilesTests: XCTestCase {
    /// Holds a rule to the cases in a file of `Tests/TestFiles`, and says how many of each sort there were.
    private func check(_ name: String, _ holds: (String) -> Bool) throws -> (held: Int, others: Int) {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("TestFiles")
        var counts = (held: 0, others: 0)
        for line in try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8).split(separator: "\n")
        where line.hasPrefix("+ ") || line.hasPrefix("- ") {
            let path = String(line.dropFirst(2)), isHeld = line.hasPrefix("+")
            XCTAssertEqual(holds(path), isHeld, "“\(path)”")
            if isHeld { counts.held += 1 } else { counts.others += 1 }
        }
        return counts
    }

    func testTheSharedCases() throws {
        let counts = try check("cases.txt") { TestFiles.holds($0) }
        XCTAssertGreaterThan(counts.held, 50)
        XCTAssertGreaterThan(counts.others, 35)
    }

    func testTheSharedCasesOfImages() throws {
        let counts = try check("images.txt", ImageFiles.holds)
        XCTAssertGreaterThan(counts.held, 20)
        XCTAssertGreaterThan(counts.others, 20)
    }

    func testAnImageOfTheTestsIsOneOfTheTests() {
        func kind(_ path: String, _ kind: FileChange.Kind = .modified) -> ApartKind? { .of(FileChange(path: path, kind: kind)) }
        XCTAssertEqual(kind("Tests/Snapshots/cart.png"), .tests)
        XCTAssertEqual(kind("docs/cart.png"), .images)
        XCTAssertNil(kind("src/Cart.swift"))
        XCTAssertNil(kind("docs/cart.png", .conflicted), "it waits for an answer")
        XCTAssertNil(kind("Tests/CartTests.swift", .conflicted))
    }

    func testAListIsMixedWithOthersBesideThoseSetApart() {
        func mixed(_ paths: String...) -> Bool { ApartMix(paths.map { FileChange(path: $0, kind: .modified) }).isMixed }
        XCTAssertFalse(mixed())
        XCTAssertFalse(mixed("a.swift", "b.swift"))
        XCTAssertFalse(mixed("ATests.swift", "Tests/b.swift"))
        XCTAssertFalse(mixed("ATests.swift", "b.png"), "nothing would be left to look at")
        XCTAssertTrue(mixed("a.swift", "Tests/b.swift"))
        XCTAssertTrue(mixed("Tests/b.swift", "c.swift"))
        XCTAssertTrue(mixed("b.png", "c.swift"))
    }

    func testAListWithEnoughOfBothIsWorthATip() {
        func isWorth(_ paths: String...) -> Bool { ApartMix(paths.map { FileChange(path: $0, kind: .modified) }).isWorthATip }
        XCTAssertFalse(isWorth("a.swift", "b.swift", "c.swift", "d.swift", "d.png"))
        XCTAssertFalse(isWorth("a.swift", "b.swift", "Tests/a.swift", "Tests/b.swift", "d.png"))
        XCTAssertTrue(isWorth("a.swift", "b.swift", "Tests/a.swift", "c.swift", "d.png"))
    }
}
