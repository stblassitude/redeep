#!/bin/bash
# Regenerate Resources/AppIcon.icns from Resources/redeep.svg.
# Requires librsvg (brew install librsvg) for rsvg-convert.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SVG="$REPO_ROOT/Resources/redeep.svg"
OUT="$REPO_ROOT/Resources/AppIcon.icns"

command -v rsvg-convert >/dev/null || { echo "rsvg-convert not found — brew install librsvg"; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

ICONSET="$TMP/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  rsvg-convert -w "$size" -h "$size" -o "$ICONSET/icon_${size}x${size}.png" "$SVG"
  rsvg-convert -w "$((size * 2))" -h "$((size * 2))" -o "$ICONSET/icon_${size}x${size}@2x.png" "$SVG"
done

iconutil -c icns -o "$OUT" "$ICONSET"
echo "==> Wrote $OUT"