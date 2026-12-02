//! Renders the capture overlay and pins to PNGs without opening a window, so
//! their look can be checked (and reviewed) headlessly:
//!
//! `cargo test --release -- --ignored preview` writes `target/preview/`.
//!
//! Each overlay state is driven through the same input methods the real
//! windows call, over a made-up desktop, on a light and a dark wallpaper.

use std::path::{Path, PathBuf};

use winit::keyboard::{Key, NamedKey};

use crate::capture::{Frame, Shot};
use crate::gfx::{self, Canvas, Rect, rgb};
use crate::hud::{self, Kind};
use crate::overlay::{Scene, Screen};
use crate::pin;

#[derive(Clone, Copy, PartialEq, Eq)]
enum Theme {
    Light,
    Dark,
}

impl Theme {
    const fn name(self) -> &'static str {
        match self {
            Theme::Light => "light",
            Theme::Dark => "dark",
        }
    }
}

/// Height of the made-up Dock's strip, in points, including its margin.
const DOCK: f64 = 80.0;

/// A made-up desktop in points, with the frames of its windows topmost first.
struct Desktop {
    image: image::RgbaImage,
    frames: Vec<Frame>,
    size: (f64, f64),
    scale: f32,
}

fn desktop(theme: Theme, (pw, ph): (f64, f64), scale: f32) -> Desktop {
    let k = |pt: f64| (pt * scale as f64).round() as i32;
    let r = |x: f64, y: f64, w: f64, h: f64| Rect::new(k(x), k(y), k(w), k(h));
    let (w, h) = (k(pw), k(ph));
    let mut px = vec![0u32; (w * h) as usize];
    let mut c = Canvas { px: &mut px, w, h };
    let dark = theme == Theme::Dark;

    // Wallpaper: a soft diagonal gradient.
    let (from, to) = if dark {
        ([24, 26, 52], [70, 36, 78])
    } else {
        ([170, 196, 232], [236, 206, 222])
    };
    for y in 0..h {
        for x in 0..w {
            let t = (x as f32 / w as f32 * 0.6 + y as f32 / h as f32 * 0.4).clamp(0.0, 1.0);
            let mix = |i: usize| (from[i] as f32 + (to[i] as f32 - from[i] as f32) * t) as u8;
            c.px[(y * w + x) as usize] = rgb(mix(0), mix(1), mix(2));
        }
    }

    let (window_bg, chrome, ink, soft, rule) = if dark {
        (
            rgb(30, 30, 32),
            rgb(44, 44, 47),
            rgb(236, 236, 240),
            rgb(152, 152, 160),
            rgb(58, 58, 62),
        )
    } else {
        (
            rgb(255, 255, 255),
            rgb(236, 236, 238),
            rgb(28, 28, 30),
            rgb(108, 108, 116),
            rgb(222, 222, 226),
        )
    };
    let text = |c: &mut Canvas, s: &str, size: f32, x: f64, y: f64, color: u32| {
        c.text(s, size * scale, k(x), k(y), color)
    };
    let window = |c: &mut Canvas, f: (f64, f64, f64, f64), title: &str, bg: u32, bar: u32| {
        let (x, y, ww, wh) = f;
        c.round(
            r(x - 1.0, y - 1.0, ww + 2.0, wh + 2.0),
            11.0 * scale,
            rgb(0, 0, 0),
        );
        c.round(r(x, y, ww, wh), 10.0 * scale, bg);
        c.round(r(x, y, ww, 30.0), 10.0 * scale, bar);
        c.fill(r(x, y + 20.0, ww, 10.0), bar);
        for (i, dot) in [rgb(255, 95, 87), rgb(254, 188, 46), rgb(40, 200, 64)]
            .into_iter()
            .enumerate()
        {
            c.round(
                r(x + 12.0 + i as f64 * 20.0, y + 9.0, 12.0, 12.0),
                6.0 * scale,
                dot,
            );
        }
        let tw = gfx::text_width(title, 13.0 * scale);
        c.text(
            title,
            13.0 * scale,
            k(x + ww / 2.0) - tw / 2,
            k(y + 7.0),
            if bar == rgb(37, 37, 38) {
                rgb(200, 200, 204)
            } else {
                ink
            },
        );
    };

    // Menu bar.
    c.tint(
        r(0.0, 0.0, pw, 25.0),
        if dark {
            rgb(0, 0, 0)
        } else {
            rgb(255, 255, 255)
        },
        110,
    );
    let bar_ink = if dark {
        rgb(240, 240, 244)
    } else {
        rgb(20, 20, 22)
    };
    let mut x = 46.0;
    for item in [
        "Safari",
        "File",
        "Edit",
        "View",
        "History",
        "Bookmarks",
        "Window",
        "Help",
    ] {
        text(&mut c, item, 13.5, x, 4.0, bar_ink);
        x += gfx::text_width(item, 13.5 * scale) as f64 / scale as f64 + 20.0;
    }
    text(&mut c, "Tue 1 Dec  9:41", 13.5, pw - 130.0, 4.0, bar_ink);

    // Browser, back.
    let browser = (70.0, 60.0, 800.0, 560.0);
    window(&mut c, browser, "Pinch: capture and pin", window_bg, chrome);
    let (bx, by) = (browser.0, browser.1);
    c.round(r(bx + 180.0, by + 40.0, 440.0, 24.0), 6.0 * scale, chrome);
    text(
        &mut c,
        "pinch.app/docs/capture",
        12.5,
        bx + 196.0,
        by + 44.0,
        soft,
    );
    c.fill(r(bx, by + 74.0, browser.2, 1.0), rule);
    text(
        &mut c,
        "Capture anything on screen",
        30.0,
        bx + 48.0,
        by + 102.0,
        ink,
    );
    let body = "Press Control-1, drag over what you need, and mark it up with arrows, \
                boxes and numbered steps. Press Return to copy it, or P to pin it above \
                every window while you work. Pins stay sharp when you zoom, and Control-3 \
                brings back the last one you closed.";
    for (i, line) in gfx::wrap(body, 15.0 * scale, k(700.0)).iter().enumerate() {
        c.text(
            line,
            15.0 * scale,
            k(bx + 48.0),
            k(by + 156.0 + i as f64 * 24.0),
            soft,
        );
    }
    c.round(
        r(bx + 48.0, by + 270.0, 190.0, 40.0),
        9.0 * scale,
        rgb(10, 132, 255),
    );
    text(
        &mut c,
        "Download for macOS",
        15.0,
        bx + 70.0,
        by + 280.0,
        rgb(255, 255, 255),
    );
    text(
        &mut c,
        "Version 0.1 · 13 MB",
        13.0,
        bx + 256.0,
        by + 283.0,
        soft,
    );
    // A bar chart, a natural thing to capture.
    let chart = (bx + 48.0, by + 340.0, 700.0, 190.0);
    c.round(r(chart.0, chart.1, chart.2, chart.3), 10.0 * scale, chrome);
    text(
        &mut c,
        "Memory at idle (MB)",
        13.0,
        chart.0 + 16.0,
        chart.1 + 12.0,
        soft,
    );
    let bars = [
        ("Pinch", 13.0, rgb(10, 132, 255)),
        ("CleanShot", 96.0, rgb(255, 159, 10)),
        ("Shottr", 61.0, rgb(52, 199, 89)),
        ("PixPin", 160.0, rgb(255, 69, 58)),
    ];
    for (i, (name, v, color)) in bars.iter().enumerate() {
        let y = chart.1 + 42.0 + i as f64 * 34.0;
        text(&mut c, name, 13.0, chart.0 + 16.0, y + 4.0, ink);
        c.round(r(chart.0 + 110.0, y, v * 3.4, 24.0), 4.0 * scale, *color);
        text(
            &mut c,
            &format!("{v:.0}"),
            12.0,
            chart.0 + 118.0 + v * 3.4,
            y + 5.0,
            soft,
        );
    }

    // Notes, right.
    let notes = (930.0, 80.0, 420.0, 300.0);
    window(&mut c, notes, "Release checklist", window_bg, chrome);
    let items = [
        (true, "Sign the app bundle"),
        (true, "Check memory at idle under 15 MB"),
        (false, "Screenshots for the README"),
        (false, "Write the changelog"),
        (false, "Tag v0.1.0 and upload"),
    ];
    for (i, (done, item)) in items.iter().enumerate() {
        let y = notes.1 + 50.0 + i as f64 * 44.0;
        let box_color = if *done { rgb(255, 159, 10) } else { rule };
        c.round(r(notes.0 + 24.0, y, 20.0, 20.0), 10.0 * scale, box_color);
        text(
            &mut c,
            item,
            15.0,
            notes.0 + 56.0,
            y + 1.0,
            if *done { soft } else { ink },
        );
        c.fill(r(notes.0 + 56.0, y + 32.0, 340.0, 1.0), rule);
    }

    // Editor, front: always dark, like most code editors.
    let editor = (560.0, 420.0, 760.0, 400.0);
    window(
        &mut c,
        editor,
        "overlay.rs — pinch",
        rgb(30, 30, 30),
        rgb(37, 37, 38),
    );
    let code: [&[(&str, u32)]; 11] = [
        &[("/// Paints screen `si` into `buffer`.", rgb(106, 153, 85))],
        &[
            ("pub fn ", rgb(86, 156, 214)),
            ("paint", rgb(220, 220, 170)),
            ("(&self, si: usize) -> bool {", rgb(212, 212, 212)),
        ],
        &[
            ("    let ", rgb(86, 156, 214)),
            ("screen = &self.screens[si];", rgb(212, 212, 212)),
        ],
        &[
            ("    if ", rgb(197, 134, 192)),
            ("buffer.len() != screen.pixels.len() {", rgb(212, 212, 212)),
        ],
        &[
            ("        return ", rgb(197, 134, 192)),
            ("false", rgb(86, 156, 214)),
            (";", rgb(212, 212, 212)),
        ],
        &[("    }", rgb(212, 212, 212))],
        &[(
            "    compose_base(buffer, &screen.pixels, w, bright);",
            rgb(212, 212, 212),
        )],
        &[(
            "    // Toolbar, handles and the size label.",
            rgb(106, 153, 85),
        )],
        &[
            ("    toolbar::draw(&mut canvas, &bar, ", rgb(212, 212, 212)),
            ("\"⏎\"", rgb(206, 145, 120)),
            (");", rgb(212, 212, 212)),
        ],
        &[("    true", rgb(86, 156, 214))],
        &[("}", rgb(212, 212, 212))],
    ];
    for (i, line) in code.iter().enumerate() {
        let y = editor.1 + 48.0 + i as f64 * 28.0;
        text(
            &mut c,
            &format!("{:>3}", i + 41),
            13.0,
            editor.0 + 14.0,
            y,
            rgb(110, 118, 129),
        );
        let mut x = editor.0 + 56.0;
        for (part, color) in line.iter() {
            text(&mut c, part, 14.0, x, y, *color);
            x += gfx::text_width(part, 14.0 * scale) as f64 / scale as f64;
        }
    }

    // Dock.
    let dock_w = 9.0 * 58.0 + 16.0;
    let dock = r((pw - dock_w) / 2.0, ph - 72.0, dock_w, 64.0);
    c.round(
        dock,
        18.0 * scale,
        if dark {
            rgb(52, 50, 70)
        } else {
            rgb(232, 232, 240)
        },
    );
    let tiles = [
        rgb(10, 132, 255),
        rgb(52, 199, 89),
        rgb(255, 159, 10),
        rgb(255, 69, 58),
        rgb(175, 82, 222),
        rgb(90, 200, 250),
        rgb(255, 214, 10),
        rgb(142, 142, 147),
        rgb(48, 48, 52),
    ];
    for (i, tile) in tiles.into_iter().enumerate() {
        let x = (pw - dock_w) / 2.0 + 12.0 + i as f64 * 58.0;
        c.round(r(x, ph - 64.0, 48.0, 48.0), 11.0 * scale, tile);
    }

    let bytes = px.iter().flat_map(|&p| {
        let [r, g, b] = gfx::channels(p);
        [r, g, b, 255]
    });
    let image = image::RgbaImage::from_vec(w as u32, h as u32, bytes.collect()).unwrap();
    let frame = |(x, y, width, height): (f64, f64, f64, f64)| Frame {
        x,
        y,
        width,
        height,
    };
    Desktop {
        image,
        frames: vec![frame(editor), frame(notes), frame(browser)],
        size: (pw, ph),
        scale,
    }
}

/// Drives a scene with input in points, like the overlay window would.
struct Driver {
    scene: Scene,
    scale: f32,
    w: i32,
    h: i32,
}

impl Driver {
    fn new(desktop: &Desktop, cursor: (f64, f64)) -> Self {
        let shot = Shot {
            monitor: Frame {
                x: 0.0,
                y: 0.0,
                width: desktop.size.0,
                height: desktop.size.1,
            },
            image: desktop.image.clone(),
        };
        // What macOS leaves free: below the 25 pt menu bar, above the Dock.
        let visible = Frame {
            x: 0.0,
            y: 25.0,
            width: desktop.size.0,
            height: desktop.size.1 - 25.0 - DOCK,
        };
        let screen = Screen::new(&shot, &desktop.frames, Some(visible));
        let mut driver = Self {
            scene: Scene::new(vec![screen], Some(cursor), None),
            scale: desktop.scale,
            w: desktop.image.width() as i32,
            h: desktop.image.height() as i32,
        };
        driver.at(cursor);
        driver
    }

    fn px(&self, (x, y): (f64, f64)) -> (i32, i32) {
        (
            (x * self.scale as f64) as i32,
            (y * self.scale as f64) as i32,
        )
    }

    fn at(&mut self, p: (f64, f64)) -> &mut Self {
        let p = self.px(p);
        self.scene.on_move(0, p);
        self
    }

    fn click(&mut self, p: (f64, f64)) -> &mut Self {
        self.at(p);
        let _ = self.scene.on_press(0);
        self.scene.on_release();
        self
    }

    fn drag(&mut self, from: (f64, f64), to: (f64, f64)) -> &mut Self {
        self.press(from).at(to);
        self.scene.on_release();
        self
    }

    fn press(&mut self, p: (f64, f64)) -> &mut Self {
        self.at(p);
        let _ = self.scene.on_press(0);
        self
    }

    fn key(&mut self, key: &str) -> &mut Self {
        let _ = self
            .scene
            .on_key(&Key::Character(key.into()), Some(key), false);
        self
    }

    fn named(&mut self, key: NamedKey) -> &mut Self {
        let _ = self.scene.on_key(&Key::Named(key), None, false);
        self
    }

    fn typing(&mut self, text: &str) -> &mut Self {
        for ch in text.chars() {
            let s = ch.to_string();
            let _ = self
                .scene
                .on_key(&Key::Character(s.as_str().into()), Some(&s), false);
        }
        self
    }

    fn scroll(&mut self, lines: f32) -> &mut Self {
        self.scene.on_scroll(lines);
        self
    }

    fn render(&self) -> image::RgbaImage {
        let mut px = vec![0u32; (self.w * self.h) as usize];
        assert!(self.scene.paint(0, &mut px));
        to_image(&px, self.w, self.h)
    }
}

fn to_image(px: &[u32], w: i32, h: i32) -> image::RgbaImage {
    let bytes = px.iter().flat_map(|&p| {
        let [r, g, b] = gfx::channels(p);
        [r, g, b, 255]
    });
    image::RgbaImage::from_vec(w as u32, h as u32, bytes.collect()).unwrap()
}

fn out_dir(name: &str) -> PathBuf {
    let dir = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("target/preview")
        .join(name);
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

/// Saves the whole screen, plus a full-resolution crop of `zoom` (in points)
/// where the detail is.
fn save(dir: &Path, name: &str, image: &image::RgbaImage, scale: f32, zoom: Option<Frame>) {
    image.save(dir.join(format!("{name}.png"))).unwrap();
    if let Some(z) = zoom {
        let k = |v: f64| (v * scale as f64).max(0.0) as u32;
        let (x, y) = (k(z.x), k(z.y));
        let (w, h) = (
            k(z.width).min(image.width() - x),
            k(z.height).min(image.height() - y),
        );
        image::imageops::crop_imm(image, x, y, w, h)
            .to_image()
            .save(dir.join(format!("{name}-zoom.png")))
            .unwrap();
    }
}

fn zoom(x: f64, y: f64, width: f64, height: f64) -> Option<Frame> {
    Some(Frame {
        x,
        y,
        width,
        height,
    })
}

#[test]
#[ignore]
fn preview_overlay() {
    let dir = out_dir("overlay");
    for theme in [Theme::Light, Theme::Dark] {
        for (scale, size) in [(2.0, (1440.0, 900.0)), (1.0, (1280.0, 800.0))] {
            let desk = desktop(theme, size, scale);
            let tag = format!("{}-{}x", theme.name(), scale);
            let shot = |name: &str, d: &Driver, z: Option<Frame>| {
                save(&dir, &format!("{name}-{tag}"), &d.render(), scale, z)
            };

            // Hovering picks out the window under the cursor, with the loupe.
            let d = Driver::new(&desk, (400.0, 300.0));
            shot("01-hover-window", &d, zoom(300.0, 200.0, 420.0, 340.0));

            // Dragging out a region.
            let mut d = Driver::new(&desk, (110.0, 390.0));
            d.press((110.0, 390.0)).at((820.0, 600.0));
            shot("02-dragging", &d, zoom(60.0, 350.0, 820.0, 470.0));

            // A region selected: handles, size and the toolbar.
            let mut d = Driver::new(&desk, (110.0, 390.0));
            d.drag((110.0, 390.0), (820.0, 600.0)).at((960.0, 720.0));
            shot("03-selected", &d, zoom(60.0, 350.0, 820.0, 340.0));

            // Hovering a toolbar button.
            let save_button = (820.0 - 30.0 * 2.0 - 15.0, 600.0 + 8.0 + 20.0);
            d.at(save_button);
            shot("04-toolbar-hover", &d, zoom(360.0, 580.0, 480.0, 120.0));

            // Marked up: box, arrow, numbered steps, highlighter, mosaic, text.
            let mut d = Driver::new(&desk, (110.0, 390.0));
            d.drag((110.0, 390.0), (820.0, 600.0));
            d.key("r").drag((170.0, 445.0), (340.0, 480.0));
            d.key("a").drag((560.0, 430.0), (440.0, 470.0));
            d.key("n").click((180.0, 520.0)).click((180.0, 555.0));
            d.key("h").drag((280.0, 525.0), (520.0, 525.0));
            d.key("m").drag((600.0, 520.0), (790.0, 590.0));
            d.key("t").click((570.0, 410.0)).typing("Smallest by far");
            d.named(NamedKey::Enter);
            d.key("a").at((700.0, 450.0));
            shot("05-annotated", &d, zoom(60.0, 350.0, 820.0, 340.0));

            // Typing a label, with its caret, then scrolling to size it up:
            // the size readout takes the size label's place.
            let mut d = Driver::new(&desk, (110.0, 390.0));
            d.drag((110.0, 390.0), (820.0, 600.0));
            d.key("t")
                .click((200.0, 430.0))
                .typing("Ship it")
                .scroll(4.0);
            shot("06-typing", &d, zoom(60.0, 350.0, 820.0, 340.0));

            // Typing without scrolling: the label slot says how to finish.
            let mut d = Driver::new(&desk, (110.0, 390.0));
            d.drag((110.0, 390.0), (820.0, 600.0));
            d.key("t").click((200.0, 430.0)).typing("Ship it");
            shot("11-typing-hint", &d, zoom(60.0, 350.0, 820.0, 340.0));

            // Near the bottom edge the toolbar flips above the selection.
            let bottom = size.1 - 10.0;
            let mut d = Driver::new(&desk, (500.0, 700.0));
            d.drag((500.0, 700.0), (900.0, bottom)).at((300.0, 300.0));
            shot(
                "07-bottom-edge",
                &d,
                zoom(380.0, 600.0, 560.0, size.1 - 600.0),
            );

            // The whole screen: the toolbar has to go inside.
            let mut d = Driver::new(&desk, (700.0, 400.0));
            d.scene.select_screen();
            d.at((700.0, 400.0));
            shot(
                "08-whole-screen",
                &d,
                zoom(size.0 - 560.0, size.1 - 140.0, 560.0, 140.0),
            );

            // A tiny selection near the right edge.
            let mut d = Driver::new(&desk, (size.0 - 90.0, 140.0));
            d.drag((size.0 - 90.0, 140.0), (size.0 - 40.0, 176.0))
                .at((size.0 - 200.0, 400.0));
            shot(
                "09-tiny-selection",
                &d,
                zoom(size.0 - 560.0, 80.0, 560.0, 200.0),
            );

            // A click snaps to the window under the cursor; colour cycled.
            let mut d = Driver::new(&desk, (1100.0, 200.0));
            d.click((1100.0, 200.0));
            let _ = d
                .scene
                .on_key(&Key::Character("r".into()), Some("r"), false);
            d.at((1200.0, 250.0));
            shot("10-window-snapped", &d, zoom(880.0, 40.0, 520.0, 420.0));
        }
    }
}

#[test]
#[ignore]
fn preview_pins() {
    let dir = out_dir("pins");
    for theme in [Theme::Light, Theme::Dark] {
        for (scale, size) in [(2.0f32, (1440.0, 900.0)), (1.0, (1280.0, 800.0))] {
            let desk = desktop(theme, size, scale);
            let mut px = gfx::to_pixels(&desk.image);
            let (w, h) = (desk.image.width() as i32, desk.image.height() as i32);
            let k = |v: f64| (v * scale as f64) as i32;

            // An image pin of the chart, focused; another unfocused; one locked.
            let chart = image::imageops::crop_imm(
                &desk.image,
                k(118.0) as u32,
                k(400.0) as u32,
                k(700.0) as u32,
                k(190.0) as u32,
            )
            .to_image();
            let small = image::imageops::resize(
                &chart,
                chart.width() / 2,
                chart.height() / 2,
                image::imageops::FilterType::Triangle,
            );
            let text = gfx::text_card(
                "cargo test --release -- --ignored preview\nwrites target/preview/{overlay,pins,setup}",
                scale as f64,
                theme == Theme::Dark,
            );
            let swatch = gfx::swatch_card(rgb(10, 132, 255), scale as f64, theme == Theme::Dark);
            // The chart pin is locked and focused (accent line inside its
            // orange edge) and was just zoomed, so it shows its readout chip.
            // The one under it was faded to 60%: the window fades, and its
            // readout floats above it at full opacity in its own window. The
            // locked pin at the left has the pointer over it (badge), the
            // locked text card does not; the swatch is a plain unfocused pin.
            let pins = [
                (
                    &chart,
                    (600.0, 140.0),
                    true,
                    true,
                    Some("150% · 0 resets"),
                    false,
                    1.0,
                ),
                (
                    &small,
                    (980.0, 560.0),
                    false,
                    false,
                    Some("Opacity 60% · 0 resets"),
                    false,
                    0.6,
                ),
                (&text, (120.0, 660.0), true, false, None, false, 1.0),
                (&swatch, (1240.0, 420.0), false, false, None, false, 1.0),
                (&small, (120.0, 420.0), true, false, None, true, 1.0),
            ];
            for (image, at, locked, focused, readout, badge, opacity) in pins {
                let (pw, ph) = (image.width() as i32, image.height() as i32);
                let dimmed = opacity < 1.0;
                let mut out = vec![0u32; (pw * ph) as usize];
                pin::frame(
                    &mut out,
                    &gfx::to_pixels(image),
                    pw,
                    pin::Look {
                        locked,
                        focused,
                        scale,
                        readout: readout.filter(|_| !dimmed).map(|t| (t, t)),
                        badge,
                    },
                );
                // The pins are laid out for the 1440 pt desktop; keep them on the smaller one.
                let (x0, y0) = (k(at.0).min(w - pw - k(20.0)), k(at.1).min(h - ph - k(90.0)));
                let alpha = (opacity * 255.0) as u8;
                for y in 0..ph {
                    for x in 0..pw {
                        let (dx, dy) = (x0 + x, y0 + y);
                        if dx < w && dy < h {
                            let d = &mut px[(dy * w + dx) as usize];
                            *d = gfx::blend(*d, out[(y * pw + x) as usize], alpha);
                        }
                    }
                }
                if let Some(text) = readout.filter(|_| dimmed) {
                    let (cw, ch) = gfx::chip_size(text, scale);
                    let r = Rect::new(x0 + (pw - cw) / 2, y0 + ph - ch - k(8.0), cw, ch);
                    hud::card(
                        &mut Canvas { px: &mut px, w, h },
                        r,
                        text,
                        Kind::Chip,
                        scale,
                    );
                }
            }
            to_image(&px, w, h)
                .save(dir.join(format!("pins-{}-{scale}x.png", theme.name())))
                .unwrap();
        }
    }
}

#[test]
#[ignore]
fn preview_hud() {
    let dir = out_dir("hud");
    let messages = [
        ("copied", "Copied 1420 × 420", Kind::Success),
        ("reading", hud::READING_TEXT, Kind::Reading),
        (
            "saved",
            "Saved to Desktop as Pinch 2026-12-01 at 09.41.12.png",
            Kind::Success,
        ),
        ("colour", "Copied #0A84FF", Kind::Swatch(rgb(10, 132, 255))),
        ("pinned", hud::FIRST_PIN, Kind::Success),
        (
            "text",
            "Copied “Release checklist…” · 5 lines",
            Kind::Success,
        ),
        ("no-text", hud::NO_TEXT_FOUND, Kind::Problem),
        (
            "clipboard",
            "Clipboard has no image, text or colour",
            Kind::Problem,
        ),
    ];
    for theme in [Theme::Light, Theme::Dark] {
        for (scale, size) in [(2.0, (1440.0, 900.0)), (1.0, (1280.0, 800.0))] {
            let desk = desktop(theme, size, scale);
            let (w, h) = (desk.image.width() as i32, desk.image.height() as i32);
            for (name, message, kind) in messages {
                let mut px = gfx::to_pixels(&desk.image);
                let (cw, ch) = hud::size(message, kind, scale);
                // Where the app puts it: bottom centre, just above the Dock. The real window
                // clips its corners, so paint the card straight onto the desktop.
                let card = Rect::new(
                    (w - cw) / 2,
                    h - ch - ((DOCK + hud::BOTTOM_MARGIN) * scale as f64) as i32,
                    cw,
                    ch,
                );
                hud::card(
                    &mut Canvas { px: &mut px, w, h },
                    card,
                    message,
                    kind,
                    scale,
                );
                let image = to_image(&px, w, h);
                let z = (size.0 / 2.0 - 260.0, size.1 - 160.0, 520.0, 120.0);
                save(
                    &dir,
                    &format!("{name}-{}-{scale}x", theme.name()),
                    &image,
                    scale,
                    zoom(z.0, z.1, z.2, z.3),
                );
            }
        }
    }
}
