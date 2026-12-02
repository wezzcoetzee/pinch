#!/usr/bin/env bash
# Usage: release.sh [version]
# Builds dist/Pinch.app, dist/Pinch-<version>.zip and dist/Pinch-<version>.dmg (with an
# Applications shortcut to drag onto). The release workflow passes the tag without its leading v;
# the version defaults to Info.plist's.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Pinch"
VERSION="${1:-$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$ROOT/Resources/Info.plist")}"
DIST="$ROOT/dist"

# Assemble and sign outside the repo: file providers (iCloud Drive, Dropbox) attach xattrs that
# can't be stripped, and codesign rejects them ("resource fork … detritus not allowed").
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/$APP_NAME.app"

"$ROOT/scripts/bundle.sh" release "$APP" "$VERSION"

mkdir -p "$DIST"
rm -rf "$DIST/$APP_NAME.app"
ditto "$APP" "$DIST/$APP_NAME.app"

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
