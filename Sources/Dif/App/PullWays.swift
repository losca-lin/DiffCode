import Foundation

/// What follows a pull that went through (#223).
enum AfterPull {
    case nothing
    case push
    /// The branch follows from then on where it is pushed to.
    case pushAndFollow
}

extension Settings {
    /// How a pull joins the two sides when both have commits: what was picked last while git's settings said the same as
    /// now (`configured`), and git's own way until something was.
    func pullWay(configured: PullMode?) -> PullMode {
        let own: PullMode = configured == .rebase ? .rebase : .merge
        return pullsOtherwise.contains(Self.pullKey(configured)) ? (own == .rebase ? .merge : .rebase) : own
    }

    func keepPullWay(_ way: PullMode, configured: PullMode?) {
        let key = Self.pullKey(configured), others = pullsOtherwise.filter { $0 != key }
        pullsOtherwise = way == (configured == .rebase ? .rebase : .merge) ? others : others + [key]
        save()
    }

    private static func pullKey(_ configured: PullMode?) -> String {
        switch configured {
        case .merge: "merge"
        case .rebase: "rebase"
        case .configured, nil: "none"
        }
    }
}

extension AppStore {
    /// Asks `request` for a pull into a branch that has commits of its own, with merge and rebase to pick from (#223).
    /// - Parameter source: the branch pulled from; nil for the one `branch` follows.
    func askHowToPull(_ request: DialogRequest, into branch: String, from source: Git.RemoteBranch? = nil, named upstream: String,
                      autostash: Bool = false, then: AfterPull, in project: Project) async {
        let configured = await Git.configuredPull(into: branch, in: project.url)
        var request = request
        request.confirmTitle = then == .nothing ? L("Pull", "拉取") : L("Pull and Push", "拉取并推送")
        request.choices = [
            .init(title: L("Merge", "合并"), detail: L("Joins the two sides with a merge commit", "用一个合并提交把两边连起来")),
            .init(title: L("Rebase", "变基"), detail: L("Replays your commits on top of \(upstream)", "把你的提交重新接在 \(upstream) 之后")),
        ]
        request.choice = settings.pullWay(configured: configured) == .rebase ? 1 : 0
        request.onAnswer = { [weak self] answer in
            guard let self else { return }
            // Switched meanwhile, in a terminal or by an agent: what was asked is not about the branch checked out now.
            guard project.status.branch == branch else {
                return self.showToast(L("\(branch) is no longer checked out · nothing was pulled", "已经不在 \(branch) 分支上 · 没有拉取"))
            }
            let way: PullMode = answer.choice == 1 ? .rebase : .merge
            self.settings.keepPullWay(way, configured: configured)
            // Git's settings may name a kind of rebase of their own ("merges").
            self.pull(in: project, mode: way == .rebase && configured == .rebase ? .configured : way, autostash: autostash, from: source, then: then)
        }
        ask(request)
    }

    /// Said beside conflicts that keep a pull from going on to the push.
    static func notPushedNote(_ then: AfterPull) -> String? {
        then == .nothing ? nil : L("Nothing was pushed yet: push again once they are resolved.", "还没有推送：解决冲突后再推送。")
    }
}
