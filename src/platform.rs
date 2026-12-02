//! The few things winit can't do portably: window levels above the menu bar,
//! whole-window opacity, rounded window corners (and a shadow that follows
//! them), the free part of a screen (clear of the Dock), the global cursor
//! position, the modifier keys held now, native context menus, the system's
//! double-click speed, the Screen Recording permission and the login item.

use std::time::Duration;

use crate::capture::Frame;

/// The double-click interval where the system doesn't say.
const DOUBLE_CLICK: Duration = Duration::from_millis(350);

/// How close in time two clicks must be to make a double-click: the system
/// setting (slower for people who need it), else 350 ms.
pub fn double_click_interval() -> Duration {
    imp::double_click_interval()
        .filter(|interval| !interval.is_zero())
        .unwrap_or(DOUBLE_CLICK)
}

#[cfg(target_os = "macos")]
mod imp {
    use super::Frame;

    use objc2::msg_send;
    use objc2::rc::Retained;
    use std::time::Duration;

    use objc2::runtime::{AnyClass, AnyObject, Bool};
    use objc2_app_kit::{NSView, NSWindow, NSWindowCollectionBehavior};
    use objc2_core_graphics::CGEvent;
    use tray_icon::menu::{ContextMenu, Menu};
    use winit::keyboard::ModifiersState;
    use winit::raw_window_handle::{HasWindowHandle, RawWindowHandle};
    use winit::window::Window;

    /// `NSScreenSaverWindowLevel`: above the menu bar, the Dock and floating panels.
    const OVERLAY_LEVEL: isize = 1000;

    fn ns_view(window: &Window) -> Option<*mut std::ffi::c_void> {
        match window.window_handle().ok()?.as_raw() {
            RawWindowHandle::AppKit(handle) => Some(handle.ns_view.as_ptr()),
            _ => None,
        }
    }

    fn ns_window(window: &Window) -> Option<Retained<NSWindow>> {
        // SAFETY: winit hands out a live NSView, and we are on the main thread.
        unsafe { (*ns_view(window)?.cast::<NSView>()).window() }
    }

    pub fn raise_overlay(window: &Window) {
        if let Some(w) = ns_window(window) {
            w.setLevel(OVERLAY_LEVEL);
            w.setCollectionBehavior(
                NSWindowCollectionBehavior::CanJoinAllSpaces
                    | NSWindowCollectionBehavior::FullScreenAuxiliary
                    | NSWindowCollectionBehavior::Stationary,
            );
        }
    }

    pub fn float_on_all_spaces(window: &Window) {
        if let Some(w) = ns_window(window) {
            w.setCollectionBehavior(
                NSWindowCollectionBehavior::CanJoinAllSpaces
                    | NSWindowCollectionBehavior::FullScreenAuxiliary,
            );
        }
    }

    pub fn set_opacity(window: &Window, opacity: f64) {
        if let Some(w) = ns_window(window) {
            w.setAlphaValue(opacity);
        }
    }

    /// Clips a transparent window's content to rounded corners of `radius` points.
    /// The software surface carries no alpha, so the layer does the clipping.
    pub fn round_corners(window: &Window, radius: f64) {
        let Some(view) = ns_view(window) else {
            return;
        };
        // SAFETY: `view` is the live NSView backing `window`; these are plain
        // NSView and CALayer messages with the argument types AppKit declares.
        unsafe {
            let view = &*view.cast::<AnyObject>();
            let _: () = msg_send![view, setWantsLayer: Bool::YES];
            let layer: Option<Retained<AnyObject>> = msg_send![view, layer];
            if let Some(layer) = layer {
                let _: () = msg_send![&*layer, setCornerRadius: radius];
                let _: () = msg_send![&*layer, setMasksToBounds: Bool::YES];
            }
        }
    }

    /// Makes the window's shadow follow what it shows now. The system draws the
    /// shadow around the window's opaque pixels, so call this after the first
    /// paint: a window clipped to rounded corners then gets a rounded shadow.
    pub fn invalidate_shadow(window: &Window) {
        if let Some(w) = ns_window(window) {
            w.invalidateShadow();
        }
    }

    /// `NSEvent.doubleClickInterval`, the System Settings double-click speed.
    pub fn double_click_interval() -> Option<Duration> {
        let class = AnyClass::get(c"NSEvent")?;
        // SAFETY: a plain class getter that returns an NSTimeInterval (seconds).
        let seconds: f64 = unsafe { msg_send![class, doubleClickInterval] };
        Duration::try_from_secs_f64(seconds).ok()
    }

    /// Whether the system appearance is dark, for the cards pins show.
    pub fn dark_mode() -> bool {
        use objc2_foundation::NSString;
        let Some(class) = AnyClass::get(c"NSApplication") else {
            return false;
        };
        // SAFETY: plain NSApplication / NSAppearance getters on the main thread.
        unsafe {
            let app: Option<Retained<AnyObject>> = msg_send![class, sharedApplication];
            let Some(app) = app else { return false };
            let appearance: Option<Retained<AnyObject>> = msg_send![&*app, effectiveAppearance];
            let Some(appearance) = appearance else {
                return false;
            };
            let name: Option<Retained<NSString>> = msg_send![&*appearance, name];
            name.is_some_and(|name| name.to_string().contains("Dark"))
        }
    }

    /// The part of the screen at `monitor` that the menu bar and Dock leave free,
    /// in the same global top-left points. None if no NSScreen matches.
    pub fn visible_frame(monitor: Frame) -> Option<Frame> {
        use objc2_core_foundation::CGRect;

        let class = AnyClass::get(c"NSScreen")?;
        // SAFETY: plain NSScreen / NSArray getters on the main thread; the
        // selectors and their CGRect / NSUInteger types are AppKit's.
        unsafe {
            let screens: Retained<AnyObject> = msg_send![class, screens];
            let count: usize = msg_send![&*screens, count];
            let screen =
                |i: usize| -> Retained<AnyObject> { msg_send![&*screens, objectAtIndex: i] };
            // Cocoa measures up from the primary screen's bottom-left corner.
            let primary: CGRect = msg_send![&*screen(0), frame];
            let top_left = |r: CGRect| Frame {
                x: r.origin.x,
                y: primary.size.height - r.origin.y - r.size.height,
                width: r.size.width,
                height: r.size.height,
            };
            (0..count).find_map(|i| {
                let screen = screen(i);
                let frame: CGRect = msg_send![&*screen, frame];
                let frame = top_left(frame);
                if (frame.x - monitor.x).abs() > 1.0 || (frame.y - monitor.y).abs() > 1.0 {
                    return None;
                }
                let visible: CGRect = msg_send![&*screen, visibleFrame];
                Some(top_left(visible))
            })
        }
    }

    /// Global cursor position in desktop points.
    pub fn cursor_position() -> Option<(f64, f64)> {
        let event = CGEvent::new(None)?;
        let p = CGEvent::location(Some(&event));
        Some((p.x, p.y))
    }

    /// The modifier keys held right now, whichever window has the focus
    /// (`NSEvent.modifierFlags`). Windows only hear about changes while key.
    pub fn modifiers_now() -> ModifiersState {
        // NSEventModifierFlags' device-independent bits.
        const MODIFIERS: [(usize, ModifiersState); 4] = [
            (1 << 17, ModifiersState::SHIFT),
            (1 << 18, ModifiersState::CONTROL),
            (1 << 19, ModifiersState::ALT),
            (1 << 20, ModifiersState::SUPER),
        ];
        let Some(class) = AnyClass::get(c"NSEvent") else {
            return ModifiersState::empty();
        };
        // SAFETY: a plain class getter that returns an NSEventModifierFlags (NSUInteger).
        let flags: usize = unsafe { msg_send![class, modifierFlags] };
        MODIFIERS
            .into_iter()
            .filter(|&(bit, _)| flags & bit != 0)
            .fold(ModifiersState::empty(), |held, (_, state)| held | state)
    }

    pub fn show_menu(window: &Window, menu: &Menu) {
        if let Some(view) = ns_view(window) {
            // SAFETY: `view` is the live NSView backing `window`.
            unsafe { menu.show_context_menu_for_nsview(view, None) };
        }
    }

    /// Whether macOS lets Pinch read the screen. Without it, captures only
    /// show the wallpaper. macOS may not report a new grant until Pinch restarts.
    pub fn screen_recording_allowed() -> bool {
        objc2_core_graphics::CGPreflightScreenCaptureAccess()
    }

    /// Adds Pinch to the Screen Recording list (showing the system prompt the
    /// first time) and opens that page of System Settings, or says why it couldn't.
    pub fn open_screen_recording_settings() -> std::io::Result<()> {
        objc2_core_graphics::CGRequestScreenCaptureAccess();
        const PANE: &str =
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture";
        let status = std::process::Command::new("open").arg(PANE).status()?;
        if status.success() {
            Ok(())
        } else {
            Err(std::io::Error::other(format!("open exited with {status}")))
        }
    }

    // `SMAppService` lives in ServiceManagement, which nothing else links.
    #[link(name = "ServiceManagement", kind = "framework")]
    unsafe extern "C" {}

    /// `SMAppServiceStatusEnabled` and `SMAppServiceStatusRequiresApproval`.
    const LOGIN_ENABLED: isize = 1;
    const LOGIN_NEEDS_APPROVAL: isize = 2;

    /// `SMAppService.mainApp`, Pinch's own login item. None before macOS 13, and
    /// when Pinch runs as a bare binary (`cargo run`), which has nothing to register.
    fn login_service() -> Option<Retained<AnyObject>> {
        let bundle = AnyClass::get(c"NSBundle")?;
        let service = AnyClass::get(c"SMAppService")?;
        // SAFETY: plain class and instance getters on NSBundle and SMAppService.
        unsafe {
            let main: Retained<AnyObject> = msg_send![bundle, mainBundle];
            let id: Option<Retained<AnyObject>> = msg_send![&*main, bundleIdentifier];
            id?;
            msg_send![service, mainAppService]
        }
    }

    fn login_status(service: &AnyObject) -> isize {
        // SAFETY: `status` is an SMAppServiceStatus (NSInteger) property.
        unsafe { msg_send![service, status] }
    }

    /// Whether Pinch opens at login. None where that can't be set.
    pub fn launches_at_login() -> Option<bool> {
        login_service().map(|service| login_status(&service) == LOGIN_ENABLED)
    }

    /// Adds Pinch to the login items or removes it, or says why it couldn't.
    pub fn set_launch_at_login(on: bool) -> Result<(), String> {
        use objc2_foundation::NSError;

        let service = login_service().ok_or("needs Pinch.app on macOS 13 or later")?;
        // SAFETY: SMAppService's register/unregister, which return BOOL and an NSError.
        let result: Result<(), Retained<NSError>> = unsafe {
            if on {
                msg_send![&*service, registerAndReturnError: _]
            } else {
                msg_send![&*service, unregisterAndReturnError: _]
            }
        };
        result.map_err(|error| error.localizedDescription().to_string())?;
        // Turned off in System Settings before: registering again can't override that.
        if on && login_status(&service) == LOGIN_NEEDS_APPROVAL {
            // SAFETY: a class method that takes and returns nothing.
            let _: () = unsafe { msg_send![service.class(), openSystemSettingsLoginItems] };
            return Err("allow Pinch in Login Items".into());
        }
        Ok(())
    }

    unsafe extern "C" {
        fn malloc_zone_pressure_relief(zone: *mut std::ffi::c_void, goal: usize) -> usize;
    }

    /// Returns freed pages to the OS. macOS malloc otherwise keeps the
    /// closed overlay's screen-sized buffers cached and counted against us.
    pub fn trim_heap() {
        // SAFETY: a null zone means every zone, and a goal of 0 means "as much as possible".
        unsafe { malloc_zone_pressure_relief(std::ptr::null_mut(), 0) };
    }
}

#[cfg(not(target_os = "macos"))]
mod imp {
    use std::time::Duration;

    use tray_icon::menu::Menu;
    use winit::keyboard::ModifiersState;
    use winit::window::Window;

    use super::Frame;

    pub fn raise_overlay(_: &Window) {}
    pub fn float_on_all_spaces(_: &Window) {}
    pub fn set_opacity(_: &Window, _: f64) {}
    pub fn round_corners(_: &Window, _: f64) {}
    pub fn invalidate_shadow(_: &Window) {}
    pub fn double_click_interval() -> Option<Duration> {
        None
    }
    pub fn dark_mode() -> bool {
        false
    }
    pub fn visible_frame(_: Frame) -> Option<Frame> {
        None
    }
    pub fn cursor_position() -> Option<(f64, f64)> {
        None
    }
    pub fn modifiers_now() -> ModifiersState {
        ModifiersState::empty()
    }
    pub fn show_menu(_: &Window, _: &Menu) {}
    pub fn screen_recording_allowed() -> bool {
        true
    }
    pub fn open_screen_recording_settings() -> std::io::Result<()> {
        Ok(())
    }
    pub fn launches_at_login() -> Option<bool> {
        None
    }
    pub fn set_launch_at_login(_: bool) -> Result<(), String> {
        Err("not supported here".into())
    }
    pub fn trim_heap() {}
}

pub use imp::*;

/// The monitor under `point` (global points), else the primary one.
pub fn monitor_at(point: Option<(f64, f64)>) -> Option<xcap::Monitor> {
    point
        .and_then(|(x, y)| xcap::Monitor::from_point(x as i32, y as i32).ok())
        .or_else(|| {
            xcap::Monitor::all()
                .ok()?
                .into_iter()
                .find(|m| m.is_primary().unwrap_or(false))
        })
}

/// What a notice or a new pin may use of `monitor`, in global points: the screen
/// less the menu bar and Dock. None if the monitor can't be read.
pub fn free_frame(monitor: &xcap::Monitor) -> Option<Frame> {
    let frame = Frame {
        x: monitor.x().ok()? as f64,
        y: monitor.y().ok()? as f64,
        width: monitor.width().ok()? as f64,
        height: monitor.height().ok()? as f64,
    };
    Some(visible_frame(frame).unwrap_or(frame))
}

/// The free part of every screen, in global points.
pub fn free_frames() -> Vec<Frame> {
    xcap::Monitor::all()
        .unwrap_or_default()
        .iter()
        .filter_map(free_frame)
        .collect()
}
