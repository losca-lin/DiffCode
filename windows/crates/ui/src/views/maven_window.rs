//! The Maven tool window: a project's modules with their lifecycle, plugins and dependencies on the left, and what
//! Maven printed on the right. It floats over the window as IntelliJ's Maven window floats beside the editor, and
//! nothing here writes to the repository.

use crate::app::maven::{MavenKind, MavenRow};
use crate::app::{App, PlatformRequest};
use crate::core::lang::l;
use crate::geom::Rect;
use crate::icons::Icon;
use crate::paint::{Overflow, Weight};
use crate::platform::Platform;
use crate::ui::{Align, Id, Ui};
use crate::widgets::{icon_button, scroll_area};

const ROW_HEIGHT: f32 = 24.0;

pub fn maven(app: &mut App, ui: &mut Ui, _platform: &mut dyn Platform, room: Rect, caption_reserve: f32) {
    // What Maven printed arrives on its own thread; take it, and keep the frames coming while it runs.
    app.maven.poll();
    if app.maven.running {
        ui.request_repaint();
    }
    let panel = Rect::new(room.x, room.y, room.w, room.h).snapped(ui.painter.scale());
    let t2 = ui.theme;
    ui.fill(panel, t2.panel);
    ui.hline(panel.x, panel.y, panel.w, t2.hairline);

    let header = Rect::new(panel.x, panel.y, panel.w, t2.s(38.0));
    let cy = header.center().y;
    // The project's own folder beside the title: two projects can hold modules of the same name.
    let folder = app
        .maven
        .root
        .as_ref()
        .and_then(|root| root.file_name().map(|name| name.to_string_lossy().into_owned()))
        .unwrap_or_default();
    let title = if folder.is_empty() { l("Maven", "Maven") } else { format!("Maven — {folder}") };
    ui.label_with(
        Rect::new(header.x + t2.s(14.0), header.y, t2.s(220.0), header.h),
        &title,
        t2.font_w(13.0, Weight::Semibold),
        t2.text,
        Align::Left,
        Overflow::Ellipsis,
    );
    // The close button, at the far right.
    // The window's caption buttons are drawn over the right end of this header: the panel's own close button keeps
    // to their left, or two crosses sit on top of each other (it did, on Windows).
    let close = Rect::new(header.right() - caption_reserve - t2.s(38.0), cy - t2.s(12.0), t2.s(26.0), t2.s(24.0));
    if icon_button(ui, Id::new("maven-close"), close, Icon::Dismiss, &l("Hide the Maven panel", "收起 Maven 面板"), true, false).clicked {
        app.maven.shown = false;
        return;
    }

    // The toolbar: reload, run, skip tests, and how to show the output.
    let bar = Rect::new(panel.x, header.bottom(), panel.w, t2.s(40.0));
    let b = t2.s(26.0);
    let mut x = bar.x + t2.s(10.0);
    let reload = Rect::new(x, bar.y + t2.s(7.0), b, t2.s(24.0));
    if icon_button(ui, Id::new("maven-reload"), reload, Icon::ArrowClockwise, &l("Reload poms", "重新读取 pom"), true, false).clicked {
        app.maven.reload();
    }
    x = reload.right() + t2.s(2.0);
    // Fold everything away, or open everything (IDEA's two buttons in one).
    let folds = Rect::new(x, bar.y + t2.s(7.0), b, t2.s(24.0));
    let folding = app.maven.has_open_folds();
    let (icon, tip) = if folding {
        (Icon::ArrowCollapseAll, l("Collapse all", "全部折叠"))
    } else {
        (Icon::ArrowExpandAll, l("Expand all", "全部展开"))
    };
    if icon_button(ui, Id::new("maven-folds"), folds, icon, &tip, app.maven.tree.is_some(), false).clicked {
        app.maven.toggle_folds();
    }
    x = folds.right() + t2.s(6.0);
    let run = Rect::new(x, bar.y + t2.s(7.0), b, t2.s(24.0));
    let can_run = app.maven.tree.is_some() && !app.maven.running;
    if icon_button(ui, Id::new("maven-run"), run, Icon::Play, &l("Run the last goal", "运行上一次的目标"), can_run, app.maven.running).clicked {
        app.maven.run_default();
    }
    x = run.right() + t2.s(2.0);
    // Stop: ends the run in flight, java and all.
    let stop = Rect::new(x, bar.y + t2.s(7.0), b, t2.s(24.0));
    if icon_button(ui, Id::new("maven-stop"), stop, Icon::SubtractCircle, &l("Stop the run", "停止运行"), app.maven.running, false).clicked {
        app.maven.stop();
    }
    x = stop.right() + t2.s(8.0);
    let skip = Rect::new(x, bar.y + t2.s(7.0), b, t2.s(24.0));
    let skipping = app.maven.skip_tests;
    if icon_button(ui, Id::new("maven-skip"), skip, if skipping { Icon::CheckmarkCircle } else { Icon::Circle }, &l("Skip tests", "跳过测试"), true, skipping).clicked {
        app.maven.skip_tests = !app.maven.skip_tests;
    }
    x = skip.right() + t2.s(6.0);
    ui.label_with(
        Rect::new(x, bar.y, t2.s(90.0), bar.h),
        &l("Skip tests", "跳过测试"),
        t2.font(11.0),
        t2.text3,
        Align::Left,
        Overflow::Clip,
    );
    ui.hline(panel.x, bar.bottom(), panel.w, t2.hairline);

    // A narrow column: the tree above, what Maven printed below it.
    let body = Rect::new(panel.x, bar.bottom() + 1.0, panel.w, panel.bottom() - bar.bottom() - 1.0);
    let out_h = (body.h * 0.38).max(t2.s(150.0)).min((body.h - t2.s(200.0)).max(t2.s(80.0)));
    let tree_rect = Rect::new(body.x, body.y, body.w, body.h - out_h - 1.0);
    let out_rect = Rect::new(body.x, tree_rect.bottom() + 1.0, body.w, out_h);
    ui.hline(tree_rect.x, tree_rect.bottom(), tree_rect.w, t2.hairline);

    if app.maven.tree.is_none() {
        let text = l("No pom.xml in this project", "这个项目里没有 pom.xml");
        ui.label_with(tree_rect, &text, t2.font(12.5), t2.text2, Align::Center, Overflow::Ellipsis);
    } else {
        tree(app, ui, tree_rect);
    }
    output(app, ui, out_rect);
}

/// The modules, their groups and the goals under them.
fn tree(app: &mut App, ui: &mut Ui, rect: Rect) {
    let t = ui.theme;
    let rows = app.maven.rows();
    let pad = t.s(4.0);
    let content = rows.len() as f32 * t.s(ROW_HEIGHT) + pad * 2.0;
    scroll_area(ui, Id::new("maven-scroll"), rect, content, &mut app.maven.scroll);
    let offset = app.maven.scroll.offset;
    let mut press: Option<(usize, bool)> = None;
    ui.clipped(rect, |ui| {
        for (i, row) in rows.iter().enumerate() {
            let y = rect.y + pad + i as f32 * t.s(ROW_HEIGHT) - offset;
            if y + t.s(ROW_HEIGHT) < rect.y || y > rect.bottom() {
                continue;
            }
            let row_rect = Rect::new(rect.x, y, rect.w, t.s(ROW_HEIGHT));
            let hit = ui.interact(Id::new("maven-row").with(i), row_rect);
            // The picked row stays lit, so it is plain which goal a second click would run.
            if app.maven.selected.as_deref() == Some(row.key.as_str()) {
                ui.round(row_rect.inset_xy(t.s(6.0), 1.0), t.s(5.0), t.selection);
            }
            if hit.hovered && app.maven.selected.as_deref() != Some(row.key.as_str()) {
                ui.round(row_rect.inset_xy(t.s(6.0), 0.0), t.s(6.0), t.hover.alpha(0.6));
            }
            let x = row_rect.x + t.s(12.0) + t.s(14.0) * row.depth as f32;
            let mut tx = x;
            if row.foldable {
                let s = t.s(9.0);
                ui.icon(
                    if row.open { Icon::ChevronDown } else { Icon::ChevronRight },
                    Rect::new(x, row_rect.center().y - s / 2.0, s, s),
                    t.text3,
                );
            }
            tx += t.s(14.0);
            let skipped_goal = matches!(row.goal.as_ref(), Some((_, goal)) if app.maven.is_skipped(goal));
            let (icon, color, weight) = match row.kind {
                MavenKind::Module => (Some(Icon::Cube), t.text, Weight::Semibold),
                MavenKind::Group => (None, t.text2, Weight::Medium),
                // A goal that runs is white, as IDEA writes it; one the skip-tests switch leaves nothing to do in is grey.
                MavenKind::Goal if skipped_goal => (Some(Icon::Play), t.text3, Weight::Regular),
                MavenKind::Goal => (Some(Icon::Play), t.text, Weight::Regular),
                MavenKind::Plugin => (Some(Icon::Cube), t.text2, Weight::Regular),
                MavenKind::Dependency => (Some(Icon::Archive), t.text2, Weight::Regular),
            };
            if let Some(icon) = icon {
                let s = t.s(11.0);
                let color = if row.kind == MavenKind::Module { t.accent } else { t.text3 };
                ui.icon(icon, Rect::new(tx, row_rect.center().y - s / 2.0, s, s), color);
                tx += s + t.s(6.0);
            }
            let label_w = (row_rect.right() - t.s(16.0) - tx).max(0.0);
            let show_detail = !row.detail.is_empty() && label_w > t.s(150.0);
            let name_w = if show_detail { (label_w * 0.56).max(t.s(60.0)) } else { label_w };
            ui.label_with(
                Rect::new(tx, row_rect.y, name_w, row_rect.h),
                &row.label,
                t.font_w(12.0, weight),
                color,
                Align::Left,
                Overflow::Ellipsis,
            );
            if skipped_goal {
                // A line through the middle of the name, as IDEA strikes out what the switch leaves out.
                let width = ui.text_width(&row.label, t.font_w(12.0, weight)).min(name_w);
                ui.fill(Rect::new(tx, row_rect.center().y - t.s(0.5), width, t.s(1.0)), t.text3);
            }
            if show_detail {
                ui.label_with(
                    Rect::new(tx + name_w + t.s(8.0), row_rect.y, (label_w - name_w - t.s(8.0)).max(0.0), row_rect.h),
                    &row.detail,
                    t.font(10.5),
                    t.text3,
                    Align::Left,
                    Overflow::Ellipsis,
                );
            }
            // The goal last run keeps the row faintly filled and a line under its name, as IDEA marks the goal it ran:
            // thin and moving while it runs, then green or red once it is over.
            if let Some(last) = app
                .maven
                .last_run
                .as_ref()
                .filter(|last| row.goal.as_ref() == Some(&(last.pom.clone(), last.goal.clone())))
                .filter(|_| !skipped_goal)
            {
                ui.round(row_rect.inset_xy(t.s(6.0), 1.0), t.s(5.0), t.accent.alpha(if t.dark { 0.16 } else { 0.10 }));
                let (color, thickness) = match last.code {
                    None => (t.accent, 2.0),
                    Some(0) => (t.status(Some(crate::core::git::ChangeKind::Added)), 2.0),
                    Some(_) => (t.status(Some(crate::core::git::ChangeKind::Deleted)), 2.0),
                };
                let width = ui.text_width(&row.label, t.font_w(12.0, weight)).min(name_w);
                let y = row_rect.bottom() - t.s(2.0);
                ui.fill(Rect::new(tx, y, width, t.s(thickness)), color);
            }
            // A goal runs on a double-click, as IDEA's do; one click picks it. A module or a group still opens on one.
            if hit.double_clicked {
                press = Some((i, true));
            } else if hit.clicked {
                press = Some((i, false));
            }
        }
    });
    if let Some((i, second)) = press {
        let row: &MavenRow = &app.maven.rows()[i];
        let key = row.key.clone();
        app.maven.selected = Some(key.clone());
        match row.kind {
            MavenKind::Goal => {
                if second {
                    if let Some((pom, goal)) = row.goal.clone() {
                        app.maven.run_goal(&pom, &goal);
                    }
                }
            }
            _ => app.maven.toggle(&key),
        }
    }
}

/// What Maven printed, as it arrives.
fn output(app: &mut App, ui: &mut Ui, rect: Rect) {
    let t = ui.theme;
    let head = Rect::new(rect.x, rect.y, rect.w, t.s(26.0));
    ui.label_with(
        Rect::new(head.x + t.s(12.0), head.y, t.s(120.0), head.h),
        &l("Output", "输出"),
        t.font_w(11.0, Weight::Semibold),
        t.text2,
        Align::Left,
        Overflow::Ellipsis,
    );
    if app.maven.running {
        ui.label_with(
            Rect::new(head.right() - t.s(90.0), head.y, t.s(78.0), head.h),
            &l("Running…", "运行中…"),
            t.font(10.5),
            t.text3,
            Align::Right,
            Overflow::Ellipsis,
        );
    }
    let pane = Rect::new(rect.x, head.bottom(), rect.w, rect.h - head.h);
    // A right-click on what Maven printed empties it.
    let hit = ui.interact(Id::new("maven-output"), pane);
    if hit.secondary {
        app.open_menu(ui.mouse(), vec![crate::app::MenuItem::new(l("Clear Output", "清空输出"), |app: &mut App| {
            app.maven.clear_output();
        })]);
    }
    let text: String = if app.maven.output.is_empty() {
        l("Run a goal to see what Maven says.", "运行一个目标，看 Maven 输出。")
    } else {
        app.maven.output.clone()
    };
    let font = t.font(11.0);
    let line_h = t.s(15.0);
    let lines: Vec<&str> = text.lines().collect();
    let content = lines.len() as f32 * line_h + t.s(12.0);
    let mut scroll = std::mem::take(&mut app.maven.output_scroll);
    // A run keeps its end in view: the last thing Maven said is what matters.
    if app.maven.running {
        scroll.offset = (content - pane.h).max(0.0);
    }
    scroll_area(ui, Id::new("maven-output-scroll"), pane, content, &mut scroll);
    let offset = scroll.offset;
    app.maven.output_scroll = scroll;
    ui.clipped(pane, |ui| {
        let first = ((offset - t.s(6.0)) / line_h).floor().max(0.0) as usize;
        for (i, line) in lines.iter().enumerate().skip(first) {
            let y = pane.y + t.s(6.0) + i as f32 * line_h - offset;
            if y > pane.bottom() {
                break;
            }
            let color = if line.starts_with('[') && line.contains("ERROR") {
                t.status(Some(crate::core::git::ChangeKind::Deleted))
            } else if line.contains("BUILD SUCCESS") {
                t.status(Some(crate::core::git::ChangeKind::Added))
            } else {
                t.text
            };
            ui.label_with(
                Rect::new(pane.x + t.s(10.0), y, pane.w - t.s(20.0), line_h),
                line,
                font,
                color,
                Align::Left,
                Overflow::Clip,
            );
        }
    });
}

/// The window's own requests: nothing for now, kept so the signature matches its neighbours.
#[allow(dead_code)]
fn unused(app: &mut App) {
    app.requests.push(PlatformRequest::Attention);
}
