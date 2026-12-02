//! First-run setup: a four-step window that walks through what Pinch needs.
//!
//! Welcome → Screen Recording → Shortcuts → Try it. Progress is saved after
//! every step, because granting Screen Recording makes macOS restart Pinch,
//! and setup should carry on where it left off. The window only describes
//! what it shows; `main.rs` does the work behind each choice and keeps the
//! [`Status`] up to date.

use std::num::NonZeroU32;
use std::path::PathBuf;
use std::sync::Arc;

use softbuffer::{Context, Surface};
use tiny_skia::{PathBuilder, Pixmap};
use winit::dpi::{LogicalPosition, LogicalSize};
use winit::event::{ElementState, MouseButton, WindowEvent};
use winit::event_loop::ActiveEventLoop;
use winit::keyboard::{Key, NamedKey};
use winit::window::{CursorIcon, Theme, Window, WindowId};

use crate::gfx::{self, ACCENT, Canvas, HINT, PANEL, PANEL_EDGE, Rect, WHITE, blend, rgb};
use crate::overlay::{Error, latin_key};
use crate::{config, icon, toolbar};

type Px = (i32, i32);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Step {
    Welcome,
    ScreenRecording,
    Shortcuts,
    TryIt,
}

impl Step {
    const ALL: [Step; 4] = [
        Step::Welcome,
        Step::ScreenRecording,
        Step::Shortcuts,
        Step::TryIt,
    ];

    const fn id(self) -> &'static str {
        match self {
            Step::Welcome => "welcome",
            Step::ScreenRecording => "screen-recording",
            Step::Shortcuts => "shortcuts",
            Step::TryIt => "try-it",
        }
    }

    fn index(self) -> usize {
        Step::ALL.iter().position(|&s| s == self).unwrap_or(0)
    }

    fn can_go_back(self) -> bool {
        self != Step::Welcome
    }

    fn offset(self, by: isize) -> Step {
        let i = self
            .index()
            .saturating_add_signed(by)
            .min(Step::ALL.len() - 1);
        Step::ALL[i]
    }
}

/// What the app currently knows, shown by the window.
pub struct Status {
    pub screen_recording: bool,
    pub shortcuts: Vec<Shortcut>,
    /// The first working capture shortcut, if any.
    pub capture: Option<CaptureKeys>,
    /// Whether a capture has ever been exported, as [`captured_before`] reports
    /// at launch and the app updates after each one.
    pub captured: bool,
}

pub struct CaptureKeys {
    pub keys: String,
    /// Captures the whole screen rather than a dragged region.
    pub whole_screen: bool,
}

pub struct Shortcut {
    pub label: &'static str,
    pub keys: String,
    /// False when another app already holds it.
    pub ok: bool,
}

/// Something the window asks the app to do.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Choice {
    OpenSettings,
    Restart,
    UseAlternatives,
    EditShortcuts,
    /// The window regained focus, so the status may be stale.
    Refresh,
    /// Setup is complete; don't show it again.
    Finish,
    /// Closed part-way; setup resumes next launch.
    Close,
}

// ---- Progress, kept beside the config so setup survives restarts ----------

fn progress_path() -> PathBuf {
    config::dir().join("onboarding")
}

/// Marks that a capture has been exported, so setup can tell a returning user
/// from a new one.
fn captured_path() -> PathBuf {
    config::dir().join("captured")
}

/// Writes `contents` to `path` in the config dir; failures are only logged, as
/// nothing here is worth interrupting the user for.
fn save(path: PathBuf, contents: &str, what: &str) {
    let saved =
        std::fs::create_dir_all(config::dir()).and_then(|()| std::fs::write(path, contents));
    if let Err(e) = saved {
        eprintln!("could not save {what}: {e}");
    }
}

fn save_progress(progress: &str) {
    save(progress_path(), progress, "setup progress");
}

pub fn finish() {
    save_progress("done");
}

/// Whether a capture was ever exported, in this launch or an earlier one.
pub fn captured_before() -> bool {
    captured_path().exists()
}

/// Remembers the first exported capture; later calls do nothing.
pub fn record_capture() {
    if !captured_before() {
        save(captured_path(), "yes", "first capture");
    }
}

/// The step to open at launch, or `None` when setup is done and still holds.
pub fn resume(screen_recording: bool) -> Option<Step> {
    let progress = std::fs::read_to_string(progress_path()).ok();
    resume_from(progress.as_deref().map(str::trim), screen_recording)
}

fn resume_from(progress: Option<&str>, screen_recording: bool) -> Option<Step> {
    match progress {
        // A rebuild or reset can revoke the permission after setup finished.
        Some("done") if screen_recording => None,
        Some("done") => Some(Step::ScreenRecording),
        Some(id) => Some(
            Step::ALL
                .into_iter()
                .find(|s| s.id() == id)
                .unwrap_or(Step::Welcome),
        ),
        None => Some(Step::Welcome),
    }
}

// ---- What each step says ---------------------------------------------------

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Mark {
    Done,
    Problem,
    Waiting,
    /// A neutral pointer to something worth knowing, not a status.
    Tip,
}

struct Row {
    mark: Mark,
    title: String,
    detail: Option<&'static str>,
    keys: Option<String>,
}

impl Row {
    fn new(mark: Mark, title: impl Into<String>) -> Self {
        Self {
            mark,
            title: title.into(),
            detail: None,
            keys: None,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Target {
    Next,
    Back,
    Step(Step),
    Choice(Choice),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Style {
    Primary,
    Secondary,
    Plain,
}

struct Button {
    label: String,
    style: Style,
    target: Target,
}

fn button(label: impl Into<String>, style: Style, target: Target) -> Button {
    Button {
        label: label.into(),
        style,
        target,
    }
}

/// The label for switching clashing shortcuts to Option, naming the keys it
/// sets ("Use ⌥1 and ⌥2"). Past two keys it stays short rather than wide.
/// Only ⌃ shortcuts count, since those are what the app rewrites; with none
/// there is nothing to offer.
fn alternatives_label(shortcuts: &[Shortcut]) -> Option<String> {
    let keys: Vec<String> = shortcuts
        .iter()
        .filter(|s| !s.ok && s.keys.contains('⌃'))
        .map(|s| s.keys.replace('⌃', "⌥"))
        .collect();
    match keys.as_slice() {
        [] => None,
        [one] => Some(format!("Use {one}")),
        [a, b] => Some(format!("Use {a} and {b}")),
        _ => Some("Use ⌥ Instead".into()),
    }
}

/// What to try after the first capture. The first two keys only work inside
/// a capture (the caption says so); the restore row is the exception, so it
/// says it works any time, naming the working Restore Last Pin shortcut or
/// pointing at the menu when it has none.
fn tip_rows(shortcuts: &[Shortcut]) -> [Row; 3] {
    let keys = shortcuts
        .iter()
        .find(|s| s.label == "Restore Last Pin" && s.ok)
        .map(|s| s.keys.clone());
    let restore = match keys {
        Some(keys) => Row {
            keys: Some(keys),
            ..Row::new(Mark::Tip, "Bring back a closed pin, any time")
        },
        None => Row::new(Mark::Tip, "Bring back a closed pin from the menu bar"),
    };
    [
        Row {
            keys: Some("P".into()),
            ..Row::new(Mark::Tip, "Pin it instead of copying")
        },
        Row {
            keys: Some("⇧T".into()),
            ..Row::new(Mark::Tip, "Copy the text in it")
        },
        restore,
    ]
}

/// The Try It row for shortcuts that are taken, naming up to two of them
/// ("⌃1 and ⌃2 belong to another app") so the user needn't go back to find out.
fn clash_title(shortcuts: &[Shortcut]) -> String {
    let taken: Vec<&str> = shortcuts
        .iter()
        .filter(|s| !s.ok)
        .map(|s| s.keys.as_str())
        .collect();
    match taken.as_slice() {
        [one] => format!("{one} belongs to another app"),
        [a, b] => format!("{a} and {b} belong to another app"),
        _ => "Some shortcuts belong to another app".into(),
    }
}

struct View {
    title: &'static str,
    body: String,
    rows: Vec<Row>,
    callout: Option<&'static str>,
    /// Right-aligned footer buttons, in drawing order.
    buttons: Vec<Button>,
}

impl View {
    /// What Return does: the primary button, which is drawn last. A step
    /// without one (Try It before the first capture, with working shortcuts)
    /// ignores Return, so a stray key can't end setup.
    fn default_target(&self) -> Option<Target> {
        self.buttons
            .last()
            .filter(|b| b.style == Style::Primary)
            .map(|b| b.target)
    }

    /// What → does: go to the next step (Next, or the Skip that does so).
    /// The last step has none, so → never finishes setup by accident.
    fn forward_target(&self) -> Option<Target> {
        self.buttons
            .iter()
            .any(|b| b.target == Target::Next)
            .then_some(Target::Next)
    }
}

/// What a key does: Return takes the primary button, ← and → step through
/// setup, and Esc or ⌘W close it like the close button.
fn key_target(step: Step, view: &View, key: &Key, command: bool) -> Option<Target> {
    let close = Target::Choice(Choice::Close);
    match key {
        Key::Named(NamedKey::Enter) => view.default_target(),
        Key::Named(NamedKey::ArrowLeft) => step.can_go_back().then_some(Target::Back),
        Key::Named(NamedKey::ArrowRight) => view.forward_target(),
        Key::Named(NamedKey::Escape) => Some(close),
        Key::Character(c) if command && c.eq_ignore_ascii_case("w") => Some(close),
        _ => None,
    }
}

fn view(step: Step, status: &Status) -> View {
    let all_shortcuts_ok = status.shortcuts.iter().all(|s| s.ok);
    let recording_row = || {
        if status.screen_recording {
            Row::new(Mark::Done, "Screen Recording is on")
        } else {
            Row {
                detail: Some("Until it is, captures only show your wallpaper."),
                ..Row::new(Mark::Problem, "Screen Recording is off")
            }
        }
    };
    match step {
        Step::Welcome => View {
            title: "Welcome to Pinch",
            body: "Capture, mark up and pin screenshots from your menu bar. Setup takes about \
                   a minute: one permission, a quick check of your shortcuts, then your first capture."
                .into(),
            rows: Vec::new(),
            callout: Some(
                "Pinch lives in the menu bar, near the clock. You can come back here any time \
                 with Set Up Pinch… in its menu.",
            ),
            buttons: vec![button("Get Started", Style::Primary, Target::Next)],
        },
        Step::ScreenRecording => View {
            title: "Let Pinch see your screen",
            body: "macOS calls this Screen Recording. Pinch only looks at the screen when you \
                   take a capture, and nothing leaves your Mac."
                .into(),
            rows: vec![recording_row()],
            callout: (!status.screen_recording).then_some(
                "In System Settings, turn on Pinch. macOS then asks to quit and reopen it, \
                 and setup carries on from here. If you've turned it on and this still says \
                 off, use Restart Pinch.",
            ),
            buttons: if status.screen_recording {
                vec![button("Continue", Style::Primary, Target::Next)]
            } else {
                // macOS may only report a new grant after a restart, so offer
                // one. Skip lets setup go on without it (captures then show
                // only the wallpaper, which the next steps say).
                vec![
                    button("Skip", Style::Plain, Target::Next),
                    button(
                        "Restart Pinch",
                        Style::Secondary,
                        Target::Choice(Choice::Restart),
                    ),
                    button(
                        "Open System Settings",
                        Style::Primary,
                        Target::Choice(Choice::OpenSettings),
                    ),
                ]
            },
        },
        Step::Shortcuts => View {
            title: "Your shortcuts",
            body: if all_shortcuts_ok {
                "These work in any app. Edit Shortcuts… changes them any time."
            } else {
                "Some of these already belong to another app, so pressing them reaches it \
                 instead of Pinch. PixPin, for one, uses the same defaults."
            }
            .into(),
            rows: status
                .shortcuts
                .iter()
                .map(|s| Row {
                    detail: (!s.ok).then_some("In use by another app"),
                    keys: Some(s.keys.clone()),
                    ..Row::new(if s.ok { Mark::Done } else { Mark::Problem }, s.label)
                })
                .collect(),
            callout: None,
            buttons: if all_shortcuts_ok {
                vec![
                    button(
                        "Edit Shortcuts…",
                        Style::Secondary,
                        Target::Choice(Choice::EditShortcuts),
                    ),
                    button("Continue", Style::Primary, Target::Next),
                ]
            } else {
                // Without ⌃ keys to swap, editing is the only fix, so it leads.
                let alternatives = alternatives_label(&status.shortcuts);
                let edit_style = if alternatives.is_some() {
                    Style::Secondary
                } else {
                    Style::Primary
                };
                let mut buttons = vec![
                    button("Skip", Style::Plain, Target::Next),
                    button(
                        "Edit Shortcuts…",
                        edit_style,
                        Target::Choice(Choice::EditShortcuts),
                    ),
                ];
                buttons.extend(alternatives.map(|label| {
                    button(
                        label,
                        Style::Primary,
                        Target::Choice(Choice::UseAlternatives),
                    )
                }));
                buttons
            },
        },
        Step::TryIt => View {
            title: "Try it now",
            body: match &status.capture {
                Some(CaptureKeys {
                    keys,
                    whole_screen: false,
                }) => format!("Press {keys}, click a window or drag over anything, then press Return to copy it."),
                Some(CaptureKeys {
                    keys,
                    whole_screen: true,
                }) => format!("Press {keys} to capture the screen, then press Return to copy it."),
                None => "Choose Capture from the menu bar icon, click a window or drag over \
                         anything, then press Return to copy it."
                    .into(),
            },
            rows: [
                recording_row(),
                if all_shortcuts_ok {
                    Row::new(Mark::Done, "Shortcuts are ready")
                } else {
                    Row::new(Mark::Problem, clash_title(&status.shortcuts))
                },
                if status.captured {
                    Row::new(Mark::Done, "First capture done")
                } else {
                    Row::new(Mark::Waiting, "Waiting for your first capture")
                },
            ]
            .into_iter()
            .chain(tip_rows(&status.shortcuts))
            .collect(),
            callout: None,
            buttons: {
                let finish = Target::Choice(Choice::Finish);
                let mut buttons = Vec::new();
                if !status.captured {
                    buttons.push(button("Skip", Style::Plain, finish));
                }
                if !all_shortcuts_ok {
                    // Until the first capture works, fixing the clash is the
                    // next move; afterwards Done is.
                    let style = if status.captured {
                        Style::Secondary
                    } else {
                        Style::Primary
                    };
                    buttons.push(button(
                        "Review Shortcuts",
                        style,
                        Target::Step(Step::Shortcuts),
                    ));
                }
                if status.captured {
                    buttons.push(button("Done", Style::Primary, finish));
                }
                buttons
            },
        },
    }
}

// ---- Drawing ---------------------------------------------------------------

/// Window size in points. The height fits the tallest step (the key rows on
/// Try It), so every step shares one window with no dead band.
const WIDTH: f64 = 520.0;
const HEIGHT: f64 = 424.0;
const PAD: f32 = 32.0;
/// Footer height, and the least space left between content and its divider.
const FOOTER: f32 = 58.0;
#[cfg(test)]
const MIN_GAP: f32 = 16.0;

const GREEN: u32 = rgb(48, 209, 88);
const ORANGE: u32 = rgb(255, 159, 10);
const DIVIDER: u32 = rgb(52, 52, 56);
/// A step dimmer than HINT, for the caption above the tips.
const CAPTION: u32 = rgb(138, 138, 146);
/// Darker than ACCENT so white labels on it stay readable.
const PRIMARY: u32 = rgb(10, 111, 216);
const SECONDARY: u32 = rgb(58, 58, 62);
const CHIP: u32 = rgb(50, 50, 54);

struct Painted {
    /// Where the buttons landed, for hit testing.
    buttons: Vec<(Rect, Target)>,
    /// The first pixel row below the step's content, so a test can check
    /// every step fits the window.
    #[cfg_attr(not(test), allow(dead_code))]
    content_bottom: i32,
}

/// Draws `step`.
fn paint(
    canvas: &mut Canvas,
    scale: f32,
    step: Step,
    view: &View,
    app_icon: &Pixmap,
    marks: &Marks,
    hover: Option<Px>,
) -> Painted {
    let ui = |points: f32| (points * scale).round() as i32;
    let (w, h) = (canvas.w, canvas.h);
    let (left, right) = (ui(PAD), w - ui(PAD));
    canvas.fill(Rect::new(0, 0, w, h), PANEL);

    // Progress: one segment per step; done steps dimmer than the current one.
    let (seg_w, seg_gap) = (ui(28.0), ui(6.0));
    let bar_w = Step::ALL.len() as i32 * (seg_w + seg_gap) - seg_gap;
    for (i, _) in Step::ALL.iter().enumerate() {
        let x = (w - bar_w) / 2 + i as i32 * (seg_w + seg_gap);
        let color = match i.cmp(&step.index()) {
            std::cmp::Ordering::Less => blend(PANEL, ACCENT, 130),
            std::cmp::Ordering::Equal => ACCENT,
            std::cmp::Ordering::Greater => PANEL_EDGE,
        };
        let segment = Rect::new(x, ui(18.0), seg_w, ui(4.0));
        canvas.round(segment, 2.0 * scale, color);
    }

    let mut y = ui(44.0);
    if step == Step::Welcome {
        composite(canvas, app_icon, (left - ui(6.0), y - ui(6.0)));
        y += app_icon.height() as i32 - ui(4.0);
    }

    canvas.weighted(view.title, gfx::Weight::Bold, 22.0 * scale, left, y, WHITE);
    y += ui(34.0);
    let (body_px, body_line) = (13.0 * scale, ui(17.0));
    for line in gfx::wrap(&view.body, body_px, right - left) {
        canvas.text(&line, body_px, left, y, HINT);
        y += body_line;
    }
    y += ui(12.0);

    let text_x = left + marks.size + ui(12.0);
    let mut previous = None;
    for row in &view.rows {
        // Tips are lighter than the status rows: no disc, regular grey text,
        // under a caption, so they don't read as more steps to finish.
        let tip = row.mark == Mark::Tip;
        let starts_tips = tip && previous != Some(Mark::Tip);
        if starts_tips {
            y += ui(8.0);
            let top = gfx::centered_top(y, ui(16.0), 12.0 * scale);
            canvas.text("While capturing, try", 12.0 * scale, text_x, top, CAPTION);
            y += ui(18.0);
        }
        let row_h = ui(match (tip, row.detail.is_some()) {
            (false, false) => 38.0,
            (false, true) => 48.0,
            (true, _) => 30.0,
        });
        if previous.is_some() && !starts_tips {
            // Dividers start where the row's text does.
            let from = if tip { text_x } else { left };
            canvas.fill(Rect::new(from, y, right - from, 1), DIVIDER);
        }
        previous = Some(row.mark);
        let title_px = 13.5 * scale;
        let title_top = match row.detail {
            Some(_) => y + ui(8.0),
            None => gfx::centered_top(y, row_h, title_px),
        };
        if tip {
            canvas.text(&row.title, title_px, text_x, title_top, HINT);
        } else {
            marks.draw(canvas, row.mark, (left, y + (row_h - marks.size) / 2));
            canvas.weighted(
                &row.title,
                gfx::Weight::Bold,
                title_px,
                text_x,
                title_top,
                WHITE,
            );
        }
        if let Some(detail) = row.detail {
            canvas.text(detail, 12.0 * scale, text_x, y + ui(27.0), HINT);
        }
        if let Some(keys) = &row.keys {
            let px = 12.5 * scale;
            let chip_w = gfx::text_width(keys, px) + ui(16.0);
            let chip = Rect::new(right - chip_w, y + (row_h - ui(24.0)) / 2, chip_w, ui(24.0));
            canvas.round(chip, 6.0 * scale, CHIP);
            let color = if row.mark == Mark::Problem {
                ORANGE
            } else {
                WHITE
            };
            let top = gfx::centered_top(chip.y, chip.h, px);
            canvas.text(keys, px, chip.x + ui(8.0), top, color);
        }
        y += row_h;
    }

    if let Some(callout) = view.callout {
        y += ui(14.0);
        let (px, line_h, inset) = (12.5 * scale, ui(17.0), ui(12.0));
        let lines = gfx::wrap(callout, px, right - left - 2 * inset);
        let box_h = lines.len() as i32 * line_h + 2 * inset - ui(2.0);
        let area = Rect::new(left, y, right - left, box_h);
        canvas.round(area, 9.0 * scale, blend(PANEL, ACCENT, 38));
        for (i, line) in lines.iter().enumerate() {
            let top = y + inset + i as i32 * line_h - ui(1.0);
            canvas.text(line, px, left + inset, top, rgb(207, 228, 255));
        }
        y += box_h;
    }

    // Footer: Back on the left, actions on the right with the default last.
    let footer = h - ui(FOOTER);
    canvas.fill(Rect::new(0, footer, w, 1), DIVIDER);
    let (button_h, label_px) = (ui(30.0), 13.0 * scale);
    let button_y = footer + (h - footer - button_h) / 2;
    let width_of = |label: &str| gfx::text_width(label, label_px) + ui(28.0);
    let back = step
        .can_go_back()
        .then(|| button("Back", Style::Plain, Target::Back));
    let mut placed = Vec::new();
    if let Some(back) = &back {
        let rect = Rect::new(ui(18.0), button_y, width_of(&back.label), button_h);
        placed.push((back, rect));
    }
    // A plain button's label is its visible edge, so a trailing one (Skip) is
    // nudged out by its padding to end on the content margin, like Back.
    let trailing_plain = view.buttons.last().is_some_and(|b| b.style == Style::Plain);
    let mut x = right + if trailing_plain { ui(14.0) } else { 0 };
    for b in view.buttons.iter().rev() {
        let bw = width_of(&b.label);
        x -= bw;
        placed.push((b, Rect::new(x, button_y, bw, button_h)));
        x -= ui(8.0);
    }
    for (b, r) in &placed {
        let hovered = hover.is_some_and(|p| r.contains(p));
        let (fill, text) = match b.style {
            Style::Primary => (Some(if hovered { ACCENT } else { PRIMARY }), WHITE),
            Style::Secondary => (
                Some(blend(SECONDARY, WHITE, if hovered { 24 } else { 0 })),
                WHITE,
            ),
            Style::Plain => (None, if hovered { WHITE } else { HINT }),
        };
        if let Some(fill) = fill {
            canvas.round(*r, 7.0 * scale, fill);
        }
        let label_x = r.x + (r.w - gfx::text_width(&b.label, label_px)) / 2;
        canvas.text(
            &b.label,
            label_px,
            label_x,
            gfx::centered_top(r.y, r.h, label_px),
            text,
        );
    }
    Painted {
        buttons: placed.into_iter().map(|(b, r)| (r, b.target)).collect(),
        content_bottom: y,
    }
}

/// Draws a premultiplied RGBA pixmap over the canvas.
fn composite(canvas: &mut Canvas, pixmap: &Pixmap, (x, y): Px) {
    let w = pixmap.width() as i32;
    for (i, p) in pixmap.pixels().iter().enumerate() {
        let (px, py) = (x + i as i32 % w, y + i as i32 / w);
        if p.alpha() == 0 || px < 0 || py < 0 || px >= canvas.w || py >= canvas.h {
            continue;
        }
        let dst = &mut canvas.px[(py * canvas.w + px) as usize];
        let [dr, dg, db] = gfx::channels(*dst);
        let over =
            |s: u8, d: u8| s.saturating_add((d as u32 * (255 - p.alpha() as u32) / 255) as u8);
        *dst = rgb(over(p.red(), dr), over(p.green(), dg), over(p.blue(), db));
    }
}

/// The status marks: a tinted circle with a check, an exclamation or dots.
struct Marks {
    size: i32,
    circle: Vec<u8>,
    check: Vec<u8>,
    alert: Vec<u8>,
    dots: Vec<u8>,
}

impl Marks {
    fn new(scale: f32) -> Self {
        let size = (24.0 * scale).round() as i32;
        let shape = |build: fn(&mut PathBuilder, &mut PathBuilder)| {
            let (mut line, mut solid) = (PathBuilder::new(), PathBuilder::new());
            build(&mut line, &mut solid);
            toolbar::rasterise(line.finish().as_ref(), solid.finish().as_ref(), size)
        };
        Self {
            size,
            circle: shape(|_, solid| solid.push_circle(12.0, 12.0, 12.0)),
            check: shape(|line, _| {
                line.move_to(7.5, 12.5);
                line.line_to(10.8, 15.8);
                line.line_to(16.8, 8.8);
            }),
            alert: shape(|line, solid| {
                line.move_to(12.0, 6.8);
                line.line_to(12.0, 13.2);
                solid.push_circle(12.0, 17.0, 1.3);
            }),
            dots: shape(|_, solid| {
                for x in [7.5, 12.0, 16.5] {
                    solid.push_circle(x, 12.0, 1.4);
                }
            }),
        }
    }

    /// Draws the mark for a status row; a tip has none.
    fn draw(&self, canvas: &mut Canvas, mark: Mark, at: Px) {
        let (color, glyph) = match mark {
            Mark::Done => (GREEN, &self.check),
            Mark::Problem => (ORANGE, &self.alert),
            Mark::Waiting => (HINT, &self.dots),
            Mark::Tip => return,
        };
        canvas.mask(&self.circle, self.size, at, blend(PANEL, color, 46));
        canvas.mask(glyph, self.size, at, color);
    }
}

// ---- The window ------------------------------------------------------------

/// The button under `at`.
fn button_at(buttons: &[(Rect, Target)], at: Option<Px>) -> Option<Target> {
    let p = at?;
    buttons.iter().find(|(r, _)| r.contains(p)).map(|&(_, t)| t)
}

/// Where hover shows. While a button is held only it lights up, so sliding
/// off it shows that releasing will do nothing.
fn lit_cursor(buttons: &[(Rect, Target)], cursor: Option<Px>, armed: Option<Target>) -> Option<Px> {
    cursor.filter(|&p| armed.is_none_or(|held| button_at(buttons, Some(p)) == Some(held)))
}

/// The target a release acts on: the armed button, if the pointer is still over it.
fn released_on(
    buttons: &[(Rect, Target)],
    cursor: Option<Px>,
    armed: Option<Target>,
) -> Option<Target> {
    armed.filter(|&held| button_at(buttons, cursor) == Some(held))
}

pub struct Onboarding {
    window: Arc<Window>,
    surface: Surface<Arc<Window>, Arc<Window>>,
    step: Step,
    status: Status,
    app_icon: Pixmap,
    marks: Marks,
    cursor: Option<Px>,
    buttons: Vec<(Rect, Target)>,
    /// The button the left mouse button went down on; it acts on release
    /// if the pointer is still over it.
    armed: Option<Target>,
    /// Whether ⌘ is held, for ⌘W.
    command: bool,
}

impl Onboarding {
    pub fn open(event_loop: &ActiveEventLoop, step: Step, status: Status) -> Result<Self, Error> {
        let mut attributes = Window::default_attributes()
            .with_title("Set Up Pinch")
            .with_resizable(false)
            .with_theme(Some(Theme::Dark))
            .with_inner_size(LogicalSize::new(WIDTH, HEIGHT));
        if let Some(monitor) = event_loop.primary_monitor() {
            let size = monitor.size().to_logical::<f64>(monitor.scale_factor());
            attributes = attributes.with_position(LogicalPosition::new(
                (size.width - WIDTH) / 2.0,
                (size.height - HEIGHT) / 2.5,
            ));
        }
        let window = Arc::new(event_loop.create_window(attributes)?);
        let surface = Surface::new(&Context::new(window.clone())?, window.clone())?;
        let scale = window.scale_factor() as f32;
        window.focus_window();
        // Progress is saved only on moving between steps, so opening setup on
        // demand never undoes a finished setup.
        Ok(Self {
            window,
            surface,
            step,
            status,
            app_icon: icon::app_icon((76.0 * scale).round() as u32),
            marks: Marks::new(scale),
            cursor: None,
            buttons: Vec::new(),
            armed: None,
            command: false,
        })
    }

    pub fn id(&self) -> WindowId {
        self.window.id()
    }

    /// Brings the window forward, optionally jumping to `step`.
    pub fn show(&mut self, step: Option<Step>) {
        if let Some(step) = step {
            self.go(step);
        }
        self.window.focus_window();
    }

    pub fn set_status(&mut self, status: Status) {
        self.status = status;
        self.window.request_redraw();
    }

    fn go(&mut self, step: Step) {
        self.step = step;
        save_progress(step.id());
        self.window.request_redraw();
    }

    fn activate(&mut self, target: Target) -> Option<Choice> {
        match target {
            Target::Next => self.go(self.step.offset(1)),
            Target::Back => self.go(self.step.offset(-1)),
            Target::Step(step) => self.go(step),
            Target::Choice(choice) => return Some(choice),
        }
        None
    }

    pub fn handle(&mut self, event: WindowEvent) -> Option<Choice> {
        match event {
            WindowEvent::RedrawRequested => self.draw(),
            WindowEvent::CloseRequested => return Some(Choice::Close),
            WindowEvent::Focused(true) => return Some(Choice::Refresh),
            WindowEvent::CursorMoved { position, .. } => {
                let p = (position.x as i32, position.y as i32);
                let over = button_at(&self.buttons, Some(p));
                if over != button_at(&self.buttons, self.cursor) {
                    self.window.request_redraw();
                }
                let icon = if over.is_some() {
                    CursorIcon::Pointer
                } else {
                    CursorIcon::Default
                };
                self.window.set_cursor(icon);
                self.cursor = Some(p);
            }
            WindowEvent::CursorLeft { .. } => {
                self.cursor = None;
                self.window.request_redraw();
            }
            WindowEvent::MouseInput {
                state,
                button: MouseButton::Left,
                ..
            } => match state {
                ElementState::Pressed => {
                    self.armed = button_at(&self.buttons, self.cursor);
                    self.window.request_redraw();
                }
                ElementState::Released => {
                    let target = released_on(&self.buttons, self.cursor, self.armed.take());
                    self.window.request_redraw();
                    return target.and_then(|t| self.activate(t));
                }
            },
            WindowEvent::ModifiersChanged(mods) => self.command = mods.state().super_key(),
            // Held keys repeat; act once per press.
            WindowEvent::KeyboardInput { event, .. }
                if event.state == ElementState::Pressed && !event.repeat =>
            {
                let view = view(self.step, &self.status);
                let key = latin_key(&event);
                let target = key_target(self.step, &view, &key, self.command);
                return target.and_then(|t| self.activate(t));
            }
            _ => {}
        }
        None
    }

    fn draw(&mut self) {
        let size = self.window.inner_size();
        let (Some(w), Some(h)) = (NonZeroU32::new(size.width), NonZeroU32::new(size.height)) else {
            return;
        };
        if self.surface.resize(w, h).is_err() {
            return;
        }
        let Ok(mut buffer) = self.surface.buffer_mut() else {
            return;
        };
        let mut canvas = Canvas {
            px: &mut buffer,
            w: size.width as i32,
            h: size.height as i32,
        };
        let view = view(self.step, &self.status);
        let scale = self.window.scale_factor() as f32;
        self.buttons = paint(
            &mut canvas,
            scale,
            self.step,
            &view,
            &self.app_icon,
            &self.marks,
            lit_cursor(&self.buttons, self.cursor, self.armed),
        )
        .buttons;
        let _ = buffer.present();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn status(screen_recording: bool, shortcut_ok: bool) -> Status {
        Status {
            screen_recording,
            shortcuts: vec![
                Shortcut {
                    label: "Capture",
                    keys: "⌃1".into(),
                    ok: shortcut_ok,
                },
                Shortcut {
                    label: "Capture Screen",
                    keys: "⌃⇧1".into(),
                    ok: true,
                },
                Shortcut {
                    label: "Pin Clipboard",
                    keys: "⌃2".into(),
                    ok: shortcut_ok,
                },
                Shortcut {
                    label: "Restore Last Pin",
                    keys: "⌃3".into(),
                    ok: true,
                },
            ],
            // As the app reports it: the first capture shortcut that works.
            capture: Some(if shortcut_ok {
                CaptureKeys {
                    keys: "⌃1".into(),
                    whole_screen: false,
                }
            } else {
                CaptureKeys {
                    keys: "⌃⇧1".into(),
                    whole_screen: true,
                }
            }),
            captured: false,
        }
    }

    fn default_action(step: Step, status: &Status) -> Target {
        view(step, status).default_target().expect("a default")
    }

    #[test]
    fn each_step_defaults_to_fixing_what_is_missing() {
        let missing = status(false, false);
        let ready = status(true, true);
        assert_eq!(
            default_action(Step::ScreenRecording, &missing),
            Target::Choice(Choice::OpenSettings)
        );
        assert_eq!(default_action(Step::ScreenRecording, &ready), Target::Next);
        assert_eq!(
            default_action(Step::Shortcuts, &missing),
            Target::Choice(Choice::UseAlternatives)
        );
        assert_eq!(default_action(Step::Shortcuts, &ready), Target::Next);
        assert!(
            view(Step::ScreenRecording, &missing)
                .buttons
                .iter()
                .any(|b| b.target == Target::Choice(Choice::Restart))
        );
    }

    #[test]
    fn alternatives_button_names_the_keys_it_sets() {
        let label = alternatives_label;
        let clashes = status(true, false).shortcuts;
        assert_eq!(label(&clashes).as_deref(), Some("Use ⌥1 and ⌥2"));
        assert_eq!(label(&clashes[..1]).as_deref(), Some("Use ⌥1"));
        let mut many = clashes;
        many.iter_mut().for_each(|s| s.ok = false);
        assert_eq!(label(&many).as_deref(), Some("Use ⌥ Instead"));
    }

    #[test]
    fn only_control_shortcuts_can_switch_to_option() {
        let mut taken = status(true, false);
        taken.shortcuts[0].keys = "⌘⇧4".into();
        taken.shortcuts[2].keys = "⌘⇧5".into();
        assert_eq!(alternatives_label(&taken.shortcuts), None);
        assert_eq!(
            default_action(Step::Shortcuts, &taken),
            Target::Choice(Choice::EditShortcuts)
        );
        // A mix counts only the ⌃ key: ⌘⇧4 isn't rewritten.
        taken.shortcuts[2].keys = "⌃2".into();
        assert_eq!(
            alternatives_label(&taken.shortcuts).as_deref(),
            Some("Use ⌥2")
        );
    }

    #[test]
    fn try_it_names_the_clashing_keys() {
        let mut shortcuts = status(true, false).shortcuts;
        assert_eq!(clash_title(&shortcuts), "⌃1 and ⌃2 belong to another app");
        shortcuts[2].ok = true;
        assert_eq!(clash_title(&shortcuts), "⌃1 belongs to another app");
        shortcuts.iter_mut().for_each(|s| s.ok = false);
        assert_eq!(
            clash_title(&shortcuts),
            "Some shortcuts belong to another app"
        );
    }

    #[test]
    fn restore_tip_names_the_working_key_or_the_menu() {
        let mut shortcuts = status(true, true).shortcuts;
        assert_eq!(tip_rows(&shortcuts)[0].keys.as_deref(), Some("P"));
        assert_eq!(tip_rows(&shortcuts)[2].keys.as_deref(), Some("⌃3"));
        shortcuts[3].ok = false;
        let restore = &tip_rows(&shortcuts)[2];
        assert_eq!(restore.keys, None);
        assert!(restore.title.contains("menu bar"));
    }

    #[test]
    fn return_only_finishes_try_it_after_a_capture() {
        let mut ready = status(true, true);
        assert_eq!(view(Step::TryIt, &ready).default_target(), None);
        ready.captured = true;
        assert_eq!(
            default_action(Step::TryIt, &ready),
            Target::Choice(Choice::Finish)
        );
        // A clash makes Review Shortcuts the Return action until the first
        // capture works; after that Done is.
        let mut clash = status(true, false);
        assert_eq!(
            default_action(Step::TryIt, &clash),
            Target::Step(Step::Shortcuts)
        );
        clash.captured = true;
        assert_eq!(
            default_action(Step::TryIt, &clash),
            Target::Choice(Choice::Finish)
        );
    }

    #[test]
    fn try_it_offers_a_way_back_to_fix_shortcuts() {
        let goes_back = |status: &Status| {
            view(Step::TryIt, status)
                .buttons
                .iter()
                .any(|b| b.target == Target::Step(Step::Shortcuts))
        };
        assert!(goes_back(&status(true, false)));
        assert!(!goes_back(&status(true, true)));
    }

    #[test]
    fn arrows_step_through_setup_and_command_w_closes() {
        let press = |step, status: &Status, key: Key, command| {
            key_target(step, &view(step, status), &key, command)
        };
        let (left, right) = (
            Key::Named(NamedKey::ArrowLeft),
            Key::Named(NamedKey::ArrowRight),
        );
        let w = || Key::Character("w".into());
        let ready = status(true, true);
        let clash = status(true, false);
        let close = Some(Target::Choice(Choice::Close));

        assert_eq!(press(Step::Welcome, &ready, left.clone(), false), None);
        assert_eq!(
            press(Step::Shortcuts, &ready, left, false),
            Some(Target::Back)
        );
        assert_eq!(
            press(Step::Welcome, &ready, right.clone(), false),
            Some(Target::Next)
        );
        // Skip is the way forward when shortcuts clash, and on Screen
        // Recording while it is off.
        assert_eq!(
            press(Step::Shortcuts, &clash, right.clone(), false),
            Some(Target::Next)
        );
        assert_eq!(
            press(
                Step::ScreenRecording,
                &status(false, true),
                right.clone(),
                false
            ),
            Some(Target::Next)
        );
        assert_eq!(press(Step::TryIt, &ready, right, false), None);
        assert_eq!(press(Step::TryIt, &ready, w(), true), close);
        assert_eq!(press(Step::TryIt, &ready, w(), false), None);
    }

    #[test]
    fn skip_is_always_plain() {
        for status in [status(true, false), status(true, true)] {
            for step in Step::ALL {
                for b in view(step, &status)
                    .buttons
                    .iter()
                    .filter(|b| b.label == "Skip")
                {
                    assert_eq!(b.style, Style::Plain, "{step:?}");
                }
            }
        }
    }

    #[test]
    fn every_step_fits_the_window() {
        let scale = 1.0;
        let (w, h) = (WIDTH as i32, HEIGHT as i32);
        let (app_icon, marks) = (icon::app_icon(76), Marks::new(scale));
        for step in Step::ALL {
            let mut no_restore = status(true, true);
            no_restore.shortcuts[3].ok = false;
            for status in [
                status(false, false),
                status(true, false),
                status(true, true),
                no_restore,
            ] {
                let mut px = vec![0u32; (w * h) as usize];
                let mut canvas = Canvas { px: &mut px, w, h };
                let view = view(step, &status);
                let painted = paint(&mut canvas, scale, step, &view, &app_icon, &marks, None);
                assert!(
                    painted.content_bottom + MIN_GAP as i32 <= h - FOOTER as i32,
                    "{step:?} ends at {} of {}",
                    painted.content_bottom,
                    h - FOOTER as i32
                );
            }
        }
    }

    #[test]
    fn a_button_acts_only_on_release_over_the_button_it_was_pressed_on() {
        let buttons = [
            (Rect::new(0, 0, 40, 20), Target::Back),
            (Rect::new(50, 0, 40, 20), Target::Next),
        ];
        let (on_back, on_next, off) = (Some((10, 10)), Some((60, 10)), Some((200, 10)));
        let armed = button_at(&buttons, on_back);
        assert_eq!(armed, Some(Target::Back));
        assert_eq!(released_on(&buttons, on_back, armed), Some(Target::Back));
        // Sliding off the button, onto another, or out of the window aborts.
        assert_eq!(released_on(&buttons, off, armed), None);
        assert_eq!(released_on(&buttons, on_next, armed), None);
        assert_eq!(released_on(&buttons, None, armed), None);
        // A press that missed every button arms nothing.
        assert_eq!(
            released_on(&buttons, on_back, button_at(&buttons, off)),
            None
        );
        // Only the held button lights up, and only while the pointer is on it.
        assert_eq!(lit_cursor(&buttons, on_back, armed), on_back);
        assert_eq!(lit_cursor(&buttons, on_next, armed), None);
        assert_eq!(lit_cursor(&buttons, on_next, None), on_next);
    }

    #[test]
    fn setup_resumes_where_it_stopped_and_returns_if_permission_is_lost() {
        assert_eq!(resume_from(None, false), Some(Step::Welcome));
        assert_eq!(resume_from(Some("shortcuts"), true), Some(Step::Shortcuts));
        assert_eq!(resume_from(Some("done"), true), None);
        assert_eq!(
            resume_from(Some("done"), false),
            Some(Step::ScreenRecording)
        );
        assert_eq!(resume_from(Some("garbage"), true), Some(Step::Welcome));
    }

    /// Renders every step to `target/preview/setup/*.png` for checking the
    /// layout without opening windows: `cargo test --release -- --ignored preview`.
    #[test]
    #[ignore]
    fn preview() {
        let scale = 2.0f32;
        let (w, h) = ((WIDTH * 2.0) as i32, (HEIGHT * 2.0) as i32);
        let out = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("target/preview/setup");
        std::fs::create_dir_all(&out).unwrap();
        let (app_icon, marks) = (icon::app_icon((76.0 * scale) as u32), Marks::new(scale));
        let mut captured = status(true, true);
        captured.captured = true;
        let mut no_restore = status(true, true);
        no_restore.shortcuts[3].ok = false;
        let cases = [
            ("1-welcome", Step::Welcome, status(false, false)),
            (
                "2-screen-recording",
                Step::ScreenRecording,
                status(false, false),
            ),
            (
                "2-screen-recording-on",
                Step::ScreenRecording,
                status(true, false),
            ),
            ("3-shortcuts-clash", Step::Shortcuts, status(true, false)),
            ("3-shortcuts-ok", Step::Shortcuts, status(true, true)),
            ("4-try-it", Step::TryIt, status(true, true)),
            // A clash leaves only the whole-screen shortcut working.
            ("4-try-it-clash", Step::TryIt, status(true, false)),
            ("4-try-it-captured", Step::TryIt, captured),
            ("4-try-it-no-restore", Step::TryIt, no_restore),
        ];
        for (name, step, status) in cases {
            let mut px = vec![0u32; (w * h) as usize];
            let mut canvas = Canvas { px: &mut px, w, h };
            paint(
                &mut canvas,
                scale,
                step,
                &view(step, &status),
                &app_icon,
                &marks,
                None,
            );
            let bytes = px.iter().flat_map(|&c| {
                let [r, g, b] = gfx::channels(c);
                [r, g, b, 255]
            });
            image::RgbaImage::from_vec(w as u32, h as u32, bytes.collect())
                .unwrap()
                .save(out.join(format!("{name}.png")))
                .unwrap();
        }
    }
}
