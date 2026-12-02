//! The capture toolbar: its buttons, where it sits beside the selection, and
//! how it draws. Each button is a line icon with its shortcut key under it.

use tiny_skia::{
    FillRule, LineCap, LineJoin, Paint, Path, PathBuilder, Pixmap, Rect as SkRect, Stroke,
    Transform,
};

use crate::annotate::Tool;
use crate::gfx::{self, ACCENT, Canvas, PANEL_EDGE, PANEL_HOVER, Rect, WHITE};

type Px = (i32, i32);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Button {
    Tool(Tool),
    Color,
    Undo,
    Pin,
    CopyText,
    Save,
    Copy,
    Cancel,
}

impl Button {
    /// The shortcut shown under the icon.
    const fn key(self) -> &'static str {
        match self {
            Button::Tool(tool) => tool.key(),
            Button::Color => "1–6",
            Button::Undo => "⌘Z",
            Button::Pin => "P",
            Button::CopyText => "⇧T",
            Button::Save => "⌘S",
            Button::Copy => "⏎",
            Button::Cancel => "esc",
        }
    }

    /// The name shown in the chip while the pointer is over the button.
    const fn name(self) -> &'static str {
        match self {
            Button::Tool(Tool::Rect) => "Rectangle",
            Button::Tool(Tool::Oval) => "Oval",
            Button::Tool(Tool::Arrow) => "Arrow",
            Button::Tool(Tool::Pen) => "Pen",
            Button::Tool(Tool::Marker) => "Highlighter",
            Button::Tool(Tool::Mosaic) => "Mosaic",
            Button::Tool(Tool::Step) => "Numbered step",
            Button::Tool(Tool::Text) => "Text",
            Button::Color => "Colour",
            Button::Undo => "Undo",
            Button::Pin => "Pin",
            Button::CopyText => "Copy Text",
            Button::Save => "Save to Desktop",
            Button::Copy => "Copy",
            Button::Cancel => "Cancel",
        }
    }

    /// The gesture that does the same without the button, where there is one.
    const fn alternative(self) -> Option<&'static str> {
        match self {
            Button::Tool(_) => Some("scroll for size"),
            Button::Copy => Some("or double-click"),
            Button::Cancel => Some("or right-click"),
            Button::Undo => Some("⇧⌘Z redo"),
            Button::Color => Some("click to cycle"),
            Button::Pin | Button::CopyText | Button::Save => None,
        }
    }

    /// The hover chip's text: the name, then the hidden gesture if any.
    fn chip(self) -> String {
        match self.alternative() {
            Some(gesture) => format!("{} · {gesture}", self.name()),
            None => self.name().to_owned(),
        }
    }
}

const GROUPS: [&[Button]; 3] = [
    &[
        Button::Tool(Tool::Rect),
        Button::Tool(Tool::Oval),
        Button::Tool(Tool::Arrow),
        Button::Tool(Tool::Pen),
        Button::Tool(Tool::Marker),
        Button::Tool(Tool::Mosaic),
        Button::Tool(Tool::Step),
        Button::Tool(Tool::Text),
    ],
    &[Button::Color, Button::Undo],
    &[
        Button::Pin,
        Button::CopyText,
        Button::Save,
        Button::Copy,
        Button::Cancel,
    ],
];

/// Metrics in points.
const BUTTON_W: f32 = 30.0;
const BUTTON_H: f32 = 42.0;
const ICON: f32 = 18.0;
const ICON_TOP: f32 = 5.0;
const GAP: f32 = 8.0;
/// Space between the buttons and the panel edge.
const PAD: f32 = 3.0;
/// Space kept clear between the panel and the screen edge.
const MARGIN: f32 = 8.0;
/// How far the overlay's handle discs reach beyond the selection edge.
const HANDLE_REACH: f32 = 6.0;
/// The colour well's diameter, whatever the stroke size.
const WELL: f32 = 14.0;
const WELL_SHADOW: u32 = gfx::rgb(0, 0, 0);
/// The hover name chip: text size, padding, height and distance from the panel.
const CHIP_GAP: f32 = 4.0;
const FILL_RADIUS: f32 = 6.0;
const FILL_INSET: f32 = 2.0;
/// Concentric with the button highlights, which sit `PAD + FILL_INSET` inside it.
const PANEL_RADIUS: f32 = FILL_RADIUS + PAD + FILL_INSET;
const CAPTION_PT: f32 = 10.0;
/// Captions are brighter than `HINT` so they read at 1×.
const CAPTION: u32 = gfx::rgb(205, 205, 212);
/// Icon and caption of a button with nothing to do (Undo with no markup).
const DISABLED: u32 = gfx::rgb(98, 98, 106);
/// How strongly an icon's solid parts show next to its outline.
const SOLID_ALPHA: u32 = 110;

/// Points to device pixels at the screen's scale.
fn ui(points: f32, scale: f32) -> i32 {
    (points * scale).round() as i32
}

/// How far from the selection's edge the overlay's chrome (the toolbar, the
/// size label) keeps clear: the handle discs' reach plus a gap, in pixels.
pub(crate) fn gap_from_selection(scale: f32) -> i32 {
    ui(HANDLE_REACH + GAP, scale)
}

/// Lays the toolbar out with its panel under the selection's right edge,
/// flipping above it (or inside it) when there is no room, and keeping the
/// panel `MARGIN` clear of the screen edge. The gap to the selection is
/// measured from the outer edge of the handle discs, outside or inside: a
/// whole-screen selection has its corner handles inside the screen.
pub fn layout(sel: Rect, bounds: Rect, scale: f32) -> Vec<(Button, Rect)> {
    let (w, h, gap, pad) = (
        ui(BUTTON_W, scale),
        ui(BUTTON_H, scale),
        ui(GAP, scale),
        ui(PAD, scale),
    );
    let margin = ui(MARGIN, scale);
    let count = GROUPS.iter().map(|g| g.len()).sum::<usize>() as i32;
    let total = w * count + gap * (GROUPS.len() as i32 - 1);
    let (panel_w, panel_h) = (total + 2 * pad, h + 2 * pad);

    let clear = gap_from_selection(scale);
    let below = sel.bottom() + clear;
    let above = sel.y - clear - panel_h;
    let (right, y) = if below + panel_h <= bounds.h - margin {
        (sel.right(), below)
    } else if above >= margin {
        (sel.right(), above)
    } else {
        (sel.right() - clear, sel.bottom() - clear - panel_h)
    };
    let x = (right - panel_w).clamp(margin, (bounds.w - panel_w - margin).max(margin));

    let mut cursor = x + pad;
    let mut buttons = Vec::new();
    for group in GROUPS {
        for button in group {
            buttons.push((*button, Rect::new(cursor, y + pad, w, h)));
            cursor += w;
        }
        cursor += gap;
    }
    buttons
}

/// The panel behind the buttons, padding included.
pub fn panel(buttons: &[(Button, Rect)], scale: f32) -> Option<Rect> {
    let ((_, first), (_, last)) = (buttons.first()?, buttons.last()?);
    let span = Rect::new(first.x, first.y, last.right() - first.x, first.h);
    Some(span.inset(-ui(PAD, scale)))
}

/// The icons as coverage masks, rasterised once per screen at its scale.
pub struct Icons {
    size: i32,
    masks: Vec<(Button, Vec<u8>)>,
}

impl Icons {
    pub fn new(scale: f32) -> Self {
        let size = (ICON * scale).round().max(1.0) as i32;
        let masks = GROUPS
            .iter()
            .flat_map(|group| group.iter())
            .filter_map(|&button| {
                let (line, solid) = glyph(button)?;
                let mut mask = rasterise(Some(&line), None, size);
                if let Some(solid) = solid {
                    // Solid parts are lighter than the outline so they read as a fill.
                    let fill = rasterise(None, Some(&solid), size);
                    for (m, f) in mask.iter_mut().zip(fill) {
                        *m = (*m).max((u32::from(f) * SOLID_ALPHA / 255) as u8);
                    }
                }
                Some((button, mask))
            })
            .collect();
        Self { size, masks }
    }

    fn get(&self, button: Button) -> Option<&[u8]> {
        self.masks
            .iter()
            .find(|(b, _)| *b == button)
            .map(|(_, mask)| mask.as_slice())
    }
}

/// What the toolbar shows besides its buttons.
#[derive(Clone, Copy, Debug)]
pub struct Look {
    /// The pointer, if it is over this screen; its button gets a hover fill and name chip.
    pub cursor: Option<Px>,
    /// The active tool, filled with the accent.
    pub tool: Option<Tool>,
    /// The colour the active tool draws with; the Color button shows it as a
    /// fixed-size well (the stroke size is the overlay's readout).
    pub color: u32,
    /// The selection; the name chip goes on the side of the panel away from it.
    pub sel: Rect,
    /// Whether there is markup to undo; Undo is dimmed and inert when not.
    pub can_undo: bool,
}

/// Draws the toolbar as described by `look`.
pub fn draw(
    canvas: &mut Canvas,
    buttons: &[(Button, Rect)],
    icons: &Icons,
    look: &Look,
    scale: f32,
) {
    let Look {
        cursor,
        tool,
        color,
        sel,
        can_undo,
    } = *look;
    let Some(panel) = panel(buttons, scale) else {
        return;
    };
    let ui = |points: f32| ui(points, scale);
    canvas.shadow(panel, ui(PANEL_RADIUS) as f32, scale);
    canvas.panel(panel, ui(PANEL_RADIUS) as f32, ui(1.0));

    // A divider in each gap between groups.
    for pair in buttons.windows(2) {
        let (a, b) = (pair[0].1, pair[1].1);
        if b.x > a.right() {
            let inset = ui(8.0);
            let divider = Rect::new((a.right() + b.x) / 2, a.y + inset, 1, a.h - 2 * inset);
            canvas.fill(divider, PANEL_EDGE);
        }
    }

    let caption_px = CAPTION_PT * scale;
    for &(button, r) in buttons {
        let active = matches!(button, Button::Tool(t) if Some(t) == tool);
        let dimmed = button == Button::Undo && !can_undo;
        if active || (!dimmed && cursor.is_some_and(|p| r.contains(p))) {
            let fill = if active { ACCENT } else { PANEL_HOVER };
            canvas.round(r.inset(ui(FILL_INSET)), ui(FILL_RADIUS) as f32, fill);
        }

        let icon = Rect::new(
            r.x + (r.w - icons.size) / 2,
            r.y + ui(ICON_TOP),
            icons.size,
            icons.size,
        );
        if button == Button::Color {
            // The colour inside a white ring (dark colours show on the panel),
            // with a faint dark ring outside it (white ones do too).
            let ring = ui(1.0);
            let d = ui(WELL).min(icons.size - 2 * ring);
            let well = Rect::new(icon.x + (icon.w - d) / 2, icon.y + (icon.h - d) / 2, d, d);
            for (r, fill) in [
                (well.inset(-ring), WELL_SHADOW),
                (well, WHITE),
                (well.inset(ring), color),
            ] {
                canvas.round(r, r.w as f32 / 2.0, fill);
            }
        } else if let Some(mask) = icons.get(button) {
            canvas.mask(
                mask,
                icons.size,
                (icon.x, icon.y),
                if dimmed { DISABLED } else { WHITE },
            );
        }

        let key = button.key();
        let x = r.x + (r.w - gfx::text_width(key, caption_px)) / 2;
        let below_icon = icon.bottom() + ui(1.0);
        let top = gfx::centered_top(below_icon, r.bottom() - below_icon, caption_px);
        let ink = match (active, dimmed) {
            (true, _) => WHITE,
            (false, true) => DISABLED,
            (false, false) => CAPTION,
        };
        canvas.text(key, caption_px, x, top, ink);
    }

    if let Some(&(button, r)) = buttons
        .iter()
        .find(|(_, r)| cursor.is_some_and(|p| r.contains(p)))
    {
        draw_name_chip(canvas, &button.chip(), r, panel, sel, scale);
    }
}

/// A static chip naming the hovered button, centred on it and clamped to the
/// screen margin, on the side of the panel away from the selection `sel` (below it
/// when the panel sits inside the selection), unless that side has no room.
fn draw_name_chip(
    canvas: &mut Canvas,
    name: &str,
    button: Rect,
    panel: Rect,
    sel: Rect,
    scale: f32,
) {
    let ui = |points: f32| ui(points, scale);
    let ((w, h), gap) = (gfx::chip_size(name, scale), ui(CHIP_GAP));
    let margin = ui(MARGIN);
    let x = (button.x + (button.w - w) / 2).clamp(margin, (canvas.w - w - margin).max(margin));
    let (below, above) = (panel.bottom() + gap, panel.y - gap - h);
    let fits_below = below + h <= canvas.h - ui(MARGIN);
    let fits_above = above >= ui(MARGIN);
    let panel_above_selection = panel.bottom() <= sel.y;
    let y = match (panel_above_selection, fits_below, fits_above) {
        (true, _, true) | (false, false, true) => above,
        _ => below,
    };
    canvas.chip((x, y), name, scale);
}

/// A button's line icon on a 24-point grid: the stroked outline, plus any
/// solid parts.
pub(crate) fn glyph(button: Button) -> Option<(Path, Option<Path>)> {
    let mut line = PathBuilder::new();
    let mut solid = PathBuilder::new();
    let rect = |x, y, w, h| SkRect::from_xywh(x, y, w, h).expect("positive size");
    match button {
        Button::Tool(tool) => match tool {
            Tool::Rect => line.push_rect(rect(4.0, 6.0, 16.0, 12.0)),
            Tool::Oval => line.push_oval(rect(3.5, 5.5, 17.0, 13.0)),
            Tool::Arrow => {
                polyline(&mut line, &[(5.0, 19.0), (18.0, 6.0)]);
                polyline(&mut line, &[(10.0, 6.0), (18.0, 6.0), (18.0, 14.0)]);
            }
            Tool::Pen => {
                polyline(
                    &mut line,
                    &[
                        (4.0, 20.0),
                        (5.0, 16.0),
                        (16.0, 5.0),
                        (19.0, 8.0),
                        (8.0, 19.0),
                    ],
                );
                line.close();
            }
            Tool::Marker => {
                polyline(
                    &mut line,
                    &[(9.0, 14.0), (15.0, 4.0), (20.0, 7.0), (14.0, 17.0)],
                );
                line.close();
                polyline(
                    &mut line,
                    &[(9.0, 14.0), (8.0, 18.0), (12.0, 19.0), (14.0, 17.0)],
                );
                // The broad mark it leaves, so it differs from the pen at 18 px.
                solid.push_rect(rect(3.0, 20.5, 18.0, 3.0));
            }
            Tool::Mosaic => {
                line.push_rect(rect(4.0, 4.0, 16.0, 16.0));
                polyline(&mut line, &[(4.0, 12.0), (20.0, 12.0)]);
                polyline(&mut line, &[(12.0, 4.0), (12.0, 20.0)]);
                solid.push_rect(rect(5.0, 5.0, 6.0, 6.0));
                solid.push_rect(rect(13.0, 13.0, 6.0, 6.0));
            }
            Tool::Step => {
                line.push_circle(12.0, 12.0, 8.5);
                polyline(&mut line, &[(10.5, 9.5), (12.5, 8.0), (12.5, 16.0)]);
            }
            Tool::Text => {
                polyline(&mut line, &[(6.0, 6.0), (18.0, 6.0)]);
                polyline(&mut line, &[(12.0, 6.0), (12.0, 19.0)]);
                polyline(&mut line, &[(9.5, 19.0), (14.5, 19.0)]);
            }
        },
        Button::Color => return None,
        Button::Undo => {
            polyline(&mut line, &[(9.0, 5.0), (5.0, 9.0), (9.0, 13.0)]);
            polyline(&mut line, &[(5.0, 9.0), (14.0, 9.0)]);
            // A half circle of radius 5 back to the bottom.
            line.cubic_to(16.76, 9.0, 19.0, 11.24, 19.0, 14.0);
            line.cubic_to(19.0, 16.76, 16.76, 19.0, 14.0, 19.0);
            line.line_to(10.0, 19.0);
        }
        Button::Pin => {
            polyline(&mut line, &[(9.0, 4.0), (15.0, 4.0)]);
            polyline(
                &mut line,
                &[
                    (10.0, 4.0),
                    (10.0, 10.0),
                    (7.0, 14.0),
                    (17.0, 14.0),
                    (14.0, 10.0),
                    (14.0, 4.0),
                ],
            );
            polyline(&mut line, &[(12.0, 14.0), (12.0, 20.0)]);
        }
        Button::CopyText => {
            // A T inside selection corners.
            for (sx, sy) in [(4.0, 4.0), (20.0, 4.0), (4.0, 20.0), (20.0, 20.0)] {
                let (dx, dy) = (
                    if sx < 12.0 { 4.0 } else { -4.0 },
                    if sy < 12.0 { 4.0 } else { -4.0 },
                );
                polyline(&mut line, &[(sx, sy + dy), (sx, sy), (sx + dx, sy)]);
            }
            polyline(&mut line, &[(9.0, 9.0), (15.0, 9.0)]);
            polyline(&mut line, &[(12.0, 9.0), (12.0, 16.0)]);
        }
        Button::Save => {
            polyline(&mut line, &[(12.0, 4.0), (12.0, 15.0)]);
            polyline(&mut line, &[(7.0, 10.0), (12.0, 15.0), (17.0, 10.0)]);
            polyline(&mut line, &[(5.0, 19.0), (19.0, 19.0)]);
        }
        Button::Copy => {
            line.push_rect(rect(8.0, 8.0, 11.0, 12.0));
            polyline(&mut line, &[(5.0, 15.0), (5.0, 6.0)]);
            line.quad_to(5.0, 4.0, 7.0, 4.0);
            line.line_to(15.0, 4.0);
        }
        Button::Cancel => {
            polyline(&mut line, &[(6.0, 6.0), (18.0, 18.0)]);
            polyline(&mut line, &[(18.0, 6.0), (6.0, 18.0)]);
        }
    }
    Some((line.finish()?, solid.finish()))
}

fn polyline(path: &mut PathBuilder, points: &[(f32, f32)]) {
    let mut points = points.iter();
    if let Some(&(x, y)) = points.next() {
        path.move_to(x, y);
    }
    for &(x, y) in points {
        path.line_to(x, y);
    }
}

/// Rasterises a line icon drawn on a 24-point grid into a `size`-pixel coverage mask.
pub fn rasterise(line: Option<&Path>, solid: Option<&Path>, size: i32) -> Vec<u8> {
    let mut pixmap = Pixmap::new(size as u32, size as u32).expect("non-zero size");
    let grid = size as f32 / 24.0;
    let transform = Transform::from_scale(grid, grid);
    let mut paint = Paint {
        anti_alias: true,
        ..Paint::default()
    };
    paint.set_color_rgba8(255, 255, 255, 255);
    let stroke = Stroke {
        width: 1.8,
        line_cap: LineCap::Round,
        line_join: LineJoin::Round,
        ..Stroke::default()
    };
    if let Some(line) = line {
        pixmap.stroke_path(line, &paint, &stroke, transform, None);
    }
    if let Some(solid) = solid {
        pixmap.fill_path(solid, &paint, FillRule::Winding, transform, None);
    }
    pixmap.pixels().iter().map(|p| p.alpha()).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn toolbar_stays_on_screen_and_flips_above_a_selection_at_the_bottom() {
        let screen = Rect::new(0, 0, 1600, 1000);
        let sel = Rect::new(1200, 800, 380, 190);
        let panel = panel(&layout(sel, screen, 2.0), 2.0).unwrap();
        assert_eq!(
            panel.intersect(screen),
            panel,
            "toolbar must be fully visible"
        );
        assert_eq!(
            sel.y - panel.bottom(),
            ui(HANDLE_REACH + GAP, 2.0),
            "gap above the selection, from the handles' outer edge"
        );
    }

    #[test]
    fn a_whole_screen_toolbar_stays_clear_of_the_corner_handle() {
        // Whole-screen selections have no room outside, and their corner
        // handles are pushed inside the screen, to `HANDLE_REACH` from the edge.
        for scale in [1.0, 2.0] {
            let screen = Rect::new(0, 0, 1600, 1000);
            let panel = panel(&layout(screen, screen, scale), scale).unwrap();
            let reach = ui(HANDLE_REACH, scale);
            let corner = Rect::new(
                screen.right() - 2 * reach,
                screen.bottom() - 2 * reach,
                2 * reach,
                2 * reach,
            );
            assert!(
                panel.intersect(corner).is_empty(),
                "panel {panel:?} overlaps the handle {corner:?} at {scale}×"
            );
            assert!(
                screen.right() - panel.right() >= ui(HANDLE_REACH + GAP, scale)
                    && screen.bottom() - panel.bottom() >= ui(HANDLE_REACH + GAP, scale),
                "gap from the selection edges at {scale}×"
            );
        }
    }

    #[test]
    fn chips_name_the_button_and_the_gesture_that_does_the_same() {
        assert_eq!(Button::Tool(Tool::Pen).chip(), "Pen · scroll for size");
        assert_eq!(Button::Copy.chip(), "Copy · or double-click");
        assert_eq!(Button::Cancel.chip(), "Cancel · or right-click");
        assert_eq!(Button::Undo.chip(), "Undo · ⇧⌘Z redo");
        assert_eq!(Button::Color.chip(), "Colour · click to cycle");
        assert_eq!(Button::CopyText.chip(), "Copy Text");
    }

    #[test]
    fn panel_keeps_the_screen_margin_and_aligns_to_the_selection() {
        let screen = Rect::new(0, 0, 1600, 1000);
        let margin = ui(MARGIN, 2.0);
        let safe = screen.inset(margin);
        for sel in [
            screen,
            Rect::new(1300, 100, 300, 200),
            Rect::new(0, 0, 40, 40),
        ] {
            let panel = panel(&layout(sel, screen, 2.0), 2.0).unwrap();
            assert_eq!(
                panel.intersect(safe),
                panel,
                "panel leaves the margin: {sel:?}"
            );
        }

        let sel = Rect::new(300, 100, 900, 400);
        let panel = panel(&layout(sel, screen, 2.0), 2.0).unwrap();
        assert_eq!(
            panel.right(),
            sel.right(),
            "panel is right-aligned to the selection"
        );
        assert_eq!(
            panel.y - sel.bottom(),
            ui(HANDLE_REACH + GAP, 2.0),
            "gap below the selection, from the handles' outer edge"
        );
    }
}
