//! Grabbing the screen: one frozen image per monitor, plus the frames of the
//! visible windows so the overlay can snap to them.

use image::RgbaImage;

/// A rectangle in global desktop points (top-left origin), the space macOS
/// and winit's logical coordinates share.
#[derive(Clone, Copy, Debug)]
pub struct Frame {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

pub struct Shot {
    pub monitor: Frame,
    pub image: RgbaImage,
}

pub struct Snapshot {
    pub shots: Vec<Shot>,
    /// How many monitors could not be captured; their screens stay uncovered.
    pub failed: usize,
}

/// Captures every monitor in parallel.
pub fn snapshot() -> Snapshot {
    let monitors = xcap::Monitor::all().unwrap_or_default();
    let total = monitors.len();
    let shots: Vec<Shot> = std::thread::scope(|scope| {
        let jobs: Vec<_> = monitors
            .into_iter()
            .map(|m| scope.spawn(move || shoot(&m)))
            .collect();
        jobs.into_iter()
            .filter_map(|job| job.join().ok().flatten())
            .collect()
    });
    Snapshot {
        failed: total - shots.len(),
        shots,
    }
}

fn shoot(m: &xcap::Monitor) -> Option<Shot> {
    let monitor = Frame {
        x: m.x().ok()? as f64,
        y: m.y().ok()? as f64,
        width: m.width().ok()? as f64,
        height: m.height().ok()? as f64,
    };
    Some(Shot {
        monitor,
        image: m.capture_image().ok()?,
    })
}

/// Backing scale of the monitor containing a global point.
pub fn scale_at((x, y): (f64, f64)) -> f64 {
    xcap::Monitor::from_point(x as i32, y as i32)
        .and_then(|m| m.scale_factor())
        .map_or(1.0, f64::from)
}

/// Frames of ordinary application windows, topmost first.
#[cfg(target_os = "macos")]
pub fn window_frames() -> Vec<Frame> {
    use std::ffi::c_void;

    use objc2_core_foundation::{CFDictionary, CFNumber, CFNumberType, CFString, CGRect};
    use objc2_core_graphics::{
        CGRectMakeWithDictionaryRepresentation, CGWindowListCopyWindowInfo, CGWindowListOption,
    };

    let Some(list) = CGWindowListCopyWindowInfo(
        CGWindowListOption::OptionOnScreenOnly | CGWindowListOption::ExcludeDesktopElements,
        0,
    ) else {
        return Vec::new();
    };

    let lookup = |dict: &CFDictionary, key: &str| {
        let key = CFString::from_str(key);
        let value = unsafe { dict.value((&*key as *const CFString).cast()) };
        (!value.is_null()).then_some(value)
    };
    let number = |dict: &CFDictionary, key: &str| {
        let number = lookup(dict, key)? as *const CFNumber;
        let mut out = 0f64;
        unsafe { (*number).value(CFNumberType::Float64Type, (&raw mut out).cast::<c_void>()) }
            .then_some(out)
    };

    let own_pid = std::process::id() as f64;
    (0..list.count())
        .filter_map(|i| {
            let dict = unsafe { &*(list.value_at_index(i) as *const CFDictionary) };
            // Layer 0 is normal app windows; this skips menu bars, docks and
            // invisible overlays that would otherwise swallow every hover.
            let ordinary = number(dict, "kCGWindowLayer")? == 0.0
                && number(dict, "kCGWindowAlpha")? > 0.0
                && number(dict, "kCGWindowOwnerPID")? != own_pid;
            if !ordinary {
                return None;
            }
            let bounds = lookup(dict, "kCGWindowBounds")? as *const CFDictionary;
            let mut rect = CGRect::default();
            unsafe { CGRectMakeWithDictionaryRepresentation(Some(&*bounds), &mut rect) }.then_some(
                Frame {
                    x: rect.origin.x,
                    y: rect.origin.y,
                    width: rect.size.width,
                    height: rect.size.height,
                },
            )
        })
        .collect()
}

#[cfg(not(target_os = "macos"))]
pub fn window_frames() -> Vec<Frame> {
    let own_pid = std::process::id();
    xcap::Window::all()
        .unwrap_or_default()
        .iter()
        .filter(|w| w.pid().is_ok_and(|pid| pid != own_pid) && !w.is_minimized().unwrap_or(true))
        .filter_map(|w| {
            Some(Frame {
                x: w.x().ok()? as f64,
                y: w.y().ok()? as f64,
                width: w.width().ok()? as f64,
                height: w.height().ok()? as f64,
            })
        })
        .collect()
}
