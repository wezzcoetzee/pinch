#!/usr/bin/env bash
# Usage: sign.sh <path/to/Pinch.app>
# Signs with the stable local identity (see setup-signing.sh) so the Screen
# Recording grant survives rebuilds. Falls back to ad-hoc, which re-prompts
# after every build.
set -euo pipefail

APP="$1"
IDENTITY="${SIGN_IDENTITY:-Pinch Local Signing}"

if ! security find-identity -p codesigning | grep -qF "\"$IDENTITY\""; then
    echo "⚠ No \"$IDENTITY\" identity; signing ad-hoc. Screen Recording will re-prompt after each rebuild."
    echo "  Fix once with: ./scripts/setup-signing.sh"
    IDENTITY="-"
fi

echo "▸ Signing with ${IDENTITY/#-/ad-hoc}…"
codesign --force --sign "$IDENTITY" --options runtime "$APP"
codesign --verify --strict "$APP"
