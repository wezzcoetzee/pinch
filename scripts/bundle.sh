#!/bin/sh
# Builds target/release/Pinch.app: the release binary, its icon and Info.plist,
# signed by sign.sh so macOS can attach the Screen Recording permission to it.
# VERSION overrides the version from Cargo.toml (release.sh passes the tag).
set -eu
cd "$(dirname "$0")/.."

version=${VERSION:-$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -n 1)}
app=target/release/Pinch.app
iconset=target/release/Pinch.iconset

cargo build --release
cargo run --release --quiet --example icon -- "$iconset"

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp target/release/pinch "$app/Contents/MacOS/pinch"
iconutil --convert icns "$iconset" --output "$app/Contents/Resources/Pinch.icns"

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Pinch</string>
    <key>CFBundleDisplayName</key><string>Pinch</string>
    <key>CFBundleIdentifier</key><string>app.pinch.Pinch</string>
    <key>CFBundleExecutable</key><string>pinch</string>
    <key>CFBundleIconFile</key><string>Pinch</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$version</string>
    <key>LSMinimumSystemVersion</key><string>11.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

./scripts/sign.sh "$app"
echo "$app"
