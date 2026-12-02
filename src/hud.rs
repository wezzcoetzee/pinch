//! The feedback HUD: a small static message at the bottom centre of the
//! screen under the cursor ("Copied", "Saved to Desktop as …", failures).
//!
//! The window never takes focus or mouse input, is painted when it opens (or
//! when a pin's readout changes in place) and is dropped by the app's timer, so
//! nothing is animated or held while idle. It has the system's shadow, redone
//! after each paint so it follows the rounded corners.

use std::borrow::Cow;
use std::num::NonZeroU32;
use std::sync::Arc;
use std::time::{Duration, Instant};

use softbuffer::{Context, Surface};
use tiny_skia::{Path, PathBuilder};
use winit::dpi::{LogicalPosition, LogicalSize};
use winit::event_loop::ActiveEventLoop;
use winit::window::{Window, WindowLevel};

use crate::gfx::{self, Canvas, PANEL_EDGE, PANEL_HOVER, Rect, WHITE, Weight, rgb};
use crate::overlay::Error;
use crate::platform;
use crate::toolbar::{self, Button};

/// Every message stays at least this long, then ~55 ms per character for the
/// longer ones; problems get `PROBLEM_LIFETIME` at least. Text is cut at
/// `MAX_CHARS`, so nothing but a busy message stays longer than about 4 s.
const MIN_LIFETIME: Duration = Duration::from_millis(1500);
const PER_CHAR: Duration = Duration::from_millis(55);
const PROBLEM_LIFETIME: Duration = Duration::from_secs(3);
/// A busy message waits for its result to replace it; this only keeps it from
/// staying forever if the result never comes.
const BUSY_LIFETIME: Duration = Duration::from_secs(15);

const GREEN: u32 = rgb(48, 209, 88);
const ORANGE: u32 = rgb(255, 159, 10);
/// The ring that keeps a swatch visible when its colour matches the card.
const SWATCH_EDGE: u32 = rgb(140, 140, 148);

// In points.
const HEIGHT: f32 = gfx::PILL_HEIGHT;
/// A capsule, like the capture's hint pill in the same spot.
const RADIUS: f32 = HEIGHT / 2.0;
/// The corner radius `gfx::chip` paints, so the window clips to the same shape.
const PAD: f32 = 14.0;
const TEXT: f32 = gfx::PILL_TEXT;
const MARK: f32 = 16.0;
/// How much of the mark's slot the Copy Text glyph fills; its corners would otherwise touch the disc.
const READING_GLYPH: f32 = 0.72;
/// A colour swatch sits in the mark's slot, a little smaller.
const SWATCH: f32 = 14.0;
const SWATCH_RADIUS: f32 = 4.0;
const GAP: f32 = 8.0;
/// Distance above the bottom of the screen's visible frame (so above the Dock), in points.
pub const BOTTOM_MARGIN: f64 = 24.0;
/// Longer messages (error text) are cut so the card stays on screen.
const MAX_CHARS: usize = 70;

// Messages the app shows and the preview renders, so the two can't drift apart.
pub(crate) const NO_TEXT_FOUND: &str = "No text found · clipboard unchanged";
pub(crate) const FIRST_PIN: &str = "Pinned · scroll to zoom, right-click for more";
pub(crate) const READING_TEXT: &str = "Reading text…";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    /// A green check.
    Success,
    /// An orange exclamation mark.
    Problem,
    /// No mark: a plain readout.
    Plain,
    /// No mark: work in progress ("Saving…"). Stays until the result replaces
    /// it, up to `BUSY_LIFETIME`.
    Busy,
    /// Work in progress with a static grey mark holding the Copy Text glyph
    /// ("Reading text…"), so the text stays put when the result's mark replaces it.
    Reading,
    /// A swatch of this colour (0xRRGGBB), for a copied colour.
    Swatch(u32),
    /// The small label chip instead of the capsule: a pin's readout, shown here
    /// when the pin is faded so the readout isn't.
    Chip,
}

impl Kind {
    /// Whether the card shows a status mark before the text.
    fn has_mark(self) -> bool {
        !matches!(self, Kind::Plain | Kind::Busy | Kind::Chip)
    }

    /// The corner radius of the card and its window, in points.
    fn radius(self) -> f32 {
        match self {
            Kind::Chip => gfx::CHIP_RADIUS,
            _ => RADIUS,
        }
    }
}

/// Where the message window goes.
#[derive(Clone, Copy, Debug)]
pub enum Place {
    /// Bottom centre of the screen under this point (global points), above the
    /// Dock; the primary screen if there is no point.
    Screen(Option<(f64, f64)>),
    /// Centred on `x`, its bottom edge at `bottom` (global points).
    Above { x: f64, bottom: f64 },
}

/// What to tell the user.
#[derive(Clone, Debug)]
pub struct Notice {
    pub message: String,
    pub kind: Kind,
}

impl Notice {
    pub fn plain(message: impl Into<String>) -> Self {
        Self {
            message: message.into(),
            kind: Kind::Plain,
        }
    }

    pub fn success(message: impl Into<String>) -> Self {
        Self {
            message: message.into(),
            kind: Kind::Success,
        }
    }

    pub fn problem(message: impl Into<String>) -> Self {
        Self {
            message: message.into(),
            kind: Kind::Problem,
        }
    }

    pub fn busy(message: impl Into<String>) -> Self {
        Self {
            message: message.into(),
            kind: Kind::Busy,
        }
    }

    /// Text recognition under way: [`READING_TEXT`] with its mark.
    pub fn reading() -> Self {
        Self {
            message: READING_TEXT.into(),
            kind: Kind::Reading,
        }
    }
}

fn shortened(message: &str) -> Cow<'_, str> {
    match message.char_indices().nth(MAX_CHARS) {
        Some((end, _)) => format!("{}…", message[..end].trim_end()).into(),
        None => message.into(),
    }
}

/// How long `message` should stay up: long enough to read what is shown of it.
pub fn lifetime(message: &str, kind: Kind) -> Duration {
    let chars = shortened(message).chars().count() as u32;
    let floor = match kind {
        Kind::Busy | Kind::Reading => return BUSY_LIFETIME,
        Kind::Problem => PROBLEM_LIFETIME,
        _ => MIN_LIFETIME,
    };
    (PER_CHAR * chars).max(floor)
}

/// Size of the card in pixels at `scale` pixels per point.
pub fn size(message: &str, kind: Kind, scale: f32) -> (i32, i32) {
    let message = shortened(message);
    if kind == Kind::Chip {
        return gfx::chip_size(&message, scale);
    }
    let mark = if kind.has_mark() {
        (MARK + GAP) * scale
    } else {
        0.0
    };
    let text = gfx::weighted_width(&message, Weight::Regular, TEXT * scale) as f32;
    (
        (2.0 * PAD * scale + mark + text).ceil() as i32,
        (HEIGHT * scale).round() as i32,
    )
}

/// Paints the card over the whole canvas. The window clips its corners to the
/// same radius, so the canvas is first filled with the edge colour.
pub fn paint(canvas: &mut Canvas, message: &str, kind: Kind, scale: f32) {
    let all = Rect::new(0, 0, canvas.w, canvas.h);
    canvas.fill(all, PANEL_EDGE);
    card(canvas, all, message, kind, scale);
}

/// Paints the card inside `r`: a rounded panel holding one line, after the
/// status mark if `kind` has one. A [`Kind::Chip`] is `gfx::chip` at `r`'s corner.
pub fn card(canvas: &mut Canvas, r: Rect, message: &str, kind: Kind, scale: f32) {
    if kind == Kind::Chip {
        canvas.chip((r.x, r.y), &shortened(message), scale);
        return;
    }
    canvas.panel(r, RADIUS * scale, gfx::hairline(scale));
    let mut x = r.x + (PAD * scale) as i32;
    let mark = (MARK * scale).round() as i32;
    if kind.has_mark() {
        let slot = Rect::new(x, r.y + (r.h - mark) / 2, mark, mark);
        match kind {
            Kind::Swatch(color) => swatch(canvas, slot, color, scale),
            _ => {
                if let Some((colour, line, solid)) = mark_glyph(kind) {
                    canvas.round(slot, mark as f32 / 2.0, colour);
                    // The Copy Text glyph spans most of its grid, so it is drawn smaller to
                    // keep the margin the check and "!" have inside the disc.
                    let size = match kind {
                        Kind::Reading => (mark as f32 * READING_GLYPH).round() as i32,
                        _ => mark,
                    };
                    let mask = toolbar::rasterise(line.as_ref(), solid.as_ref(), size);
                    let inset = (mark - size) / 2;
                    canvas.mask(&mask, size, (slot.x + inset, slot.y + inset), WHITE);
                }
            }
        }
        x += mark + (GAP * scale) as i32;
    }
    let px = TEXT * scale;
    canvas.text(
        &shortened(message),
        px,
        x,
        gfx::centered_top(r.y, r.h, px),
        WHITE,
    );
}

/// A rounded swatch of `color` with a hairline edge, centred in `slot`.
fn swatch(canvas: &mut Canvas, slot: Rect, color: u32, scale: f32) {
    let side = (SWATCH * scale).round() as i32;
    let r = Rect::new(
        slot.x + (slot.w - side) / 2,
        slot.y + (slot.h - side) / 2,
        side,
        side,
    );
    let (radius, edge) = (SWATCH_RADIUS * scale, gfx::hairline(scale));
    canvas.round(r, radius, SWATCH_EDGE);
    canvas.round(r.inset(edge), (radius - edge as f32).max(0.0), color);
}

/// The status mark's colour and its glyph on a 24-point grid, as a stroked and a filled path.
fn mark_glyph(kind: Kind) -> Option<(u32, Option<Path>, Option<Path>)> {
    match kind {
        Kind::Plain | Kind::Busy | Kind::Chip | Kind::Swatch(_) => None,
        Kind::Reading => {
            let (line, solid) = toolbar::glyph(Button::CopyText)?;
            Some((PANEL_HOVER, Some(line), solid))
        }
        Kind::Success => {
            let mut check = PathBuilder::new();
            check.move_to(6.5, 12.5);
            check.line_to(10.5, 16.5);
            check.line_to(17.5, 8.0);
            Some((GREEN, check.finish(), None))
        }
        Kind::Problem => {
            let mut stem = PathBuilder::new();
            stem.move_to(12.0, 6.5);
            stem.line_to(12.0, 13.5);
            Some((
                ORANGE,
                stem.finish(),
                PathBuilder::from_circle(12.0, 17.5, 1.3),
            ))
        }
    }
}

/// Where a notice goes and how big it is: its window size in pixels, the
/// screen's pixels per point, and its top-left in points if the screen can be read.
struct Layout {
    px: (u32, u32),
    scale: f64,
    at: Option<LogicalPosition<f64>>,
}

impl Layout {
    fn new(notice: &Notice, place: Place) -> Self {
        let monitor = platform::monitor_at(match place {
            Place::Screen(cursor) => cursor,
            Place::Above { x, bottom } => Some((x, bottom - 1.0)),
        });
        let monitor = monitor.as_ref();
        let scale = monitor
            .and_then(|m| m.scale_factor().ok())
            .map_or(1.0, f64::from);
        let (w, h) = size(&notice.message, notice.kind, scale as f32);
        let (w, h) = (w.max(0) as u32, h.max(0) as u32);
        let (lw, lh) = (f64::from(w) / scale, f64::from(h) / scale);
        let at = match place {
            Place::Screen(_) => monitor.and_then(platform::free_frame).map(|free| {
                LogicalPosition::new(
                    free.x + (free.width - lw) / 2.0,
                    free.y + free.height - lh - BOTTOM_MARGIN,
                )
            }),
            Place::Above { x, bottom } => Some(LogicalPosition::new(x - lw / 2.0, bottom - lh)),
        };
        Self {
            px: (w, h),
            scale,
            at,
        }
    }

    fn logical_size(&self) -> LogicalSize<f64> {
        LogicalSize::new(
            f64::from(self.px.0) / self.scale,
            f64::from(self.px.1) / self.scale,
        )
    }
}

/// The open message window. Dropping it closes the window.
pub struct Hud {
    window: Arc<Window>,
    surface: Surface<Arc<Window>, Arc<Window>>,
    until: Instant,
}

impl Hud {
    /// Shows `notice` at `place`. If a screen can't be read, the system places the window.
    pub fn open(
        event_loop: &ActiveEventLoop,
        notice: &Notice,
        place: Place,
    ) -> Result<Self, Error> {
        let layout = Layout::new(notice, place);
        let mut attributes = Window::default_attributes()
            .with_title("Pinch")
            .with_decorations(false)
            .with_resizable(false)
            .with_transparent(true)
            .with_active(false)
            .with_window_level(WindowLevel::AlwaysOnTop)
            .with_inner_size(layout.logical_size());
        if let Some(at) = layout.at {
            attributes = attributes.with_position(at);
        }
        let window = Arc::new(event_loop.create_window(attributes)?);
        window.set_cursor_hittest(false)?;
        // Above the capture overlay too: a message about a screen it failed to
        // cover must not hide behind it. The window ignores the mouse, so nothing is blocked.
        platform::raise_overlay(&window);
        platform::round_corners(&window, f64::from(notice.kind.radius()));

        let surface = Surface::new(&Context::new(window.clone())?, window.clone())?;
        let mut hud = Self {
            window,
            surface,
            until: Instant::now(),
        };
        hud.show(notice, &layout)?;
        Ok(hud)
    }

    /// Changes the message in place: the same window is resized, moved and
    /// repainted, so a readout that changes on every scroll tick opens no
    /// window of its own. `notice` must be of the kind this window opened with
    /// (its corners are clipped to that kind's radius).
    pub fn update(&mut self, notice: &Notice, place: Place) -> Result<(), Error> {
        let layout = Layout::new(notice, place);
        let _ = self.window.request_inner_size(layout.logical_size());
        if let Some(at) = layout.at {
            self.window.set_outer_position(at);
        }
        self.show(notice, &layout)
    }

    /// Paints `notice` over the whole window and restarts its clock.
    fn show(&mut self, notice: &Notice, layout: &Layout) -> Result<(), Error> {
        let (w, h) = layout.px;
        let (Some(pw), Some(ph)) = (NonZeroU32::new(w), NonZeroU32::new(h)) else {
            return Err("empty message window".into());
        };
        self.surface.resize(pw, ph)?;
        let mut buffer = self.surface.buffer_mut()?;
        let mut canvas = Canvas {
            px: &mut buffer,
            w: w as i32,
            h: h as i32,
        };
        paint(
            &mut canvas,
            &notice.message,
            notice.kind,
            layout.scale as f32,
        );
        buffer.present()?;
        platform::invalidate_shadow(&self.window);
        self.until = Instant::now() + lifetime(&notice.message, notice.kind);
        Ok(())
    }

    /// When the app should drop this message.
    pub fn until(&self) -> Instant {
        self.until
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_card_fits_its_message_and_marks_grow_it() {
        let (plain, h) = size("Copied", Kind::Plain, 2.0);
        let (marked, _) = size("Copied", Kind::Success, 2.0);
        assert_eq!(h, 64);
        assert_eq!(marked - plain, ((MARK + GAP) * 2.0) as i32);
        // The reading mark takes the result's mark's room, so the text doesn't move.
        let (reading, _) = size("Copied", Kind::Reading, 2.0);
        assert_eq!(reading, marked);

        let long = "x".repeat(500);
        assert!(size(&long, Kind::Problem, 2.0).0 < 1200, "long text is cut");
    }

    #[test]
    fn messages_stay_long_enough_to_read() {
        let secs = |message: &str, kind| lifetime(message, kind).as_secs_f32();
        assert_eq!(secs("Copied", Kind::Success), 1.5);
        assert_eq!(secs("No text found", Kind::Problem), 3.0);
        // 40 characters at 55 ms is 2.2 s; text is cut at 70 characters and "…", so 3.9 s at most.
        assert!((secs(&"x".repeat(40), Kind::Success) - 2.2).abs() < 0.01);
        assert!((secs(&"x".repeat(500), Kind::Problem) - 3.9).abs() < 0.01);
        // A busy message waits for its result, however short it is.
        assert_eq!(secs("Saving…", Kind::Busy), 15.0);
        assert_eq!(secs(READING_TEXT, Kind::Reading), 15.0);
    }
}
