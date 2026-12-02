//! Renders the app icon set that `scripts/bundle.sh` turns into `Pinch.icns`:
//! `cargo run --release --example icon -- <dir>.iconset`.

#[allow(dead_code)]
#[path = "../src/icon.rs"]
mod icon;

use std::path::PathBuf;

fn main() {
    let dir = PathBuf::from(std::env::args().nth(1).expect("usage: icon <dir>.iconset"));
    std::fs::create_dir_all(&dir).expect("create the icon set directory");
    for points in [16, 32, 128, 256, 512] {
        for (scale, suffix) in [(1, ""), (2, "@2x")] {
            let size = points * scale;
            // tiny-skia stores premultiplied colour; PNG wants it straight.
            let rgba = icon::app_icon(size)
                .pixels()
                .iter()
                .flat_map(|p| {
                    let c = p.demultiply();
                    [c.red(), c.green(), c.blue(), c.alpha()]
                })
                .collect();
            image::RgbaImage::from_raw(size, size, rgba)
                .expect("buffer matches the size")
                .save(dir.join(format!("icon_{points}x{points}{suffix}.png")))
                .expect("write the png");
        }
    }
}
