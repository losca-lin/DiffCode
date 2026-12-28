import AppKit

/// A feature worth pointing out to someone who has not come across it: once, by a bubble at its button.
///
/// For another one: a case here with its words, when it is of use and what tells that it is known already, and
/// `pointedOut(as:)` on the button. The rest, when a bubble may open at all, is the same for each (`FeatureTips`).
enum FeatureTip: String, CaseIterable {
    /// The tests and the images set apart in a list (`FilesApart`).
    case filesApart

    var title: String {
        switch self {
        case .filesApart: L("Review the code first", "先看业务代码")
        }
    }

    var text: String {
        switch self {
        case .filesApart: L("Tests and images can go to the foot of the list, folded until you want to see them.",
                            "测试代码和图片可以收到列表底部，要看时再展开。")
        }
    }

    /// Whether the feature is in use: then there is nothing to point out, now or later.
    @MainActor func isUsed(in store: AppStore) -> Bool {
        switch self {
        case .filesApart: store.settings.filesApart
        }
    }

    /// Whether it would be of use with what is on screen: its one bubble waits for a list that shows what it is for.
    @MainActor func suits(_ store: AppStore) -> Bool {
        switch self {
        case .filesApart:
            guard store.currentProject?.status.operation == nil else { return false }
            if let folder = store.groupInView { return store.groupProjects(folder).contains(where: \.changesMix.isWorthATip) }
            return store.currentProject?.mixOnScreen.isWorthATip == true
        }
    }

    /// The bubble's button: turns the feature on.
    @MainActor func use(in store: AppStore) {
        switch self {
        case .filesApart: store.toggleFilesApart()
        }
    }
}

/// The bubble of a window. A feature gets one in all, and a launch opens one at most. It opens only in the main window, with
/// nothing over it, some time after the launch and not while the user writes something; it takes no key, and stays until it
/// is answered or the feature is used.
@MainActor
@Observable
final class FeatureTips {
    var shown: FeatureTip?
    /// One opened since the launch.
    fileprivate(set) var hasShown = false
    @ObservationIgnored var launch = ProcessInfo.processInfo.systemUptime
    /// Seconds since the last key, in any program. Another one in tests.
    @ObservationIgnored var sinceTyping: () -> TimeInterval = {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
    }

    /// How long to wait still, with the button there for `there` seconds; none when it may open.
    nonisolated static func wait(launched: TimeInterval, typed: TimeInterval, there: TimeInterval) -> TimeInterval {
        max(6 - launched, 2 - typed, 1.5 - there, 0)
    }
}

extension AppStore {
    /// The feature to point out, of those whose buttons are on screen.
    func tipDue(among buttons: some Collection<FeatureTip>) -> FeatureTip? {
        guard isMainWindow, !tips.hasShown, popup == nil, toast == nil, !isDropTargeted, !terminals.isMaximized, !buttons.isEmpty, !isWriting else {
            return nil
        }
        return FeatureTip.allCases.first { buttons.contains($0) && !settings.seenTips.contains($0.rawValue) && !$0.isUsed(in: self) && $0.suits(self) }
    }

    /// In the middle of a search or of a commit message, where a pause is for thinking.
    private var isWriting: Bool {
        guard let project = currentProject else { return false }
        let texts = groupInView.map { [groupFilter, groupMessage($0)] } ?? [project.filter, project.commitMessage]
        return projectSearch != nil || (texts + [project.logQuery]).contains { !$0.isEmpty }
    }

    func pointOut(_ tip: FeatureTip) {
        tips.shown = tip
        tips.hasShown = true
        markSeen(tip)
    }

    /// The bubble's buttons: the feature on, or left for another time.
    func answerTip(using: Bool) {
        guard let tip = tips.shown else { return }
        tips.shown = nil
        if using, !tip.isUsed(in: self) { tip.use(in: self) }
    }

    /// Features in use, found without a bubble or with one: they need none any more.
    func noteUsedTips(_ used: [FeatureTip]) {
        used.forEach(markSeen)
        if let tip = tips.shown, used.contains(tip) { tips.shown = nil }
    }

    private func markSeen(_ tip: FeatureTip) {
        guard settings.seenTips.insert(tip.rawValue).inserted else { return }
        settings.save()
    }
}
