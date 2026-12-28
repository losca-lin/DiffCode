//! Pointing a feature out to someone who has not come across it: once, by a bubble at its button.
//!
//! For another one: a case of `FeatureTip` with its words, when it is of use and what tells that it is known already, and
//! `FeatureTips::button` where its button is drawn. The rest, when a bubble may open at all, is the same for each. A feature
//! gets one in all, and a launch opens one at most: in the main window, with nothing over it, some time after the launch and
//! not while the user writes something. It takes no key, and stays until it is answered or the feature is used.

use std::time::{Duration, Instant};

use super::App;
use crate::core::lang::l;
use crate::geom::Rect;
use crate::input::Event;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FeatureTip {
    /// The tests and the images set apart in a list (`FilesApart`).
    FilesApart,
}

impl FeatureTip {
    pub const ALL: [FeatureTip; 1] = [FeatureTip::FilesApart];

    /// What it is called in the settings.
    pub fn key(self) -> &'static str {
        match self {
            FeatureTip::FilesApart => "filesApart",
        }
    }

    pub fn title(self) -> String {
        match self {
            FeatureTip::FilesApart => l("Review the code first", "先看业务代码"),
        }
    }

    pub fn text(self) -> String {
        match self {
            FeatureTip::FilesApart => {
                l("Tests and images can go to the foot of the list, folded until you want to see them.", "测试代码和图片可以收到列表底部，要看时再展开。")
            }
        }
    }

    /// Whether the feature is in use: then there is nothing to point out, now or later.
    fn is_used(self, app: &App) -> bool {
        match self {
            FeatureTip::FilesApart => app.settings.files_apart,
        }
    }

    /// Whether it would be of use with what is on screen: its one bubble waits for a list that shows what it is for.
    fn suits(self, app: &App) -> bool {
        match self {
            FeatureTip::FilesApart => {
                if app.current_project().is_none_or(|p| p.status.operation.is_some()) {
                    return false;
                }
                match app.group_in_view() {
                    Some(folder) => app.group_projects(&folder).into_iter().any(|id| app.project(id).is_some_and(|p| p.changes_mix().is_worth_a_tip())),
                    None => app.current_project().is_some_and(|p| p.mix_on_screen().is_worth_a_tip()),
                }
            }
        }
    }

    /// The bubble's button: turns the feature on.
    fn use_in(self, app: &mut App) {
        match self {
            FeatureTip::FilesApart => app.toggle_files_apart(),
        }
    }
}

/// The bubble of a window.
pub struct FeatureTips {
    pub shown: Option<FeatureTip>,
    /// One opened since the launch.
    has_shown: bool,
    launch: Instant,
    typed: Option<Instant>,
    /// The feature to point out, and since when its button has been there for it.
    due: Option<(FeatureTip, Instant)>,
    /// Where the buttons are in the frame that is drawn.
    buttons: Vec<(FeatureTip, Rect)>,
}

impl Default for FeatureTips {
    fn default() -> Self {
        FeatureTips { shown: None, has_shown: false, launch: Instant::now(), typed: None, due: None, buttons: Vec::new() }
    }
}

impl FeatureTips {
    /// The button of a feature that is pointed out once is drawn at `rect`.
    pub fn button(&mut self, tip: FeatureTip, rect: Rect) {
        self.buttons.push((tip, rect));
    }

    pub fn note_typing(&mut self, event: Option<&Event>) {
        if matches!(event, Some(Event::Key { .. } | Event::Text(_) | Event::Preedit { .. })) {
            self.typed = Some(Instant::now());
        }
    }

    /// As if the launch, the last key and the button were `by` further back, for tests and pictures.
    pub fn age(&mut self, by: Duration) {
        let back = |t: Instant| t.checked_sub(by).unwrap_or(t);
        self.launch = back(self.launch);
        self.typed = self.typed.map(back);
        self.due = self.due.map(|(tip, since)| (tip, back(since)));
    }

    /// How long to wait still, with the button there `since`; none when it may open.
    fn wait(&self, since: Instant, now: Instant) -> Duration {
        let left = |from: Instant, seconds: f32| Duration::from_secs_f32(seconds).saturating_sub(now.saturating_duration_since(from));
        left(self.launch, 6.0).max(left(since, 1.5)).max(self.typed.map_or(Duration::ZERO, |typed| left(typed, 2.0)))
    }
}

impl App {
    /// The feature to point out, of those whose buttons are on screen.
    fn tip_due(&self, buttons: &[(FeatureTip, Rect)]) -> Option<FeatureTip> {
        let is_covered = self.is_covered_for_tips() || self.menu.is_some() || self.toast.is_some() || self.drop_targeted;
        if self.tips.has_shown || !self.window_active || !self.is_main_window() || is_covered || self.is_writing() {
            return None;
        }
        let is_new = |tip: FeatureTip| !self.settings.seen_tips.iter().any(|seen| seen == tip.key()) && !tip.is_used(self);
        FeatureTip::ALL.into_iter().find(|tip| buttons.iter().any(|(of, _)| of == tip) && is_new(*tip) && tip.suits(self))
    }

    /// In the middle of a search or of a commit message, where a pause is for thinking.
    fn is_writing(&self) -> bool {
        let Some(p) = self.current_project() else { return false };
        let in_list = match self.group_in_view() {
            Some(folder) => !self.group_filter.text.is_empty() || !self.group_message_text(&folder).is_empty(),
            None => !p.filter.text.is_empty() || !p.commit_message.text.is_empty(),
        };
        in_list || !p.log_query.text.is_empty() || self.project_search.is_some()
    }

    fn is_covered_for_tips(&self) -> bool {
        self.popup.is_some() || self.dialog.is_some() || self.layout_picker.is_some() || self.tabs.list.is_some() || self.terminals.maximized
    }

    /// Once a frame, with everything under the bubble drawn: the bubble to draw, with its button's place, and how long to
    /// wait for the next one.
    pub(crate) fn step_tips(&mut self) -> (Option<(FeatureTip, Rect)>, Option<Duration>) {
        let buttons = std::mem::take(&mut self.tips.buttons);
        for tip in FeatureTip::ALL.into_iter().filter(|tip| tip.is_used(self)).collect::<Vec<_>>() {
            // Found without a bubble or with one: it needs none any more.
            self.mark_seen(tip);
            self.tips.shown = self.tips.shown.filter(|shown| *shown != tip);
        }
        let now = Instant::now();
        let mut wait = None;
        self.tips.due = self.tip_due(&buttons).map(|tip| self.tips.due.filter(|(due, _)| *due == tip).unwrap_or((tip, now)));
        if let Some((tip, since)) = self.tips.due {
            let left = self.tips.wait(since, now);
            if left.is_zero() {
                self.point_out(tip);
            } else {
                wait = Some(left);
            }
        }
        let shown = self.tips.shown.filter(|_| !self.is_covered_for_tips());
        (shown.and_then(|tip| buttons.into_iter().find(|(of, _)| *of == tip)), wait)
    }

    pub fn point_out(&mut self, tip: FeatureTip) {
        self.tips.shown = Some(tip);
        self.tips.has_shown = true;
        self.mark_seen(tip);
    }

    /// The bubble's buttons: the feature on, or left for another time.
    pub fn answer_tip(&mut self, using: bool) {
        let Some(tip) = self.tips.shown.take() else { return };
        if using && !tip.is_used(self) {
            tip.use_in(self);
        }
    }

    fn mark_seen(&mut self, tip: FeatureTip) {
        if !self.settings.seen_tips.iter().any(|seen| seen == tip.key()) {
            self.settings.seen_tips.push(tip.key().into());
            self.settings.save();
        }
    }
}

/// The same cases as in `FeatureTipsTests.swift`.
#[cfg(test)]
mod tests {
    use super::*;
    use crate::app::project::Project;
    use crate::app::settings::Settings;
    use crate::app::Popup;
    use crate::core::git::{ChangeKind, FileChange, RepoStatus};
    use crate::core::remote::RepoOperation;
    use crate::input::{Key, Modifiers};

    const PATHS: [&str; 5] = ["src/a.rs", "src/b.rs", "src/c.rs", "tests/a.rs", "docs/a.png"];

    fn status(paths: &[&str]) -> RepoStatus {
        RepoStatus { changes: paths.iter().map(|p| FileChange::new(*p, None, ChangeKind::Modified)).collect(), ..Default::default() }
    }

    /// A window whose project has a list the first feature is of use for, some time after the launch.
    fn app(dir: &std::path::Path) -> App {
        let mut app = App::new(Settings::load(&dir.join("settings.ini")));
        let mut p = Project::new(1, "/nonexistent-dif/shop".into());
        p.status = status(&PATHS).into();
        app.selected = Some(p.id);
        app.projects.push(p);
        app.tips.age(Duration::from_secs(60));
        app
    }

    /// One frame with the button on screen.
    fn step(app: &mut App) -> (Option<FeatureTip>, Option<Duration>) {
        app.tips.button(FeatureTip::FilesApart, Rect::new(300.0, 8.0, 26.0, 24.0));
        let (shown, wait) = app.step_tips();
        (shown.map(|(tip, _)| tip), wait)
    }

    /// Whether the bubble opens once the button has been there for a while.
    fn opens(app: &mut App) -> bool {
        step(app);
        app.tips.age(Duration::from_secs(10));
        step(app).0.is_some()
    }

    #[test]
    fn it_opens_after_a_while_and_only_once() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = app(dir.path());
        let (shown, wait) = step(&mut a);
        assert!(shown.is_none() && wait.is_some_and(|w| w > Duration::from_secs(1) && w <= Duration::from_millis(1500)), "{wait:?}");
        assert!(opens(&mut a));
        assert_eq!(step(&mut a), (Some(FeatureTip::FilesApart), None), "it stays");
        assert_eq!(a.step_tips().0, None, "its button is not on screen");
        assert!(step(&mut a).0.is_some());
        a.answer_tip(false);
        assert!(!a.settings.files_apart);
        assert!(!opens(&mut a), "answered");
        // Another feature's would wait for the next launch too.
        let seen = std::mem::take(&mut a.settings.seen_tips);
        assert!(!opens(&mut a), "one in a launch");
        a.settings.seen_tips = seen;
        // Nor at the next launch: that it was seen is kept.
        assert!(!opens(&mut app(dir.path())));
    }

    #[test]
    fn it_waits_after_the_launch_and_while_the_user_types() {
        let now = Instant::now();
        let ago = |seconds: u64| now - Duration::from_secs(seconds);
        let tips = |launch: u64, typed: Option<u64>| FeatureTips { launch: ago(launch), typed: typed.map(ago), ..Default::default() };
        assert_eq!(tips(2, None).wait(ago(2), now), Duration::from_secs(4));
        assert_eq!(tips(60, None).wait(ago(1), now), Duration::from_millis(500));
        assert_eq!(tips(60, Some(1)).wait(ago(30), now), Duration::from_secs(1));
        assert_eq!(tips(60, Some(3)).wait(ago(30), now), Duration::ZERO);
        let mut typing = tips(60, None);
        typing.note_typing(Some(&Event::MouseLeave));
        assert_eq!(typing.wait(ago(30), Instant::now()), Duration::ZERO);
        typing.note_typing(Some(&Event::Key { key: Key::Char('a'), mods: Modifiers::NONE, repeat: false }));
        assert!(typing.wait(ago(30), Instant::now()) > Duration::from_secs(1));
    }

    #[test]
    fn it_stays_away_where_it_would_be_in_the_way() {
        let dir = tempfile::tempdir().unwrap();
        let away = |set: fn(&mut App)| {
            let mut a = app(dir.path());
            set(&mut a);
            !opens(&mut a) && a.settings.seen_tips.is_empty()
        };
        assert!(away(|a| a.window_active = false));
        assert!(away(|a| a.popup = Some(Popup::Settings)));
        assert!(away(|a| a.show_toast("Copied")));
        assert!(away(|a| a.drop_targeted = true));
        assert!(away(|a| a.terminals.maximized = true));
        assert!(away(|a| a.projects[0].status = status(&PATHS[1..]).into()), "too few files for it to be of use");
        assert!(away(|a| {
            let mut merging = status(&PATHS);
            merging.operation = Some(RepoOperation::Merge);
            a.projects[0].status = merging.into();
        }));
        assert!(away(|a| a.projects[0].filter.set_text("cart")));
        assert!(away(|a| a.projects[0].commit_message.set_text("Fix")), "a message is being written");
        assert!(opens(&mut app(dir.path())), "with none of that");
    }

    #[test]
    fn using_the_feature_answers_it() {
        let dir = tempfile::tempdir().unwrap();
        let mut a = app(dir.path());
        assert!(opens(&mut a));
        // Under a popup it is away, and comes back.
        a.popup = Some(Popup::Settings);
        assert_eq!(step(&mut a).0, None);
        a.popup = None;
        assert!(step(&mut a).0.is_some());
        a.answer_tip(true);
        assert!(a.settings.files_apart && a.tips.shown.is_none());

        let other = tempfile::tempdir().unwrap();
        let mut b = app(other.path());
        assert!(opens(&mut b));
        b.toggle_files_apart();
        assert_eq!(step(&mut b).0, None, "the button itself was clicked");
        // Found without a bubble: turned off again, it is known all the same.
        let third = tempfile::tempdir().unwrap();
        let mut c = app(third.path());
        c.toggle_files_apart();
        step(&mut c);
        c.toggle_files_apart();
        assert!(!opens(&mut c));
        assert_eq!(Settings::load(&third.path().join("settings.ini")).seen_tips, ["filesApart"]);
    }
}
