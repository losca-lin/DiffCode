import SwiftUI
import XCTest
@testable import DifKit

/// A window that says it has the keyboard, which no window of a test run gets.
private final class SaidToBeKeyWindow: NSWindow {
    var saysKey = false {
        didSet { NotificationCenter.default.post(name: saysKey ? NSWindow.didBecomeKeyNotification : NSWindow.didResignKeyNotification, object: self) }
    }
    override var isKeyWindow: Bool { saysKey }
}

/// When a feature is pointed out by a bubble at its button, and what answers it. The same cases are in `feature_tips.rs`.
@MainActor
final class FeatureTipsTests: XCTestCase {
    private var was = (apart: false, seen: Set<String>())
    private let paths = ["src/a.swift", "src/b.swift", "src/c.swift", "Tests/a.swift", "docs/a.png"]

    override func setUp() async throws {
        was = (Settings.shared.filesApart, Settings.shared.seenTips)
        Settings.shared.filesApart = false
        Settings.shared.seenTips = []
    }

    override func tearDown() async throws {
        (Settings.shared.filesApart, Settings.shared.seenTips) = was
        Settings.shared.save()
    }

    private func status(_ paths: [String]) -> RepoStatus { RepoStatus(changes: paths.map { FileChange(path: $0, kind: .modified) }) }

    /// The main window, its project with a list the first feature is of use for. Not started, so nothing is saved of it.
    private func makeStore() -> AppStore {
        let store = AppStore()
        let project = Project(url: URL(fileURLWithPath: "/nonexistent-dif/shop"))
        project.status = status(paths)
        store.projects = [project]
        store.selectedProjectID = project.id
        return store
    }

    private func due(_ store: AppStore) -> FeatureTip? { store.tipDue(among: [.filesApart]) }

    func testItIsDueOnlyOnce() {
        let store = makeStore()
        XCTAssertEqual(due(store), .filesApart)
        XCTAssertNil(store.tipDue(among: []), "its button is not on screen")
        store.pointOut(.filesApart)
        XCTAssertEqual(store.tips.shown, .filesApart)
        XCTAssertNil(due(store))
        store.answerTip(using: false)
        XCTAssertNil(store.tips.shown)
        XCTAssertFalse(store.settings.filesApart)
        XCTAssertNil(due(store))
        // Nor at the next launch: that it was seen is kept.
        XCTAssertNil(due(makeStore()))
        XCTAssertEqual(UserDefaults.standard.stringArray(forKey: "seenTips"), ["filesApart"])
        // Another feature's would wait for the next launch.
        store.settings.seenTips = []
        XCTAssertNil(due(store), "one in a launch")
    }

    func testItWaitsAfterTheLaunchAndWhileTheUserTypes() {
        XCTAssertEqual(FeatureTips.wait(launched: 2, typed: 100, there: 2), 4)
        XCTAssertEqual(FeatureTips.wait(launched: 60, typed: 100, there: 1), 0.5)
        XCTAssertEqual(FeatureTips.wait(launched: 60, typed: 1, there: 30), 1)
        XCTAssertEqual(FeatureTips.wait(launched: 60, typed: 3, there: 30), 0)
    }

    func testItStaysAwayWhereItWouldBeInTheWay() {
        func isAway(_ set: (AppStore) -> Void) -> Bool {
            let store = makeStore()
            set(store)
            return due(store) == nil
        }
        XCTAssertTrue(isAway { $0.popup = .settings })
        XCTAssertTrue(isAway { $0.toast = "Copied" })
        XCTAssertTrue(isAway { $0.isDropTargeted = true })
        XCTAssertTrue(isAway { $0.projects[0].status = status(Array(paths.dropFirst())) }, "too few files for it to be of use")
        XCTAssertTrue(isAway { $0.projects[0].status.operation = .merge })
        XCTAssertTrue(isAway { $0.projects[0].filter = "cart" })
        XCTAssertTrue(isAway { $0.projects[0].commitMessage = "Fix" }, "a message is being written")
        let folder = AppStore(single: SingleRepository(folder: URL(fileURLWithPath: "/nonexistent-dif"), roots: [], inRepository: false))
        folder.projects = makeStore().projects
        folder.selectedProjectID = folder.projects[0].id
        XCTAssertNil(due(folder), "a window of its own is there for one thing")
        XCTAssertFalse(isAway { _ in })
    }

    func testItOpensByItselfInAWindowWithTheKeyboard() async throws {
        let store = makeStore()
        store.tips.launch -= 60
        store.tips.sinceTyping = { 60 }
        let window = SaidToBeKeyWindow(contentRect: NSRect(x: -3000, y: -3000, width: 1200, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: RootView().environment(store))
        store.window = window
        window.orderBack(nil)
        defer { window.close() }
        try await Task.sleep(for: .seconds(2))
        XCTAssertNil(store.tips.shown, "another window has the keyboard")
        window.saysKey = true
        for _ in 0..<50 where store.tips.shown == nil { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(store.tips.shown, .filesApart)
        // Clicking away from the window does not take it away.
        window.saysKey = false
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(store.tips.shown, .filesApart)
        store.toggleFilesApart()
        for _ in 0..<20 where store.tips.shown != nil { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertNil(store.tips.shown, "the button was clicked")
    }

    func testUsingTheFeatureAnswersIt() {
        let store = makeStore()
        store.pointOut(.filesApart)
        store.answerTip(using: true)
        XCTAssertTrue(store.settings.filesApart)
        XCTAssertNil(store.tips.shown)
        // The button itself clicked, or the feature found without a bubble.
        store.toggleFilesApart()
        store.settings.seenTips = []
        store.tips.shown = .filesApart
        store.noteUsedTips([.filesApart])
        XCTAssertNil(store.tips.shown)
        XCTAssertEqual(store.settings.seenTips, ["filesApart"])
    }

    func testItPointsAtItsButtonFromWithinTheWindow() {
        func at(_ x: CGFloat, _ y: CGFloat) -> TipPlace {
            TipPlace(button: CGRect(x: x, y: y, width: 26, height: 24), width: 268, height: 120, in: CGSize(width: 800, height: 600), corner: 20)
        }
        XCTAssertEqual(at(400, 8).x, 279)
        XCTAssertEqual(at(400, 8).point, 134)
        XCTAssertTrue(at(400, 8).isUnder)
        XCTAssertEqual(at(4, 8).x, 8)
        XCTAssertEqual(at(4, 8).point, 20)
        XCTAssertEqual(at(770, 8).x, 524)
        XCTAssertEqual(at(770, 8).point, 248)
        XCTAssertFalse(at(400, 560).isUnder)
        let low = TipPlace(button: CGRect(x: 400, y: 60, width: 26, height: 24), width: 268, height: 120, in: CGSize(width: 800, height: 150), corner: 20)
        XCTAssertTrue(low.isUnder, "no room on either side")
    }
}
