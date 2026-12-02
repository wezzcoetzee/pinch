//! Pinch's mark, crop corners around a pin head, for the menu bar and the
//! app icon.
//!
//! This module imports nothing from the crate, so `examples/icon.rs` can
//! include it to render the app bundle's icon set.

use tiny_skia::{
    Color, FillRule, GradientStop, LineCap, LineJoin, LinearGradient, Paint, Path, PathBuilder,
    Pixmap, Point, Rect, SpreadMode, Stroke, Transform,
};

/// The menu bar icon: a black mark on transparent, used as a template image.
pub fn template(size: u32) -> Pixmap {
    let mut pixmap = Pixmap::new(size, size).expect("non-zero size");
    let inset = size as f32 * 3.0 / 44.0;
    let area = Rect::from_xywh(
        inset,
        inset,
        size as f32 - 2.0 * inset,
        size as f32 - 2.0 * inset,
    );
    mark(&mut pixmap, area.expect("positive size"), &solid(0, 0, 0));
    pixmap
}

/// The app icon: a white mark on a blue rounded square, on Apple's icon grid
/// (the body fills about 80% of the canvas). Only the bundle script uses it.
#[allow(dead_code)]
pub fn app_icon(size: u32) -> Pixmap {
    let mut pixmap = Pixmap::new(size, size).expect("non-zero size");
    let s = size as f32;
    let body = Rect::from_xywh(s * 0.1, s * 0.1, s * 0.8, s * 0.8).expect("positive size");

    let mut background = Paint {
        anti_alias: true,
        ..Paint::default()
    };
    background.shader = LinearGradient::new(
        Point::from_xy(body.left(), body.top()),
        Point::from_xy(body.right(), body.bottom()),
        vec![
            GradientStop::new(0.0, Color::from_rgba8(58, 160, 255, 255)),
            GradientStop::new(1.0, Color::from_rgba8(10, 95, 214, 255)),
        ],
        SpreadMode::Pad,
        Transform::identity(),
    )
    .expect("two distinct stops");
    if let Some(path) = rounded(body, body.width() * 0.225) {
        pixmap.fill_path(
            &path,
            &background,
            FillRule::Winding,
            Transform::identity(),
            None,
        );
    }

    let span = body.width() * 0.56;
    let at = s / 2.0 - span / 2.0;
    let area = Rect::from_xywh(at, at, span, span).expect("positive size");
    mark(&mut pixmap, area, &solid(255, 255, 255));
    pixmap
}

/// Draws the mark so it fills the square `area`, stroke included.
fn mark(pixmap: &mut Pixmap, area: Rect, paint: &Paint) {
    let width = area.width() * 0.13;
    let (x, y) = (area.x() + width / 2.0, area.y() + width / 2.0);
    let span = area.width() - width;
    let arm = span / 3.0;

    let mut corners = PathBuilder::new();
    corners.move_to(x, y + arm);
    corners.line_to(x, y);
    corners.line_to(x + arm, y);
    corners.move_to(x + span, y + span - arm);
    corners.line_to(x + span, y + span);
    corners.line_to(x + span - arm, y + span);
    let stroke = Stroke {
        width,
        line_cap: LineCap::Round,
        line_join: LineJoin::Round,
        ..Stroke::default()
    };
    if let Some(path) = corners.finish() {
        pixmap.stroke_path(&path, paint, &stroke, Transform::identity(), None);
    }

    let half = area.width() / 2.0;
    if let Some(head) = PathBuilder::from_circle(area.x() + half, area.y() + half, span * 0.2) {
        pixmap.fill_path(&head, paint, FillRule::Winding, Transform::identity(), None);
    }
}

fn solid(r: u8, g: u8, b: u8) -> Paint<'static> {
    let mut paint = Paint {
        anti_alias: true,
        ..Paint::default()
    };
    paint.set_color_rgba8(r, g, b, 255);
    paint
}

/// A rounded rectangle with circular corners of `radius`.
pub fn rounded(r: Rect, radius: f32) -> Option<Path> {
    let (left, top, right, bottom) = (r.left(), r.top(), r.right(), r.bottom());
    // Distance from a corner to its Bézier control points for a circular arc.
    let k = radius * (1.0 - 0.5523);
    let mut p = PathBuilder::new();
    p.move_to(left + radius, top);
    p.line_to(right - radius, top);
    p.cubic_to(right - k, top, right, top + k, right, top + radius);
    p.line_to(right, bottom - radius);
    p.cubic_to(right, bottom - k, right - k, bottom, right - radius, bottom);
    p.line_to(left + radius, bottom);
    p.cubic_to(left + k, bottom, left, bottom - k, left, bottom - radius);
    p.line_to(left, top + radius);
    p.cubic_to(left, top + k, left + k, top, left + radius, top);
    p.close();
    p.finish()
}
