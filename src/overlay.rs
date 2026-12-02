//! The capture overlay: a frozen screenshot on every monitor where the user
//! picks a region (snapping to windows), annotates it, and exports it.

use std::cell::RefCell;
use std::num::NonZeroU32;
use std::ops::Deref;
use std::sync::Arc;
use std::time::Instant;

use image::RgbaImage;
use softbuffer::{Context, Surface};
use tiny_skia::{Pixmap, Point};
use winit::dpi::{LogicalPosition, LogicalSize};
use winit::event::{ElementState, Ime, KeyEvent, MouseButton, MouseScrollDelta, WindowEvent};
use winit::event_loop::ActiveEventLoop;
use winit::keyboard::{Key, KeyCode, ModifiersState, NamedKey, PhysicalKey};
use winit::window::{CursorIcon, Window, WindowId, WindowLevel};

use crate::annotate::{self, Annotation, PALETTE, Tool};
use crate::capture::{Frame, Shot};
use crate::gfx::{self, ACCENT, Canvas, HINT, PANEL, Rect, WHITE, Weight, rgb};
use crate::platform;
use crate::toolbar::{self, Button, Icons, Look};

pub type Error = Box<dyn std::error::Error>;

/// What the user chose to do with the capture.
pub enum Export {
    Copy(RgbaImage),
    Save(RgbaImage),
    /// Copy a colour as `text` (hex or RGB); `color` is for the HUD swatch.
    CopyColor {
        text: String,
        color: u32,
    },
    /// Copy the text in this image, once recognised.
    RecogniseText(RgbaImage),
    Pin {
        image: RgbaImage,
        at: LogicalPosition<f64>,
        scale: f64,
    },
    PinColor {
        color: u32,
        at: LogicalPosition<f64>,
        scale: f64,
    },
}

pub enum Outcome {
    Continue,
    Cancel,
    Done(Export),
    /// The overlay closed itself and the user should hear why: the display
    /// layout or scale changed, so the frozen picture no longer fits.
    Closed(&'static str),
}

type Px = (i32, i32);

/// A double-click's presses may be this far apart, in points. How close in
/// time is the system's setting, [`platform::double_click_interval`].
pub(crate) const DOUBLE_CLICK_SLOP: f64 = 3.0;

/// How far the pointer may drift from where a notice appeared before the
/// notice goes, in points. A resting hand or trackpad jitter stays under it.
const NOTICE_REACH: f64 = 12.0;

/// Whether two positions are within `slop` of each other, in whatever unit
/// the positions and `slop` share. The overlay and pins both use it to tell a
/// double-click from two unrelated presses.
pub(crate) fn near(a: (f64, f64), b: (f64, f64), slop: f64) -> bool {
    (a.0 - b.0).hypot(a.1 - b.1) <= slop
}

/// [`near`] for pixel positions.
fn within(a: Px, b: Px, slop: f64) -> bool {
    let as_f64 = |(x, y): Px| (f64::from(x), f64::from(y));
    near(as_f64(a), as_f64(b), slop)
}

const LETTERS: [KeyCode; 26] = [
    KeyCode::KeyA,
    KeyCode::KeyB,
    KeyCode::KeyC,
    KeyCode::KeyD,
    KeyCode::KeyE,
    KeyCode::KeyF,
    KeyCode::KeyG,
    KeyCode::KeyH,
    KeyCode::KeyI,
    KeyCode::KeyJ,
    KeyCode::KeyK,
    KeyCode::KeyL,
    KeyCode::KeyM,
    KeyCode::KeyN,
    KeyCode::KeyO,
    KeyCode::KeyP,
    KeyCode::KeyQ,
    KeyCode::KeyR,
    KeyCode::KeyS,
    KeyCode::KeyT,
    KeyCode::KeyU,
    KeyCode::KeyV,
    KeyCode::KeyW,
    KeyCode::KeyX,
    KeyCode::KeyY,
    KeyCode::KeyZ,
];

const DIGITS: [KeyCode; 10] = [
    KeyCode::Digit0,
    KeyCode::Digit1,
    KeyCode::Digit2,
    KeyCode::Digit3,
    KeyCode::Digit4,
    KeyCode::Digit5,
    KeyCode::Digit6,
    KeyCode::Digit7,
    KeyCode::Digit8,
    KeyCode::Digit9,
];

/// The key a shortcut should match: the logical key, except that a character
/// outside ASCII (a Cyrillic or Greek layout) becomes the letter or digit
/// printed on the physical key, so `R` still means the rectangle. The text a
/// key types is `event.text`, which this leaves alone.
pub(crate) fn latin_key(event: &KeyEvent) -> Key {
    latin(&event.logical_key, event.physical_key)
}

fn latin(logical: &Key, physical: PhysicalKey) -> Key {
    let PhysicalKey::Code(code) = physical else {
        return logical.clone();
    };
    let letter = LETTERS
        .iter()
        .position(|&k| k == code)
        .map(|i| char::from(b'a' + i as u8));
    let digit = DIGITS
        .iter()
        .position(|&k| k == code)
        .map(|i| char::from(b'0' + i as u8));
    match (logical, letter.or(digit)) {
        (Key::Character(c), Some(ascii)) if !c.is_ascii() => {
            Key::Character(ascii.to_string().into())
        }
        _ => logical.clone(),
    }
}

/// The grey of the key labels in the loupe: the toolbar's caption grey.
const KEY_LABEL: u32 = rgb(205, 205, 212);

/// Why the overlay closes itself when a display changes mid-capture.
const DISPLAY_CHANGED: &str = "Display changed · capture closed";

/// Windows with a side shorter than this, in points, are not snapped to.
const MIN_WINDOW: f64 = 40.0;

/// The shortest side a selection may have, in points: thinner is too thin to
/// grab (see [`Screen::too_thin`]), by mouse or keyboard.
const MIN_SIDE: f32 = 2.0;

/// The least reach, in pixels, of a selection's edge grab zone.
const MIN_GRAB: i32 = 2;

/// One reversible change to the shapes. Applying a step gives back the step
/// that reverses it, so one type serves both undo and redo.
enum Step {
    Insert(usize, Annotation),
    Remove(usize),
    /// Swaps the shape at the index for this one.
    Swap(usize, Annotation),
}

/// The committed annotations, with the history that undo and redo walk.
#[derive(Default)]
struct Markup {
    shapes: Vec<Annotation>,
    /// What undo reverses, newest last.
    done: Vec<Step>,
    /// What redo reverses, newest last. Any new change clears it.
    undone: Vec<Step>,
    /// Counts every change, so a cache can tell its picture is stale.
    revision: u64,
}

impl Markup {
    /// Applies `step` and returns the step that reverses it.
    fn apply(&mut self, step: Step) -> Step {
        self.revision += 1;
        match step {
            Step::Insert(at, shape) => {
                self.shapes.insert(at, shape);
                Step::Remove(at)
            }
            Step::Remove(at) => Step::Insert(at, self.shapes.remove(at)),
            Step::Swap(at, shape) => Step::Swap(at, std::mem::replace(&mut self.shapes[at], shape)),
        }
    }

    /// Applies a new change, which can no longer be redone over.
    fn record(&mut self, step: Step) {
        let reverse = self.apply(step);
        self.done.push(reverse);
        self.undone.clear();
    }

    fn push(&mut self, shape: Annotation) {
        self.record(Step::Insert(self.shapes.len(), shape));
    }

    /// Reverses the newest change; false when there is none.
    fn undo(&mut self) -> bool {
        let Some(step) = self.done.pop() else {
            return false;
        };
        let reverse = self.apply(step);
        self.undone.push(reverse);
        true
    }

    /// Reverses the change undo reversed last; false when there is none.
    fn redo(&mut self) -> bool {
        let Some(step) = self.undone.pop() else {
            return false;
        };
        let reverse = self.apply(step);
        self.done.push(reverse);
        true
    }

    fn clear(&mut self) {
        self.shapes.clear();
        self.done.clear();
        self.undone.clear();
        self.revision += 1;
    }

    /// Takes the shape at `at` out to edit it. This is not a history step: it
    /// ends in [`Markup::put_back`] or [`Markup::amend`].
    fn lift(&mut self, at: usize) -> Annotation {
        self.revision += 1;
        self.shapes.remove(at)
    }

    /// Returns a lifted shape, unchanged and unrecorded.
    fn put_back(&mut self, at: usize, shape: Annotation) {
        self.revision += 1;
        self.shapes.insert(at, shape);
    }

    /// Ends an edit of the lifted shape `was`: `edited` takes its place, or
    /// `None` deletes it. Either is one step, which undo reverses to `was`.
    fn amend(&mut self, at: usize, edited: Option<Annotation>, was: Annotation) {
        self.revision += 1;
        match edited {
            Some(edited) => {
                self.shapes.insert(at, edited);
                self.done.push(Step::Swap(at, was));
            }
            None => self.done.push(Step::Insert(at, was)),
        }
        self.undone.clear();
    }
}

impl Deref for Markup {
    type Target = [Annotation];

    fn deref(&self) -> &[Annotation] {
        &self.shapes
    }
}

/// A message in the size label's slot, and where the pointer was when it
/// appeared. It goes once the pointer is [`NOTICE_REACH`] away from there.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Notice {
    text: &'static str,
    /// The pointer's screen and position when the notice was set, or when it
    /// first moved if there was none.
    from: Option<(usize, Px)>,
}

/// A finished text label reopened for typing. It is lifted out of the markup
/// while `current` holds the copy being edited, and goes back at the end.
struct Reopened {
    /// Where it sat in the markup.
    at: usize,
    /// The label as it was, which undo restores.
    was: Annotation,
    /// Whether the text or size was touched; if not, `was` goes straight back
    /// and leaves no undo step.
    changed: bool,
}

/// What [`Scene::paint`] keeps between frames while markup is showing, so a
/// repaint does not rebuild a selection-sized picture. Dropped with the scene,
/// and emptied once the markup is gone.
#[derive(Default)]
struct CropCache {
    /// The selection's pixels with the committed shapes drawn, and the screen,
    /// selection and [`Markup::revision`] they were composed for.
    crop: Option<((usize, Rect, u64), Pixmap)>,
    /// `crop` with the shape in progress drawn on top, reused between frames.
    scratch: Option<Pixmap>,
}

/// `reuse` if it is `sel`-sized, else a fresh pixmap of that size.
fn fit(reuse: Option<Pixmap>, sel: Rect) -> Option<Pixmap> {
    let (w, h) = (u32::try_from(sel.w).ok()?, u32::try_from(sel.h).ok()?);
    reuse
        .filter(|p| (p.width(), p.height()) == (w, h))
        .or_else(|| Pixmap::new(w, h))
}

/// Fills `pixmap`, which is `sel`-sized, with the screen's pixels under `sel`
/// and draws the committed `shapes` over them.
fn compose_crop(screen: &Screen, shapes: &[Annotation], sel: Rect, pixmap: &mut Pixmap) {
    let stride = screen.bounds.w as usize;
    for (row, out) in pixmap
        .data_mut()
        .chunks_exact_mut(sel.w as usize * 4)
        .enumerate()
    {
        let start = (sel.y as usize + row) * stride + sel.x as usize;
        for (dst, &c) in out
            .chunks_exact_mut(4)
            .zip(&screen.pixels[start..start + sel.w as usize])
        {
            let [r, g, b] = gfx::channels(c);
            dst.copy_from_slice(&[r, g, b, 255]);
        }
    }
    let origin = point((sel.x, sel.y));
    for shape in shapes {
        shape.draw(pixmap, origin, false);
    }
}

/// Copies an opaque pixmap into the frame with its top-left at `at`.
fn blit_pixmap(canvas: &mut Canvas, pixmap: &Pixmap, (x, y): Px) {
    let w = pixmap.width() as usize;
    for (row, src) in pixmap.data().chunks_exact(w * 4).enumerate() {
        let start = (y as usize + row) * canvas.w as usize + x as usize;
        for (dst, p) in canvas.px[start..start + w]
            .iter_mut()
            .zip(src.chunks_exact(4))
        {
            *dst = rgb(p[0], p[1], p[2]);
        }
    }
}

#[derive(Clone, Copy, Default, PartialEq, Eq)]
struct Edges {
    left: bool,
    right: bool,
    top: bool,
    bottom: bool,
}

impl Edges {
    fn any(self) -> bool {
        self.left || self.right || self.top || self.bottom
    }

    fn cursor(self) -> CursorIcon {
        match (self.left || self.right, self.top || self.bottom) {
            (true, true) if self.left == self.top => CursorIcon::NwseResize,
            (true, true) => CursorIcon::NeswResize,
            (true, false) => CursorIcon::EwResize,
            _ => CursorIcon::NsResize,
        }
    }
}

#[derive(Clone, Copy)]
enum Drag {
    Idle,
    Selecting {
        from: Px,
    },
    /// Dragging the selection by `grab`, the offset of the press inside it.
    /// `from` is the rectangle before the drag, which Esc restores.
    Moving {
        grab: Px,
        from: Rect,
    },
    /// Dragging `edges` of `from`, the rectangle before the drag.
    Resizing {
        from: Rect,
        edges: Edges,
    },
    Drawing,
}

/// What asked to give up the markup: [`Scene::step_back`] undoing a level, a
/// press outside the selection, or the toolbar's ✕. The discard warning names it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Exit {
    Escape,
    RightClick,
    Click,
    Button,
}

impl Exit {
    fn warning(self) -> &'static str {
        match self {
            Self::Escape => "Press Esc again to discard markup",
            Self::RightClick => "Right-click again to clear markup",
            Self::Click => "Click again to discard markup",
            Self::Button => "Click Cancel again to discard markup",
        }
    }
}

/// The palette slot a `1`-`6` key picks.
fn palette_index(key: &str) -> Option<usize> {
    let slot: usize = key.parse().ok()?;
    (1..=PALETTE.len()).contains(&slot).then(|| slot - 1)
}

/// One monitor's frozen pixels and the window frames on it.
pub(crate) struct Screen {
    pixels: Vec<u32>,
    bounds: Rect,
    origin: (f64, f64),
    scale: f64,
    windows: Vec<Rect>,
    /// What the menu bar and Dock leave free, in pixels, when known.
    visible: Option<Rect>,
    icons: Icons,
    /// The loupe's grid width in cells; see [`loupe_cols`].
    loupe_cols: i32,
}

impl Screen {
    /// `visible` is the monitor's free area (see `platform::visible_frame`) in
    /// global points; without it the chrome falls back to fixed margins.
    pub(crate) fn new(shot: &Shot, frames: &[Frame], visible: Option<Frame>) -> Self {
        let Shot { monitor: m, image } = shot;
        let (w, h) = (image.width(), image.height());
        let scale = w as f64 / m.width;
        let bounds = Rect::new(0, 0, w as i32, h as i32);
        // What shows of a window is what can be picked, so helper windows and
        // slivers at the edge of the screen are not worth snapping to.
        let least = (MIN_WINDOW * scale).round() as i32;
        let windows = frames
            .iter()
            .map(|&f| frame_to_px(f, (m.x, m.y), scale).intersect(bounds))
            .filter(|r| r.w >= least && r.h >= least)
            .collect();
        let visible = visible
            .map(|f| frame_to_px(f, (m.x, m.y), scale).intersect(bounds))
            .filter(|r| !r.is_empty());
        Self {
            pixels: gfx::to_pixels(image),
            bounds,
            origin: (m.x, m.y),
            scale,
            windows,
            visible,
            icons: Icons::new(scale as f32),
            loupe_cols: loupe_cols(scale as f32),
        }
    }

    /// Whether `r` is too thin to grab or use: its short side is under
    /// [`MIN_SIDE`].
    fn too_thin(&self, r: Rect) -> bool {
        r.w.min(r.h) < self.ui(MIN_SIDE)
    }

    /// The top of the free area, below the menu bar.
    fn top(&self) -> i32 {
        self.visible.map_or(0, |v| v.y)
    }

    /// Where a pill of chrome text sits: its horizontal centre and bottom
    /// edge. Above the Dock when the free area is known.
    fn pill_anchor(&self) -> (i32, i32) {
        match self.visible {
            Some(v) => (v.x + v.w / 2, v.bottom() - self.ui(12.0)),
            None => (self.bounds.w / 2, self.bounds.h - self.ui(40.0)),
        }
    }

    /// Scales a UI metric in points to this screen's pixels.
    fn ui(&self, points: f32) -> i32 {
        (points * self.scale as f32).round() as i32
    }

    fn pixel(&self, (x, y): Px) -> u32 {
        let (x, y) = (x.clamp(0, self.bounds.w - 1), y.clamp(0, self.bounds.h - 1));
        self.pixels[(y * self.bounds.w + x) as usize]
    }

    fn to_global(&self, (x, y): Px) -> LogicalPosition<f64> {
        LogicalPosition::new(
            self.origin.0 + x as f64 / self.scale,
            self.origin.1 + y as f64 / self.scale,
        )
    }

    /// A rectangle on this screen in global desktop points.
    fn to_frame(&self, r: Rect) -> Frame {
        let at = self.to_global((r.x, r.y));
        Frame {
            x: at.x,
            y: at.y,
            width: r.w as f64 / self.scale,
            height: r.h as f64 / self.scale,
        }
    }

    fn local(&self, (x, y): (f64, f64)) -> Px {
        (
            ((x - self.origin.0) * self.scale) as i32,
            ((y - self.origin.1) * self.scale) as i32,
        )
    }

    /// The topmost window under the cursor, or the whole screen.
    fn snap(&self, p: Px) -> Rect {
        self.windows
            .iter()
            .copied()
            .find(|r| r.contains(p))
            .unwrap_or(self.bounds)
    }
}

/// One monitor's overlay window.
struct Output {
    window: Arc<Window>,
    surface: Surface<Arc<Window>, Arc<Window>>,
    /// Whether this window has keyboard focus; see [`Overlay::is_focused`].
    focused: bool,
}

impl Output {
    fn open(event_loop: &ActiveEventLoop, m: Frame, size: Rect) -> Result<Self, Error> {
        #[allow(unused_mut)]
        let mut attributes = Window::default_attributes()
            .with_title("Pinch")
            .with_decorations(false)
            .with_resizable(false)
            .with_visible(false)
            .with_window_level(WindowLevel::AlwaysOnTop)
            .with_position(LogicalPosition::new(m.x, m.y))
            .with_inner_size(LogicalSize::new(m.width, m.height));
        #[cfg(target_os = "macos")]
        {
            use winit::platform::macos::WindowAttributesExtMacOS;
            attributes = attributes.with_has_shadow(false);
        }
        let window = Arc::new(event_loop.create_window(attributes)?);
        platform::raise_overlay(&window);
        let mut surface = Surface::new(&Context::new(window.clone())?, window.clone())?;
        surface.resize(
            NonZeroU32::new(size.w as u32).ok_or("empty capture")?,
            NonZeroU32::new(size.h as u32).ok_or("empty capture")?,
        )?;
        Ok(Self {
            window,
            surface,
            focused: false,
        })
    }
}

/// The capture overlay: a window per monitor showing the [`Scene`].
pub struct Overlay {
    outputs: Vec<Output>,
    scene: Scene,
    /// Whether the windows accept input-method composition (while typing text).
    ime: bool,
}

impl Overlay {
    pub fn open(
        event_loop: &ActiveEventLoop,
        shots: Vec<Shot>,
        frames: &[Frame],
        cursor: Option<(f64, f64)>,
        last_area: Option<Frame>,
    ) -> Result<Self, Error> {
        if shots.is_empty() {
            return Err("nothing was captured; check the Screen Recording permission".into());
        }
        let screens: Vec<Screen> = shots
            .iter()
            .map(|shot| Screen::new(shot, frames, platform::visible_frame(shot.monitor)))
            .collect();
        let outputs = shots
            .iter()
            .zip(&screens)
            .map(|(shot, screen)| Output::open(event_loop, shot.monitor, screen.bounds))
            .collect::<Result<Vec<_>, _>>()?;
        // The screenshots now live in `screens`; free the originals.
        drop(shots);

        let mut overlay = Self {
            outputs,
            scene: Scene::new(screens, cursor, last_area),
            ime: false,
        };
        // Paint before showing so the freeze is seamless.
        for i in 0..overlay.outputs.len() {
            overlay.draw(i);
        }
        for output in &overlay.outputs {
            output.window.set_cursor(CursorIcon::Crosshair);
            output.window.set_visible(true);
        }
        let focused = overlay.scene.cursor.map_or(0, |c| c.0);
        overlay.outputs[focused].window.focus_window();
        overlay.outputs[focused].focused = true;
        Ok(overlay)
    }

    pub fn owns(&self, id: WindowId) -> bool {
        self.screen_of(id).is_some()
    }

    /// Whether any overlay window has keyboard focus. False means something
    /// else took it (⌘Tab, Spotlight), so Esc would no longer reach us.
    pub fn is_focused(&self) -> bool {
        self.outputs.iter().any(|o| o.focused)
    }

    fn screen_of(&self, id: WindowId) -> Option<usize> {
        self.outputs.iter().position(|o| o.window.id() == id)
    }

    pub fn handle(&mut self, id: WindowId, event: WindowEvent) -> Outcome {
        let Some(si) = self.screen_of(id) else {
            return Outcome::Continue;
        };
        // A key or a click can change what is under a still pointer.
        let refresh_cursor = matches!(
            event,
            WindowEvent::KeyboardInput { .. } | WindowEvent::MouseInput { .. }
        );
        let scene = &mut self.scene;
        let outcome = match event {
            WindowEvent::RedrawRequested => {
                self.draw(si);
                Outcome::Continue
            }
            WindowEvent::Focused(focused) => {
                self.outputs[si].focused = focused;
                Outcome::Continue
            }
            // The frozen picture is sized for the display as it was. macOS also
            // reports the scale a window starts at, which is no change.
            WindowEvent::ScaleFactorChanged { scale_factor, .. }
                if scale_differs(scale_factor, scene.screens[si].scale) =>
            {
                Outcome::Closed(DISPLAY_CHANGED)
            }
            // A pixel or two of rounding is not a different display.
            WindowEvent::Resized(size)
                if (size.width as i32 - scene.screens[si].bounds.w).abs() > 2
                    || (size.height as i32 - scene.screens[si].bounds.h).abs() > 2 =>
            {
                Outcome::Closed(DISPLAY_CHANGED)
            }
            WindowEvent::ModifiersChanged(mods) => {
                scene.mods = mods.state();
                Outcome::Continue
            }
            WindowEvent::CursorMoved { position, .. } => {
                let p = (position.x as i32, position.y as i32);
                scene.on_move(si, p);
                self.outputs[si].window.set_cursor(scene.cursor_icon(si, p));
                Outcome::Continue
            }
            WindowEvent::CursorLeft { .. } => {
                scene.on_leave(si);
                Outcome::Continue
            }
            WindowEvent::MouseInput { state, button, .. } => match (state, button) {
                (ElementState::Pressed, MouseButton::Left) => scene.on_press(si),
                (ElementState::Released, MouseButton::Left) => scene.on_release(),
                (ElementState::Pressed, MouseButton::Right) => scene.on_right_click(),
                _ => Outcome::Continue,
            },
            WindowEvent::MouseWheel { delta, .. } => {
                scene.on_scroll(match delta {
                    MouseScrollDelta::LineDelta(_, y) => y,
                    MouseScrollDelta::PixelDelta(p) => p.y as f32 / 20.0,
                });
                Outcome::Continue
            }
            WindowEvent::KeyboardInput { event, .. } if event.state == ElementState::Pressed => {
                scene.on_key(&latin_key(&event), event.text.as_deref(), event.repeat)
            }
            WindowEvent::Ime(Ime::Commit(text)) => {
                scene.on_commit(&text);
                Outcome::Continue
            }
            _ => Outcome::Continue,
        };
        if refresh_cursor && let Some((si, p)) = self.scene.cursor {
            let icon = self.scene.cursor_icon(si, p);
            self.outputs[si].window.set_cursor(icon);
        }
        self.flush();
        outcome
    }

    /// Pins the selection, or the colour under the cursor when nothing is selected.
    pub fn pin(&mut self) -> Outcome {
        let outcome = self.scene.pin();
        self.flush();
        outcome
    }

    /// What Esc does: finishes text, leaves the tool, then warns before
    /// discarding markup, and finally cancels. The capture shortcut pressed
    /// during a capture does this.
    pub fn step_back(&mut self) -> Outcome {
        let outcome = self.scene.escape();
        self.flush();
        outcome
    }

    /// Selects the whole screen under the cursor.
    pub fn select_screen(&mut self) {
        self.scene.select_screen();
        self.flush();
    }

    /// The selection in global desktop points.
    pub fn area(&self) -> Option<Frame> {
        self.scene.area()
    }

    /// Whether annotations are drawn or text is being typed.
    pub fn has_markup(&self) -> bool {
        self.scene.has_markup()
    }

    /// Asks each screen the scene changed to repaint, and keeps the input
    /// method in step with text entry.
    fn flush(&mut self) {
        for (output, dirty) in self.outputs.iter().zip(&mut self.scene.dirty) {
            if std::mem::take(dirty) {
                output.window.request_redraw();
            }
        }
        let typing = self.scene.typing;
        if typing.is_some() != self.ime {
            self.ime = typing.is_some();
            for output in &self.outputs {
                output.window.set_ime_allowed(self.ime);
            }
        }
        // Candidate windows open where the text starts.
        if let Some((si, (x, y))) = typing {
            let scale = self.scene.screens[si].scale;
            self.outputs[si].window.set_ime_cursor_area(
                LogicalPosition::new(x as f64 / scale, y as f64 / scale),
                LogicalSize::new(1.0, 20.0),
            );
        }
    }

    fn draw(&mut self, si: usize) {
        let Ok(mut buffer) = self.outputs[si].surface.buffer_mut() else {
            return;
        };
        if self.scene.paint(si, &mut buffer) {
            let _ = buffer.present();
        }
    }
}

/// What the overlay shows and how input changes it, with no windows attached,
/// so it can be driven and rendered headlessly (see `preview.rs`).
pub(crate) struct Scene {
    screens: Vec<Screen>,
    cursor: Option<(usize, Px)>,
    selection: Option<(usize, Rect)>,
    drag: Drag,
    tool: Option<Tool>,
    /// The palette slot the user picked. Until they do, the highlighter is
    /// yellow and every other tool red (see [`Scene::ink`]).
    color: Option<usize>,
    /// Stroke width in points.
    size: f32,
    annotations: Markup,
    /// Reused between frames while markup shows; see [`CropCache`].
    crop: RefCell<CropCache>,
    /// The shape being drawn, or the text being typed.
    current: Option<Annotation>,
    /// The text being typed: its screen and where the user placed it. The
    /// label sits there, or further left where it would pass the selection's
    /// right edge (see [`Scene::fit_label`]).
    typing: Option<(usize, Px)>,
    /// The finished label being edited, when `typing` reopened one.
    reopened: Option<Reopened>,
    /// What warned that the next one discards the markup.
    discard_armed: Option<Exit>,
    /// A one-line message in the size label's slot, until the next input or
    /// the pointer strays; see [`Notice`].
    notice: Option<Notice>,
    /// The toolbar button under the held press. It acts on release over the
    /// same button, so sliding off aborts.
    armed: Option<Button>,
    /// The last input was a scroll, so the size readout shows. Move, press or
    /// key ends it.
    scrolled: bool,
    /// The first press of this capture has happened, so the idle hint is gone.
    pressed: bool,
    /// The previous press: when, on which screen, and where.
    last_click: Option<(Instant, usize, Px)>,
    pub(crate) mods: ModifiersState,
    /// The previous capture's area, in global points, for L to reselect.
    last_area: Option<Frame>,
    /// Screens whose picture changed since they were last asked to repaint.
    dirty: Vec<bool>,
}

impl Scene {
    pub(crate) fn new(
        screens: Vec<Screen>,
        cursor: Option<(f64, f64)>,
        last_area: Option<Frame>,
    ) -> Self {
        let cursor = cursor.and_then(|global| {
            screens.iter().enumerate().find_map(|(i, s)| {
                let p = s.local(global);
                s.bounds.contains(p).then_some((i, p))
            })
        });
        Self {
            dirty: vec![false; screens.len()],
            screens,
            cursor,
            selection: None,
            drag: Drag::Idle,
            tool: None,
            color: None,
            size: 3.0,
            annotations: Markup::default(),
            crop: RefCell::default(),
            current: None,
            typing: None,
            reopened: None,
            discard_armed: None,
            notice: None,
            armed: None,
            scrolled: false,
            pressed: false,
            last_click: None,
            // A modifier still held from the capture shortcut counts at once.
            mods: platform::modifiers_now(),
            last_area,
        }
    }

    pub(crate) fn on_leave(&mut self, si: usize) {
        if matches!(self.drag, Drag::Idle) && self.cursor.is_some_and(|(s, _)| s == si) {
            self.cursor = None;
            self.redraw(si);
        }
    }

    pub(crate) fn on_move(&mut self, si: usize, p: Px) {
        self.end_scroll();
        if let Some(notice) = &mut self.notice {
            let (from_screen, from) = *notice.from.get_or_insert((si, p));
            let reach = NOTICE_REACH * self.screens[si].scale;
            if from_screen != si || !within(from, p, reach) {
                self.notice = None;
                self.redraw_all();
            }
        }
        let previous = self.cursor.map(|(s, _)| s);
        self.cursor = Some((si, p));
        if let Some((s, sel)) = &mut self.selection {
            let bounds = self.screens[*s].bounds;
            match self.drag {
                Drag::Selecting { from } => *sel = Rect::spanning(from, p).intersect(bounds),
                Drag::Moving { grab, .. } => {
                    sel.x = (p.0 - grab.0).clamp(0, bounds.w - sel.w);
                    sel.y = (p.1 - grab.1).clamp(0, bounds.h - sel.h);
                }
                Drag::Resizing { from, edges } => {
                    let pick =
                        |moving: bool, edge: i32, cursor: i32| if moving { cursor } else { edge };
                    let a = (pick(edges.left, from.x, p.0), pick(edges.top, from.y, p.1));
                    let b = (
                        pick(edges.right, from.right(), p.0),
                        pick(edges.bottom, from.bottom(), p.1),
                    );
                    *sel = Rect::spanning(a, b).intersect(bounds);
                }
                Drag::Drawing => {
                    if let Some(shape) = &mut self.current {
                        shape.drag_to(point(p));
                    }
                }
                Drag::Idle => {}
            }
        }
        if let Some(old) = previous.filter(|&old| old != si) {
            self.redraw(old);
        }
        self.redraw(si);
    }

    pub(crate) fn on_press(&mut self, si: usize) -> Outcome {
        self.end_scroll();
        // The second press on ✕ must still find the warning the first raised.
        let again = self.discard_armed == Some(Exit::Button)
            && self
                .cursor
                .is_some_and(|(s, p)| s == si && self.button_at(si, p) == Some(Button::Cancel));
        let armed = again || self.disarm();
        self.armed = None;
        let Some((_, p)) = self.cursor.filter(|(s, _)| *s == si) else {
            return Outcome::Continue;
        };
        self.pressed = true;
        self.finish_typing();
        if let Some(button) = self.button_at(si, p) {
            self.armed = Some(button);
            self.redraw(si);
            return Outcome::Continue;
        }
        // The gaps and padding of the toolbar swallow the press too.
        if self.over_toolbar(si, p) {
            self.redraw(si);
            return Outcome::Continue;
        }
        // A double-click is two presses close in time and place, the first
        // inside the selection: a click that picked a window and a press
        // that moves or resizes it must not copy.
        let slop = DOUBLE_CLICK_SLOP * self.screens[si].scale;
        let interval = platform::double_click_interval();
        let first = self
            .last_click
            .filter(|&(at, s, first)| s == si && at.elapsed() < interval && within(first, p, slop))
            .map(|(_, _, first)| first);
        self.last_click = Some((Instant::now(), si, p));

        let sel = self.selection.filter(|(s, _)| *s == si).map(|(_, r)| r);
        let edges = sel.map_or_else(Edges::default, |sel| self.edges_at(si, sel, p));
        match sel {
            Some(sel)
                if self.tool.is_none()
                    && sel.contains(p)
                    && first.is_some_and(|first| sel.contains(first)) =>
            {
                return self.click(Button::Copy);
            }
            // Edges win over a tool, so the crop stays adjustable while marking up.
            Some(sel) if edges.any() => self.drag = Drag::Resizing { from: sel, edges },
            Some(sel) if sel.contains(p) => match self.tool {
                Some(tool) => self.begin_annotation(si, tool, p),
                None => {
                    self.drag = Drag::Moving {
                        grab: (p.0 - sel.x, p.1 - sel.y),
                        from: sel,
                    }
                }
            },
            _ => self.press_outside(si, p, armed),
        }
        self.redraw_all();
        Outcome::Continue
    }

    /// A press away from the selection starts a new one. Markup survives a
    /// stray click: the first press only warns, the second discards it.
    fn press_outside(&mut self, si: usize, p: Px, armed: bool) {
        if !self.annotations.is_empty() {
            if !armed {
                self.discard_armed = Some(Exit::Click);
                return;
            }
            self.clear_selection();
        }
        self.begin_selection(si, p);
    }

    fn begin_selection(&mut self, si: usize, p: Px) {
        self.selection = Some((si, Rect::new(p.0, p.1, 0, 0)));
        self.drag = Drag::Selecting { from: p };
        self.tool = None;
    }

    fn begin_annotation(&mut self, si: usize, tool: Tool, p: Px) {
        // The Text tool on a finished label edits it rather than adding another.
        if tool == Tool::Text
            && let Some((at, label)) = self
                .annotations
                .iter()
                .enumerate()
                .rev()
                .find_map(|(i, a)| a.label_box().filter(|b| b.contains(p)).map(|b| (i, b)))
        {
            self.reopen(si, at, label);
            return;
        }
        let scale = self.screens[si].scale as f32;
        let step = self.annotations.iter().filter(|a| a.is_step()).count() as u32 + 1;
        let shape = Annotation::start(
            tool,
            point(p),
            self.ink(Some(tool)),
            self.size * scale,
            step,
            scale,
        );
        match tool {
            Tool::Step => self.annotations.push(shape),
            Tool::Text => {
                self.current = Some(shape);
                self.typing = Some((si, p));
            }
            _ => {
                self.current = Some(shape);
                self.drag = Drag::Drawing;
            }
        }
    }

    /// Reopens the finished label at `at`, which covers `label`, for typing,
    /// caret at the end of its text.
    fn reopen(&mut self, si: usize, at: usize, label: Rect) {
        let was = self.annotations.lift(at);
        self.typing = Some((si, (label.x, label.y)));
        self.current = Some(was.clone());
        self.reopened = Some(Reopened {
            at,
            was,
            changed: false,
        });
    }

    /// A held toolbar button acts here, if the pointer is still over it.
    pub(crate) fn on_release(&mut self) -> Outcome {
        if let Some(button) = self.armed.take() {
            let over = self
                .cursor
                .is_some_and(|(si, p)| self.button_at(si, p) == Some(button));
            if over {
                return self.click(button);
            }
            self.redraw_all();
            return Outcome::Continue;
        }
        match self.drag {
            Drag::Selecting { from } => {
                if let Some((s, sel)) = &mut self.selection {
                    let screen = &self.screens[*s];
                    // A click rather than a drag picks the window under the
                    // cursor; so does a sliver, which would be too thin to use.
                    if sel.w.max(sel.h) < screen.ui(4.0) || screen.too_thin(*sel) {
                        *sel = screen.snap(from);
                    }
                }
            }
            Drag::Drawing => {
                if let Some(shape) = self.current.take().filter(Annotation::is_visible) {
                    self.annotations.push(shape);
                }
            }
            // A resize that collapsed the selection to a sliver would leave
            // edges too close to grab again, so it reverts.
            Drag::Resizing { from, .. } => {
                if let Some((s, sel)) = &mut self.selection
                    && self.screens[*s].too_thin(*sel)
                {
                    *sel = from;
                }
            }
            _ => {}
        }
        self.drag = Drag::Idle;
        self.redraw_all();
        Outcome::Continue
    }

    pub(crate) fn on_right_click(&mut self) -> Outcome {
        self.end_scroll();
        let armed = self.disarm();
        self.step_back(armed, Exit::RightClick)
    }

    /// What the Esc key does, for callers other than the key handler.
    pub(crate) fn escape(&mut self) -> Outcome {
        self.end_scroll();
        let armed = self.disarm();
        self.step_back(armed, Exit::Escape)
    }

    /// Clears a pending discard warning, returning whether there was one, and
    /// any notice.
    fn disarm(&mut self) -> bool {
        let armed = self.discard_armed.take().is_some();
        if armed | self.notice.take().is_some() {
            self.redraw_all();
        }
        armed
    }

    /// Drops the size readout, which only lasts while the user keeps scrolling.
    fn end_scroll(&mut self) {
        if std::mem::take(&mut self.scrolled) {
            self.redraw_all();
        }
    }

    /// Esc or right-click: undoes one level of state. Esc during a move or
    /// resize cancels only the drag, putting the rectangle back; while the
    /// selection is first being dragged out, it drops that selection. A stroke in
    /// progress is dropped first, leaving the tool on. Otherwise both finish
    /// typing, then leave the tool. With markup drawn they then warn, then
    /// give up (cancel for Esc, clear the selection for right-click), so markup
    /// is never lost to a single stray press; without markup the next one
    /// gives up at once. `armed` says the warning was showing.
    fn step_back(&mut self, armed: bool, exit: Exit) -> Outcome {
        if let (
            Exit::Escape,
            Drag::Moving { from, .. } | Drag::Resizing { from, .. },
            Some((_, sel)),
        ) = (exit, self.drag, &mut self.selection)
        {
            *sel = from;
            self.drag = Drag::Idle;
        } else if matches!(self.drag, Drag::Selecting { .. }) {
            // Dragging out the first selection: Esc drops just that drag.
            self.clear_selection();
        } else if matches!(self.drag, Drag::Drawing) {
            self.current = None;
            self.drag = Drag::Idle;
        } else if self.typing.is_some() {
            self.finish_typing();
        } else if self.annotations.is_empty() {
            match (exit, self.tool, self.selection) {
                (_, Some(_), _) => self.tool = None,
                (Exit::RightClick, None, Some(_)) => self.clear_selection(),
                _ => return Outcome::Cancel,
            }
        } else if self.tool.is_some() {
            self.tool = None;
        } else if !armed {
            self.discard_armed = Some(exit);
        } else if exit == Exit::Escape {
            return Outcome::Cancel;
        } else {
            self.clear_selection();
        }
        self.redraw_all();
        Outcome::Continue
    }

    fn clear_selection(&mut self) {
        self.selection = None;
        self.tool = None;
        self.annotations.clear();
        self.current = None;
        self.drag = Drag::Idle;
    }

    /// Scrolling by `dy` lines changes the stroke or text size.
    pub(crate) fn on_scroll(&mut self, dy: f32) {
        // Trackpads send zero-length scrolls at the start and end of a gesture.
        if dy == 0.0 {
            return;
        }
        self.disarm();
        if self.tool.is_none() && self.typing.is_none() {
            return;
        }
        self.size = (self.size + dy * 0.5).clamp(1.0, 20.0);
        if let (Some((si, _)), Some(text)) = (
            self.selection,
            self.current.as_mut().filter(|_| self.typing.is_some()),
        ) {
            text.set_size(self.size * self.screens[si].scale as f32);
        }
        if self.typing.is_some() {
            self.label_changed();
        }
        self.scrolled = true;
        self.redraw_all();
    }

    /// Whether a held key keeps acting. Nudging, undo and text entry repeat;
    /// every other key fires once, so holding Esc cannot run through the
    /// discard warning.
    fn repeats(&self, key: &Key, command: bool) -> bool {
        match key {
            Key::Named(
                NamedKey::ArrowLeft
                | NamedKey::ArrowRight
                | NamedKey::ArrowUp
                | NamedKey::ArrowDown,
            ) => true,
            Key::Named(NamedKey::Escape | NamedKey::Enter) => false,
            Key::Character(c) if command => c.eq_ignore_ascii_case("z"),
            _ => self.typing.is_some(),
        }
    }

    /// A key press: its logical key, the text it types if any, and whether it
    /// is the OS repeating a held key.
    pub(crate) fn on_key(&mut self, key: &Key, typed: Option<&str>, repeat: bool) -> Outcome {
        // Only ⌘: a ⌃ still held from the ⌃1 that opened the capture must not
        // turn C into a copy.
        let command = self.mods.super_key();
        if repeat && !self.repeats(key, command) {
            return Outcome::Continue;
        }
        self.end_scroll();
        let armed = self.disarm();
        let chord = command && matches!(key, Key::Character(_));
        let paste = self.mods.super_key()
            && matches!(key, Key::Character(c) if c.eq_ignore_ascii_case("v"));
        if self.typing.is_some() && (!chord || paste) {
            match key {
                Key::Named(NamedKey::Escape) => return self.step_back(armed, Exit::Escape),
                Key::Named(NamedKey::Enter) => self.finish_typing(),
                _ if paste => {
                    if let Some(text) = clipboard_text() {
                        self.insert(&text);
                    }
                }
                Key::Named(NamedKey::Backspace) => self.edit_text(pop_grapheme),
                _ => self.insert(typed.unwrap_or_default()),
            }
            self.redraw_all();
            return Outcome::Continue;
        }
        // A ⌘ or ⌃ chord commits the text, then runs as the shortcut it is.
        self.finish_typing();

        match key {
            Key::Named(NamedKey::Escape) => return self.step_back(armed, Exit::Escape),
            // An export mid-drag would act on a rectangle still changing.
            Key::Named(NamedKey::Enter) if self.dragging() => {}
            Key::Named(NamedKey::Enter) => return self.click(Button::Copy),
            Key::Named(
                arrow @ (NamedKey::ArrowLeft
                | NamedKey::ArrowRight
                | NamedKey::ArrowUp
                | NamedKey::ArrowDown),
            ) => {
                let step = if self.mods.shift_key() { 10 } else { 1 };
                let (dx, dy) = match arrow {
                    NamedKey::ArrowLeft => (-step, 0),
                    NamedKey::ArrowRight => (step, 0),
                    NamedKey::ArrowUp => (0, -step),
                    _ => (0, step),
                };
                if let Some((s, sel)) = &mut self.selection {
                    let b = self.screens[*s].bounds;
                    if self.mods.alt_key() {
                        // ⌥ moves the bottom-right edge instead of the whole
                        // selection, down to the least a drag may leave.
                        let least = self.screens[*s].ui(MIN_SIDE);
                        sel.w = (sel.w + dx).min(b.w - sel.x).max(least);
                        sel.h = (sel.h + dy).min(b.h - sel.y).max(least);
                    } else {
                        sel.x = (sel.x + dx).clamp(0, b.w - sel.w);
                        sel.y = (sel.y + dy).clamp(0, b.h - sel.h);
                    }
                }
                self.redraw_all();
            }
            Key::Character(c) => match (command, c.to_lowercase().as_str()) {
                (true, "c" | "s" | "2") | (false, "p") if self.dragging() => {}
                (false, "t") if self.mods.shift_key() && self.dragging() => {}
                (true, "c") => return self.click(Button::Copy),
                (true, "s") => return self.click(Button::Save),
                // ⇧⌘Z is the macOS redo chord.
                (true, "z") => self.step_history(self.mods.shift_key()),
                (true, "2") | (false, "p") => return self.pin(),
                (false, "c") => return self.copy_color(self.mods.shift_key()),
                // ⇧T reads text; plain T stays the Text tool.
                (false, "t") if self.mods.shift_key() => return self.recognise_text(),
                (false, "l") => self.select_last_area(),
                (false, key) => {
                    if let Some(slot) = palette_index(key) {
                        // Like a tool key, it acts on the window under the cursor.
                        self.select_under_cursor();
                        self.color = Some(slot);
                        self.redraw_all();
                    } else if let Some(tool) = Tool::from_key(key) {
                        return self.click(Button::Tool(tool));
                    }
                }
                _ => {}
            },
            _ => {}
        }
        Outcome::Continue
    }

    /// Whether a mouse button is held on a drag, so the rectangle is changing.
    fn dragging(&self) -> bool {
        !matches!(self.drag, Drag::Idle)
    }

    /// Text an input method composed.
    pub(crate) fn on_commit(&mut self, text: &str) {
        if self.typing.is_some() {
            self.insert(text);
            self.redraw_all();
        }
    }

    fn edit_text(&mut self, edit: impl FnOnce(&mut String)) {
        if let Some(text) = &mut self.current {
            text.edit_text(edit);
        }
        self.label_changed();
    }

    /// The label being typed changed in text or size: a reopened one now needs
    /// recording, and the label must still fit the selection.
    fn label_changed(&mut self) {
        if let Some(reopened) = &mut self.reopened {
            reopened.changed = true;
        }
        self.fit_label();
    }

    /// Slides the label being typed left from where the user placed it, as far
    /// as the selection's left edge, so it does not run past the right edge.
    fn fit_label(&mut self) {
        let (Some((_, (x, _))), Some((_, sel)), Some(label)) =
            (self.typing, self.selection, &mut self.current)
        else {
            return;
        };
        if let Some(covered) = label.label_box() {
            label.move_label_to(x.min(sel.right() - covered.w).max(sel.x));
        }
    }

    /// Types `text` into the label, without control characters.
    fn insert(&mut self, text: &str) {
        let typed: String = text.chars().filter(|c| !c.is_control()).collect();
        if !typed.is_empty() {
            self.edit_text(|s| s.push_str(&typed));
        }
    }

    fn click(&mut self, button: Button) -> Outcome {
        self.finish_typing();
        let export = |overlay: &Self, wrap: fn(RgbaImage) -> Export| {
            overlay
                .image()
                .map_or(Outcome::Continue, |image| Outcome::Done(wrap(image)))
        };
        match button {
            Button::Tool(tool) => {
                self.select_under_cursor();
                if self.selection.is_some() {
                    self.tool = (self.tool != Some(tool)).then_some(tool);
                }
            }
            Button::Color => {
                self.color = Some((self.ink_index(self.tool) + 1) % PALETTE.len());
            }
            Button::Undo => self.step_history(false),
            Button::Pin => return self.pin(),
            Button::CopyText => return self.recognise_text(),
            Button::Save | Button::Copy => {
                self.select_under_cursor();
                let wrap = if button == Button::Save {
                    Export::Save
                } else {
                    Export::Copy
                };
                return export(self, wrap);
            }
            // Right beside Copy, so markup gets the same warning as Esc.
            Button::Cancel if self.has_markup() && self.discard_armed != Some(Exit::Button) => {
                self.discard_armed = Some(Exit::Button);
            }
            Button::Cancel => return Outcome::Cancel,
        }
        self.redraw_all();
        Outcome::Continue
    }

    /// Undoes the newest annotation, or redoes the one undone last. With
    /// nothing to move it says so in the label's slot.
    fn step_history(&mut self, redo: bool) {
        let moved = if redo {
            self.annotations.redo()
        } else {
            self.annotations.undo()
        };
        if !moved {
            self.notify(if redo {
                "Nothing to redo"
            } else {
                "Nothing to undo"
            });
        }
        self.redraw_all();
    }

    /// Shows `text` in the size label's slot until the next input or until
    /// the pointer moves [`NOTICE_REACH`] from where it is now.
    fn notify(&mut self, text: &'static str) {
        self.notice = Some(Notice {
            text,
            from: self.cursor,
        });
    }

    /// With nothing selected, selects the window under the cursor, as a click
    /// there would, so a tool or export key has something to act on.
    fn select_under_cursor(&mut self) {
        if self.selection.is_none()
            && let Some((si, p)) = self.cursor
        {
            self.select(si, self.screens[si].snap(p));
        }
    }

    /// Pins the selection, or the colour under the cursor when nothing is selected.
    pub(crate) fn pin(&mut self) -> Outcome {
        self.finish_typing();
        if let Some((si, sel)) = self.selection {
            let screen = &self.screens[si];
            let (at, scale) = (screen.to_global((sel.x, sel.y)), screen.scale);
            return self.image().map_or(Outcome::Continue, |image| {
                Outcome::Done(Export::Pin { image, at, scale })
            });
        }
        let Some((si, p)) = self.loupe() else {
            return Outcome::Continue;
        };
        let screen = &self.screens[si];
        Outcome::Done(Export::PinColor {
            color: screen.pixel(p),
            at: screen.to_global(p),
            scale: screen.scale,
        })
    }

    /// Recognises the text in the selection, or in the window under the cursor
    /// when nothing is selected.
    fn recognise_text(&self) -> Outcome {
        let target = self
            .selection
            .or_else(|| self.cursor.map(|(si, p)| (si, self.screens[si].snap(p))));
        target
            .and_then(|target| self.image_of(target))
            .map_or(Outcome::Continue, |image| {
                Outcome::Done(Export::RecogniseText(image))
            })
    }

    /// Selects the whole screen under the cursor.
    pub(crate) fn select_screen(&mut self) {
        let si = self.cursor.map_or(0, |(si, _)| si);
        self.select(si, self.screens[si].bounds);
    }

    /// Selects the previous capture's area on whichever screen holds its centre.
    fn select_last_area(&mut self) {
        let Some(area) = self.last_area else {
            return;
        };
        if self.has_markup() {
            self.notify("Clear the markup to reselect");
            self.redraw_all();
            return;
        }
        let centre = (area.x + area.width / 2.0, area.y + area.height / 2.0);
        let found = self.screens.iter().enumerate().find_map(|(si, s)| {
            s.bounds
                .contains(s.local(centre))
                .then(|| (si, frame_to_px(area, s.origin, s.scale).intersect(s.bounds)))
        });
        match found {
            Some((si, rect)) => self.select(si, rect),
            None => {
                self.notify("Last area isn't on a connected screen");
                self.redraw_all();
            }
        }
    }

    /// Replaces the selection, unless annotations are already drawn against it.
    fn select(&mut self, si: usize, rect: Rect) {
        if rect.is_empty() || !self.annotations.is_empty() || self.current.is_some() {
            return;
        }
        self.selection = Some((si, rect));
        self.tool = None;
        self.drag = Drag::Idle;
        self.redraw_all();
    }

    /// The selection in global desktop points.
    fn area(&self) -> Option<Frame> {
        let (si, sel) = self.selection.filter(|(_, r)| !r.is_empty())?;
        Some(self.screens[si].to_frame(sel))
    }

    /// Copies the colour under the loupe, so only while the loupe shows it.
    /// Elsewhere it copies nothing and says how to get the loupe back. With
    /// markup drawn it copies nothing either, since closing would lose it.
    fn copy_color(&mut self, as_rgb: bool) -> Outcome {
        if self.has_markup() {
            self.notify("Copy the markup first, or clear it to pick a colour");
            self.redraw_all();
            return Outcome::Continue;
        }
        let Some((si, p)) = self.loupe() else {
            if self.selection.is_some() {
                self.notify(if self.tool.is_some() {
                    "Esc leaves the tool, then pick a colour"
                } else {
                    "Move outside the selection to pick a colour"
                });
                self.redraw_all();
            }
            return Outcome::Continue;
        };
        let color = self.screens[si].pixel(p);
        let text = if as_rgb {
            gfx::rgb_string(color)
        } else {
            gfx::hex(color)
        };
        Outcome::Done(Export::CopyColor { text, color })
    }

    /// Whether there is anything to lose: annotations drawn, or text typed.
    fn has_markup(&self) -> bool {
        !self.annotations.is_empty() || self.current.as_ref().is_some_and(Annotation::is_visible)
    }

    /// Commits the label being typed. A reopened one is one undo step, back to
    /// the old text; if nothing changed it just goes back, and if it was
    /// emptied it is deleted.
    fn finish_typing(&mut self) {
        if self.typing.take().is_none() {
            return;
        }
        let text = self.current.take().filter(Annotation::is_visible);
        match (self.reopened.take(), text) {
            (None, Some(text)) => self.annotations.push(text),
            (Some(r), edited) if r.changed => self.annotations.amend(r.at, edited, r.was),
            (Some(r), _) => self.annotations.put_back(r.at, r.was),
            (None, None) => {}
        }
    }

    /// The selection with its annotations, as it will be exported.
    fn image(&self) -> Option<RgbaImage> {
        self.image_of(self.selection?)
    }

    fn image_of(&self, (si, rect): (usize, Rect)) -> Option<RgbaImage> {
        if rect.is_empty() {
            return None;
        }
        let pixmap = self.render_selection(si, rect)?;
        RgbaImage::from_raw(pixmap.width(), pixmap.height(), pixmap.take())
    }

    /// The selection as it is exported, rendered from scratch (never from the
    /// paint cache): the screen's pixels, the annotations, and the shape in
    /// progress.
    fn render_selection(&self, si: usize, sel: Rect) -> Option<Pixmap> {
        let mut pixmap = fit(None, sel)?;
        compose_crop(&self.screens[si], &self.annotations, sel, &mut pixmap);
        if let Some(shape) = &self.current {
            shape.draw(&mut pixmap, point((sel.x, sel.y)), false);
        }
        Some(pixmap)
    }

    /// Draws the selection with its markup into `canvas`. The committed shapes
    /// are composed once per selection and revision and kept in the cache; a
    /// frame only adds the shape in progress, on a reused scratch. The result
    /// matches [`Scene::render_selection`] apart from the typing caret.
    fn paint_markup(&self, si: usize, sel: Rect, canvas: &mut Canvas) {
        let mut cache = self.crop.borrow_mut();
        let key = (si, sel, self.annotations.revision);
        let crop = match cache.crop.take() {
            Some((cached, pixmap)) if cached == key => pixmap,
            stale => {
                // A moved selection keeps its size, so the allocation is reused.
                let Some(mut pixmap) = fit(stale.map(|(_, p)| p), sel) else {
                    return;
                };
                compose_crop(&self.screens[si], &self.annotations, sel, &mut pixmap);
                pixmap
            }
        };
        let at = (sel.x, sel.y);
        match &self.current {
            Some(shape) => {
                if let Some(mut scratch) = fit(cache.scratch.take(), sel) {
                    scratch.data_mut().copy_from_slice(crop.data());
                    shape.draw(&mut scratch, point(at), self.typing.is_some());
                    blit_pixmap(canvas, &scratch, at);
                    cache.scratch = Some(scratch);
                }
            }
            None => {
                blit_pixmap(canvas, &crop, at);
                cache.scratch = None;
            }
        }
        cache.crop = Some((key, crop));
    }

    fn redraw(&mut self, si: usize) {
        self.dirty[si] = true;
    }

    fn redraw_all(&mut self) {
        self.dirty.fill(true);
    }

    /// Which edges of `sel` the point grabs. The grab zone is 6 pt wide, but
    /// at most a third of the side, so a tiny selection keeps a middle to move,
    /// and never under [`MIN_GRAB`] so its edges can still be hit.
    fn edges_at(&self, si: usize, sel: Rect, (x, y): Px) -> Edges {
        let reach = self.screens[si].ui(6.0);
        let tol = |side: i32| reach.min(side / 3).max(MIN_GRAB);
        let (tol_x, tol_y) = (tol(sel.w), tol(sel.h));
        let near = |a: i32, b: i32, tol: i32| (a - b).abs() <= tol;
        let in_x = x >= sel.x - tol_x && x <= sel.right() + tol_x;
        let in_y = y >= sel.y - tol_y && y <= sel.bottom() + tol_y;
        Edges {
            left: in_y && near(x, sel.x, tol_x),
            right: in_y && near(x, sel.right(), tol_x),
            top: in_x && near(y, sel.y, tol_y),
            bottom: in_x && near(y, sel.bottom(), tol_y),
        }
    }

    pub(crate) fn cursor_icon(&self, si: usize, p: Px) -> CursorIcon {
        if self.button_at(si, p).is_some() {
            return CursorIcon::Pointer;
        }
        if self.over_toolbar(si, p) {
            return CursorIcon::Default;
        }
        match self.selection {
            Some((s, sel)) if s == si && matches!(self.drag, Drag::Idle) => {
                let edges = self.edges_at(si, sel, p);
                if edges.any() {
                    edges.cursor()
                } else if sel.contains(p) {
                    match self.tool {
                        Some(Tool::Text) => CursorIcon::Text,
                        Some(_) => CursorIcon::Crosshair,
                        None => CursorIcon::Move,
                    }
                } else {
                    CursorIcon::Crosshair
                }
            }
            _ => CursorIcon::Crosshair,
        }
    }

    /// The text of the size label: the pending discard warning, else a notice,
    /// else the stroke or text size while scrolling it, else how to finish a
    /// label being typed, else the selection's size.
    fn label(&self, sel: Rect) -> String {
        if let Some(exit) = self.discard_armed {
            exit.warning().to_string()
        } else if let Some(notice) = self.notice {
            notice.text.to_string()
        } else if self.scrolled {
            let (what, points) = if self.tool == Some(Tool::Text) {
                ("Text", annotate::text_points(self.size))
            } else {
                ("Stroke", self.size)
            };
            let size = format!("{points:.1}");
            format!("{what} {} pt", size.strip_suffix(".0").unwrap_or(&size))
        } else if self.typing.is_some() {
            "Return to finish the label".to_string()
        } else {
            format!("{} × {}", sel.w, sel.h)
        }
    }

    fn toolbar(&self, si: usize) -> Vec<(Button, Rect)> {
        match self.selection {
            Some((s, sel))
                if s == si
                    && !sel.is_empty()
                    && matches!(self.drag, Drag::Idle | Drag::Drawing) =>
            {
                let screen = &self.screens[si];
                toolbar::layout(sel, screen.bounds, screen.scale as f32)
            }
            _ => Vec::new(),
        }
    }

    fn button_at(&self, si: usize, p: Px) -> Option<Button> {
        self.toolbar(si)
            .into_iter()
            .find(|(_, r)| r.contains(p))
            .map(|(b, _)| b)
    }

    /// Whether `p` is on the toolbar's panel, buttons or not.
    fn over_toolbar(&self, si: usize, p: Px) -> bool {
        let scale = self.screens[si].scale as f32;
        toolbar::panel(&self.toolbar(si), scale).is_some_and(|panel| panel.contains(p))
    }

    /// Whether `p` is on the toolbar or in the gap around it, where the loupe
    /// would cover the toolbar as the pointer heads for it.
    fn near_toolbar(&self, si: usize, p: Px) -> bool {
        let scale = self.screens[si].scale as f32;
        toolbar::panel(&self.toolbar(si), scale)
            .is_some_and(|panel| panel.inset(-toolbar::gap_from_selection(scale)).contains(p))
    }

    /// Where the loupe is showing: under the cursor while no tool is active,
    /// except on or next to the toolbar or inside an idle selection.
    fn loupe(&self) -> Option<(usize, Px)> {
        let (si, p) = self.cursor?;
        let hovering = match self.selection {
            None => true,
            Some((s, sel)) => match self.drag {
                Drag::Selecting { .. } | Drag::Resizing { .. } => true,
                Drag::Idle => s != si || !sel.contains(p),
                Drag::Moving { .. } | Drag::Drawing => false,
            },
        };
        (self.tool.is_none() && hovering && !self.near_toolbar(si, p)).then_some((si, p))
    }

    /// The palette slot `tool` draws with: the user's pick, else yellow for
    /// the highlighter and red for the rest.
    fn ink_index(&self, tool: Option<Tool>) -> usize {
        self.color
            .unwrap_or(if tool == Some(Tool::Marker) { 1 } else { 0 })
    }

    fn ink(&self, tool: Option<Tool>) -> u32 {
        PALETTE[self.ink_index(tool)]
    }

    /// Paints screen `si` into `buffer`, which must match its size. Returns
    /// false, painting nothing, when it does not.
    pub(crate) fn paint(&self, si: usize, buffer: &mut [u32]) -> bool {
        let selection = self.selection.filter(|(s, _)| *s == si).map(|(_, r)| r);
        let cursor = self.cursor.filter(|(s, _)| *s == si).map(|(_, p)| p);
        let hover = match (self.selection, cursor) {
            (None, Some(p)) => Some(self.screens[si].snap(p)),
            _ => None,
        };
        let marked_up = !self.annotations.is_empty() || self.current.is_some();
        if !marked_up {
            *self.crop.borrow_mut() = CropCache::default();
        }
        let toolbar = self.toolbar(si);
        let show_handles = !matches!(self.drag, Drag::Drawing);
        let loupe = self.loupe().filter(|(s, _)| *s == si).map(|(_, p)| p);
        let show_hint = !self.pressed && self.selection.is_none() && cursor.is_some();

        let screen = &self.screens[si];
        let (w, h, scale) = (screen.bounds.w, screen.bounds.h, screen.scale as f32);
        let ui = |points: f32| (points * scale).round() as i32;
        if buffer.len() != screen.pixels.len() {
            return false;
        }
        let bright = selection.or(hover);
        compose_base(buffer, &screen.pixels, w, bright);
        let mut canvas = Canvas { px: buffer, w, h };

        if let Some(sel) = selection.filter(|_| marked_up) {
            self.paint_markup(si, sel, &mut canvas);
        }
        if let Some(r) = bright {
            // A dark line outside the accent one, so the edge reads on blue content.
            let edge = ui(1.0).max(1);
            canvas.outline(r.inset(-edge), edge, PANEL);
            canvas.outline(r, edge, ACCENT);
        }
        if let Some(sel) = selection.filter(|r| !r.is_empty()) {
            let bar = toolbar::panel(&toolbar, scale);
            draw_label(&mut canvas, &self.label(sel), sel, bar, screen.top(), scale);
            if show_handles {
                draw_handles(&mut canvas, sel, scale);
            }
            // While a button is held only it lights up, so sliding off shows the abort.
            let hover = cursor.filter(|&p| {
                self.armed
                    .is_none_or(|held| toolbar.iter().any(|&(b, r)| b == held && r.contains(p)))
            });
            let look = Look {
                cursor: hover,
                tool: self.tool,
                color: self.ink(self.tool),
                sel,
                can_undo: self.has_markup(),
            };
            toolbar::draw(&mut canvas, &toolbar, &screen.icons, &look, scale);
        }
        // The size label carries a warning or notice on the selection's
        // screen; elsewhere (another monitor, or no selection yet) a pill under
        // the cursor does, in place of the idle hint.
        let message = self
            .discard_armed
            .map(Exit::warning)
            .or(self.notice.map(|notice| notice.text))
            .filter(|_| cursor.is_some() && self.selection.is_none_or(|(s, _)| s != si));
        if let Some(text) = message {
            draw_warning(&mut canvas, text, screen.pill_anchor(), scale);
        } else if show_hint {
            draw_hint(
                &mut canvas,
                self.last_area.is_some(),
                screen.pill_anchor(),
                scale,
            );
        }
        if let Some(p) = loupe {
            draw_magnifier(&mut canvas, &screen.pixels, p, scale, screen.loupe_cols);
        }
        true
    }
}

/// A global frame in a monitor's pixels, given the monitor's origin and backing scale.
fn frame_to_px(f: Frame, origin: (f64, f64), scale: f64) -> Rect {
    let px = |v: f64| (v * scale).round() as i32;
    Rect::new(
        px(f.x - origin.0),
        px(f.y - origin.1),
        px(f.width),
        px(f.height),
    )
}

fn point((x, y): Px) -> Point {
    Point::from_xy(x as f32, y as f32)
}

/// The clipboard's text on one line. The clipboard is opened only to paste.
fn clipboard_text() -> Option<String> {
    let text = arboard::Clipboard::new().ok()?.get_text().ok()?;
    Some(text.lines().collect::<Vec<_>>().join(" "))
}

/// Whether black reads better than white over `c`.
fn is_light(c: u32) -> bool {
    let [r, g, b] = gfx::channels(c).map(u32::from);
    (2126 * r + 7152 * g + 722 * b) / 10_000 > 128
}

/// Copies the screenshot into the frame, dimming everything outside `bright`.
fn compose_base(out: &mut [u32], pixels: &[u32], w: i32, bright: Option<Rect>) {
    let w = w as usize;
    for (y, (dst, src)) in out
        .chunks_exact_mut(w)
        .zip(pixels.chunks_exact(w))
        .enumerate()
    {
        let (lit_from, lit_to) = match bright {
            Some(r) if (r.y..r.bottom()).contains(&(y as i32)) => {
                (r.x as usize, r.right() as usize)
            }
            _ => (0, 0),
        };
        for (x, (d, &s)) in dst.iter_mut().zip(src).enumerate() {
            *d = if (lit_from..lit_to).contains(&x) {
                s
            } else {
                gfx::darken(s)
            };
        }
    }
}

/// Whether a scale factor an event reports is a different display from the one
/// the screenshot was taken at, rather than the same one restated.
fn scale_differs(reported: f64, captured: f64) -> bool {
    (reported - captured).abs() > 0.01
}

/// Whether `c` joins the character before it into one the user sees: a
/// combining mark, a variation selector, a skin-tone modifier or the joiner
/// of an emoji sequence.
fn is_extender(c: char) -> bool {
    matches!(
        c,
        '\u{0300}'..='\u{036F}'   // combining diacritics
            | '\u{1AB0}'..='\u{1AFF}'
            | '\u{1DC0}'..='\u{1DFF}'
            | '\u{20D0}'..='\u{20FF}'
            | '\u{FE00}'..='\u{FE0F}' // variation selectors
            | '\u{FE20}'..='\u{FE2F}'
            | '\u{1F3FB}'..='\u{1F3FF}' // skin tones
            | ZERO_WIDTH_JOINER
    )
}

const ZERO_WIDTH_JOINER: char = '\u{200D}';

/// Removes the last character as the user sees it: the base character with the
/// marks that follow it, and for a joined emoji, each part back through its joiner.
fn pop_grapheme(text: &mut String) {
    loop {
        while text.pop().is_some_and(is_extender) {}
        if !text.ends_with(ZERO_WIDTH_JOINER) {
            return;
        }
    }
}

/// The diameter of a selection handle with its outer ring, in pixels.
fn handle_outer(scale: f32) -> i32 {
    let ring = ((1.0 * scale).round() as i32).max(1);
    (8.0 * scale).round() as i32 + 2 * (ring + 1)
}

/// A small chrome label on the selection: above its top-left corner, clear of
/// the corner handle's disc, or just inside it when that spot is off the
/// screen or under the toolbar. Inside, it sits past the corner handle and
/// below `top`, the bottom of the menu bar.
fn draw_label(
    canvas: &mut Canvas,
    text: &str,
    sel: Rect,
    toolbar: Option<Rect>,
    top: i32,
    scale: f32,
) {
    let ui = |points: f32| (points * scale).round() as i32;
    let (w, h) = gfx::chip_size(text, scale);
    // The toolbar's distance from the selection, so both clear the handles alike.
    let above = Rect::new(
        sel.x.clamp(0, (canvas.w - w).max(0)),
        sel.y - h - toolbar::gap_from_selection(scale),
        w,
        h,
    );
    let clear = above.y >= 0 && toolbar.is_none_or(|bar| bar.intersect(above).is_empty());
    let at = if clear {
        above
    } else {
        // The handle is kept `outer / 2` inside the screen, so a whole-screen
        // selection's handle sits further in than its corner.
        let outer = handle_outer(scale);
        Rect::new(
            sel.x.max(outer / 2) + outer / 2 + ui(4.0),
            (sel.y + ui(8.0)).max(top + ui(6.0)),
            w,
            h,
        )
    };
    canvas.chip((at.x, at.y), text, scale);
}

/// White discs with an accent ring and a faint dark outer ring, which keeps
/// them visible on white and on blue content alike: the four corners, plus
/// the middle of each side long enough to fit five discs. Centres stay far
/// enough inside the screen that no disc is cut off.
fn draw_handles(canvas: &mut Canvas, sel: Rect, scale: f32) {
    let ring = ((1.0 * scale).round() as i32).max(1);
    let disc = (8.0 * scale).round() as i32;
    let outer = handle_outer(scale);
    let (cx, cy) = (sel.x + sel.w / 2, sel.y + sel.h / 2);
    let mut spots = vec![
        (sel.x, sel.y),
        (sel.right(), sel.y),
        (sel.x, sel.bottom()),
        (sel.right(), sel.bottom()),
    ];
    if sel.w >= 5 * outer {
        spots.extend([(cx, sel.y), (cx, sel.bottom())]);
    }
    if sel.h >= 5 * outer {
        spots.extend([(sel.x, cy), (sel.right(), cy)]);
    }
    let inside = |v: i32, bound: i32| v.clamp(outer / 2, (bound - outer / 2).max(outer / 2));
    for (x, y) in spots {
        let (x, y) = (inside(x, canvas.w), inside(y, canvas.h));
        for (d, color) in [(outer, PANEL), (disc + 2 * ring, ACCENT), (disc, WHITE)] {
            canvas.round(Rect::new(x - d / 2, y - d / 2, d, d), d as f32, color);
        }
    }
}

/// A rounded chrome pill `w` wide, centred on `anchor.0` with its bottom edge
/// at `anchor.1` (see [`Screen::pill_anchor`]).
fn draw_pill(canvas: &mut Canvas, w: i32, (centre, floor): Px, scale: f32) -> Rect {
    let ui = |points: f32| (points * scale).round() as i32;
    let h = ui(gfx::PILL_HEIGHT);
    let pill = Rect::new((centre - w / 2).max(0), floor - h, w, h);
    canvas.panel(pill, h as f32 / 2.0, ui(1.0).max(1));
    pill
}

/// A line of plain text in a pill.
fn draw_warning(canvas: &mut Canvas, text: &str, anchor: Px, scale: f32) {
    let px = gfx::PILL_TEXT * scale;
    let pad = (16.0 * scale).round() as i32;
    let pill = draw_pill(canvas, gfx::text_width(text, px) + 2 * pad, anchor, scale);
    let top = gfx::centered_top(pill.y, pill.h, px);
    canvas.text(text, px, pill.x + pad, top, WHITE);
}

/// The idle prompt, shown until the first press: what can be done.
fn draw_hint(canvas: &mut Canvas, last_area: bool, anchor: Px, scale: f32) {
    let ui = |points: f32| (points * scale).round() as i32;
    let mut items = vec![("Click", "a window or drag")];
    if last_area {
        items.push(("L", "last area"));
    }
    items.extend([
        ("C", "copy colour"),
        ("P", "pin colour"),
        ("⇧T", "copy text"),
        ("Esc", "or right-click back"),
    ]);

    let px = gfx::PILL_TEXT * scale;
    let pad = ui(16.0);
    let (space, divider) = (gfx::text_width(" ", px), gfx::text_width("  ·  ", px));
    let key_w = |key| gfx::weighted_width(key, Weight::Bold, px);
    let items_w: i32 = items
        .iter()
        .map(|&(key, label)| key_w(key) + space + gfx::text_width(label, px))
        .sum();
    let w = items_w + divider * (items.len() as i32 - 1) + 2 * pad;
    let pill = draw_pill(canvas, w, anchor, scale);

    let top = gfx::centered_top(pill.y, pill.h, px);
    let mut x = pill.x + pad;
    for (i, (key, label)) in items.into_iter().enumerate() {
        if i > 0 {
            canvas.text("  ·  ", px, x, top, HINT);
            x += divider;
        }
        canvas.weighted(key, Weight::Bold, px, x, top, WHITE);
        x += key_w(key) + space;
        canvas.text(label, px, x, top, HINT);
        x += gfx::text_width(label, px);
    }
}

/// The loupe's measurements in points. Its frame width is derived from these
/// and the widest values it can show (see [`loupe_cols`]).
const LOUPE_ROWS: i32 = 17;
const LOUPE_CELL: f32 = 7.0;
/// The gap between the panel's edge and the grid, which is also the grid's
/// side and top margin: the panel's 10 pt rounding less this is the grid's.
/// The text rows share it, less the grid's white edge, so the swatch's ring
/// and the coordinates line up with the grid's sides.
const LOUPE_PAD: f32 = 4.0;
const LOUPE_RADIUS: f32 = 6.0;
/// The colour swatch and its gap to the hex value.
const LOUPE_SWATCH: f32 = 12.0;
const LOUPE_SWATCH_GAP: f32 = 6.0;
/// Between a value and the key label that copies it.
const LOUPE_KEY_GAP: f32 = 4.0;
/// The least clear space between the hex row's key label and the coordinates.
const LOUPE_COORDS_GAP: f32 = 12.0;
const LOUPE_TEXT: f32 = 11.0;
const LOUPE_SMALL: f32 = 10.0;
const LOUPE_KEYS: [&str; 2] = ["C", "⇧C"];

/// How many columns of pixels the loupe shows at `scale`. The frame is sized
/// once from the widest values it can ever hold, so it keeps one width as the
/// cursor moves, and the grid fills it edge to edge: whole cells, an odd count
/// so one stays at the centre.
fn loupe_cols(scale: f32) -> i32 {
    let ui = |points: f32| (points * scale).round() as i32;
    let (text, small) = (LOUPE_TEXT * scale, LOUPE_SMALL * scale);
    let widest = |alphabet: &str, px: f32| {
        alphabet
            .chars()
            .max_by_key(|c| gfx::text_width(&c.to_string(), px))
            .unwrap_or('8')
    };
    let (hex_digit, d, s) = (
        widest("0123456789ABCDEF", text),
        widest("0123456789", text),
        widest("0123456789", small),
    );
    let hex = format!("#{}", hex_digit.to_string().repeat(6));
    let rgb = format!("rgb({d}{d}{d}, {d}{d}{d}, {d}{d}{d})");
    let coords = format!("{s}{s}{s}{s}, {s}{s}{s}{s}");

    let key = |i: usize| gfx::text_width(LOUPE_KEYS[i], small) + ui(LOUPE_KEY_GAP);
    let hex_row = ui(LOUPE_SWATCH + LOUPE_SWATCH_GAP)
        + gfx::text_width(&hex, text)
        + key(0)
        + ui(LOUPE_COORDS_GAP)
        + gfx::text_width(&coords, small);
    let rgb_row = gfx::text_width(&rgb, text) + key(1);
    let edge = ui(1.0).max(1);
    let wanted = hex_row.max(rgb_row) + 2 * edge;
    let cell = ui(LOUPE_CELL);
    ((wanted + cell - 1) / cell) | 1
}

/// A pixel loupe beside the cursor with its coordinates and colour. The grid
/// fills a dark rounded frame of fixed width, its corners concentric with the
/// frame's and its white edge reading on white content, and the crosshair is
/// edged in black or white per cell, so it reads on dark, light and blue
/// content alike. `cols` is [`loupe_cols`].
fn draw_magnifier(canvas: &mut Canvas, pixels: &[u32], (cx, cy): Px, scale: f32, cols: i32) {
    let ui = |points: f32| (points * scale).round() as i32;
    let (cell, pad, edge) = (ui(LOUPE_CELL), ui(LOUPE_PAD), ui(1.0).max(1));
    let (width, height) = (cols * cell, LOUPE_ROWS * cell);
    let (w, h) = (canvas.w, canvas.h);
    let at = |x: i32, y: i32| {
        if x >= 0 && y >= 0 && x < w && y < h {
            pixels[(y * w + x) as usize]
        } else {
            0
        }
    };
    let color = at(cx, cy);
    let (hex, rgb_text) = (gfx::hex(color), gfx::rgb_string(color));
    let coords = format!("{cx}, {cy}");
    // The text rows start and end `edge` inside the grid, which puts the
    // swatch's outer ring on the grid's white edge.
    let (margin, row_h) = (pad + edge, ui(14.0));
    let (px, small) = (LOUPE_TEXT * scale, LOUPE_SMALL * scale);

    let frame_w = width + 2 * pad;
    let frame_h = pad + height + ui(44.0);
    let gap = ui(22.0);
    let mut x = cx + gap;
    let mut y = cy + gap;
    if x + frame_w > w {
        x = cx - gap - frame_w;
    }
    if y + frame_h > h {
        y = cy - gap - frame_h;
    }
    let frame = Rect::new(x, y, frame_w, frame_h);
    canvas.shadow(frame, ui(10.0) as f32, scale);
    canvas.panel(frame, ui(10.0) as f32, edge);

    let grid = Rect::new(x + pad, y + pad, width, height);
    let radius = ui(LOUPE_RADIUS);
    // The white edge, as a plate under the grid so it follows the rounded corners.
    canvas.round(grid.inset(-edge), (radius + edge) as f32, WHITE);
    let cell_at =
        |col: i32, row: i32| Rect::new(grid.x + col * cell, grid.y + row * cell, cell, cell);
    let sample = |col: i32, row: i32| at(cx + col - cols / 2, cy + row - LOUPE_ROWS / 2);
    // A faint line under and beside each cell, so flat colour still reads as a grid.
    for row in 0..LOUPE_ROWS {
        for col in 0..cols {
            let (r, color) = (cell_at(col, row), sample(col, row));
            let line = if is_light(color) { 0 } else { WHITE };
            canvas.fill(r, color);
            canvas.tint(Rect::new(r.right() - 1, r.y, 1, cell), line, 28);
            canvas.tint(Rect::new(r.x, r.bottom() - 1, cell, 1), line, 28);
        }
    }
    // The crosshair: a tint, with a 1 px line along both sides of each cell
    // in whichever of black and white contrasts with that cell.
    let (mid_col, mid_row) = (cols / 2, LOUPE_ROWS / 2);
    let along_row = (0..cols)
        .filter(|&col| col != mid_col)
        .map(|col| (col, mid_row, true));
    let along_col = (0..LOUPE_ROWS)
        .filter(|&row| row != mid_row)
        .map(|row| (mid_col, row, false));
    for (col, row, along_x) in along_row.chain(along_col) {
        let r = cell_at(col, row);
        let line = if is_light(sample(col, row)) { 0 } else { WHITE };
        canvas.tint(r, ACCENT, 110);
        let (a, b) = if along_x {
            (
                Rect::new(r.x, r.y, cell, 1),
                Rect::new(r.x, r.bottom() - 1, cell, 1),
            )
        } else {
            (
                Rect::new(r.x, r.y, 1, cell),
                Rect::new(r.right() - 1, r.y, 1, cell),
            )
        };
        canvas.fill(a, line);
        canvas.fill(b, line);
    }
    let centre = cell_at(mid_col, mid_row);
    canvas.outline(centre.inset(-edge), edge, PANEL);
    canvas.outline(centre, edge, WHITE);
    round_corners(canvas, grid, radius, edge);

    let (hex_row, rgb_row) = (grid.bottom() + ui(6.0), grid.bottom() + ui(24.0));
    // Two rings, a dark one against the colour and a light one outside it, so
    // a colour near the panel's own still reads as a chip.
    let swatch = Rect::new(
        x + margin,
        hex_row + ui(1.0),
        ui(LOUPE_SWATCH),
        ui(LOUPE_SWATCH),
    );
    let inner = swatch.inset(-edge);
    let outer = inner.inset(-edge);
    canvas.round(outer, ui(4.0) as f32, WHITE);
    canvas.round(inner, ui(3.0) as f32, rgb(0, 0, 0));
    canvas.round(swatch, ui(2.0) as f32, color);
    let hex_x = x + margin + ui(LOUPE_SWATCH + LOUPE_SWATCH_GAP);
    let rgb_x = x + margin;
    canvas.text(
        &hex,
        px,
        hex_x,
        gfx::centered_top(hex_row, row_h, px),
        WHITE,
    );
    canvas.text(
        &rgb_text,
        px,
        rgb_x,
        gfx::centered_top(rgb_row, row_h, px),
        HINT,
    );
    // Each key label follows its own value; the coordinates stand apart on the right.
    for (key, value_end, row) in [
        (LOUPE_KEYS[0], hex_x + gfx::text_width(&hex, px), hex_row),
        (
            LOUPE_KEYS[1],
            rgb_x + gfx::text_width(&rgb_text, px),
            rgb_row,
        ),
    ] {
        canvas.text(
            key,
            small,
            value_end + ui(LOUPE_KEY_GAP),
            gfx::centered_top(row, row_h, small),
            KEY_LABEL,
        );
    }
    let coords_x = x + frame_w - margin - gfx::text_width(&coords, small);
    canvas.text(
        &coords,
        small,
        coords_x,
        gfx::centered_top(hex_row, row_h, small),
        HINT,
    );
}

/// Rounds the corners of `grid`, which was painted square over a white edge
/// plate rounded to `radius + edge`: pixels outside the inner arc go back to
/// the edge colour and those outside the outer arc to the panel's, both
/// anti-aliased.
fn round_corners(canvas: &mut Canvas, grid: Rect, radius: i32, edge: i32) {
    let r = radius as f32;
    for dy in 0..radius {
        for dx in 0..radius {
            // How far the pixel's centre is past an arc of `radius` about the corner's centre.
            let from_centre = (r - dx as f32 - 0.5).hypot(r - dy as f32 - 0.5);
            let past = |arc: f32| ((from_centre - arc + 0.5).clamp(0.0, 1.0) * 255.0) as u8;
            let (edge_alpha, panel_alpha) = (past(r), past(r + edge as f32));
            if edge_alpha == 0 {
                continue;
            }
            for (x, y) in [
                (grid.x + dx, grid.y + dy),
                (grid.right() - 1 - dx, grid.y + dy),
                (grid.x + dx, grid.bottom() - 1 - dy),
                (grid.right() - 1 - dx, grid.bottom() - 1 - dy),
            ] {
                let pixel = Rect::new(x, y, 1, 1);
                canvas.tint(pixel, WHITE, edge_alpha);
                canvas.tint(pixel, PANEL, panel_alpha);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use winit::keyboard::NativeKeyCode;

    /// A 400×300 screen at 1× with one 200×150 window, the cursor over it.
    fn scene() -> Scene {
        scene_after(None)
    }

    /// [`scene`] opened after a capture of `last_area`.
    fn scene_after(last_area: Option<Frame>) -> Scene {
        let shot = Shot {
            monitor: Frame {
                x: 0.0,
                y: 0.0,
                width: 400.0,
                height: 300.0,
            },
            image: RgbaImage::new(400, 300),
        };
        let window = Frame {
            x: 100.0,
            y: 75.0,
            width: 200.0,
            height: 150.0,
        };
        let screen = Screen::new(&shot, &[window], None);
        Scene::new(vec![screen], Some((200.0, 150.0)), last_area)
    }

    fn press_key(scene: &mut Scene, key: Key) -> Outcome {
        scene.on_key(&key, None, false)
    }

    fn press_at(scene: &mut Scene, p: Px) {
        scene.on_move(0, p);
        let _ = scene.on_press(0);
    }

    /// Selects the window, then draws one rectangle with the tool left active.
    fn with_rectangle(scene: &mut Scene) {
        scene.on_move(0, (200, 150));
        let _ = scene.on_press(0);
        scene.on_release();
        let _ = scene.on_key(&Key::Character("r".into()), Some("r"), false);
        scene.on_move(0, (150, 120));
        let _ = scene.on_press(0);
        scene.on_move(0, (250, 180));
        scene.on_release();
        assert_eq!(scene.annotations.len(), 1);
    }

    #[test]
    fn escape_while_dragging_out_a_selection_drops_only_that_drag() {
        let mut scene = scene();
        scene.on_move(0, (100, 100));
        let _ = scene.on_press(0);
        scene.on_move(0, (300, 260));
        assert!(matches!(
            press_key(&mut scene, Key::Named(NamedKey::Escape)),
            Outcome::Continue
        ));
        assert!(scene.selection.is_none() && matches!(scene.drag, Drag::Idle));
    }

    #[test]
    fn escape_steps_back_before_it_discards_markup() {
        let esc = || Key::Named(NamedKey::Escape);
        let mut scene = scene();
        with_rectangle(&mut scene);

        assert!(matches!(press_key(&mut scene, esc()), Outcome::Continue));
        assert!(
            scene.tool.is_none() && scene.discard_armed.is_none(),
            "leaves the tool"
        );
        assert!(matches!(press_key(&mut scene, esc()), Outcome::Continue));
        assert_eq!(scene.discard_armed, Some(Exit::Escape), "warns");

        // Any other action disarms, and Esc then starts the warning again.
        let _ = press_key(&mut scene, Key::Named(NamedKey::ArrowLeft));
        assert!(scene.discard_armed.is_none());
        let _ = press_key(&mut scene, esc());
        assert!(scene.discard_armed.is_some());

        assert!(matches!(press_key(&mut scene, esc()), Outcome::Cancel));
        assert_eq!(scene.annotations.len(), 1, "markup survives until then");
    }

    #[test]
    fn right_click_clears_the_selection_only_after_the_warning() {
        let mut scene = scene();
        with_rectangle(&mut scene);

        let _ = scene.on_right_click();
        let _ = scene.on_right_click();
        assert_eq!(scene.discard_armed, Some(Exit::RightClick));
        assert!(scene.selection.is_some());
        assert!(matches!(scene.on_right_click(), Outcome::Continue));
        assert!(scene.selection.is_none() && scene.annotations.is_empty());
    }

    #[test]
    fn a_press_outside_starts_over_but_only_discards_markup_on_the_second() {
        let mut scene = scene();
        scene.on_move(0, (200, 150));
        let _ = scene.on_press(0);
        scene.on_release();
        let _ = press_key(&mut scene, Key::Character("r".into()));

        // No markup: the tool is left and a new selection starts at once.
        press_at(&mut scene, (390, 20));
        assert!(scene.tool.is_none());
        assert!(matches!(scene.drag, Drag::Selecting { from: (390, 20) }));
        scene.on_release();

        let mut scene = self::scene();
        with_rectangle(&mut scene);
        press_at(&mut scene, (390, 20));
        assert_eq!(scene.discard_armed, Some(Exit::Click));
        assert_eq!(scene.annotations.len(), 1, "the first press only warns");
        assert_eq!(
            scene.label(scene.selection.unwrap().1),
            Exit::Click.warning()
        );

        press_at(&mut scene, (390, 20));
        assert!(scene.annotations.is_empty() && !scene.has_markup());
        assert!(matches!(scene.drag, Drag::Selecting { .. }));
    }

    #[test]
    fn edges_resize_with_a_tool_on_and_an_emptied_selection_reverts() {
        let mut scene = scene();
        with_rectangle(&mut scene);
        let before = scene.selection.unwrap().1;

        // The right edge, with the rectangle tool still active.
        press_at(&mut scene, (before.right(), 150));
        assert!(matches!(scene.drag, Drag::Resizing { .. }));
        scene.on_move(0, (340, 150));
        scene.on_release();
        let sel = scene.selection.unwrap().1;
        assert_eq!((sel.x, sel.right()), (before.x, 340));
        assert_eq!(scene.annotations.len(), 1, "no shape was started");

        // Dragging it back over the left edge leaves no width.
        press_at(&mut scene, (sel.right(), 150));
        scene.on_move(0, (sel.x, 150));
        scene.on_release();
        assert_eq!(scene.selection.unwrap().1, sel);

        // So does a sliver 1 pt wide, which the edges could no longer grab.
        press_at(&mut scene, (sel.right(), 150));
        scene.on_move(0, (sel.x + 1, 150));
        scene.on_release();
        assert_eq!(scene.selection.unwrap().1, sel);
    }

    /// The centre of `button` on the only screen.
    fn button_centre(scene: &Scene, button: Button) -> Px {
        let (_, r) = scene
            .toolbar(0)
            .into_iter()
            .find(|&(b, _)| b == button)
            .unwrap();
        (r.x + r.w / 2, r.y + r.h / 2)
    }

    #[test]
    fn toolbar_buttons_act_on_release_over_the_same_button() {
        let mut scene = scene();
        scene.on_move(0, (200, 150));
        let _ = scene.on_press(0);
        scene.on_release();
        let (copy, save) = (
            button_centre(&scene, Button::Copy),
            button_centre(&scene, Button::Save),
        );

        press_at(&mut scene, copy);
        assert!(scene.armed.is_some(), "the press only arms it");
        assert!(matches!(scene.on_release(), Outcome::Done(Export::Copy(_))));

        // Sliding off, or onto another button, aborts.
        for elsewhere in [(5, 5), save] {
            press_at(&mut scene, copy);
            scene.on_move(0, elsewhere);
            assert!(matches!(scene.on_release(), Outcome::Continue));
            assert!(scene.armed.is_none() && scene.selection.is_some());
        }
    }

    #[test]
    fn a_notice_clears_once_the_pointer_is_12_pt_away() {
        let mut scene = scene();
        scene.notify("Nothing to undo");
        scene.on_move(0, (201, 150));
        scene.on_move(0, (208, 156));
        assert!(scene.notice.is_some(), "jitter and a short drift stay");
        scene.on_move(0, (200, 138));
        assert!(scene.notice.is_some(), "12 pt away still counts as near");
        scene.on_move(0, (200, 137));
        assert!(scene.notice.is_none());

        // Measured from where it appeared, not from the last move.
        scene.notify("Nothing to undo");
        for x in 201..=211 {
            scene.on_move(0, (x, 137));
        }
        assert!(scene.notice.is_some());
        scene.on_move(0, (213, 137));
        assert!(scene.notice.is_none());
    }

    #[test]
    fn windows_under_40_pt_are_not_snapped_to() {
        let shot = Shot {
            monitor: Frame {
                x: 0.0,
                y: 0.0,
                width: 400.0,
                height: 300.0,
            },
            image: RgbaImage::new(400, 300),
        };
        let frame = |width, height| Frame {
            x: 100.0,
            y: 100.0,
            width,
            height,
        };
        // A 30 pt helper window over a 200 × 150 one.
        let screen = Screen::new(&shot, &[frame(30.0, 30.0), frame(200.0, 150.0)], None);
        assert_eq!(screen.snap((110, 110)), Rect::new(100, 100, 200, 150));
    }

    #[test]
    fn held_keys_repeat_only_for_undo_and_nudging() {
        let mut scene = scene();
        with_rectangle(&mut scene);
        let held = |scene: &mut Scene, key: Key| scene.on_key(&key, None, true);

        let _ = held(&mut scene, Key::Named(NamedKey::Escape));
        assert!(scene.tool.is_some(), "a held Esc does nothing");
        let _ = held(&mut scene, Key::Character("o".into()));
        assert_eq!(scene.tool, Some(Tool::Rect), "nor does a held tool key");

        let x = scene.selection.unwrap().1.x;
        let _ = held(&mut scene, Key::Named(NamedKey::ArrowRight));
        assert_eq!(scene.selection.unwrap().1.x, x + 1);
    }

    #[test]
    fn the_size_readout_lasts_until_the_next_input() {
        let mut scene = scene();
        with_rectangle(&mut scene);
        let sel = scene.selection.unwrap().1;

        scene.on_scroll(2.0);
        assert_eq!(scene.label(sel), "Stroke 4 pt");
        scene.on_scroll(-1.0);
        assert_eq!(scene.label(sel), "Stroke 3.5 pt");
        scene.on_move(0, (10, 10));
        assert_eq!(scene.label(sel), format!("{} × {}", sel.w, sel.h));
    }

    #[test]
    fn typing_ends_before_the_tool_does() {
        let mut scene = scene();
        scene.on_move(0, (200, 150));
        let _ = scene.on_press(0);
        scene.on_release();
        let _ = scene.on_key(&Key::Character("t".into()), Some("t"), false);
        let _ = scene.on_press(0);
        let _ = scene.on_key(&Key::Character("a".into()), Some("a"), false);
        assert!(scene.typing.is_some());
        let sel = scene.selection.unwrap().1;
        assert_eq!(scene.label(sel), "Return to finish the label");

        let _ = press_key(&mut scene, Key::Named(NamedKey::Escape));
        assert!(scene.typing.is_none() && scene.tool == Some(Tool::Text));
        assert_eq!(scene.annotations.len(), 1);
    }

    #[test]
    fn escape_without_markup_leaves_the_tool_then_cancels() {
        let esc = || Key::Named(NamedKey::Escape);
        let mut scene = scene();
        assert!(
            matches!(press_key(&mut scene, esc()), Outcome::Cancel),
            "nothing to step back from"
        );

        scene.on_move(0, (200, 150));
        let _ = scene.on_press(0);
        scene.on_release();
        let _ = press_key(&mut scene, Key::Character("r".into()));
        assert!(scene.tool.is_some());

        assert!(matches!(press_key(&mut scene, esc()), Outcome::Continue));
        assert!(scene.tool.is_none() && scene.selection.is_some());
        assert!(matches!(press_key(&mut scene, esc()), Outcome::Cancel));
    }

    #[test]
    fn escape_and_right_click_cancel_the_stroke_being_drawn() {
        let esc = || Key::Named(NamedKey::Escape);
        for from_right_click in [false, true] {
            let mut scene = scene();
            with_rectangle(&mut scene);
            scene.on_move(0, (120, 100));
            let _ = scene.on_press(0);
            scene.on_move(0, (200, 160));
            assert!(matches!(scene.drag, Drag::Drawing) && scene.current.is_some());

            let outcome = if from_right_click {
                scene.on_right_click()
            } else {
                press_key(&mut scene, esc())
            };
            assert!(matches!(outcome, Outcome::Continue));
            assert!(scene.current.is_none() && matches!(scene.drag, Drag::Idle));
            assert_eq!(scene.tool, Some(Tool::Rect), "the tool stays on");
            assert!(scene.discard_armed.is_none());

            scene.on_move(0, (220, 170));
            scene.on_release();
            assert_eq!(scene.annotations.len(), 1, "the stroke is not committed");
        }
    }

    #[test]
    fn escape_mid_drag_puts_the_rectangle_back_and_keeps_the_capture() {
        let esc = || Key::Named(NamedKey::Escape);
        for edge in [false, true] {
            let mut scene = scene();
            press_at(&mut scene, (200, 150));
            scene.on_release();
            let before = scene.selection.unwrap().1;

            // An interior press moves the selection; one on the right edge resizes it.
            press_at(
                &mut scene,
                if edge {
                    (before.right(), 150)
                } else {
                    (230, 170)
                },
            );
            scene.on_move(0, (260, 190));
            assert_ne!(scene.selection.unwrap().1, before);

            assert!(matches!(press_key(&mut scene, esc()), Outcome::Continue));
            assert_eq!(scene.selection.unwrap().1, before, "edge: {edge}");
            assert!(matches!(scene.drag, Drag::Idle));

            scene.on_move(0, (280, 200));
            scene.on_release();
            assert_eq!(scene.selection.unwrap().1, before, "the drag is over");
            assert!(matches!(press_key(&mut scene, esc()), Outcome::Cancel));
        }
    }

    #[test]
    fn the_cancel_button_warns_before_it_discards_markup() {
        let click = |scene: &mut Scene| {
            let (_, r) = (scene.toolbar(0).into_iter())
                .find(|(b, _)| *b == Button::Cancel)
                .unwrap();
            scene.on_move(0, (r.x + r.w / 2, r.y + r.h / 2));
            let _ = scene.on_press(0);
            scene.on_release()
        };

        let mut scene = scene();
        with_rectangle(&mut scene);
        assert!(matches!(click(&mut scene), Outcome::Continue));
        assert_eq!(scene.discard_armed, Some(Exit::Button));
        assert_eq!(
            scene.label(scene.selection.unwrap().1),
            Exit::Button.warning()
        );
        assert!(matches!(click(&mut scene), Outcome::Cancel), "second click");

        // Any other input disarms, so the next click warns again.
        let mut scene = self::scene();
        with_rectangle(&mut scene);
        let _ = click(&mut scene);
        let _ = press_key(&mut scene, Key::Named(NamedKey::ArrowLeft));
        assert!(matches!(click(&mut scene), Outcome::Continue));

        // Nothing to lose: it cancels at once.
        let mut scene = self::scene();
        press_at(&mut scene, (200, 150));
        scene.on_release();
        assert!(matches!(click(&mut scene), Outcome::Cancel));
    }

    #[test]
    fn c_with_markup_drawn_says_so_and_keeps_the_overlay_open() {
        let mut scene = scene();
        with_rectangle(&mut scene);
        let _ = press_key(&mut scene, Key::Named(NamedKey::Escape));
        scene.on_move(0, (10, 10));
        assert!(scene.loupe().is_some(), "the colour is under the loupe");

        for shift in [false, true] {
            scene.mods = if shift {
                ModifiersState::SHIFT
            } else {
                ModifiersState::empty()
            };
            assert!(matches!(
                scene.on_key(&Key::Character("c".into()), None, false),
                Outcome::Continue
            ));
            assert_eq!(
                scene.label(scene.selection.unwrap().1),
                "Copy the markup first, or clear it to pick a colour"
            );
        }
        assert_eq!(scene.annotations.len(), 1, "the markup is still there");
    }

    #[test]
    fn a_tiny_selection_keeps_edges_to_grab() {
        let scene = scene();
        let sliver = Rect::new(50, 50, 2, 40);
        assert!(scene.edges_at(0, sliver, (sliver.right() + 2, 70)).right);
        assert!(!scene.edges_at(0, sliver, (sliver.right() + 3, 70)).any());
    }

    /// Selects the window and arms the Text tool.
    fn with_text_tool(scene: &mut Scene) {
        scene.on_move(0, (200, 150));
        let _ = scene.on_press(0);
        scene.on_release();
        let _ = press_key(scene, Key::Character("t".into()));
        assert_eq!(scene.tool, Some(Tool::Text));
    }

    fn type_text(scene: &mut Scene, text: &str) {
        for c in text.chars() {
            let typed = c.to_string();
            let _ = scene.on_key(&Key::Character(typed.as_str().into()), Some(&typed), false);
        }
    }

    /// The text of every finished label, oldest first.
    fn labels(scene: &Scene) -> Vec<String> {
        scene
            .annotations
            .iter()
            .map(|a| {
                let mut text = String::new();
                a.clone().edit_text(|s| text = s.clone());
                text
            })
            .collect()
    }

    #[test]
    fn the_text_tool_reopens_a_finished_label_as_one_undo_step() {
        let enter = || Key::Named(NamedKey::Enter);
        let mut scene = scene();
        with_text_tool(&mut scene);
        press_at(&mut scene, (120, 100));
        type_text(&mut scene, "hell");
        let _ = press_key(&mut scene, enter());
        assert_eq!(labels(&scene), ["hell"]);

        // A press on the label edits it, with the caret after its last letter.
        press_at(&mut scene, (125, 105));
        scene.on_release();
        assert!(scene.typing.is_some() && scene.annotations.is_empty());
        type_text(&mut scene, "o");
        let _ = press_key(&mut scene, enter());
        assert_eq!(labels(&scene), ["hello"], "replaced, not added");

        let _ = chord(&mut scene, "z", false);
        assert_eq!(labels(&scene), ["hell"], "one undo restores the old text");
        let _ = chord(&mut scene, "z", false);
        assert!(scene.annotations.is_empty());
        let _ = chord(&mut scene, "Z", true);
        let _ = chord(&mut scene, "Z", true);
        assert_eq!(labels(&scene), ["hello"], "and redo goes forward again");

        // A press elsewhere in the selection still starts a new label.
        press_at(&mut scene, (250, 200));
        type_text(&mut scene, "new");
        let _ = press_key(&mut scene, enter());
        assert_eq!(labels(&scene), ["hello", "new"]);
    }

    #[test]
    fn a_reopened_label_left_alone_adds_no_undo_step_and_an_emptied_one_is_deleted() {
        let enter = || Key::Named(NamedKey::Enter);
        let mut scene = scene();
        with_text_tool(&mut scene);
        press_at(&mut scene, (120, 100));
        type_text(&mut scene, "hello");
        let _ = press_key(&mut scene, enter());

        press_at(&mut scene, (125, 105));
        let _ = press_key(&mut scene, Key::Named(NamedKey::Shift));
        let _ = press_key(&mut scene, enter());
        assert_eq!(labels(&scene), ["hello"]);
        assert_eq!(scene.annotations.done.len(), 1, "nothing new to undo");

        press_at(&mut scene, (125, 105));
        for _ in 0..5 {
            let _ = press_key(&mut scene, Key::Named(NamedKey::Backspace));
        }
        let _ = press_key(&mut scene, enter());
        assert!(scene.annotations.is_empty());
        let _ = chord(&mut scene, "z", false);
        assert_eq!(labels(&scene), ["hello"]);
    }

    #[test]
    fn a_label_slides_left_to_stay_inside_the_selection_and_back_as_it_shrinks() {
        let mut scene = scene();
        with_text_tool(&mut scene);
        // The window spans x 100 to 300; the label starts 10 pt from its right edge.
        press_at(&mut scene, (290, 100));
        let label = |scene: &Scene| scene.current.as_ref().unwrap().label_box().unwrap();

        type_text(&mut scene, "Fits");
        assert!(label(&scene).x < 290 && label(&scene).right() <= 300);

        type_text(&mut scene, &"a long label ".repeat(10));
        assert_eq!(label(&scene).x, 100, "stops at the selection's left edge");

        for _ in 0..200 {
            let _ = press_key(&mut scene, Key::Named(NamedKey::Backspace));
        }
        assert_eq!(label(&scene).x, 290, "back where it was placed");
    }

    #[test]
    fn colour_keys_without_a_selection_select_the_window_under_the_cursor_first() {
        let mut scene = scene();
        assert!(scene.selection.is_none());
        let _ = press_key(&mut scene, Key::Character("4".into()));
        assert_eq!(scene.selection.unwrap().1, Rect::new(100, 75, 200, 150));
        assert_eq!(scene.color, Some(3));
    }

    #[test]
    fn a_sliver_drag_snaps_like_a_click() {
        let mut scene = scene();
        // 80 pt wide but 1 pt tall: too thin to use, so it picks the window.
        scene.on_move(0, (150, 100));
        let _ = scene.on_press(0);
        scene.on_move(0, (230, 101));
        scene.on_release();
        let sel = scene.selection.unwrap().1;
        assert_eq!((sel.w, sel.h), (200, 150));

        // A real drag is kept.
        scene.on_move(0, (10, 10));
        let _ = scene.on_press(0);
        scene.on_move(0, (60, 40));
        scene.on_release();
        assert_eq!(scene.selection.unwrap().1, Rect::new(10, 10, 50, 30));
    }

    #[test]
    fn export_keys_without_a_selection_act_on_the_window_under_the_cursor() {
        let enter = Key::Named(NamedKey::Enter);
        let mut scene = scene();
        let Outcome::Done(Export::Copy(image)) = press_key(&mut scene, enter) else {
            panic!("Enter copies the hovered window");
        };
        assert_eq!((image.width(), image.height()), (200, 150));

        // P keeps pinning the colour, and C says why it copies nothing.
        let mut scene = self::scene();
        assert!(matches!(
            press_key(&mut scene, Key::Character("p".into())),
            Outcome::Done(Export::PinColor { .. })
        ));
        let _ = press_key(&mut scene, Key::Character("t".into()));
        assert!(scene.tool.is_some());
        assert!(matches!(
            press_key(&mut scene, Key::Character("c".into())),
            Outcome::Continue
        ));
        assert!(scene.notice.is_some());
        scene.on_move(0, (1, 1));
        let _ = press_key(&mut scene, Key::Named(NamedKey::ArrowLeft));
        assert!(scene.notice.is_none(), "the next input clears it");
    }

    #[test]
    fn export_keys_wait_for_a_drag_to_finish() {
        let mut scene = scene();
        scene.on_move(0, (10, 10));
        let _ = scene.on_press(0);
        scene.on_move(0, (60, 40));
        for key in ["p", "P"] {
            let outcome = press_key(&mut scene, Key::Character(key.into()));
            assert!(matches!(outcome, Outcome::Continue), "{key} mid-drag");
        }
        assert!(matches!(
            press_key(&mut scene, Key::Named(NamedKey::Enter)),
            Outcome::Continue
        ));
        assert!(matches!(chord(&mut scene, "c", false), Outcome::Continue));

        scene.on_release();
        assert!(matches!(
            press_key(&mut scene, Key::Named(NamedKey::Enter)),
            Outcome::Done(Export::Copy(_))
        ));
    }

    #[test]
    fn only_a_changed_scale_counts_as_a_different_display() {
        assert!(!scale_differs(2.0, 2.0));
        assert!(!scale_differs(2.004, 2.0));
        assert!(scale_differs(1.0, 2.0));
        assert!(scale_differs(2.0, 1.0));
    }

    #[test]
    fn backspace_removes_a_character_as_the_user_sees_it() {
        let after = |text: &str| {
            let mut text = text.to_string();
            pop_grapheme(&mut text);
            text
        };
        assert_eq!(after("abc"), "ab");
        assert_eq!(after("cafe\u{301}"), "caf", "e with an acute accent");
        assert_eq!(after("a👍🏽"), "a", "emoji with a skin tone");
        assert_eq!(after("a❤\u{FE0F}"), "a", "variation selector");
        assert_eq!(after("a👩\u{200D}💻"), "a", "joined emoji");
        assert_eq!(after("a👩🏽\u{200D}💻"), "a", "joined, with a skin tone");
        assert_eq!(after("\u{200D}"), "", "a lone joiner");
        assert_eq!(after(""), "");
    }

    /// A ⌘ chord, with ⇧ when `shift`.
    fn chord(scene: &mut Scene, key: &str, shift: bool) -> Outcome {
        scene.mods = if shift {
            ModifiersState::SUPER | ModifiersState::SHIFT
        } else {
            ModifiersState::SUPER
        };
        let outcome = scene.on_key(&Key::Character(key.into()), None, false);
        scene.mods = ModifiersState::empty();
        outcome
    }

    #[test]
    fn shift_command_z_redoes_until_a_new_shape_clears_it() {
        let mut scene = scene();
        with_rectangle(&mut scene);
        let sel = scene.selection.unwrap().1;

        let _ = chord(&mut scene, "z", false);
        assert!(scene.annotations.is_empty());
        let _ = chord(&mut scene, "z", false);
        assert_eq!(scene.label(sel), "Nothing to undo");

        let _ = chord(&mut scene, "Z", true);
        assert_eq!(scene.annotations.len(), 1, "redo puts it back");
        let _ = chord(&mut scene, "Z", true);
        assert_eq!(scene.label(sel), "Nothing to redo");

        // Drawing anything new forgets what was undone.
        let _ = chord(&mut scene, "z", false);
        scene.on_move(0, (120, 100));
        let _ = scene.on_press(0);
        scene.on_move(0, (200, 160));
        scene.on_release();
        let _ = chord(&mut scene, "Z", true);
        assert_eq!(scene.annotations.len(), 1);
        assert_eq!(scene.label(sel), "Nothing to redo");
    }

    #[test]
    fn l_says_why_it_cannot_reselect() {
        let inside = Frame {
            x: 120.0,
            y: 90.0,
            width: 100.0,
            height: 60.0,
        };
        let mut scene = scene_after(Some(inside));
        with_rectangle(&mut scene);
        let before = scene.selection;
        let _ = press_key(&mut scene, Key::Character("l".into()));
        assert_eq!(
            scene.notice.map(|n| n.text),
            Some("Clear the markup to reselect")
        );
        assert_eq!(scene.selection, before);

        let gone = Frame {
            x: 5000.0,
            y: 5000.0,
            ..inside
        };
        let mut scene = scene_after(Some(gone));
        let _ = press_key(&mut scene, Key::Character("l".into()));
        assert_eq!(
            scene.notice.map(|n| n.text),
            Some("Last area isn't on a connected screen")
        );
        assert!(scene.selection.is_none());
    }

    #[test]
    fn a_double_click_needs_two_close_presses_the_first_inside_the_selection() {
        let select_window = |scene: &mut Scene| {
            press_at(scene, (200, 150));
            scene.on_release();
        };

        let mut close = scene();
        select_window(&mut close);
        close.on_move(0, (202, 151));
        assert!(matches!(close.on_press(0), Outcome::Done(Export::Copy(_))));

        // 4 px apart: a new gesture, here moving the selection.
        let mut far = scene();
        select_window(&mut far);
        far.on_move(0, (204, 150));
        assert!(matches!(far.on_press(0), Outcome::Continue));
        assert!(matches!(far.drag, Drag::Moving { .. }));

        // The first press was on the edge, outside the selection.
        let mut outside = scene();
        select_window(&mut outside);
        press_at(&mut outside, (98, 150));
        outside.on_release();
        outside.on_move(0, (101, 150));
        assert!(matches!(outside.on_press(0), Outcome::Continue));
    }

    #[test]
    fn alt_arrows_resize_the_bottom_right_edge_within_the_screen() {
        let mut scene = scene();
        press_at(&mut scene, (200, 150));
        scene.on_release();
        let key = |scene: &mut Scene, arrow: NamedKey, mods| {
            scene.mods = mods;
            let _ = scene.on_key(&Key::Named(arrow), None, false);
        };
        let alt = ModifiersState::ALT;
        let sel = |scene: &Scene| scene.selection.unwrap().1;
        assert_eq!(sel(&scene), Rect::new(100, 75, 200, 150));

        key(&mut scene, NamedKey::ArrowRight, alt);
        key(&mut scene, NamedKey::ArrowDown, alt | ModifiersState::SHIFT);
        assert_eq!(sel(&scene), Rect::new(100, 75, 201, 160));

        for _ in 0..50 {
            key(
                &mut scene,
                NamedKey::ArrowRight,
                alt | ModifiersState::SHIFT,
            );
        }
        assert_eq!(sel(&scene).right(), 400, "stops at the screen edge");
        for _ in 0..50 {
            key(&mut scene, NamedKey::ArrowLeft, alt | ModifiersState::SHIFT);
        }
        assert_eq!(sel(&scene).w, 2, "never below the 2 pt a drag leaves");
        assert_eq!(sel(&scene).x, 100, "the top-left stays put");
    }

    #[test]
    fn shortcuts_fall_back_to_the_physical_key_on_non_latin_layouts() {
        let key = |c: &str| Key::Character(c.into());
        let on = PhysicalKey::Code;
        assert_eq!(latin(&key("к"), on(KeyCode::KeyR)), key("r"));
        assert_eq!(latin(&key("٣"), on(KeyCode::Digit3)), key("3"));
        assert_eq!(latin(&key("r"), on(KeyCode::KeyJ)), key("r"), "ASCII wins");
        assert_eq!(latin(&key("к"), on(KeyCode::Comma)), key("к"));
        let unknown = PhysicalKey::Unidentified(NativeKeyCode::Unidentified);
        assert_eq!(latin(&key("к"), unknown), key("к"));
        let esc = Key::Named(NamedKey::Escape);
        assert_eq!(latin(&esc, on(KeyCode::KeyR)), esc);
    }

    #[test]
    fn the_paint_cache_is_reused_until_the_markup_changes_and_never_alters_the_export() {
        let mut scene = scene();
        with_rectangle(&mut scene);
        let exported = scene.image().unwrap();
        let (si, sel) = scene.selection.unwrap();
        let mut frame = vec![0u32; 400 * 300];

        assert!(scene.paint(0, &mut frame));
        let fresh = scene.render_selection(si, sel).unwrap();
        assert_eq!(
            scene.crop.borrow().crop.as_ref().unwrap().1.data(),
            fresh.data()
        );

        // An unchanged picture comes from the cache, not a rebuild.
        scene.crop.borrow_mut().crop.as_mut().unwrap().1.data_mut()[0] = 77;
        assert!(scene.paint(0, &mut frame));
        assert_eq!(scene.crop.borrow().crop.as_ref().unwrap().1.data()[0], 77);
        assert_eq!(scene.image().unwrap(), exported, "export ignores the cache");

        // A shape in progress is drawn on a scratch; the cache stays as it was.
        scene.on_move(0, (120, 100));
        let _ = scene.on_press(0);
        scene.on_move(0, (200, 160));
        assert!(scene.paint(0, &mut frame));
        let cache = scene.crop.borrow();
        let fresh = scene.render_selection(si, sel).unwrap();
        assert_eq!(
            cache.scratch.as_ref().unwrap().data()[1..],
            fresh.data()[1..]
        );
        assert_eq!(cache.crop.as_ref().unwrap().1.data()[0], 77);
        drop(cache);
        scene.on_release();
        let two_shapes = scene.image().unwrap();

        // Undo and redo change the markup, so the crop is rebuilt.
        let _ = chord(&mut scene, "z", false);
        let _ = chord(&mut scene, "Z", true);
        assert!(scene.paint(0, &mut frame));
        assert_ne!(scene.crop.borrow().crop.as_ref().unwrap().1.data()[0], 77);

        let _ = chord(&mut scene, "z", false);
        let _ = chord(&mut scene, "z", false);
        assert!(scene.paint(0, &mut frame));
        assert!(
            scene.crop.borrow().crop.is_none(),
            "dropped with the markup"
        );

        let _ = chord(&mut scene, "Z", true);
        let _ = chord(&mut scene, "Z", true);
        assert!(scene.paint(0, &mut frame));
        assert_eq!(scene.image().unwrap(), two_shapes);
    }
}
