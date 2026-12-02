//! Software drawing primitives shared by the capture overlay and pins.
//!
//! Frame buffers are softbuffer's `0RGB` `u32` pixels. Text is rasterised with
//! ab_glyph from a system font that is mapped the first time it is needed.

use std::sync::OnceLock;

use ab_glyph::{Font, FontRef, Glyph, PxScale, ScaleFont, point};
use image::RgbaImage;
use memmap2::Mmap;
use tiny_skia::{FillRule, Paint, Pixmap, Rect as SkRect, Transform};

pub const ACCENT: u32 = rgb(10, 132, 255);
pub const WHITE: u32 = rgb(255, 255, 255);
/// Overlay chrome: the toolbar, size label and magnifier panels.
pub const PANEL: u32 = rgb(28, 28, 30);
pub const PANEL_HOVER: u32 = rgb(62, 62, 66);
pub const PANEL_EDGE: u32 = rgb(80, 80, 86);
/// Secondary text on panels.
pub const HINT: u32 = rgb(190, 190, 198);

pub const fn rgb(r: u8, g: u8, b: u8) -> u32 {
    (r as u32) << 16 | (g as u32) << 8 | b as u32
}

pub const fn channels(c: u32) -> [u8; 3] {
    [(c >> 16) as u8, (c >> 8) as u8, c as u8]
}

/// Halves every channel: the cheap dimming used outside the selection.
pub const fn darken(c: u32) -> u32 {
    (c >> 1) & 0x7F_7F7F
}

pub fn blend(dst: u32, src: u32, alpha: u8) -> u32 {
    let mix =
        |d: u8, s: u8| ((s as u32 * alpha as u32 + d as u32 * (255 - alpha as u32)) / 255) as u8;
    let ([dr, dg, db], [sr, sg, sb]) = (channels(dst), channels(src));
    rgb(mix(dr, sr), mix(dg, sg), mix(db, sb))
}

pub fn hex(c: u32) -> String {
    format!("#{:06X}", c & 0xFF_FFFF)
}

pub fn rgb_string(c: u32) -> String {
    let [r, g, b] = channels(c);
    format!("rgb({r}, {g}, {b})")
}

pub fn parse_hex(text: &str) -> Option<u32> {
    let digits = text.trim().strip_prefix('#').unwrap_or(text.trim());
    (digits.len() == 6)
        .then(|| u32::from_str_radix(digits, 16).ok())
        .flatten()
}

/// The bottom-centre messages (the HUD and the capture's hint and warning
/// pills) share one shape: a capsule this tall, in points, with text this size.
pub const PILL_HEIGHT: f32 = 32.0;
pub const PILL_TEXT: f32 = 13.0;

/// Small label chips (the size label, hover names, pin readouts): text size,
/// side padding and height, in points.
const CHIP_TEXT: f32 = 11.0;
const CHIP_PAD: f32 = 6.0;
const CHIP_HEIGHT: f32 = 20.0;
pub const CHIP_RADIUS: f32 = 6.0;

/// The size in pixels of a [`Canvas::chip`] holding `text`.
pub fn chip_size(text: &str, scale: f32) -> (i32, i32) {
    let pad = (CHIP_PAD * scale).round() as i32;
    (
        text_width(text, CHIP_TEXT * scale) + 2 * pad,
        (CHIP_HEIGHT * scale).round() as i32,
    )
}

/// One point in pixels at `scale`, never less than a pixel: the width of
/// chrome edges.
pub fn hairline(scale: f32) -> i32 {
    (scale.round() as i32).max(1)
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Rect {
    pub x: i32,
    pub y: i32,
    pub w: i32,
    pub h: i32,
}

impl Rect {
    pub const fn new(x: i32, y: i32, w: i32, h: i32) -> Self {
        Self { x, y, w, h }
    }

    /// The rectangle spanned by two corners, in either order.
    pub fn spanning((ax, ay): (i32, i32), (bx, by): (i32, i32)) -> Self {
        Self::new(ax.min(bx), ay.min(by), (ax - bx).abs(), (ay - by).abs())
    }

    pub const fn right(self) -> i32 {
        self.x + self.w
    }

    pub const fn bottom(self) -> i32 {
        self.y + self.h
    }

    pub const fn is_empty(self) -> bool {
        self.w <= 0 || self.h <= 0
    }

    pub const fn contains(self, (x, y): (i32, i32)) -> bool {
        x >= self.x && x < self.right() && y >= self.y && y < self.bottom()
    }

    pub fn intersect(self, other: Rect) -> Rect {
        let (x, y) = (self.x.max(other.x), self.y.max(other.y));
        let w = (self.right().min(other.right()) - x).max(0);
        let h = (self.bottom().min(other.bottom()) - y).max(0);
        Rect::new(x, y, w, h)
    }

    pub const fn inset(self, d: i32) -> Rect {
        Rect::new(self.x + d, self.y + d, self.w - 2 * d, self.h - 2 * d)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Weight {
    Regular,
    /// Semibold, for titles. SF is a variable font, so this is the same file
    /// at another point on its weight axis.
    Bold,
}

/// The UI font. The file is memory-mapped rather than read, so its pages stay
/// clean and shared with the OS instead of counting against our footprint.
fn font(weight: Weight) -> &'static FontRef<'static> {
    static BOLD: OnceLock<FontRef<'static>> = OnceLock::new();
    match weight {
        Weight::Regular => regular(),
        Weight::Bold => BOLD.get_or_init(|| {
            use ab_glyph::VariableFont;
            let mut bold = regular().clone();
            // Fonts without a weight axis stay regular.
            bold.set_variation(b"wght", 600.0);
            bold
        }),
    }
}

fn regular() -> &'static FontRef<'static> {
    static FONT: OnceLock<FontRef<'static>> = OnceLock::new();
    FONT.get_or_init(|| {
        const CANDIDATES: &[&str] = &[
            "/System/Library/Fonts/SFNS.ttf",
            "/System/Library/Fonts/Helvetica.ttc",
            "C:\\Windows\\Fonts\\segoeui.ttf",
            "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
            "/usr/share/fonts/TTF/DejaVuSans.ttf",
        ];
        CANDIDATES
            .iter()
            .find_map(|path| {
                let file = std::fs::File::open(path).ok()?;
                // SAFETY: system font files are not modified while we run.
                let map: &'static Mmap = Box::leak(Box::new(unsafe { Mmap::map(&file) }.ok()?));
                FontRef::try_from_slice(&map[..]).ok()
            })
            .expect("no usable system font found")
    })
}

/// ab_glyph scales by the font's whole line height (ascent − descent), but a
/// point size names the em; this turns an em of `px` pixels into ab_glyph's scale.
fn em(font: &FontRef, px: f32) -> PxScale {
    let units_per_em = font.units_per_em().unwrap_or(1000.0);
    PxScale::from(px * font.height_unscaled() / units_per_em)
}

pub fn ascent(px: f32) -> f32 {
    let font = regular();
    font.as_scaled(em(font, px)).ascent()
}

/// Lays out one line, yielding each glyph positioned on the pen.
fn layout(text: &str, weight: Weight, px: f32, x: f32, baseline: f32) -> (Vec<Glyph>, f32) {
    let font = font(weight);
    let scale = em(font, px);
    let scaled = font.as_scaled(scale);
    let mut pen = x;
    let mut previous = None;
    let glyphs = text
        .chars()
        .map(|ch| {
            let id = scaled.glyph_id(ch);
            if let Some(previous) = previous {
                pen += scaled.kern(previous, id);
            }
            previous = Some(id);
            let glyph = id.with_scale_and_position(scale, point(pen, baseline));
            pen += scaled.h_advance(id);
            glyph
        })
        .collect();
    (glyphs, pen - x)
}

/// The `top` that vertically centres a line's capitals in a box.
pub fn centered_top(box_y: i32, box_h: i32, px: f32) -> i32 {
    box_y + box_h / 2 + (px * 0.36) as i32 - ascent(px) as i32
}

/// Word-wraps `text` into lines no wider than `max_w` pixels. Newlines start new lines.
pub fn wrap(text: &str, px: f32, max_w: i32) -> Vec<String> {
    let mut lines = Vec::new();
    for paragraph in text.lines() {
        let mut line = String::new();
        for word in paragraph.split_whitespace() {
            let candidate = if line.is_empty() {
                word.to_owned()
            } else {
                format!("{line} {word}")
            };
            if !line.is_empty() && text_width(&candidate, px) > max_w {
                lines.push(std::mem::replace(&mut line, word.to_owned()));
            } else {
                line = candidate;
            }
        }
        lines.push(line);
    }
    lines
}

pub fn text_width(text: &str, px: f32) -> i32 {
    weighted_width(text, Weight::Regular, px)
}

pub fn weighted_width(text: &str, weight: Weight, px: f32) -> i32 {
    layout(text, weight, px, 0.0, 0.0).1.round() as i32
}

/// Rasterises one line of text, calling `plot(x, y, coverage)` for every
/// covered pixel. `(x, top)` is the top-left of the line box.
pub fn draw_text(text: &str, px: f32, x: i32, top: i32, plot: impl FnMut(i32, i32, u8)) {
    draw_weighted(text, Weight::Regular, px, x, top, plot);
}

pub fn draw_weighted(
    text: &str,
    weight: Weight,
    px: f32,
    x: i32,
    top: i32,
    mut plot: impl FnMut(i32, i32, u8),
) {
    let (glyphs, _) = layout(text, weight, px, x as f32, top as f32 + ascent(px));
    let font = font(weight);
    for outlined in glyphs.into_iter().filter_map(|g| font.outline_glyph(g)) {
        let bounds = outlined.px_bounds();
        outlined.draw(|gx, gy, coverage| {
            let alpha = (coverage * 255.0).round() as u8;
            if alpha > 0 {
                plot(
                    bounds.min.x as i32 + gx as i32,
                    bounds.min.y as i32 + gy as i32,
                    alpha,
                );
            }
        });
    }
}

/// A mutable view over a frame buffer.
pub struct Canvas<'a> {
    pub px: &'a mut [u32],
    pub w: i32,
    pub h: i32,
}

impl Canvas<'_> {
    fn rows(&mut self, r: Rect, mut f: impl FnMut(&mut [u32])) {
        let r = r.intersect(Rect::new(0, 0, self.w, self.h));
        // An empty intersection can keep an off-canvas x, which would index past the buffer.
        if r.is_empty() {
            return;
        }
        for y in r.y..r.bottom() {
            let start = (y * self.w + r.x) as usize;
            f(&mut self.px[start..start + r.w as usize]);
        }
    }

    pub fn fill(&mut self, r: Rect, c: u32) {
        self.rows(r, |row| row.fill(c));
    }

    pub fn tint(&mut self, r: Rect, c: u32, alpha: u8) {
        self.rows(r, |row| {
            row.iter_mut().for_each(|p| *p = blend(*p, c, alpha))
        });
    }

    /// Draws a border of thickness `t` just outside `r`.
    pub fn outline(&mut self, r: Rect, t: i32, c: u32) {
        let o = r.inset(-t);
        self.fill(Rect::new(o.x, o.y, o.w, t), c);
        self.fill(Rect::new(o.x, r.bottom(), o.w, t), c);
        self.fill(Rect::new(o.x, r.y, t, r.h), c);
        self.fill(Rect::new(r.right(), r.y, t, r.h), c);
    }

    /// Blends `c` into one pixel with coverage `a`, ignoring pixels off the canvas.
    fn plot(&mut self, x: i32, y: i32, c: u32, a: u8) {
        if x >= 0 && y >= 0 && x < self.w && y < self.h {
            let p = &mut self.px[(y * self.w + x) as usize];
            *p = blend(*p, c, a);
        }
    }

    pub fn text(&mut self, text: &str, px: f32, x: i32, top: i32, c: u32) {
        self.weighted(text, Weight::Regular, px, x, top, c);
    }

    pub fn weighted(&mut self, text: &str, weight: Weight, px: f32, x: i32, top: i32, c: u32) {
        draw_weighted(text, weight, px, x, top, |x, y, a| self.plot(x, y, c, a));
    }

    /// Fills a rounded rectangle, anti-aliased. A radius of half the shorter
    /// side gives a pill or a circle.
    pub fn round(&mut self, r: Rect, radius: f32, color: u32) {
        if let Some(mask) = rounded_mask(r, radius, 255) {
            self.mask(&mask, r.w, (r.x, r.y), color);
        }
    }

    /// A faint static drop shadow under a rounded box `r` of corner `radius`
    /// pixels: three widening, fading black layers, a few points deep.
    pub fn shadow(&mut self, r: Rect, radius: f32, scale: f32) {
        /// (spread in points, black alpha) per layer, outermost first.
        const LAYERS: [(f32, u8); 3] = [(3.0, 10), (2.0, 22), (1.0, 36)];
        for (spread, alpha) in LAYERS {
            let out = (spread * scale).round() as i32;
            let grown = r.inset(-out);
            let layer = Rect::new(grown.x, grown.y + out, grown.w, grown.h);
            if let Some(mask) = rounded_mask(layer, radius + out as f32, alpha) {
                self.mask(&mask, layer.w, (layer.x, layer.y), 0);
            }
        }
    }

    /// A small label chip with its top-left at `at`, sized by [`chip_size`].
    pub fn chip(&mut self, (x, y): (i32, i32), text: &str, scale: f32) -> Rect {
        let (w, h) = chip_size(text, scale);
        let r = Rect::new(x, y, w, h);
        self.panel(r, (CHIP_RADIUS * scale).round(), hairline(scale));
        let px = CHIP_TEXT * scale;
        let pad = (CHIP_PAD * scale).round() as i32;
        self.text(text, px, x + pad, centered_top(y, h, px), WHITE);
        r
    }

    /// Overlay chrome: a rounded `PANEL` box inside a `PANEL_EDGE` ring
    /// `edge` pixels wide (pass one point at the screen's scale).
    pub fn panel(&mut self, r: Rect, radius: f32, edge: i32) {
        self.round(r, radius, PANEL_EDGE);
        self.round(r.inset(edge), (radius - edge as f32).max(0.0), PANEL);
    }

    /// Paints `c` through a coverage mask `mask_w` pixels wide, top-left at `at`.
    pub fn mask(&mut self, alpha: &[u8], mask_w: i32, (x, y): (i32, i32), c: u32) {
        for (i, &a) in alpha.iter().enumerate().filter(|(_, a)| **a > 0) {
            let i = i as i32;
            self.plot(x + i % mask_w, y + i / mask_w, c, a);
        }
    }

    /// Copies `src` in at `at`; the preview harness composes pins with it.
    #[cfg(test)]
    pub fn blit(&mut self, src: &[u32], src_w: i32, at: (i32, i32)) {
        let rows = src.len() as i32 / src_w;
        let dst = Rect::new(at.0, at.1, src_w, rows).intersect(Rect::new(0, 0, self.w, self.h));
        if dst.is_empty() {
            return;
        }
        for y in dst.y..dst.bottom() {
            let s = ((y - at.1) * src_w + dst.x - at.0) as usize;
            let d = (y * self.w + dst.x) as usize;
            self.px[d..d + dst.w as usize].copy_from_slice(&src[s..s + dst.w as usize]);
        }
    }
}

/// The anti-aliased coverage of a rounded rectangle of `r`'s size, scaled to
/// `alpha`, row by row.
fn rounded_mask(r: Rect, radius: f32, alpha: u8) -> Option<Vec<u8>> {
    if r.is_empty() {
        return None;
    }
    let mut pixmap = Pixmap::new(r.w as u32, r.h as u32)?;
    let radius = radius.min(r.w.min(r.h) as f32 / 2.0);
    let path = SkRect::from_xywh(0.0, 0.0, r.w as f32, r.h as f32)
        .and_then(|area| crate::icon::rounded(area, radius))?;
    let mut paint = Paint {
        anti_alias: true,
        ..Paint::default()
    };
    paint.set_color_rgba8(255, 255, 255, alpha);
    pixmap.fill_path(
        &path,
        &paint,
        FillRule::Winding,
        Transform::identity(),
        None,
    );
    Some(pixmap.pixels().iter().map(|p| p.alpha()).collect())
}

pub fn to_pixels(image: &RgbaImage) -> Vec<u32> {
    image.pixels().map(|p| rgb(p[0], p[1], p[2])).collect()
}

/// The ink and paper of a card, matching the system appearance.
struct CardColors {
    paper: u32,
    ink: u32,
    soft: u32,
}

const fn card_colors(dark: bool) -> CardColors {
    if dark {
        CardColors {
            paper: rgb(44, 44, 46),
            ink: rgb(242, 242, 247),
            soft: rgb(160, 160, 168),
        }
    } else {
        CardColors {
            paper: rgb(255, 254, 248),
            ink: rgb(28, 28, 30),
            soft: rgb(110, 110, 115),
        }
    }
}

/// Renders lines of text onto a card, used to pin copied text. Long lines are cut
/// at `MAX_CHARS` and a long text at `MAX_LINES`, each cut marked with "…".
pub fn text_card(text: &str, scale: f64, dark: bool) -> RgbaImage {
    const MAX_LINES: usize = 60;
    const MAX_CHARS: usize = 160;
    let k = scale as f32;
    let (px, pad, line_h) = (14.0 * k, (12.0 * k) as i32, (20.0 * k) as i32);
    let mut source = text.lines();
    let mut lines: Vec<String> = source
        .by_ref()
        .take(MAX_LINES)
        .map(|l| {
            let l = l.replace('\t', "    ");
            match l.char_indices().nth(MAX_CHARS) {
                Some((end, _)) => format!("{}…", &l[..end]),
                None => l,
            }
        })
        .collect();
    if source.next().is_some() {
        lines.push("…".to_owned());
    }
    let width = lines.iter().map(|l| text_width(l, px)).max().unwrap_or(0) + 2 * pad;
    let height = lines.len().max(1) as i32 * line_h + 2 * pad;
    let colors = card_colors(dark);
    card(width, height, colors.paper, |canvas| {
        for (i, line) in lines.iter().enumerate() {
            let top = centered_top(pad + i as i32 * line_h, line_h, px);
            canvas.text(line, px, pad, top, colors.ink);
        }
    })
}

/// A colour sample with its HEX and RGB values, used to pin colours.
pub fn swatch_card(color: u32, scale: f64, dark: bool) -> RgbaImage {
    let k = scale as f32;
    let (w, swatch_h, label_h) = ((150.0 * k) as i32, (72.0 * k) as i32, (50.0 * k) as i32);
    let (px, pad, line_h) = (13.0 * k, (10.0 * k) as i32, (19.0 * k) as i32);
    let colors = card_colors(dark);
    card(w, swatch_h + label_h, colors.paper, |canvas| {
        canvas.fill(Rect::new(0, 0, w, swatch_h), color);
        let first = swatch_h + (label_h - 2 * line_h) / 2;
        canvas.text(
            &hex(color),
            px,
            pad,
            centered_top(first, line_h, px),
            colors.ink,
        );
        let second = centered_top(first + line_h, line_h, px);
        canvas.text(&rgb_string(color), px, pad, second, colors.soft);
    })
}

fn card(w: i32, h: i32, background: u32, paint: impl FnOnce(&mut Canvas)) -> RgbaImage {
    let mut px = vec![background; (w * h) as usize];
    paint(&mut Canvas { px: &mut px, w, h });
    let bytes = px.iter().flat_map(|&c| {
        let [r, g, b] = channels(c);
        [r, g, b, 255]
    });
    RgbaImage::from_vec(w as u32, h as u32, bytes.collect()).expect("buffer matches dimensions")
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A whole-screen selection outlines its handles just past the right edge.
    #[test]
    fn drawing_past_the_right_edge_is_clipped_not_a_crash() {
        let mut px = vec![0u32; 10 * 4];
        let mut canvas = Canvas {
            px: &mut px,
            w: 10,
            h: 4,
        };
        canvas.fill(Rect::new(15, 0, 2, 4), WHITE);
        canvas.blit(&[WHITE; 4], 2, (15, 2));
        assert!(px.iter().all(|&p| p == 0));
    }

    #[test]
    fn rects_normalise_and_clip() {
        assert_eq!(
            Rect::spanning((50, 40), (10, 20)),
            Rect::new(10, 20, 40, 20)
        );
        assert_eq!(
            Rect::new(-5, -5, 20, 20).intersect(Rect::new(0, 0, 10, 10)),
            Rect::new(0, 0, 10, 10)
        );
        assert!(
            Rect::new(0, 0, 5, 5)
                .intersect(Rect::new(10, 10, 5, 5))
                .is_empty()
        );
    }

    #[test]
    fn the_ui_font_has_the_key_glyphs_and_a_bold_weight() {
        let has_glyph = |ch: char| regular().glyph_id(ch).0 != 0;
        assert!(['⌘', '⇧', '⌥', '⌃', '⏎', '⎋'].iter().all(|&c| has_glyph(c)));
        let px = 20.0;
        assert!(weighted_width("Welcome", Weight::Bold, px) > text_width("Welcome", px));
    }

    #[test]
    fn only_six_digit_hex_parses_as_a_colour() {
        assert_eq!(parse_hex(" #ff8800 "), Some(rgb(255, 136, 0)));
        assert_eq!(parse_hex("FF8800"), Some(rgb(255, 136, 0)));
        assert_eq!(parse_hex("#fff"), None);
        assert_eq!(parse_hex("not a colour"), None);
    }
}
