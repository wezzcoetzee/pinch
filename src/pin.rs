//! Pins: borderless always-on-top windows showing an image.
//!
//! Drag to move, scroll or pinch to zoom around the cursor (⌘= and ⌘- zoom around
//! the centre, ⌘0 or 0 is actual size), ⌘- or ⌥-scroll for opacity (⌃-scroll is
//! macOS's screen zoom), double-click or Esc to close,
//! right-click for the menu, ⇧T to copy the text in the image. A locked pin
//! ignores the close keys, double-click and drags, and says so in its chip. A
//! pin opens without taking focus and takes it on the first click. A zoom,
//! opacity or lock change shows its value in a chip for a second; on a faded
//! pin the chip comes up in the HUD's window, so the fade doesn't dim it.

use std::num::NonZeroU32;
use std::sync::Arc;
use std::time::{Duration, Instant};

use image::RgbaImage;
use image::imageops::{self, FilterType};
use softbuffer::{Context, Surface};
use tiny_skia::{PathBuilder, Rect as SkRect};
use tray_icon::menu::accelerator::{Accelerator, Code, Modifiers};
use winit::dpi::{LogicalPosition, LogicalSize, PhysicalPosition};
use winit::event::{ElementState, MouseButton, MouseScrollDelta, WindowEvent};
use winit::event_loop::ActiveEventLoop;
use winit::keyboard::{Key, ModifiersState, NamedKey};
use winit::window::{Window, WindowId, WindowLevel};

use crate::capture::Frame;
use crate::gfx::{self, ACCENT, Canvas, PANEL, Rect, rgb};
use crate::hud::{Hud, Kind, Notice, Place};
use crate::overlay::{self, Error};
use crate::{icon, platform, toolbar};

/// What a pin paints into.
type PinSurface = Surface<Arc<Window>, Arc<Window>>;
/// A double-click's presses may be this far apart, in points.
const DOUBLE_CLICK_SLOP: f64 = 3.0;
/// How long the readout chip and, after a lock change, the lock badge stay up.
const READOUT: Duration = Duration::from_secs(1);
const LOCKED: u32 = rgb(255, 159, 10);
/// One scroll line, or one ⌘= / ⌘- press, zooms by this factor.
const ZOOM_STEP: f64 = 1.1;
/// Zooming out stops when the pin's short side would drop below this, in points.
const MIN_SIDE: f64 = 24.0;
/// Gap between the readout chip and the pin's edge, in points.
const CHIP_MARGIN: f32 = 8.0;
/// The lock badge's size, in points.
const BADGE: f32 = 20.0;
/// Pins smaller than this, in points, skip the badge: the edge colour still says they are locked.
const BADGE_MIN: (f32, f32) = (60.0, 36.0);
/// Zooming in stops at this many times the image's size...
const MAX_ZOOM: f64 = 8.0;
/// ...or when the pin's window would hold this many pixels, whichever comes first.
/// The window is resampled and copied on every scroll tick, so this bounds its memory.
const MAX_WINDOW_PIXELS: f64 = 16_000_000.0;

/// The readout chip: its text, a shorter form for narrow pins, and when it goes.
struct Readout {
    full: String,
    short: String,
    until: Instant,
}

/// Everything needed to (re)create a pin, so a closed pin can be restored.
#[derive(Clone)]
pub struct PinSeed {
    pub image: RgbaImage,
    pub at: LogicalPosition<f64>,
    /// Image pixels per point at 100% zoom.
    pub scale: f64,
    pub zoom: f64,
    pub locked: bool,
    pub opacity: f64,
}

impl PinSeed {
    /// A new pin at 100%, unlocked and fully opaque.
    pub fn new(image: RgbaImage, at: LogicalPosition<f64>, scale: f64) -> Self {
        Self {
            image,
            at,
            scale,
            zoom: 1.0,
            locked: false,
            opacity: 1.0,
        }
    }

    /// Moves the pin inside `area` (global points), zooming it out first if it is bigger.
    pub fn fitted(mut self, area: Frame) -> Self {
        (self.zoom, self.at) = fit_in(
            area,
            natural_size(&self.image, self.scale),
            self.zoom,
            self.at,
        );
        self
    }
}

/// A pin's size in points at 100% zoom.
fn natural_size(image: &RgbaImage, scale: f64) -> (f64, f64) {
    (
        f64::from(image.width()) / scale,
        f64::from(image.height()) / scale,
    )
}

/// The zoom and top-left corner that put a pin of `size` points at 100% (shown
/// at `zoom`, with its top-left at `at`) inside `area`: zoomed out first if it
/// is bigger, then moved the shortest way.
fn fit_in(
    area: Frame,
    (w, h): (f64, f64),
    zoom: f64,
    at: LogicalPosition<f64>,
) -> (f64, LogicalPosition<f64>) {
    let zoom = zoom.min(area.width / w).min(area.height / h);
    // `max` first: a pin that still doesn't fit starts at the area's top-left.
    let right = (area.x + area.width - w * zoom).max(area.x);
    let bottom = (area.y + area.height - h * zoom).max(area.y);
    let at = LogicalPosition::new(at.x.clamp(area.x, right), at.y.clamp(area.y, bottom));
    (zoom, at)
}

/// Whether two frames share any area.
fn overlaps(a: Frame, b: Frame) -> bool {
    a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height
}

/// The pin menu's last line, disabled: the gestures that have no menu entry.
pub const MENU_HINT: &str = "Scroll to zoom · ⌘-scroll for opacity";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Command {
    Copy,
    /// Recognise the text in the image and copy that.
    CopyText,
    Save,
    Rotate,
    ToggleLock,
    ActualSize,
    Close,
    Menu,
}

impl Command {
    /// Context menu entries, in order.
    pub const MENU: [Command; 7] = [
        Command::Copy,
        Command::CopyText,
        Command::Save,
        Command::Rotate,
        Command::ToggleLock,
        Command::ActualSize,
        Command::Close,
    ];

    /// The key the menu shows next to the entry (the pin handles the key itself).
    /// A locked pin ignores Esc, so Close shows none.
    pub fn accelerator(self, locked: bool) -> Option<Accelerator> {
        let (mods, key) = match self {
            Command::Copy => (Modifiers::META, Code::KeyC),
            Command::CopyText => (Modifiers::SHIFT, Code::KeyT),
            Command::Save => (Modifiers::META, Code::KeyS),
            Command::Rotate => (Modifiers::empty(), Code::KeyR),
            Command::ToggleLock => (Modifiers::empty(), Code::KeyL),
            Command::ActualSize => (Modifiers::empty(), Code::Digit0),
            Command::Close if !locked => (Modifiers::empty(), Code::Escape),
            Command::Close | Command::Menu => return None,
        };
        Some(Accelerator::new(mods, key))
    }

    /// The menu entry's text. Actual Size also restores the opacity, which it
    /// says once the pin is `dimmed`.
    pub const fn label(self, locked: bool, dimmed: bool) -> &'static str {
        match self {
            Command::Copy => "Copy",
            Command::CopyText => "Copy Text",
            Command::Save => "Save to Desktop",
            Command::Rotate => "Rotate",
            Command::ToggleLock if locked => "Unlock Position",
            Command::ToggleLock => "Lock Position",
            Command::ActualSize if dimmed => "Actual Size and Opacity",
            Command::ActualSize => "Actual Size",
            Command::Close => "Close",
            Command::Menu => "",
        }
    }
}

pub struct Pin {
    pub window: Arc<Window>,
    surface: PinSurface,
    image: RgbaImage,
    scale: f64,
    zoom: f64,
    opacity: f64,
    pub locked: bool,
    focused: bool,
    /// Whether the pointer is over the pin.
    hovered: bool,
    cursor: PhysicalPosition<f64>,
    /// When and where (global points) the last click landed.
    last_press: Option<(Instant, Option<(f64, f64)>)>,
    /// Where a press on a locked pin is still held, to tell a drag from a click.
    held_at: Option<PhysicalPosition<f64>>,
    mods: ModifiersState,
    readout: Option<Readout>,
    /// The readout's text and its window while the pin is faded: the pin's
    /// opacity would fade the chip with it, so the HUD's window shows it instead,
    /// repainted in place as the text changes.
    floating: Option<(String, Hud)>,
    /// Until when the lock badge shows even though the pointer is elsewhere.
    badge_until: Option<Instant>,
    /// The image resampled to the current window size.
    scaled: Option<(u32, u32, Vec<u32>)>,
}

impl Pin {
    /// Opens a pin from `seed`. If the window can't open, the seed comes back
    /// with the reason, so a closed pin being restored isn't lost.
    pub fn open(event_loop: &ActiveEventLoop, seed: PinSeed) -> Result<Self, (Error, PinSeed)> {
        let (window, surface) = match open_window(event_loop, &seed) {
            Ok(parts) => parts,
            Err(e) => return Err((e, seed)),
        };
        let PinSeed {
            image,
            scale,
            zoom,
            locked,
            opacity,
            ..
        } = seed;
        Ok(Self {
            window,
            surface,
            image,
            scale,
            zoom,
            opacity,
            locked,
            focused: false,
            hovered: false,
            cursor: PhysicalPosition::default(),
            last_press: None,
            held_at: None,
            mods: ModifiersState::empty(),
            readout: None,
            floating: None,
            badge_until: None,
            scaled: None,
        })
    }

    pub fn id(&self) -> WindowId {
        self.window.id()
    }

    pub fn image(&self) -> &RgbaImage {
        &self.image
    }

    /// Whether the pin is faded, so Actual Size has an opacity to restore.
    pub fn dimmed(&self) -> bool {
        self.opacity < 1.0
    }

    /// Brings the pin back to `home` (global points) if none of `areas`, the
    /// screens' free parts, shows any of it, for a pin left off-screen by a
    /// drag or an unplugged display.
    pub fn recover(&mut self, areas: &[Frame], home: Frame) {
        let Some(frame) = self.frame() else {
            return;
        };
        let origin = LogicalPosition::new(frame.x, frame.y);
        if areas.is_empty() || areas.iter().any(|&area| overlaps(area, frame)) {
            return;
        }
        let natural = natural_size(&self.image, self.scale);
        let (zoom, at) = fit_in(home, natural, self.zoom, origin);
        self.zoom_to(zoom, None);
        self.window.set_outer_position(at);
    }

    /// Where the pin is, in global points, if the window can say.
    pub fn frame(&self) -> Option<Frame> {
        let k = self.window.scale_factor();
        let origin: LogicalPosition<f64> = self.window.outer_position().ok()?.to_logical(k);
        let size: LogicalSize<f64> = self.window.inner_size().to_logical(k);
        Some(Frame {
            x: origin.x,
            y: origin.y,
            width: size.width,
            height: size.height,
        })
    }

    pub fn seed(&self) -> PinSeed {
        let at = self
            .window
            .outer_position()
            .map_or(LogicalPosition::default(), |p| {
                p.to_logical(self.window.scale_factor())
            });
        PinSeed {
            image: self.image.clone(),
            at,
            scale: self.scale,
            zoom: self.zoom,
            locked: self.locked,
            opacity: self.opacity,
        }
    }

    pub fn handle(&mut self, event: WindowEvent) -> Option<Command> {
        match event {
            WindowEvent::RedrawRequested => self.draw(),
            WindowEvent::Resized(_) => self.window.request_redraw(),
            WindowEvent::Focused(focused) => {
                self.focused = focused;
                self.window.request_redraw();
            }
            WindowEvent::ModifiersChanged(mods) => self.mods = mods.state(),
            WindowEvent::CursorMoved { position, .. } => {
                self.cursor = position;
                let slop = DOUBLE_CLICK_SLOP * self.window.scale_factor();
                let dragged = self.held_at.is_some_and(|from| {
                    !overlay::near((from.x, from.y), (position.x, position.y), slop)
                });
                if dragged {
                    self.held_at = None;
                    self.explain_lock();
                }
            }
            WindowEvent::CursorEntered { .. } => self.set_hovered(true),
            WindowEvent::CursorLeft { .. } => self.set_hovered(false),
            WindowEvent::CloseRequested => return Some(Command::Close),
            WindowEvent::MouseInput {
                state: ElementState::Pressed,
                button,
                ..
            } => match button {
                MouseButton::Left => {
                    if !self.focused {
                        self.window.focus_window();
                    }
                    let at = platform::cursor_position();
                    // Unknown positions count as close.
                    let double = self.last_press.is_some_and(|(t, from)| {
                        t.elapsed() < platform::double_click_interval()
                            && from
                                .zip(at)
                                .is_none_or(|(a, b)| overlay::near(a, b, DOUBLE_CLICK_SLOP))
                    });
                    self.last_press = Some((Instant::now(), at));
                    if !self.locked {
                        if double {
                            return Some(Command::Close);
                        }
                        let _ = self.window.drag_window();
                    } else if double {
                        self.explain_lock();
                    } else {
                        self.held_at = Some(self.cursor);
                    }
                }
                MouseButton::Right => return Some(Command::Menu),
                _ => {}
            },
            WindowEvent::MouseInput {
                state: ElementState::Released,
                button: MouseButton::Left,
                ..
            } => self.held_at = None,
            WindowEvent::MouseWheel { delta, .. } => {
                let dy = match delta {
                    MouseScrollDelta::LineDelta(_, y) => y as f64,
                    MouseScrollDelta::PixelDelta(p) => p.y / 30.0,
                };
                // A trackpad's phase changes and sideways swipes carry no scroll.
                if dy == 0.0 {
                    return None;
                }
                // Modifier changes only reach the focused window, and a pin opens unfocused.
                let mods = self.mods | platform::modifiers_now();
                if mods.super_key() || mods.alt_key() {
                    self.set_opacity(self.opacity + dy * 0.05);
                } else {
                    self.zoom_by(ZOOM_STEP.powf(dy), self.pointer());
                }
            }
            // The trackpad's pinch: `delta` is the change in size, 0.1 for 10% bigger.
            WindowEvent::PinchGesture { delta, .. } if delta.is_finite() && delta != 0.0 => {
                self.zoom_by(1.0 + delta, self.pointer());
            }
            WindowEvent::KeyboardInput { event, .. } if event.state == ElementState::Pressed => {
                let command = self.mods.super_key() || self.mods.control_key();
                // The letter on the physical key, so R and L work on non-Latin layouts too.
                let key = overlay::latin_key(&event);
                if key == Key::Named(NamedKey::Escape) {
                    return self.close_unless_locked();
                }
                // Caps Lock or Shift must not turn R into a different key.
                let Key::Character(c) = &key else {
                    return None;
                };
                return match (c.to_lowercase().as_str(), command) {
                    ("c", true) => Some(Command::Copy),
                    ("t", false) if self.mods.shift_key() => Some(Command::CopyText),
                    ("s", true) => Some(Command::Save),
                    ("w", true) => self.close_unless_locked(),
                    ("=" | "+", true) => {
                        self.zoom_around_centre(ZOOM_STEP);
                        None
                    }
                    ("-", true) => {
                        self.zoom_around_centre(1.0 / ZOOM_STEP);
                        None
                    }
                    ("r", false) => Some(Command::Rotate),
                    ("l", false) => Some(Command::ToggleLock),
                    ("0" | "1", false) | ("0", true) => Some(Command::ActualSize),
                    _ => None,
                };
            }
            _ => {}
        }
        None
    }

    /// Closes from the keyboard, unless locked. The menu's Close still works then.
    fn close_unless_locked(&mut self) -> Option<Command> {
        if self.locked {
            self.explain_lock();
            None
        } else {
            Some(Command::Close)
        }
    }

    /// Tells the user why a locked pin ignored what they just did.
    fn explain_lock(&mut self) {
        self.badge_until = Some(Instant::now() + READOUT);
        self.show_readout("Locked · L to unlock".into(), "Locked");
    }

    fn set_hovered(&mut self, hovered: bool) {
        self.hovered = hovered;
        self.window.request_redraw();
    }

    pub fn rotate(&mut self) {
        self.image = imageops::rotate90(&self.image);
        // A square pin keeps its size, so `draw` wouldn't notice the new pixels.
        self.scaled = None;
        self.zoom_to(self.zoom, None);
    }

    /// 100% zoom and full opacity.
    pub fn actual_size(&mut self) {
        self.zoom_to(1.0, None);
        self.set_opacity(1.0);
        self.show_zoom();
    }

    /// Locks or unlocks the position. The lock badge shows for a second, with the new state.
    pub fn toggle_lock(&mut self) {
        self.locked = !self.locked;
        if self.locked {
            self.badge_until = Some(Instant::now() + READOUT);
            self.show_readout("Position locked".into(), "Locked");
        } else {
            self.badge_until = None;
            self.show_readout("Unlocked".into(), "Unlocked");
        }
    }

    fn set_opacity(&mut self, opacity: f64) {
        self.opacity = opacity.clamp(0.15, 1.0);
        platform::set_opacity(&self.window, self.opacity);
        let percent = percent(self.opacity);
        // A dimmed pin says how to undo it; narrow pins keep just the number.
        let full = if self.dimmed() {
            format!("Opacity {percent} · 0 resets")
        } else {
            format!("Opacity {percent}")
        };
        self.show_readout(full, &percent);
    }

    /// Shows the zoom as a percentage in the chip.
    fn show_zoom(&mut self) {
        let (full, short) = zoom_texts(self.zoom);
        self.show_readout(full, &short);
    }

    fn show_readout(&mut self, full: String, short: &str) {
        self.readout = Some(Readout {
            full,
            short: short.to_owned(),
            until: Instant::now() + READOUT,
        });
        self.window.request_redraw();
    }

    /// When the app should next call `expire_readout`, if a chip or badge is timed.
    pub fn readout_until(&self) -> Option<Instant> {
        [self.readout.as_ref().map(|r| r.until), self.badge_until]
            .into_iter()
            .flatten()
            .min()
    }

    /// Shows the readout in the HUD's window while the pin is faded, and takes it
    /// away when it isn't or has gone. Call after anything that may have changed
    /// the readout or the opacity.
    pub fn float_readout(&mut self, event_loop: &ActiveEventLoop) {
        let size = self.window.inner_size();
        let k = self.window.scale_factor();
        let text = self
            .readout
            .as_ref()
            .filter(|_| self.dimmed())
            .and_then(|r| {
                let texts = (r.full.as_str(), r.short.as_str());
                fitting(texts, size.width as i32, size.height as i32, k as f32)
            })
            .map(|(text, _)| text.to_owned());
        let Some(text) = text else {
            self.floating = None;
            return;
        };
        if self
            .floating
            .as_ref()
            .is_some_and(|(shown, _)| *shown == text)
        {
            return;
        }
        let Ok(origin) = self.window.outer_position() else {
            return;
        };
        let (origin, size): (LogicalPosition<f64>, LogicalSize<f64>) =
            (origin.to_logical(k), size.to_logical(k));
        let place = Place::Above {
            x: origin.x + size.width / 2.0,
            bottom: origin.y + size.height - f64::from(CHIP_MARGIN),
        };
        let notice = Notice {
            message: text.clone(),
            kind: Kind::Chip,
        };
        // A readout that changes with every scroll tick repaints its window
        // instead of opening a new one.
        if let Some((shown, hud)) = &mut self.floating {
            match hud.update(&notice, place) {
                Ok(()) => {
                    *shown = text;
                    return;
                }
                Err(e) => eprintln!("could not update a pin's readout: {e}"),
            }
        }
        self.floating = Hud::open(event_loop, &notice, place)
            .inspect_err(|e| eprintln!("could not show a pin's readout: {e}"))
            .ok()
            .map(|hud| (text, hud));
    }

    /// Removes the chip and the badge once they are due, with one redraw.
    pub fn expire_readout(&mut self, now: Instant) {
        if self.readout_until().is_some_and(|until| until <= now) {
            if self.readout.as_ref().is_some_and(|r| r.until <= now) {
                self.readout = None;
                self.floating = None;
            }
            if self.badge_until.is_some_and(|until| until <= now) {
                self.badge_until = None;
            }
            self.window.request_redraw();
        }
    }

    /// The smallest zoom that keeps the short side at `MIN_SIDE` points (never above 100%).
    fn min_zoom(&self) -> f64 {
        let short = f64::from(self.image.width().min(self.image.height())) / self.scale;
        (MIN_SIDE / short).clamp(0.1, 1.0)
    }

    /// The pointer in window pixels, read from the system: a pin opens unfocused,
    /// often under a pointer that hasn't moved, so no `CursorMoved` has told it
    /// where the pointer is. Falls back to the last position it was told.
    fn pointer(&self) -> PhysicalPosition<f64> {
        let scale = self.window.scale_factor();
        platform::cursor_position()
            .zip(self.window.inner_position().ok())
            .map_or(self.cursor, |((x, y), origin)| {
                PhysicalPosition::new(
                    x * scale - f64::from(origin.x),
                    y * scale - f64::from(origin.y),
                )
            })
    }

    /// Zooms by `factor` around `anchor` (window pixels) and shows the new zoom.
    fn zoom_by(&mut self, factor: f64, anchor: PhysicalPosition<f64>) {
        self.zoom_to(self.zoom * factor, Some(anchor));
        self.show_zoom();
    }

    /// Zooms by `factor` around the pin's centre, for the keys: the pointer may be anywhere.
    fn zoom_around_centre(&mut self, factor: f64) {
        let size = self.window.inner_size();
        let centre =
            PhysicalPosition::new(f64::from(size.width) / 2.0, f64::from(size.height) / 2.0);
        self.zoom_by(factor, centre);
    }

    /// Resizes to `zoom`, keeping the image point under `anchor` fixed.
    fn zoom_to(&mut self, zoom: f64, anchor: Option<PhysicalPosition<f64>>) {
        let max = max_zoom(&self.image, self.scale, self.window.scale_factor());
        let zoom = zoom.clamp(self.min_zoom(), max);
        let ratio = zoom / self.zoom;
        self.zoom = zoom;
        let origin = self.window.outer_position();
        let _ = self
            .window
            .request_inner_size(display_size(&self.image, self.scale, zoom));
        // Resizing keeps the bottom-left corner on macOS, so always re-pin the top-left.
        if let Ok(origin) = origin {
            let (ax, ay) = anchor.map_or((0.0, 0.0), |a| (a.x, a.y));
            let x = origin.x as f64 + ax * (1.0 - ratio);
            let y = origin.y as f64 + ay * (1.0 - ratio);
            self.window.set_outer_position(PhysicalPosition::new(x, y));
        }
        self.window.request_redraw();
    }

    fn draw(&mut self) {
        let size = self.window.inner_size();
        let (Some(w), Some(h)) = (NonZeroU32::new(size.width), NonZeroU32::new(size.height)) else {
            return;
        };
        if self.surface.resize(w, h).is_err() {
            return;
        }
        if self
            .scaled
            .as_ref()
            .is_none_or(|(sw, sh, _)| (*sw, *sh) != (size.width, size.height))
        {
            let resized = if self.image.dimensions() == (size.width, size.height) {
                gfx::to_pixels(&self.image)
            } else {
                gfx::to_pixels(&imageops::resize(
                    &self.image,
                    size.width,
                    size.height,
                    FilterType::Triangle,
                ))
            };
            self.scaled = Some((size.width, size.height, resized));
        }
        let dimmed = self.dimmed();
        let (Ok(mut buffer), Some((_, _, pixels))) = (self.surface.buffer_mut(), &self.scaled)
        else {
            return;
        };
        frame(
            &mut buffer,
            pixels,
            size.width as i32,
            Look {
                locked: self.locked,
                focused: self.focused,
                scale: self.window.scale_factor() as f32,
                // A faded pin would fade its chip too: `float_readout` shows it instead.
                readout: self
                    .readout
                    .as_ref()
                    .filter(|_| !dimmed)
                    .map(|r| (r.full.as_str(), r.short.as_str())),
                badge: self.hovered || self.badge_until.is_some(),
            },
        );
        let _ = buffer.present();
    }
}

/// The window and surface for a pin showing `seed`.
fn open_window(
    event_loop: &ActiveEventLoop,
    seed: &PinSeed,
) -> Result<(Arc<Window>, PinSurface), Error> {
    let attributes = Window::default_attributes()
        .with_title("Pin")
        .with_decorations(false)
        .with_resizable(false)
        // Stay out of the way: the user's next keys belong to the app they were in.
        .with_active(false)
        .with_window_level(WindowLevel::AlwaysOnTop)
        .with_position(seed.at)
        .with_inner_size(display_size(&seed.image, seed.scale, seed.zoom));
    let window = Arc::new(event_loop.create_window(attributes)?);
    platform::float_on_all_spaces(&window);
    if seed.opacity < 1.0 {
        platform::set_opacity(&window, seed.opacity);
    }
    let surface = Surface::new(&Context::new(window.clone())?, window.clone())?;
    Ok((window, surface))
}

/// The largest zoom for an `image` at `scale` image pixels per point, in a window
/// of `window_scale` pixels per point: `MAX_ZOOM`, or less if the window would
/// pass `MAX_WINDOW_PIXELS`. Never below 100%, which is always allowed.
fn max_zoom(image: &RgbaImage, scale: f64, window_scale: f64) -> f64 {
    let pixels_at_100 =
        f64::from(image.width()) * f64::from(image.height()) * (window_scale / scale).powi(2);
    (MAX_WINDOW_PIXELS / pixels_at_100)
        .sqrt()
        .clamp(1.0, MAX_ZOOM)
}

/// What a pin shows besides its image.
pub(crate) struct Look<'a> {
    pub locked: bool,
    pub focused: bool,
    /// Pixels per point of the pin's window.
    pub scale: f32,
    /// A chip along the bottom: its text, e.g. "Opacity 60% · 0 resets", and a
    /// shorter one for narrow pins, e.g. "60%". Skipped when neither fits.
    pub readout: Option<(&'a str, &'a str)>,
    /// Whether a locked pin shows its badge (the pointer is over it, or it was just toggled).
    pub badge: bool,
}

/// How much of black the unfocused edge's outer line takes from the image.
const OUTER_LINE: u8 = 64;

/// Paints a pin: its resized image inside a 1 pt edge that shows whether it is
/// focused (accent) or locked (orange; with focus, an accent line inside it and
/// a dark hairline inside that),
/// a lock badge top right when locked and `look.badge`, and the readout chip.
/// The unfocused grey edge has a faint dark line outside it, so it still reads
/// on grey content.
pub(crate) fn frame(out: &mut [u32], pixels: &[u32], w: i32, look: Look) {
    out.copy_from_slice(pixels);
    let h = pixels.len() as i32 / w;
    let mut canvas = Canvas { px: out, w, h };
    let k = look.scale;
    let t = gfx::hairline(k);
    let window = Rect::new(0, 0, w, h);
    if look.locked {
        canvas.outline(window.inset(t), t, LOCKED);
        // Focus keeps its accent line just inside the orange edge, with a dark
        // hairline inside that: the accent then reads at 1× and over blue content.
        if look.focused {
            canvas.outline(window.inset(2 * t), t, ACCENT);
            canvas.outline(window.inset(3 * t), t, PANEL);
        }
    } else if look.focused {
        canvas.outline(window.inset(t), t, ACCENT);
    } else {
        for line in [
            Rect::new(0, 0, w, t),
            Rect::new(0, h - t, w, t),
            Rect::new(0, t, t, h - 2 * t),
            Rect::new(w - t, t, t, h - 2 * t),
        ] {
            canvas.tint(line, 0, OUTER_LINE);
        }
        canvas.outline(window.inset(2 * t), t, rgb(120, 120, 128));
    }
    if look.locked && look.badge {
        lock_badge(&mut canvas, k);
    }
    if let Some((text, (cw, ch))) = look.readout.and_then(|texts| fitting(texts, w, h, k)) {
        canvas.chip(((w - cw) / 2, h - ch - (CHIP_MARGIN * k) as i32), text, k);
    }
}

/// The first of the chip's texts that fits a `w` × `h` pin with a margin all
/// round, with its chip size.
fn fitting<'a>(
    (full, short): (&'a str, &'a str),
    w: i32,
    h: i32,
    k: f32,
) -> Option<(&'a str, (i32, i32))> {
    let margin = 2 * (CHIP_MARGIN * k) as i32;
    [full, short]
        .into_iter()
        .map(|text| (text, gfx::chip_size(text, k)))
        .find(|&(_, (cw, ch))| cw + margin <= w && ch + margin <= h)
}

/// A small chip with a padlock in the top right corner. It needs some room, so
/// pins under `BADGE_MIN` skip it.
fn lock_badge(canvas: &mut Canvas, k: f32) {
    let size = (BADGE * k).round() as i32;
    let margin = (6.0 * k).round() as i32;
    if (canvas.w as f32) < BADGE_MIN.0 * k || (canvas.h as f32) < BADGE_MIN.1 * k {
        return;
    }
    let chip = Rect::new(canvas.w - margin - size, margin, size, size);
    canvas.panel(chip, 6.0 * k, gfx::hairline(k));

    // Drawn on toolbar's 24-point grid: a shackle over a rounded body.
    let mut shackle = PathBuilder::new();
    shackle.move_to(8.5, 11.0);
    shackle.line_to(8.5, 8.5);
    shackle.cubic_to(8.5, 4.5, 15.5, 4.5, 15.5, 8.5);
    shackle.line_to(15.5, 11.0);
    let body = SkRect::from_ltrb(5.5, 11.0, 18.5, 20.5).and_then(|r| icon::rounded(r, 2.0));
    let glyph = (14.0 * k).round() as i32;
    let mask = toolbar::rasterise(shackle.finish().as_ref(), body.as_ref(), glyph);
    let inset = (size - glyph) / 2;
    canvas.mask(&mask, glyph, (chip.x + inset, chip.y + inset), LOCKED);
}

/// The zoom chip's text and its short form for narrow pins. Away from 100% it
/// says how to get back, as the opacity chip does.
fn zoom_texts(zoom: f64) -> (String, String) {
    let short = percent(zoom);
    if (zoom * 100.0).round() == 100.0 {
        (short.clone(), short)
    } else {
        (format!("{short} · 0 resets"), short)
    }
}

/// `fraction` as a whole percentage, e.g. "60%".
fn percent(fraction: f64) -> String {
    format!("{}%", (fraction * 100.0).round())
}

fn display_size(image: &RgbaImage, scale: f64, zoom: f64) -> LogicalSize<f64> {
    LogicalSize::new(
        image.width() as f64 / scale * zoom,
        image.height() as f64 / scale * zoom,
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_chip_shortens_for_narrow_pins_and_gives_way_to_tiny_ones() {
        let texts = ("Opacity 60% · 0 resets", "60%");
        let (full_w, _) = gfx::chip_size(texts.0, 1.0);
        let (short_w, _) = gfx::chip_size(texts.1, 1.0);
        let margin = 2 * CHIP_MARGIN as i32;
        let shown = |w, h| fitting(texts, w, h, 1.0).map(|(text, _)| text);
        assert_eq!(shown(full_w + margin, 200), Some("Opacity 60% · 0 resets"));
        assert_eq!(shown(full_w + margin - 1, 200), Some("60%"));
        assert_eq!(shown(short_w + margin - 1, 200), None);
        assert_eq!(shown(400, 20), None, "too short for the chip");
    }

    #[test]
    fn the_zoom_chip_says_how_to_reset_only_when_zoomed() {
        assert_eq!(zoom_texts(1.0), ("100%".into(), "100%".into()));
        assert_eq!(zoom_texts(1.5), ("150% · 0 resets".into(), "150%".into()));
    }

    #[test]
    fn only_a_pin_clear_of_every_area_counts_as_stranded() {
        let frame = |x, y| Frame {
            x,
            y,
            width: 100.0,
            height: 50.0,
        };
        let screen = frame(0.0, 0.0);
        assert!(overlaps(screen, frame(99.0, 49.0)), "a corner still shows");
        assert!(
            !overlaps(screen, frame(100.0, 0.0)),
            "touching isn't showing"
        );
        assert!(!overlaps(screen, frame(-500.0, -500.0)));
    }

    #[test]
    fn actual_size_names_the_opacity_only_when_there_is_some_to_restore() {
        assert_eq!(Command::ActualSize.label(false, false), "Actual Size");
        assert_eq!(
            Command::ActualSize.label(false, true),
            "Actual Size and Opacity"
        );
    }

    #[test]
    fn zoom_stops_at_the_pixel_budget_but_never_below_actual_size() {
        let image = |w, h| RgbaImage::new(w, h);
        // A small pin reaches the zoom limit; a 2880×1800 px one (1440×900 pt) stops near 1.7×.
        assert_eq!(max_zoom(&image(100, 100), 2.0, 2.0), MAX_ZOOM);
        let big = max_zoom(&image(2880, 1800), 2.0, 2.0);
        assert!((1.7..1.8).contains(&big), "{big}");
        assert_eq!(max_zoom(&image(8000, 6000), 2.0, 2.0), 1.0);
    }

    #[test]
    fn a_pin_is_kept_inside_the_visible_frame() {
        let area = Frame {
            x: 0.0,
            y: 25.0,
            width: 1000.0,
            height: 700.0,
        };
        let seed = |w, h, at: (f64, f64)| {
            PinSeed::new(RgbaImage::new(w, h), LogicalPosition::new(at.0, at.1), 2.0)
        };
        // 400×300 pt near the bottom right shifts back in, at full size.
        let moved = seed(800, 600, (900.0, 600.0)).fitted(area);
        assert_eq!((moved.zoom, moved.at.x, moved.at.y), (1.0, 600.0, 425.0));
        // 2000×1400 pt shrinks to half size, which then fills the area exactly.
        let shrunk = seed(4000, 2800, (500.0, 500.0)).fitted(area);
        assert_eq!((shrunk.zoom, shrunk.at.x, shrunk.at.y), (0.5, 0.0, 25.0));
    }
}
