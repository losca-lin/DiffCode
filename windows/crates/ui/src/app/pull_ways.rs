//! A pull into a branch that has commits of its own: merge or rebase, and the push that may follow it (#223).

use super::dialog::{DialogChoice, DialogRequest};
use super::project::ProjectId;
use super::settings::Settings;
use super::App;
use crate::core::lang::l;
use crate::core::lf;
use crate::core::remote::{self, PullMode, RemoteBranch};
use crate::icons::Icon;

/// What follows a pull that went through.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AfterPull {
    Nothing,
    Push,
    /// The branch follows from then on where it is pushed to.
    PushAndFollow,
}

impl AfterPull {
    /// Said beside conflicts that keep a pull from going on to the push.
    pub(super) fn not_pushed_note(self) -> Option<String> {
        (self != AfterPull::Nothing).then(|| l("Nothing was pushed yet: push again once they are resolved.", "还没有推送：解决冲突后再推送。"))
    }
}

/// Git's own way: a merge, unless its settings say otherwise.
fn own_way(configured: Option<PullMode>) -> PullMode {
    if configured == Some(PullMode::Rebase) { PullMode::Rebase } else { PullMode::Merge }
}

fn key(configured: Option<PullMode>) -> &'static str {
    match configured {
        Some(PullMode::Merge) => "merge",
        Some(PullMode::Rebase) => "rebase",
        Some(PullMode::Configured) | None => "none",
    }
}

impl Settings {
    /// How a pull joins the two sides when both have commits: what was picked last while git's settings said the same as
    /// now (`configured`), and git's own way until something was.
    pub fn pull_way(&self, configured: Option<PullMode>) -> PullMode {
        let own = own_way(configured);
        match self.pulls_otherwise.iter().any(|k| k == key(configured)) {
            false => own,
            true if own == PullMode::Rebase => PullMode::Merge,
            true => PullMode::Rebase,
        }
    }

    pub fn keep_pull_way(&mut self, way: PullMode, configured: Option<PullMode>) {
        self.pulls_otherwise.retain(|k| k != key(configured));
        if way != own_way(configured) {
            self.pulls_otherwise.push(key(configured).to_string());
        }
        self.save();
    }
}

impl App {
    /// Asks `request` for a pull into a branch that has commits of its own, with merge and rebase to pick from (#223).
    /// `source`: the branch pulled from; None for the one `branch` follows, `upstream` its name either way.
    #[allow(clippy::too_many_arguments)]
    pub(super) fn ask_how_to_pull(
        &mut self,
        mut request: DialogRequest,
        branch: String,
        source: Option<RemoteBranch>,
        upstream: String,
        autostash: bool,
        then: AfterPull,
        id: ProjectId,
    ) {
        let Some(url) = self.project(id).map(|p| p.url.clone()) else { return };
        let into = branch.clone();
        self.jobs.spawn(
            move || remote::configured_pull(&into, &url),
            move |app: &mut App, configured| {
                request.confirm_title = if then == AfterPull::Nothing { l("Pull", "拉取") } else { l("Pull and Push", "拉取并推送") };
                let choice = |title: String, detail: String| DialogChoice { title, detail, destructive: false };
                request.choices = vec![
                    choice(l("Merge", "合并"), l("Joins the two sides with a merge commit", "用一个合并提交把两边连起来")),
                    choice(l("Rebase", "变基"), lf!("Replays your commits on top of {upstream}", "把你的提交重新接在 {upstream} 之后")),
                ];
                request.choice = usize::from(app.settings.pull_way(configured) == PullMode::Rebase);
                app.ask(request.answer(move |app, answer| {
                    // Switched meanwhile, in a terminal or by an agent: what was asked is not about the branch checked out now.
                    if app.project(id).and_then(|p| p.status.branch.as_ref()) != Some(&branch) {
                        app.show_toast(lf!("{branch} is no longer checked out · nothing was pulled", "已经不在 {branch} 分支上 · 没有拉取"));
                        return;
                    }
                    let way = if answer.choice == 1 { PullMode::Rebase } else { PullMode::Merge };
                    app.settings.keep_pull_way(way, configured);
                    // Git's settings may name a kind of rebase of their own ("merges").
                    let as_configured = way == PullMode::Rebase && configured == Some(PullMode::Rebase);
                    app.pull_and(id, if as_configured { PullMode::Configured } else { way }, autostash, source, then);
                }));
            },
        );
    }

    /// The remote has commits this computer has not heard of yet.
    pub(super) fn rejected_push(target: &str, output: String) -> DialogRequest {
        let title = lf!("Push rejected: {target} has commits you don't have", "推送被拒绝：{target} 有你本地没有的提交");
        let mut request = DialogRequest::new(super::dialog::DialogStyle::Caution, Icon::ArrowDownload, title, "")
            .message(l("They are pulled first, then yours are pushed.", "先把它们拉取进来，再推送你的提交。"));
        request.output = Some(output);
        request
    }
}
