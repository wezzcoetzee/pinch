#!/usr/bin/env bash
# Usage: release.sh [version]
# Builds and signs Pinch.app via bundle.sh, then packages it as
# dist/Pinch-<version>.zip and dist/Pinch-<version>.dmg. The version defaults
# to the one in Cargo.toml; the release workflow passes the tag without its v.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:-$(sed -n 's/^version = "\(.*\)"/\1/p' "$ROOT/Cargo.toml" | head -n 1)}"
APP_NAME="Pinch"
DIST="$ROOT/dist"

APP="$ROOT/target/release/$APP_NAME.app"

VERSION="$VERSION" "$ROOT/scripts/bundle.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$DIST"

echo "▸ Zipping…"
ZIP="$DIST/$APP_NAME-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

echo "▸ Building DMG…"
DMG="$DIST/$APP_NAME-$VERSION.dmg"
STAGE="$WORK/dmg/$APP_NAME"
rm -f "$DMG"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create \
  -volname "$APP_NAME" \
  -srcfolder "$STAGE" \
  -fs HFS+ \
  -format UDZO \
  -ov "$DMG" >/dev/null

echo "✓ Done: $ZIP"
echo "✓ Done: $DMG"
