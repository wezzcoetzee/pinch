//! Annotation shapes and how they rasterise onto the captured image.
//!
//! Shapes keep their geometry in the overlay's screen pixels, so the selection
//! can still move or resize after drawing; `draw` translates them into the
//! selection's pixmap.

use tiny_skia::{
    FillRule, LineCap, LineJoin, Paint, PathBuilder, Pixmap, Point, Rect, Stroke, Transform,
};

use crate::gfx;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Tool {
    Rect,
    Oval,
    Arrow,
    Pen,
    Marker,
    Mosaic,
    Step,
    Text,
}

impl Tool {
    pub const ALL: [Tool; 8] = [
        Tool::Rect,
        Tool::Oval,
        Tool::Arrow,
        Tool::Pen,
        Tool::Marker,
        Tool::Mosaic,
        Tool::Step,
        Tool::Text,
    ];

    /// The key that selects the tool while capturing, as shown on the toolbar.
    pub const fn key(self) -> &'static str {
        match self {
            Tool::Rect => "R",
            Tool::Oval => "O",
            Tool::Arrow => "A",
            Tool::Pen => "D",
            Tool::Marker => "H",
            Tool::Mosaic => "M",
            Tool::Step => "N",
            Tool::Text => "T",
        }
    }

    pub fn from_key(key: &str) -> Option<Tool> {
        Tool::ALL
            .into_iter()
            .find(|tool| tool.key().eq_ignore_ascii_case(key))
    }
}

pub const PALETTE: [u32; 6] = [
    gfx::rgb(255, 59, 48),
    gfx::rgb(255, 204, 0),
    gfx::rgb(52, 199, 89),
    gfx::rgb(10, 132, 255),
    gfx::rgb(28, 28, 30),
    gfx::WHITE,
];

#[derive(Clone, Debug)]
enum Shape {
    Rect(Point, Point),
    Oval(Point, Point),
    Arrow(Point, Point),
    Pen(Vec<Point>),
    Marker(Vec<Point>),
    Mosaic(Point, Point),
    Step(Point, u32),
    Text(Point, String),
}

#[derive(Clone, Debug)]
pub struct Annotation {
    shape: Shape,
    color: u32,
    /// Stroke width in screen pixels; text and step badges scale from it.
    size: f32,
    /// The screen's backing scale: the fixed sizes below are points, so a
    /// badge or label is the same physical size at 1× and 2×.
    scale: f32,
}

/// Highlighter opacity; the stroke is one path, so overlaps don't build up.
const MARKER_ALPHA: u8 = 102;
/// Width of the contrasting outline around text, in points.
const HALO_POINTS: f32 = 1.0;
/// The outline separates text from busy content without reading as a sticker.
const HALO_ALPHA: u8 = 165;

/// A one-pixel outline (1× screens) needs more opacity to read as an edge
/// rather than a glow.
fn halo_alpha(halo: i32) -> u8 {
    if halo <= 1 { 215 } else { HALO_ALPHA }
}

/// The text size, in points, for a stroke size of `size` points: what a text
/// label draws at, and what the overlay's size readout reports.
pub fn text_points(size: f32) -> f32 {
    14.0 + size * 3.0
}

impl Annotation {
    /// `size` is the stroke width in device pixels; `scale` is the screen's backing scale.
    pub fn start(tool: Tool, at: Point, color: u32, size: f32, step: u32, scale: f32) -> Self {
        let shape = match tool {
            Tool::Rect => Shape::Rect(at, at),
            Tool::Oval => Shape::Oval(at, at),
            Tool::Arrow => Shape::Arrow(at, at),
            Tool::Pen => Shape::Pen(vec![at]),
            Tool::Marker => Shape::Marker(vec![at]),
            Tool::Mosaic => Shape::Mosaic(at, at),
            Tool::Step => Shape::Step(at, step),
            Tool::Text => Shape::Text(at, String::new()),
        };
        Self {
            shape,
            color,
            size,
            scale,
        }
    }

    pub fn drag_to(&mut self, p: Point) {
        match &mut self.shape {
            Shape::Rect(_, end)
            | Shape::Oval(_, end)
            | Shape::Arrow(_, end)
            | Shape::Mosaic(_, end) => *end = p,
            Shape::Pen(points) | Shape::Marker(points) => points.push(p),
            Shape::Step(..) | Shape::Text(..) => {}
        }
    }

    /// Whether the shape is worth keeping (a click without a drag is not).
    pub fn is_visible(&self) -> bool {
        let spans = |a: &Point, b: &Point| a.distance(*b) > 2.0;
        match &self.shape {
            Shape::Rect(a, b) | Shape::Oval(a, b) | Shape::Arrow(a, b) | Shape::Mosaic(a, b) => {
                spans(a, b)
            }
            Shape::Pen(points) | Shape::Marker(points) => points.len() > 1,
            Shape::Step(..) => true,
            Shape::Text(_, text) => !text.is_empty(),
        }
    }

    pub fn is_step(&self) -> bool {
        matches!(self.shape, Shape::Step(..))
    }

    pub fn set_size(&mut self, size: f32) {
        self.size = size;
    }

    /// Text editing; returns false when this is not a text annotation.
    pub fn edit_text(&mut self, edit: impl FnOnce(&mut String)) -> bool {
        match &mut self.shape {
            Shape::Text(_, text) => {
                edit(text);
                true
            }
            _ => false,
        }
    }

    /// The screen pixels a text label covers, measured with the same size and
    /// line height as [`Annotation::draw`] and with room for its caret, so the
    /// overlay can hit-test it and keep it inside the selection. `None` for any
    /// other shape.
    pub fn label_box(&self) -> Option<gfx::Rect> {
        let Shape::Text(at, text) = &self.shape else {
            return None;
        };
        let px = self.label_px();
        let caret_room = 2 * (self.scale.round() as i32).max(1);
        Some(gfx::Rect::new(
            at.x as i32,
            at.y as i32,
            gfx::text_width(text, px).max(1) + caret_room,
            (px * 1.3) as i32,
        ))
    }

    /// Moves a text label so it starts at screen pixel column `x`, keeping its
    /// row. Does nothing for any other shape.
    pub fn move_label_to(&mut self, x: i32) {
        if let Shape::Text(at, _) = &mut self.shape {
            at.x = x as f32;
        }
    }

    /// Draws onto a pixmap whose top-left sits at `origin` in screen pixels.
    pub fn draw(&self, pixmap: &mut Pixmap, origin: Point, caret: bool) {
        let shift = Transform::from_translate(-origin.x, -origin.y);
        let local = |p: &Point| Point::from_xy(p.x - origin.x, p.y - origin.y);
        let [r, g, b] = gfx::channels(self.color);
        let mut paint = Paint::default();
        paint.set_color_rgba8(r, g, b, 255);
        paint.anti_alias = true;
        let stroke = Stroke {
            width: self.size,
            line_cap: LineCap::Round,
            line_join: LineJoin::Round,
            ..Stroke::default()
        };

        match &self.shape {
            Shape::Rect(a, b) => {
                if let Some(path) = rect(a, b).map(PathBuilder::from_rect) {
                    pixmap.stroke_path(&path, &paint, &stroke, shift, None);
                }
            }
            Shape::Oval(a, b) => {
                if let Some(path) = rect(a, b).and_then(PathBuilder::from_oval) {
                    pixmap.stroke_path(&path, &paint, &stroke, shift, None);
                }
            }
            Shape::Arrow(a, b) => {
                draw_arrow(pixmap, *a, *b, self.size, self.scale, &paint, shift);
            }
            Shape::Pen(points) => stroke_polyline(pixmap, points, &paint, &stroke, shift),
            Shape::Marker(points) => {
                // Translucent source-over reads on light and dark content alike and
                // lets the text underneath show through.
                paint.set_color_rgba8(r, g, b, MARKER_ALPHA);
                let wide = Stroke {
                    width: self.size * 4.0,
                    line_cap: LineCap::Square,
                    ..stroke
                };
                stroke_polyline(pixmap, points, &paint, &wide, shift);
            }
            Shape::Mosaic(a, b) => pixelate(
                pixmap,
                local(a),
                local(b),
                (self.size * 3.0).max(6.0 * self.scale) as usize,
            ),
            Shape::Step(at, n) => {
                let radius = self.step_radius();
                // A faint dark ring, then a contrasting one, so the badge reads
                // on content of its own colour.
                let rings = [
                    (radius + 2.0 * self.scale, gfx::rgb(0, 0, 0), 70),
                    (radius + 1.5 * self.scale, halo_for(self.color), 255),
                    (radius, self.color, 255),
                ];
                for (r, color, alpha) in rings {
                    let [cr, cg, cb] = gfx::channels(color);
                    let mut disc = paint.clone();
                    disc.set_color_rgba8(cr, cg, cb, alpha);
                    if let Some(circle) = PathBuilder::from_circle(at.x, at.y, r) {
                        pixmap.fill_path(&circle, &disc, FillRule::Winding, shift, None);
                    }
                }
                let (label, px) = (n.to_string(), radius * 1.2);
                let p = local(at);
                let x = p.x as i32 - gfx::text_width(&label, px) / 2;
                let top = (p.y - gfx::ascent(px) * 0.55) as i32 - (px * 0.14) as i32;
                let ink = if self.color == gfx::WHITE {
                    gfx::rgb(28, 28, 30)
                } else {
                    gfx::WHITE
                };
                draw_text(pixmap, &label, px, x, top, ink);
            }
            Shape::Text(at, text) => {
                let px = self.label_px();
                let p = local(at);
                let (x, top) = (p.x as i32, p.y as i32);
                // Only text that would blend into what's under it gets an outline.
                let line_h = (px * 1.3) as i32;
                let under = (x, top, gfx::text_width(text, px).max(1), line_h);
                let halo = if clashing_share(pixmap, under, self.color, self.scale) >= 0.04 {
                    (HALO_POINTS * self.scale).round().max(1.0) as i32
                } else {
                    0
                };
                let halo_color = halo_for(self.color);
                draw_haloed_text(pixmap, text, px, (x, top), (self.color, halo_color), halo);
                if caret {
                    let bar = (self.scale.round() as i32).max(1);
                    let height = (gfx::ascent(px) + px * 0.22) as i32;
                    // A point clear of the last letter.
                    let caret_x = x + gfx::text_width(text, px) + self.scale.round() as i32;
                    fill_haloed_bar(
                        pixmap,
                        (caret_x, top, bar, height),
                        (self.color, halo_color),
                        halo,
                    );
                }
            }
        }
    }

    /// A text label's size in pixels. `size` is the stroke in pixels;
    /// text_points wants it in points.
    fn label_px(&self) -> f32 {
        text_points(self.size / self.scale) * self.scale
    }

    fn step_radius(&self) -> f32 {
        10.0 * self.scale + self.size * 2.0
    }
}

/// Relative luminance (WCAG) of an sRGB colour, 0 to 1.
fn luminance([r, g, b]: [u8; 3]) -> f32 {
    let linear = |c: u8| {
        let c = c as f32 / 255.0;
        if c <= 0.04045 {
            c / 12.92
        } else {
            ((c + 0.055) / 1.055).powf(2.4)
        }
    };
    0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
}

/// The share of the pixmap inside `(x, y, w, h)` that `ink` would blend into
/// (contrast under 3:1), sampled every 1.5 points so 1× and 2× agree.
fn clashing_share(
    pixmap: &Pixmap,
    (x, y, w, h): (i32, i32, i32, i32),
    ink: u32,
    scale: f32,
) -> f32 {
    let (pw, ph) = (pixmap.width() as i32, pixmap.height() as i32);
    let step = (1.5 * scale).round().max(1.0) as usize;
    let data = pixmap.data();
    let (mut clashing, mut n) = (0u32, 0u32);
    for sy in (y.max(0)..(y + h).min(ph)).step_by(step) {
        for sx in (x.max(0)..(x + w).min(pw)).step_by(step) {
            let i = ((sy * pw + sx) * 4) as usize;
            let under = luminance([data[i], data[i + 1], data[i + 2]]);
            clashing += u32::from(contrast(ink, under) < 3.0);
            n += 1;
        }
    }
    if n == 0 {
        0.0
    } else {
        clashing as f32 / n as f32
    }
}

/// The WCAG contrast ratio between `ink` and a background of luminance `under`.
fn contrast(ink: u32, under: f32) -> f32 {
    let ink = luminance(gfx::channels(ink));
    (ink.max(under) + 0.05) / (ink.min(under) + 0.05)
}

/// The outline that keeps ink readable: near-black behind light ink, white behind the rest.
fn halo_for(ink: u32) -> u32 {
    let [r, g, b] = gfx::channels(ink).map(f32::from);
    let luma = 0.299 * r + 0.587 * g + 0.114 * b;
    if luma > 170.0 {
        gfx::rgb(20, 20, 22)
    } else {
        gfx::WHITE
    }
}

/// Draws `text` with `halo` pixels of soft contrasting outline: the glyph
/// coverage, spread around the pen, is laid down once at [`halo_alpha`] so the
/// stamps don't stack into a hard edge; then the ink goes on top.
fn draw_haloed_text(
    pixmap: &mut Pixmap,
    text: &str,
    px: f32,
    (x, top): (i32, i32),
    (ink, halo_color): (u32, u32),
    halo: i32,
) {
    if halo == 0 {
        draw_text(pixmap, text, px, x, top, ink);
        return;
    }
    // Two rings of stamps, the full width and half of it, so the outline is
    // even rather than eight separate lumps.
    let ring = |r: i32| {
        let d = (r as f32 * std::f32::consts::FRAC_1_SQRT_2).round() as i32;
        [
            (r, 0),
            (-r, 0),
            (0, r),
            (0, -r),
            (d, d),
            (d, -d),
            (-d, d),
            (-d, -d),
        ]
    };
    let half = (halo / 2).max(1);
    let offsets: Vec<(i32, i32)> = ring(halo).into_iter().chain(ring(half)).collect();
    let (bx, by) = (x - halo, top - halo);
    let bw = gfx::text_width(text, px) + 2 * halo + 2;
    let bh = (px * 1.4).ceil() as i32 + 2 * halo;
    let mut mask = vec![0u8; (bw * bh).max(0) as usize];
    for (dx, dy) in offsets {
        gfx::draw_text(text, px, x + dx - bx, top + dy - by, |mx, my, a| {
            if (0..bw).contains(&mx) && (0..bh).contains(&my) {
                let m = &mut mask[(my * bw + mx) as usize];
                *m = (*m).max(a);
            }
        });
    }
    let halo_ink = gfx::channels(halo_color);
    for (i, &a) in mask.iter().enumerate().filter(|(_, a)| **a > 0) {
        let a = (a as u32 * halo_alpha(halo) as u32 / 255) as u8;
        let i = i as i32;
        blend_into(pixmap, (bx + i % bw, by + i / bw), halo_ink, a);
    }
    draw_text(pixmap, text, px, x, top, ink);
}

/// A solid `(x, y, w, h)` bar in `ink` with the same outline as the text beside it.
fn fill_haloed_bar(
    pixmap: &mut Pixmap,
    (x, y, w, h): (i32, i32, i32, i32),
    (ink, halo_color): (u32, u32),
    halo: i32,
) {
    let mut fill = |inflate: i32, color: u32, alpha: u8| {
        let [r, g, b] = gfx::channels(color);
        let mut paint = Paint::default();
        paint.set_color_rgba8(r, g, b, alpha);
        let bar = Rect::from_xywh(
            (x - inflate) as f32,
            (y - inflate) as f32,
            (w + 2 * inflate) as f32,
            (h + 2 * inflate) as f32,
        );
        if let Some(bar) = bar {
            pixmap.fill_rect(bar, &paint, Transform::identity(), None);
        }
    };
    fill(halo, halo_color, halo_alpha(halo));
    fill(0, ink, 255);
}

fn rect(a: &Point, b: &Point) -> Option<Rect> {
    Rect::from_ltrb(a.x.min(b.x), a.y.min(b.y), a.x.max(b.x), a.y.max(b.y))
}

fn stroke_polyline(
    pixmap: &mut Pixmap,
    points: &[Point],
    paint: &Paint,
    stroke: &Stroke,
    shift: Transform,
) {
    let mut pb = PathBuilder::new();
    let Some((first, rest)) = points.split_first() else {
        return;
    };
    pb.move_to(first.x, first.y);
    rest.iter().for_each(|p| pb.line_to(p.x, p.y));
    if let Some(path) = pb.finish() {
        pixmap.stroke_path(&path, paint, stroke, shift, None);
    }
}

fn draw_arrow(
    pixmap: &mut Pixmap,
    from: Point,
    to: Point,
    size: f32,
    scale: f32,
    paint: &Paint,
    shift: Transform,
) {
    let length = from.distance(to);
    if length < 1.0 {
        return;
    }
    let (dx, dy) = ((to.x - from.x) / length, (to.y - from.y) / length);
    let head = (size * 4.0).max(14.0 * scale).min(length);
    let half = head * 0.55;
    let base = Point::from_xy(to.x - dx * head, to.y - dy * head);

    let shaft = Stroke {
        width: size,
        line_cap: LineCap::Round,
        ..Stroke::default()
    };
    stroke_polyline(pixmap, &[from, base], paint, &shaft, shift);

    let mut pb = PathBuilder::new();
    pb.move_to(to.x, to.y);
    pb.line_to(base.x - dy * half, base.y + dx * half);
    pb.line_to(base.x + dy * half, base.y - dx * half);
    pb.close();
    if let Some(path) = pb.finish() {
        pixmap.fill_path(&path, paint, FillRule::Winding, shift, None);
    }
}

/// Replaces each `block`-sized cell inside the rectangle with its average colour.
fn pixelate(pixmap: &mut Pixmap, a: Point, b: Point, block: usize) {
    let (w, h) = (pixmap.width() as usize, pixmap.height() as usize);
    let clamp = |v: f32, max: usize| (v.max(0.0) as usize).min(max);
    let (x0, x1) = (clamp(a.x.min(b.x), w), clamp(a.x.max(b.x), w));
    let (y0, y1) = (clamp(a.y.min(b.y), h), clamp(a.y.max(b.y), h));
    let data = pixmap.data_mut();
    for by in (y0..y1).step_by(block) {
        for bx in (x0..x1).step_by(block) {
            let (ex, ey) = ((bx + block).min(x1), (by + block).min(y1));
            let cells = || (by..ey).flat_map(move |y| (bx..ex).map(move |x| (y * w + x) * 4));
            let mut sum = [0u32; 4];
            for i in cells() {
                (0..4).for_each(|c| sum[c] += data[i + c] as u32);
            }
            let n = ((ex - bx) * (ey - by)) as u32;
            for i in cells() {
                (0..4).for_each(|c| data[i + c] = (sum[c] / n) as u8);
            }
        }
    }
}

fn draw_text(pixmap: &mut Pixmap, text: &str, px: f32, x: i32, top: i32, color: u32) {
    let ink = gfx::channels(color);
    gfx::draw_text(text, px, x, top, |x, y, a| {
        blend_into(pixmap, (x, y), ink, a)
    });
}

/// Blends `ink` into one pixel with coverage `a`, ignoring pixels off the pixmap.
fn blend_into(pixmap: &mut Pixmap, (x, y): (i32, i32), ink: [u8; 3], a: u8) {
    let (w, h) = (pixmap.width() as i32, pixmap.height() as i32);
    if x < 0 || y < 0 || x >= w || y >= h {
        return;
    }
    let data = pixmap.data_mut();
    let i = ((y * w + x) * 4) as usize;
    let a = a as u32;
    for c in 0..3 {
        data[i + c] = ((ink[c] as u32 * a + data[i + c] as u32 * (255 - a)) / 255) as u8;
    }
    data[i + 3] = (a + data[i + 3] as u32 * (255 - a) / 255) as u8;
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn text_gets_an_outline_only_where_it_would_blend_in() {
        let red = PALETTE[0];
        let on = |bg: u32| contrast(red, luminance(gfx::channels(bg)));
        assert!(on(gfx::WHITE) >= 3.0, "red reads on white unaided");
        assert!(
            on(gfx::rgb(200, 60, 50)) < 3.0,
            "red on red needs the outline"
        );
    }

    #[test]
    fn step_badge_is_the_same_size_in_points_at_any_scale() {
        // Stroke width is 3 pt, which the overlay hands over in device pixels.
        let radius_pt = |scale: f32| {
            Annotation::start(Tool::Step, Point::zero(), gfx::WHITE, 3.0 * scale, 1, scale)
                .step_radius()
                / scale
        };
        assert_eq!(radius_pt(1.0), radius_pt(2.0));
    }

    #[test]
    fn marker_overlap_within_one_stroke_does_not_darken() {
        let mut pixmap = Pixmap::new(40, 20).unwrap();
        pixmap.fill(tiny_skia::Color::WHITE);
        let mut marker = Annotation::start(
            Tool::Marker,
            Point::from_xy(5.0, 10.0),
            0xFF0000,
            2.0,
            0,
            1.0,
        );
        // Out and back over the same line.
        marker.drag_to(Point::from_xy(35.0, 10.0));
        marker.drag_to(Point::from_xy(5.0, 10.0));
        marker.draw(&mut pixmap, Point::zero(), false);
        let at = |x: u32| pixmap.pixel(x, 10).unwrap();
        assert_eq!(at(20), at(30));
        assert!(at(20).green() < 255, "the marker should tint the pixel");
    }

    #[test]
    fn mosaic_replaces_each_block_with_its_average() {
        let mut pixmap = Pixmap::new(4, 4).unwrap();
        // Left half black, right half white: one 4px block averages to grey.
        for (i, px) in pixmap.data_mut().chunks_exact_mut(4).enumerate() {
            let v = if i % 4 < 2 { 0 } else { 255 };
            px.copy_from_slice(&[v, v, v, 255]);
        }
        pixelate(
            &mut pixmap,
            Point::from_xy(0.0, 0.0),
            Point::from_xy(4.0, 4.0),
            4,
        );
        assert!(
            pixmap
                .data()
                .chunks_exact(4)
                .all(|px| px == [127, 127, 127, 255])
        );
    }
}
