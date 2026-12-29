//! The Worktrees window (Git ▸ Worktrees): a repository's work trees in one list, each with the branch it holds, the
//! commit it is at and what it is to the repository, and the buttons that make, remove, prune and open them.
//!
//! It floats over the panels as a window of its own rather than as a popup, so that the question Remove asks — and
//! New Worktree…'s — comes over it, and the list is still there, read again, once it is answered.

use super::components;
use crate::app::worktrees::{branch_text, head_text, path_text, state_text, WorktreesWindow};
use crate::app::App;
use crate::core::lang::l;
use crate::core::lf;
use crate::geom::{Color, Rect};
use crate::icons::Icon;
use crate::input::Key;
use crate::paint::{Overflow, Weight};
use crate::ui::{layer, Align, Id, Ui};
use crate::widgets::{self, scroll_area, Scroll, ButtonKind};

/// A row is as tall as the rows of the app's other lists.
const ROW: f32 = 24.0;
const HEADER: f32 = 48.0;
const COLUMNS: f32 = 22.0;
const FOOTER: f32 = 52.0;
const PAD: f32 = 20.0;
const WIDTH: f32 = 640.0;
/// Past this many, the list scrolls rather than the window growing over the panels.
const MOST_ROWS: usize = 8;

/// What a button was clicked for, done once the window is no longer borrowed.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Action {
    New,
    Remove,
    Prune,
    Open,
}

/// Whether the window is the top thing on screen: a question it asked, or a menu dropped over it, is above it and
/// keeps the keyboard while it is up.
fn on_top(app: &App) -> bool {
    app.popup.is_none() && app.menu.is_none()
}

/// The keys the window takes. Run before the panels are drawn: they are what a background list behind it would
/// otherwise answer first.
pub fn worktrees_keys(app: &mut App, ui: &mut Ui) {
    if app.worktrees_window.is_none() || !on_top(app) {
        return;
    }
    keys(app, ui);
}

/// The window itself. Drawn after the panels — painting goes in the order it is asked for — and over them, so that a
/// click reaches it before the list under it.
pub fn worktrees(app: &mut App, ui: &mut Ui) {
    let Some(project) = app.worktrees_window.as_ref().map(|w| w.project) else { return };
    if app.project(project).is_none() {
        app.dismiss_worktrees();
        return;
    }
    let top = on_top(app);
    let mut scroll = app.worktrees_window.as_ref().map(|w| w.scroll).unwrap_or_default();
    // With a popup or a menu over it, the window's areas go on the bottom layer, under that one's: every click is its.
    let draw_layer = if top { layer::POPUP } else { layer::BASE };
    let (clicked, action, close) = ui.with_layer(draw_layer, |ui| panel(app, ui, top, &mut scroll));
    if let Some(window) = app.worktrees_window.as_mut() {
        window.scroll = scroll;
    }
    if close {
        app.dismiss_worktrees();
        return;
    }
    if let Some(row) = clicked {
        app.pick_worktree(row);
    }
    match action {
        Some(Action::New) => app.worktree_new(),
        Some(Action::Remove) => app.worktree_remove(),
        Some(Action::Prune) => app.worktree_prune(),
        Some(Action::Open) => app.worktree_open(),
        None => {}
    }
}

/// The keys the window takes while it has them: the list's, and Escape.
fn keys(app: &mut App, ui: &mut Ui) {
    let Some((key, mods)) = ui.key() else { return };
    let actions = app.worktrees_window.as_ref().map(WorktreesWindow::actions).unwrap_or_default();
    let last = app.worktrees_window.as_ref().map_or(0, |w| w.rows.len().saturating_sub(1));
    match (key, mods) {
        (Key::Down, _) if mods.none() => app.step_worktree(1),
        (Key::Up, _) if mods.none() => app.step_worktree(-1),
        (Key::Home, _) if mods.none() => app.pick_worktree(0),
        (Key::End, _) if mods.none() => app.pick_worktree(last),
        (Key::Enter, _) if mods.none() && actions.open => app.worktree_open(),
        (Key::Delete, _) if mods.none() && actions.remove => app.worktree_remove(),
        (Key::Escape, _) if mods.none() => app.dismiss_worktrees(),
        // Anything else is typed into nothing: the window is what the keyboard is for while it is open.
        _ => {}
    }
    ui.consume();
}

/// Draws the window and says what came of the frame: the row clicked, the button clicked, and whether it is to close.
fn panel(app: &mut App, ui: &mut Ui, on_top: bool, scroll: &mut Scroll) -> (Option<usize>, Option<Action>, bool) {
    let t = ui.theme;
    let bounds = ui.bounds();
    if on_top {
        ui.fill(bounds, Color::BLACK.alpha(0.22));
        if ui.block(Id::new("worktrees-back"), bounds).pressed {
            return (None, None, true);
        }
    }
    let Some((project, loading, selected, local)) = app.worktrees_window.as_ref().map(|w| (w.project, w.loading, w.selected, w.local)) else {
        return (None, None, false);
    };
    let rows = app.worktrees_window.as_ref().map_or(0, |w| w.rows.len());
    let actions = app.worktrees_window.as_ref().map(WorktreesWindow::actions).unwrap_or_default();
    let row_h = t.s(ROW);
    let pad = t.s(PAD);
    let list_h = row_h * rows.clamp(1, MOST_ROWS) as f32 + t.s(8.0);
    // No narrower than the four columns need: below that a column would be drawn past the panel's edge.
    let w = t.s(WIDTH).min(bounds.w - t.s(48.0)).max(t.s(460.0));
    let h = (t.s(HEADER) + t.s(COLUMNS) + list_h + t.s(FOOTER)).min(bounds.h - t.s(48.0));
    let rect = Rect::new(bounds.x + (bounds.w - w) / 2.0, bounds.y + (bounds.h - h) / 2.0, w, h).snapped(ui.painter.scale());
    components::popup_panel(ui, rect, t.s(14.0));
    ui.block(Id::new("worktrees-panel"), rect);

    let mut close = false;
    let mut action = None;
    // The title, with reading the list again at its end and Esc beside it.
    let header = Rect::new(rect.x, rect.y, rect.w, t.s(HEADER));
    let (esc, esc_clicked) = components::esc_button(ui, Id::new("worktrees-esc"), header.right() - pad, header.center().y);
    close |= esc_clicked;
    let reload = Rect::new(esc.x - t.s(30.0), header.center().y - t.s(12.0), t.s(26.0), t.s(24.0));
    // While git answers, the button that asks it again turns into the spinner that says it is answering.
    if loading {
        components::spinner(ui, reload.center(), t.s(7.0), t.text3);
    } else if widgets::icon_button(ui, Id::new("worktrees-reload"), reload, Icon::ArrowClockwise, &l("Read the work trees again", "重新读取 work tree"), true, false)
        .clicked
    {
        app.reload_worktrees();
    }
    let folder = app.project(project).map_or_else(String::new, |p| p.name.clone());
    let title = lf!("Worktrees — {folder}", "worktree — {folder}");
    let title_w = (reload.x - t.s(12.0) - header.x - pad).max(0.0);
    ui.label_with(
        Rect::new(header.x + pad, header.y, title_w, header.h),
        &title,
        t.font_w(15.0, Weight::Semibold),
        t.text,
        Align::Left,
        Overflow::EllipsisMiddle,
    );
    ui.hline(rect.x, header.bottom(), rect.w, t.hairline);

    // The columns' names, over the rows.
    let gap = t.s(10.0);
    let inner = rect.w - pad * 2.0;
    let state_w = (inner * 0.34).clamp(t.s(130.0), t.s(240.0));
    let hash_w = t.s(58.0);
    let branch_w = (inner * 0.20).clamp(t.s(80.0), t.s(170.0));
    let path_w = (inner - state_w - hash_w - branch_w - gap * 3.0).max(t.s(80.0));
    let x = header.x + pad;
    let (x_branch, x_hash) = (x + path_w + gap, x + path_w + gap + branch_w + gap);
    let x_state = x_hash + hash_w + gap;
    let columns = Rect::new(rect.x, header.bottom(), rect.w, t.s(COLUMNS));
    let titles = [
        (x, path_w, l("Folder", "文件夹")),
        (x_branch, branch_w, l("Branch", "分支")),
        (x_hash, hash_w, l("Commit", "提交")),
        (x_state, state_w, l("State", "状态")),
    ];
    for (at, width, title) in titles {
        ui.label_with(Rect::new(at, columns.y, width, columns.h), &title, t.font(11.0), t.text3, Align::Left, Overflow::Ellipsis);
    }
    ui.hline(rect.x, columns.bottom(), rect.w, t.hairline);

    // The rows, the one the keyboard is on lit.
    let list = Rect::new(rect.x, columns.bottom(), rect.w, list_h);
    let content = row_h * rows as f32 + t.s(8.0);
    scroll.reveal(selected as f32 * row_h + t.s(4.0), row_h, list.h);
    scroll.clamp(content, list.h);
    scroll_area(ui, Id::new("worktrees-scroll"), list, content, scroll);
    let offset = scroll.offset;
    let mut clicked = None;
    if rows == 0 {
        let none = if loading { l("Reading the work trees…", "正在读取 work tree…") } else { l("Git listed no work trees", "git 没有列出 work tree") };
        ui.label_with(list, &none, t.font(12.5), t.text3, Align::Center, Overflow::Ellipsis);
    }
    if let Some(window) = app.worktrees_window.as_ref() {
        ui.clipped(list, |ui| {
            for (at, row) in window.rows.iter().enumerate() {
                let y = list.y + t.s(4.0) + at as f32 * row_h - offset;
                if y + row_h < list.y || y > list.bottom() {
                    continue;
                }
                let line = Rect::new(list.x + pad - t.s(6.0), y, rect.w - (pad - t.s(6.0)) * 2.0, row_h);
                let hit = ui.interact(Id::new("worktree-row").with(at as u64), line);
                let picked = at == selected;
                if picked {
                    ui.round(line, t.s(5.0), t.selection);
                } else if hit.hovered {
                    ui.round(line, t.s(5.0), t.hover);
                }
                let (strong, quiet) = if picked { (t.text, t.text2) } else { (t.text2, t.text3) };
                let font = t.font(12.5);
                let cell = |ui: &mut Ui, x: f32, width: f32, text: &str, overflow| {
                    ui.label_with(Rect::new(x, y, width, row_h), text, font, strong, Align::Left, overflow);
                };
                cell(ui, x, path_w, &path_text(&row.worktree.path), Overflow::EllipsisMiddle);
                cell(ui, x_branch, branch_w, &branch_text(row), Overflow::Ellipsis);
                cell(ui, x_hash, hash_w, &head_text(row), Overflow::Ellipsis);
                let state = Rect::new(x_state, y, state_w, row_h);
                ui.label_with(state, &state_text(row), t.font(11.5), quiet, Align::Left, Overflow::Ellipsis);
                if hit.clicked {
                    clicked = Some(at);
                }
            }
        });
    }

    // What can be done: the keys on the left, the buttons on the right.
    let footer = Rect::new(rect.x, rect.bottom() - t.s(FOOTER), rect.w, t.s(FOOTER));
    ui.hline(rect.x, footer.y, rect.w, t.hairline);
    if rect.w >= t.s(560.0) {
        let mut hint_x = footer.x + pad;
        for (caps, text) in [("↑↓", l("choose", "选择")), ("Enter", l("open", "打开")), ("Delete", l("remove", "删除"))] {
            hint_x = hint(ui, hint_x, footer.center().y, caps, &text);
        }
    }
    let busy = loading && rows == 0;
    let buttons = [
        (Action::New, l("New Worktree…", "新建 worktree…"), ButtonKind::Secondary, local),
        (Action::Prune, l("Prune", "清理"), ButtonKind::Secondary, actions.prune && !busy),
        (Action::Remove, l("Remove", "删除"), ButtonKind::Danger, actions.remove && !busy),
        (Action::Open, l("Open", "打开"), ButtonKind::Primary, actions.open && !busy),
    ];
    let mut bx = footer.right() - pad;
    for (i, (what, label, kind, enabled)) in buttons.iter().enumerate().rev() {
        let bw = widgets::button_width(ui, label);
        bx -= bw;
        let button = Rect::new(bx, footer.center().y - t.s(13.0), bw, t.s(26.0));
        let hit = widgets::button(ui, Id::new("worktrees-button").with(i as u64), button, label, *kind, *enabled);
        if *what == Action::New && !local {
            // Greyed out for a repository on another computer, which says why.
            ui.tooltip(&hit, &l("A repository over SSH has its work trees made there", "SSH 上的仓库，work tree 要在那边新建"));
        }
        if hit.clicked {
            action = Some(*what);
        }
        bx -= t.s(8.0);
    }
    (clicked, action, close)
}

/// A key cap and what it does, as the popups' own footers write them. Returns the x after it.
fn hint(ui: &mut Ui, x: f32, cy: f32, keys: &str, text: &str) -> f32 {
    let t = ui.theme;
    let caps = components::key_caps(ui, x, cy, keys, 10.0);
    let font = t.font(11.0);
    let w = ui.text_width(text, font).ceil();
    ui.label_with(Rect::new(caps.right() + t.s(4.0), cy - t.s(8.0), w + 1.0, t.s(16.0)), text, font, t.text3, Align::Left, Overflow::Clip);
    caps.right() + t.s(4.0) + w + t.s(14.0)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::app::project::Project;
    use crate::app::settings::Settings;
    use crate::app::worktrees::{worktree_rows, WorktreesWindow};
    use crate::core::git;
    use crate::geom::{Point, Size};
    use crate::input::{Event, MouseButton, Modifiers};
    use crate::markdown::export::NoPainter;
    use crate::markdown::layout::tests::FakeBackend;
    use crate::theme::Theme;
    use crate::ui::UiState;
    use std::path::Path;

    /// An app with one repository on screen and its window open on that repository's work trees: the repository's own,
    /// one beside it, and one whose folder is gone.
    fn open(dir: &Path) -> App {
        let mut app = App::new(Settings::load(&dir.join("settings.ini")));
        let root = dir.join("shop");
        app.projects = vec![Project::new(1, root.clone())];
        app.selected = Some(1);
        let gone = dir.join("gone");
        let list = [
            git::Worktree { path: root.clone(), branch: Some("refs/heads/main".into()), head: Some("4d15a3f9c8b".into()), ..Default::default() },
            git::Worktree { path: dir.join("shop-cart"), branch: Some("refs/heads/cart".into()), head: Some("9e8d7c6b5a4".into()), ..Default::default() },
            git::Worktree { path: gone.clone(), head: Some("112233445566".into()), is_prunable: true, ..Default::default() },
        ];
        let rows = worktree_rows(&list, |path| (path != gone.as_path()).then_some(1));
        app.worktrees_window = Some(WorktreesWindow { project: 1, rows, local: true, ..Default::default() });
        app
    }

    /// A frame of the screen with the window on it, as a frame runs it: the keys before the panels, the drawing over
    /// them. The state is the window's own, frame after frame.
    fn frame(app: &mut App, st: &mut UiState, event: Option<Event>) {
        if let Some(event) = &event {
            st.observe(event);
        }
        let theme = Theme::new(crate::theme_file::builtin("default").unwrap(), false, 13.0, 13.0);
        let (mut painter, backend) = (NoPainter, FakeBackend);
        let mut ui = Ui::begin(st, &mut painter, &backend, &theme, event, Size::new(900.0, 700.0));
        worktrees_keys(app, &mut ui);
        worktrees(app, &mut ui);
        ui.finish();
    }

    fn key(key: Key) -> Option<Event> {
        Some(Event::Key { key, mods: Modifiers::NONE, repeat: false })
    }

    /// It draws a frame without a window on screen, the list's keys move its pick and stop at its ends, Escape closes
    /// it, and so does a click on the dimmed screen behind it.
    #[test]
    fn the_window_draws_takes_its_keys_and_closes() {
        let folder = tempfile::tempdir().unwrap();
        let mut app = open(folder.path());
        let mut st = UiState::default();
        frame(&mut app, &mut st, None);
        assert_eq!(app.worktrees_window.as_ref().map(|w| w.picked().map(|r| r.worktree.path.clone())), Some(Some(folder.path().join("shop"))));
        let selected = |app: &App| app.worktrees_window.as_ref().map_or(9, |w| w.selected);
        frame(&mut app, &mut st, key(Key::Down));
        assert_eq!(selected(&app), 1);
        frame(&mut app, &mut st, key(Key::End));
        assert_eq!(selected(&app), 2, "the last one");
        frame(&mut app, &mut st, key(Key::Down));
        assert_eq!(selected(&app), 2, "nothing below the last one");
        frame(&mut app, &mut st, key(Key::Escape));
        assert!(app.worktrees_window.is_none(), "Escape closes it");

        // Opened again: the dimmed screen is a button of its own, and a click anywhere on it closes the window.
        let mut app = open(folder.path());
        let mut st = UiState::default();
        frame(&mut app, &mut st, Some(Event::MouseMove(Point::new(5.0, 5.0))));
        assert!(app.worktrees_window.is_some(), "a pointer alone closes nothing");
        frame(&mut app, &mut st, Some(Event::MouseDown { pos: Point::new(5.0, 5.0), button: MouseButton::Left, clicks: 1, mods: Modifiers::NONE }));
        assert!(app.worktrees_window.is_none(), "a click outside closes it");
    }
}
