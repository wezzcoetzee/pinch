#!/usr/bin/env bash
# Usage: icon.sh
# Redraws the app icon at every iconset size, offscreen, and packs it into
# Resources/AppIcon.icns. Rerun it after changing Sources/PinchKit/AppIcon.swift.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$SET"

echo "▸ Rendering the iconset…"
ICONSET_DIR="$SET" swift test --package-path "$ROOT" --filter AppIconTests/renderIconset

iconutil --convert icns --output "$ROOT/Resources/AppIcon.icns" "$SET"
echo "✓ Wrote $ROOT/Resources/AppIcon.icns"
