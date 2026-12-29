//! Context menus and menus dropped from buttons, drawn over everything but dialogs (and over a dialog they were
//! opened from). An item can have a menu of its own, which opens beside it (#210).

use std::time::{Duration, Instant};

use crate::app::{App, Menu, MenuItem, Submenu};
use crate::geom::{Point, Rect};
use crate::icons::Icon;
use crate::input::{Event, Key, Modifiers};
use crate::paint::Overflow;
use crate::ui::{layer, Align, Id, Ui};
use crate::widgets::vscrollbar;

impl App {
    /// Opens a menu with its top left at `at` (moved in to fit the window).
    pub fn open_menu(&mut self, at: Point, items: Vec<MenuItem>) {
        if items.iter().all(|i| i.separator) {
            return;
        }
        let mut menu = Menu::new(at, tidy(items));
        menu.over_dialog = self.dialog.is_some();
        self.menu = Some(menu);
    }

    /// Opens a menu under the button at `anchor`, or over it when there is no room below.
    pub fn open_menu_from(&mut self, anchor: Rect, items: Vec<MenuItem>) {
        self.open_menu(Point::new(anchor.x, anchor.bottom() + 2.0), items);
        if let Some(menu) = self.menu.as_mut() {
            menu.above = Some(anchor.y - 2.0);
        }
    }

    /// Opens a menu of choices scrolled to the current one (the ticked item), when it is too long for the window.
    pub fn open_choice_menu(&mut self, at: Point, items: Vec<MenuItem>) {
        self.open_menu(at, items);
        if let Some(menu) = self.menu.as_mut() {
            menu.reveal = menu.items.iter().position(|i| i.checked);
        }
    }
}

/// No separator at either end or twice in a row.
fn tidy(items: Vec<MenuItem>) -> Vec<MenuItem> {
    let mut tidy: Vec<MenuItem> = Vec::new();
    for item in items {
        if item.separator && tidy.last().is_none_or(|l| l.separator) {
            continue;
        }
        tidy.push(item);
    }
    while tidy.last().is_some_and(|l| l.separator) {
        tidy.pop();
    }
    tidy
}

/// How long the pointer rests on an item before the menu beside it opens, or one beside another item goes: long enough to
/// cross the items between on the way to an open one.
const REST: Duration = Duration::from_millis(200);

/// Where a menu goes.
enum Place {
    /// At its own `at`.
    Own,
    /// Beside the item of the menu it belongs to: on its right, or on its left with no room there.
    Beside { menu: Rect, top: f32 },
}

/// What came of a frame, by how deep the menu is and which of its items: 0 is the menu itself, 1 the one beside it.
#[derive(Default)]
struct Outcome {
    /// Clicked, or Enter on it.
    picked: Option<(usize, usize)>,
    /// The pointer has rested on it.
    rested: Option<(usize, usize)>,
    /// → on it: the keyboard goes into its menu.
    entered: Option<(usize, usize)>,
    close: bool,
}

pub fn menu(app: &mut App, ui: &mut Ui) {
    // The dialog it was opened from has gone: so has the menu.
    if app.menu.as_ref().is_some_and(|m| m.over_dialog) && app.dialog.is_none() {
        app.menu = None;
    }
    let Some(menu) = app.menu.as_mut() else { return };
    let menu_layer = if menu.over_dialog { layer::DIALOG_MENU } else { layer::MENU };
    let mut out = Outcome::default();
    ui.with_layer(menu_layer, |ui| {
        // A press anywhere outside closes it, and goes no further.
        let back = ui.block(Id::new("menu-back"), ui.bounds());
        if back.pressed || back.secondary || back.middle {
            out.close = true;
        }
        panel(menu, 0, Place::Own, ui, &mut out);
    });
    finish(app, out, ui);
}

/// Draws a menu, then the one open beside it. True with the pointer in either.
fn panel(menu: &mut Menu, level: usize, place: Place, ui: &mut Ui, out: &mut Outcome) -> bool {
    let t = ui.theme;
    let row_h = t.s(26.0);
    let sep_h = t.s(9.0);
    let pad = t.s(5.0);
    let font = t.font(12.5);
    let short_font = t.font(12.0);
    let arrow = t.s(11.0);
    let check_w = if menu.items.iter().any(|i| i.checked) { t.s(22.0) } else { t.s(10.0) };
    let mut title_w: f32 = 0.0;
    let mut short_w: f32 = 0.0;
    for item in &menu.items {
        if !item.separator {
            title_w = title_w.max(ui.text_width(&item.title, font).ceil());
            if !item.shortcut.is_empty() {
                short_w = short_w.max(ui.text_width(&item.shortcut, short_font).ceil());
            }
            if item.submenu.is_some() {
                short_w = short_w.max(arrow);
            }
        }
    }
    let w = (check_w + title_w + if short_w > 0.0 { t.s(28.0) + short_w } else { 0.0 } + t.s(18.0) + pad * 2.0)
        .max(t.s(if level == 0 { 180.0 } else { 120.0 }))
        .min(ui.size.w - 16.0);
    let height = |i: &MenuItem| if i.separator { sep_h } else { row_h };
    let content: f32 = menu.items.iter().map(height).sum::<f32>() + pad * 2.0;
    let bounds = ui.bounds().inset(6.0);
    // Taller than the window (a long list of fonts), it scrolls.
    let h = content.min(bounds.h);
    let mut rect = match place {
        Place::Own => Rect::new(menu.at.x, menu.at.y, w, h),
        Place::Beside { menu: beside, top } => {
            // It covers the other's edge a little, so that the pointer gets there without leaving both.
            let over = t.s(3.0);
            let right = beside.right() - over;
            let x = if right + w <= bounds.right() || beside.x + over - w < bounds.x { right } else { beside.x + over - w };
            Rect::new(x, top - pad, w, h)
        }
    };
    if level == 0 && rect.bottom() > bounds.bottom() {
        // Opens upwards when there is no room below.
        rect.y = (menu.above.unwrap_or(menu.at.y) - h).max(bounds.y);
    }
    let rect = rect.clamped_into(&bounds).snapped(ui.painter.scale());
    if let Some(i) = menu.reveal.take().filter(|i| *i < menu.items.len()) {
        let top: f32 = menu.items[..i].iter().map(height).sum();
        menu.scroll.reveal(top, row_h + pad * 2.0, rect.h);
    }
    menu.scroll.clamp(content, rect.h);

    ui.painter.shadow(rect, t.s(8.0), t.s(16.0), t.shadow);
    ui.round(rect, t.s(8.0), t.elevated);
    ui.painter.stroke_round_rect(rect.inset(0.5), t.s(8.0), 1.0, t.hairline);
    ui.block(Id::new("menu-panel").with(level), rect);
    if let Some(delta) = ui.scroll_target(Id::new("menu-scroll").with(level), rect) {
        menu.scroll.offset += delta.y;
        menu.scroll.clamp(content, rect.h);
    }
    let scrolls = content > rect.h + 0.5;
    if scrolls {
        ui.push_clip(rect.inset(1.0));
    }
    let mut y = rect.y + pad - menu.scroll.offset;
    let moved = matches!(ui.event, Some(Event::MouseMove(_)));
    let open = menu.sub.as_ref().map(|(i, _)| *i);
    // The item the pointer is on, and where the one whose menu is open is.
    let mut over = None;
    let mut open_top = rect.y + pad;
    for (i, item) in menu.items.iter().enumerate() {
        if open == Some(i) {
            open_top = y;
        }
        if y > rect.bottom() || y + height(item) < rect.y {
            y += height(item);
            continue;
        }
        if item.separator {
            ui.hline(rect.x + pad + t.s(6.0), y + sep_h / 2.0, rect.w - pad * 2.0 - t.s(12.0), t.hairline);
            y += sep_h;
            continue;
        }
        let row = Rect::new(rect.x + pad, y, rect.w - pad * 2.0, row_h);
        let r = ui.interact(Id::new("menu-item").with((level, i)), row);
        if r.hovered && item.enabled {
            over = Some(i);
        }
        if r.hovered && moved {
            menu.hovered = item.enabled.then_some(i);
        }
        let lit = item.enabled && (menu.hovered == Some(i) || r.hovered || open == Some(i) && menu.hovered.is_none());
        if lit {
            ui.round(row, t.s(5.0), t.selection);
        }
        let color = if item.enabled { t.text } else { t.text3 };
        if item.checked {
            let s = t.s(13.0);
            ui.icon(Icon::Checkmark, Rect::new(row.x + t.s(6.0), row.center().y - s / 2.0, s, s), color);
        }
        let tx = row.x + check_w;
        let short_space = if short_w > 0.0 { short_w + t.s(28.0) } else { 0.0 };
        ui.label_with(Rect::new(tx, row.y, row.right() - tx - short_space - t.s(8.0), row.h), &item.title, font, color, Align::Left, Overflow::Ellipsis);
        if item.submenu.is_some() {
            let at = Rect::new(row.right() - t.s(8.0) - arrow, row.center().y - arrow / 2.0, arrow, arrow);
            ui.icon(Icon::ChevronRight, at, if item.enabled { t.text2 } else { t.text3 });
        } else if !item.shortcut.is_empty() {
            ui.label_with(
                Rect::new(row.right() - t.s(10.0) - short_w, row.y, short_w, row.h),
                &item.shortcut,
                short_font,
                if item.enabled { t.text2 } else { t.text3 },
                Align::Right,
                Overflow::Clip,
            );
        }
        if r.clicked && item.enabled {
            out.picked = Some((level, i));
        }
        y += row_h;
    }
    if scrolls {
        ui.pop_clip();
        vscrollbar(ui, Id::new("menu-scrollbar").with(level), rect.inset(t.s(2.0)), content - t.s(4.0), &mut menu.scroll);
    }

    let mouse = ui.mouse();
    let mut inside = rect.contains(mouse);
    if let Some((i, sub)) = menu.sub.as_mut() {
        if moved && over.is_some() {
            // The pointer is back in this menu, and the keyboard with it.
            sub.hovered = None;
        }
        if panel(sub, level + 1, Place::Beside { menu: rect, top: open_top }, ui, out) {
            inside = true;
            if over.is_none() {
                menu.hovered = Some(*i);
            }
        }
    }
    if moved {
        menu.going = match over {
            // Its own menu is open, or there is none to open or to put away.
            Some(i) if open == Some(i) || open.is_none() && menu.items[i].submenu.is_none() => None,
            Some(i) => menu.going.filter(|(g, _)| *g == i).or_else(|| Some((i, Instant::now()))),
            None => None,
        };
    }
    if let Some((i, since)) = menu.going {
        match REST.checked_sub(since.elapsed()) {
            Some(left) if !left.is_zero() => ui.repaint_after(left),
            _ => out.rested = Some((level, i)),
        }
    }
    inside
}

/// The menu's keys, taken before anything under it sees them: the arrows move, → and ← go into the menu beside an item and
/// back, Enter picks, Escape closes.
pub fn menu_keys(app: &mut App, ui: &mut Ui) {
    let Some(menu) = app.menu.as_mut() else { return };
    let mut out = Outcome::default();
    if let Some((key, mods)) = ui.key() {
        // The menu the keyboard is in: the one beside, once an item of it is lit.
        let level = menu.sub.as_ref().is_some_and(|(_, sub)| sub.hovered.is_some()) as usize;
        if mods == Modifiers::NONE || mods == Modifiers::SHIFT {
            let at = menu.at_level(level).unwrap();
            let enabled: Vec<usize> = at.items.iter().enumerate().filter(|(_, i)| i.enabled && !i.separator).map(|(i, _)| i).collect();
            let pos = at.hovered.and_then(|h| enabled.iter().position(|e| *e == h));
            match key {
                Key::Down | Key::Up if !enabled.is_empty() => {
                    let n = enabled.len();
                    let to = if key == Key::Down { pos.map_or(0, |p| (p + 1) % n) } else { pos.map_or(n - 1, |p| (p + n - 1) % n) };
                    at.hovered = Some(enabled[to]);
                    at.reveal = at.hovered;
                    (at.sub, at.going) = (None, None);
                    ui.consume();
                }
                Key::Right | Key::Enter | Key::Space => {
                    let on = at.hovered.map(|i| (level, i));
                    if on.is_some_and(|(_, i)| at.items[i].submenu.is_some()) {
                        out.entered = on;
                    } else if key != Key::Right {
                        out.picked = on;
                        out.close = on.is_none();
                    }
                    ui.consume();
                }
                Key::Left | Key::Escape if level > 0 => {
                    menu.sub = None;
                    ui.consume();
                }
                Key::Left => {
                    ui.consume();
                }
                Key::Escape => {
                    out.close = true;
                    ui.consume();
                }
                _ => {}
            }
        }
        if !ui.is_consumed() {
            // Any other key closes the menu and goes on to whatever it is for.
            out.close = true;
        }
    }
    finish(app, out, ui);
}

impl Menu {
    /// This menu for 0, the one open beside it for 1.
    fn at_level(&mut self, level: usize) -> Option<&mut Menu> {
        if level == 0 { Some(self) } else { self.sub.as_mut()?.1.at_level(level - 1) }
    }
}

fn finish(app: &mut App, out: Outcome, ui: &mut Ui) {
    let item = |app: &mut App, (level, i): (usize, usize)| -> Option<Option<Submenu>> {
        let menu = app.menu.as_mut()?.at_level(level)?;
        menu.going = None;
        Some(menu.items.get(i)?.submenu.clone())
    };
    if let Some(on) = out.picked.or(out.entered) {
        match item(app, on) {
            Some(Some(items)) => open_beside(app, on, Some(items), out.entered.is_some(), ui),
            Some(None) => {
                let action = app.menu.as_mut().and_then(|m| m.at_level(on.0)).and_then(|m| m.items[on.1].action.take());
                app.menu = None;
                if let Some(action) = action {
                    action(app);
                }
            }
            None => {}
        }
    } else if out.close {
        app.menu = None;
    } else if let Some(on) = out.rested {
        if let Some(items) = item(app, on) {
            open_beside(app, on, items, false, ui);
        }
    }
}

/// Opens the menu of an item beside it, in place of another one there; none for an item without.
fn open_beside(app: &mut App, (level, i): (usize, usize), items: Option<Submenu>, enter: bool, ui: &mut Ui) {
    let items = tidy(items.map(|items| items(app)).unwrap_or_default());
    let Some(menu) = app.menu.as_mut().and_then(|m| m.at_level(level)) else { return };
    menu.sub = (!items.is_empty()).then(|| {
        let mut sub = Menu::new(menu.at, items);
        if enter {
            sub.hovered = sub.items.iter().position(|i| i.enabled && !i.separator);
        }
        (i, Box::new(sub))
    });
    ui.request_repaint();
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::app::settings::Settings;
    use crate::geom::Size;
    use crate::input::MouseButton;
    use crate::markdown::export::NoPainter;
    use crate::markdown::layout::tests::FakeBackend;
    use crate::theme::Theme;
    use crate::theme_file::builtin;
    use crate::ui::UiState;

    const ROOM: Size = Size { w: 600.0, h: 400.0 };

    /// A window with nothing but a menu: "Copy", "Run ›" (Dev, Build) and "Move ›" (Work), each item writing its name down.
    struct Window {
        app: App,
        state: UiState,
        theme: Theme,
        _dir: tempfile::TempDir,
    }

    fn item(title: &'static str) -> MenuItem {
        MenuItem::new(title, move |app| app.show_toast(title))
    }

    impl Window {
        fn new(at: Point) -> Window {
            let dir = tempfile::tempdir().unwrap();
            let mut app = App::new(Settings::load(&dir.path().join("settings.ini")));
            app.open_menu(
                at,
                vec![
                    item("Copy"),
                    MenuItem::with_menu("Run", |_| vec![item("Dev"), item("Build"), MenuItem::separator()]),
                    MenuItem::with_menu("Move", |_| vec![item("Work")]),
                ],
            );
            Window { app, state: UiState::default(), theme: Theme::new(builtin("default").unwrap(), false, 13.0, 13.0), _dir: dir }
        }

        fn frame(&mut self, event: Option<Event>) {
            if let Some(event) = &event {
                self.state.observe(event);
            }
            let mut painter = NoPainter;
            let mut ui = Ui::begin(&mut self.state, &mut painter, &FakeBackend, &self.theme, event, ROOM);
            menu_keys(&mut self.app, &mut ui);
            menu(&mut self.app, &mut ui);
            ui.finish();
        }

        /// Where an item is: the menus' layout, worked out from the widths the pointer meets.
        fn point(&self, level: usize, row: usize) -> Point {
            let t = &self.theme;
            let menu = self.app.menu.as_ref().unwrap();
            let row_at = |row: usize| t.s(5.0) + t.s(26.0) * (row as f32 + 0.5);
            if level == 0 {
                return Point::new(menu.at.x + t.s(40.0), menu.at.y + row_at(row));
            }
            let open = menu.sub.as_ref().unwrap().0;
            let (left, w) = (menu.at.x, t.s(180.0));
            let to_right = left + w + t.s(120.0) <= ROOM.w - 6.0;
            Point::new(if to_right { left + w + t.s(40.0) } else { left - t.s(40.0) }, menu.at.y + t.s(26.0) * open as f32 + row_at(row))
        }

        fn point_at(&mut self, level: usize, row: usize) {
            let p = self.point(level, row);
            // One frame lays the menus out, the next one knows what the pointer is on.
            self.frame(None);
            self.frame(Some(Event::MouseMove(p)));
        }

        /// The pointer stays where it is.
        fn rest(&mut self) {
            std::thread::sleep(REST + Duration::from_millis(5));
            self.frame(None);
            self.frame(None);
        }

        fn click(&mut self) {
            let pos = self.state.mouse;
            self.frame(Some(Event::MouseDown { pos, button: MouseButton::Left, clicks: 1, mods: Modifiers::NONE }));
            self.frame(Some(Event::MouseUp { pos, button: MouseButton::Left, mods: Modifiers::NONE }));
        }

        fn key(&mut self, key: Key) {
            self.frame(Some(Event::Key { key, mods: Modifiers::NONE, repeat: false }));
        }

        /// What the menu beside has.
        fn beside(&self) -> Vec<&str> {
            let sub = self.app.menu.as_ref().and_then(|m| m.sub.as_ref());
            sub.map(|(_, m)| m.items.iter().map(|i| i.title.as_str()).collect()).unwrap_or_default()
        }

        fn done(&self) -> Option<&str> {
            assert!(self.app.menu.is_none(), "still open");
            self.app.toast.as_ref().map(|t| t.text.as_str())
        }
    }

    /// Windows passes a move on with the next drawing of the window, not as an event of its own: resting on an item did
    /// nothing there.
    #[test]
    fn a_move_that_comes_with_the_drawing_counts_too() {
        let mut w = Window::new(Point::new(20.0, 20.0));
        w.frame(None);
        for (row, beside) in [(1, vec!["Dev", "Build"]), (2, vec!["Work"]), (0, vec![])] {
            let p = w.point(0, row);
            w.state.observe(&Event::MouseMove(p));
            w.frame(None);
            w.rest();
            assert_eq!(w.beside(), beside, "resting on {row}");
        }
    }

    #[test]
    fn an_items_menu_opens_beside_it_under_the_pointer() {
        let mut w = Window::new(Point::new(20.0, 20.0));
        w.point_at(0, 1);
        assert!(w.beside().is_empty(), "not at once: the pointer may be on its way past");
        assert!(w.state.repaint_after.is_some_and(|d| d <= REST), "a frame is asked for");
        w.rest();
        assert_eq!(w.beside(), ["Dev", "Build"]);
        // On the way to Build the pointer crosses Move, and comes in time.
        w.point_at(0, 2);
        assert_eq!(w.beside(), ["Dev", "Build"]);
        w.point_at(1, 1);
        w.rest();
        assert_eq!(w.beside(), ["Dev", "Build"]);
        w.click();
        assert_eq!(w.done(), Some("Build"));
    }

    #[test]
    fn resting_on_another_item_puts_it_away() {
        let mut w = Window::new(Point::new(20.0, 20.0));
        w.point_at(0, 1);
        w.rest();
        w.point_at(0, 2);
        w.rest();
        assert_eq!(w.beside(), ["Work"]);
        w.point_at(0, 0);
        w.rest();
        assert!(w.beside().is_empty() && w.app.menu.is_some());
        w.click();
        assert_eq!(w.done(), Some("Copy"));
    }

    /// The arrows go on from where the pointer is: in the menu it is in, whichever has the keyboard.
    #[test]
    fn the_keys_follow_the_pointer() {
        let mut w = Window::new(Point::new(20.0, 20.0));
        w.point_at(0, 1);
        w.rest();
        w.key(Key::Down);
        assert!(w.beside().is_empty(), "on to Move: Run's menu goes");
        w.key(Key::Right);
        assert_eq!(w.beside(), ["Work"]);
        w.point_at(0, 1);
        w.key(Key::Up);
        w.key(Key::Enter);
        assert_eq!(w.done(), Some("Copy"), "Work was lit, then the pointer came back");
    }

    #[test]
    fn a_click_opens_it_at_once_and_one_outside_closes_both() {
        let mut w = Window::new(Point::new(20.0, 20.0));
        w.point_at(0, 1);
        w.click();
        assert_eq!(w.beside(), ["Dev", "Build"]);
        w.click();
        assert_eq!(w.beside(), ["Dev", "Build"], "and stays");
        w.frame(Some(Event::MouseMove(Point::new(590.0, 390.0))));
        w.rest();
        assert_eq!(w.beside(), ["Dev", "Build"], "also with the pointer elsewhere");
        w.click();
        assert_eq!(w.done(), None);
    }

    /// At the window's right edge it goes to the other side, where its items can be clicked too.
    #[test]
    fn with_no_room_on_the_right_it_opens_on_the_left() {
        let mut w = Window::new(Point::new(400.0, 20.0));
        w.point_at(0, 1);
        w.rest();
        w.point_at(1, 0);
        w.click();
        assert_eq!(w.done(), Some("Dev"));
    }

    #[test]
    fn the_keys_go_into_it_and_back() {
        let mut w = Window::new(Point::new(20.0, 20.0));
        w.key(Key::Right);
        assert!(w.app.menu.is_some(), "nothing is lit yet: it stays");
        w.key(Key::Down);
        w.key(Key::Right);
        assert!(w.beside().is_empty(), "Copy has none");
        w.key(Key::Down);
        w.key(Key::Right);
        assert_eq!(w.beside(), ["Dev", "Build"]);
        w.key(Key::Left);
        assert!(w.beside().is_empty() && w.app.menu.is_some());
        w.key(Key::Enter);
        w.key(Key::Escape);
        assert!(w.beside().is_empty() && w.app.menu.is_some());
        w.key(Key::Right);
        w.key(Key::Down);
        w.key(Key::Enter);
        assert_eq!(w.done(), Some("Build"));
    }
}
