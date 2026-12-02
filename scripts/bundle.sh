#!/bin/bash
# Usage: bundle.sh [release|debug] [app-dir] [version]
# Builds Pinch.app (build/Pinch.app by default): the binary, Resources/Info.plist and the icon,
# signed by sign.sh. A version, when given, overrides the one in Info.plist; release.sh passes it.
set -euo pipefail

CONFIG="${1:-release}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Pinch"
APP_DIR="${2:-$ROOT/build/$APP_NAME.app}"
VERSION="${3:-}"
PLIST="$ROOT/Resources/Info.plist"
EXECUTABLE="$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$PLIST")"
MIN_MACOS="$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" "$PLIST")"

echo "▸ Building ($CONFIG)…"
swift build -c "$CONFIG" --package-path "$ROOT"

BIN_PATH="$(swift build -c "$CONFIG" --package-path "$ROOT" --show-bin-path)/$EXECUTABLE"

echo "▸ Assembling $APP_NAME.app…"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

# SwiftPM links without telling ld the SDK, so the binary records the deployment target as its
# SDK version and AppKit draws its older compatibility look. Stamping the real SDK version fixes it.
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
vtool -set-build-version macos "$MIN_MACOS" "$SDK_VERSION" -replace \
    -output "$APP_DIR/Contents/MacOS/$EXECUTABLE" "$BIN_PATH"
cp "$PLIST" "$APP_DIR/Contents/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"

if [[ -n "$VERSION" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP_DIR/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VERSION" "$APP_DIR/Contents/Info.plist"
fi

"$ROOT/scripts/sign.sh" "$APP_DIR"

echo "✓ Built $APP_DIR"
echo "  Run:  open \"$APP_DIR\""
