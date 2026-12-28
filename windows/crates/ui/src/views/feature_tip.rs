//! The bubble that points a feature out at its button (`FeatureTip`).

use crate::app::feature_tips::FeatureTip;
use crate::app::App;
use crate::geom::{Color, Point, Rect, Size};
use crate::core::lang::l;
use crate::paint::{Overflow, Placement, TextStyle, VectorPath, Weight};
use crate::ui::{layer, Id, Ui};
use crate::widgets::{button, button_width, ButtonKind};

/// Where a bubble goes: under its button, or over it with no room there, and within the window.
#[derive(Clone, Copy, Debug, PartialEq)]
struct Place {
    rect: Rect,
    is_under: bool,
    /// The point's place along the window.
    point: f32,
}

fn place(button: Rect, size: Size, window: Rect, corner: f32) -> Place {
    const GAP: f32 = 2.0;
    const EDGE: f32 = 8.0;
    let middle = button.center().x;
    let x = (middle - size.w / 2.0).min(window.right() - size.w - EDGE).max(window.x + EDGE);
    let is_under = button.bottom() + GAP + size.h <= window.bottom() || button.y - GAP - size.h < window.y;
    let y = if is_under { button.bottom() + GAP } else { button.y - GAP - size.h };
    Place { rect: Rect::new(x, y, size.w, size.h), is_under, point: middle.clamp(x + corner, x + size.w - corner) }
}

/// A rounded box with a point `height` high at its top or its foot.
fn outline(at: Place, height: f32, radius: f32) -> VectorPath {
    let (r, box_h) = (at.rect, at.rect.h - height);
    // Drawn with the point at the top, then turned over for one at the foot.
    let y = |from_point: f32| if at.is_under { r.y + from_point } else { r.bottom() - from_point };
    let (top, foot, left, right) = (height, height + box_h, r.x, r.right());
    let k = radius * 0.448;
    let p = |x: f32, from_point: f32| Point::new(x, y(from_point));
    let mut path = VectorPath::new();
    path.move_to(left + radius, y(top)).line_to(at.point - height * 1.15, y(top)).line_to(at.point, y(0.0)).line_to(at.point + height * 1.15, y(top));
    path.line_to(right - radius, y(top)).cubic_to(p(right - k, top), p(right, top + k), p(right, top + radius));
    path.line_to(right, y(foot - radius)).cubic_to(p(right, foot - k), p(right - k, foot), p(right - radius, foot));
    path.line_to(left + radius, y(foot)).cubic_to(p(left + k, foot), p(left, foot - k), p(left, foot - radius));
    path.line_to(left, y(top + radius)).cubic_to(p(left, top + k), p(left + k, top), p(left + radius, top)).close();
    path
}

/// Over the panels, and under every popup and menu.
pub fn feature_tip(app: &mut App, ui: &mut Ui) {
    let (shown, wait) = app.step_tips();
    if let Some(wait) = wait {
        ui.repaint_after(wait + std::time::Duration::from_millis(1));
    }
    let Some((tip, target)) = shown else { return };
    if let Some(using) = ui.with_layer(layer::POPUP, |ui| bubble(ui, tip, target)) {
        app.answer_tip(using);
        ui.request_repaint();
    }
}

/// Draws it, and says which of its buttons was clicked: whether to use the feature.
fn bubble(ui: &mut Ui, tip: FeatureTip, target: Rect) -> Option<bool> {
    let t = ui.theme;
    let (pad, point, title_h, button_h, gap) = (t.s(14.0), t.s(7.0), t.s(18.0), t.s(26.0), t.s(8.0));
    let w = t.s(268.0).min(ui.bounds().w - 16.0);
    let style = TextStyle { max_width: Some(w - pad * 2.0), overflow: Overflow::Wrap, ..TextStyle::new(t.font(12.0)) };
    let text = ui.text_layout(&tip.text(), style);
    let (inset, under_title, under_text) = (t.s(12.0), t.s(4.0), t.s(10.0));
    let h = point + inset + title_h + under_title + text.size().h + under_text + button_h + inset;
    let at = place(target, Size::new(w, h), ui.bounds(), t.s(20.0));
    let rect = at.rect;
    let body = Rect::new(rect.x, rect.y + if at.is_under { point } else { 0.0 }, w, h - point);
    // What is under it takes no click through it.
    ui.block(Id::new("feature-tip"), rect);
    ui.painter.shadow(body, t.s(10.0), t.s(12.0), Color::BLACK.alpha(0.28));
    let shape = outline(at, point, t.s(10.0));
    let origin = Placement { offset: Point::default(), scale: 1.0 };
    ui.painter.fill_path(&shape, origin, t.elevated);
    ui.painter.stroke_path(&shape, origin, 1.0, t.accent.alpha(0.55));

    let (x, mut y) = (body.x + pad, body.y + inset);
    ui.label(Rect::new(x, y, w - pad * 2.0, title_h), &tip.title(), t.font_w(13.0, Weight::Semibold), t.text);
    y += title_h + under_title;
    ui.painter.text(&*text, Point::new(x, y), t.text2);
    y += text.size().h + under_text;
    let mut right = body.right() - pad;
    let mut clicked = None;
    for (using, title, kind) in [(true, l("Try It", "试试"), ButtonKind::Primary), (false, l("Got It", "知道了"), ButtonKind::Secondary)] {
        let width = button_width(ui, &title).max(t.s(56.0));
        let r = Rect::new(right - width, y, width, button_h);
        if button(ui, Id::new("feature-tip").with(using), r, &title, kind, true).clicked {
            clicked = Some(using);
        }
        right = r.x - gap;
    }
    clicked
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn it_points_at_its_button_from_within_the_window() {
        let window = Rect::new(0.0, 0.0, 800.0, 600.0);
        let at = |x: f32, y: f32| place(Rect::new(x, y, 26.0, 24.0), Size::new(268.0, 120.0), window, 20.0);
        let middle = at(400.0, 8.0);
        assert_eq!((middle.rect.x, middle.rect.y, middle.is_under, middle.point), (279.0, 34.0, true, 413.0));
        let left = at(4.0, 8.0);
        assert_eq!((left.rect.x, left.point), (8.0, 28.0));
        let right = at(770.0, 8.0);
        assert_eq!((right.rect.right(), right.point), (792.0, 772.0));
        let foot = at(400.0, 560.0);
        assert_eq!((foot.rect.bottom(), foot.is_under), (558.0, false));
        // No room on either side: under it, where its title and its text are seen first.
        let low = place(Rect::new(400.0, 60.0, 26.0, 24.0), Size::new(268.0, 120.0), Rect::new(0.0, 0.0, 800.0, 150.0), 20.0);
        assert_eq!((low.rect.y, low.is_under), (86.0, true));
    }
}
