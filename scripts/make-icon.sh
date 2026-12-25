#!/bin/bash
# Draws the app icon (IconArt in Dev/Render.swift) and packs Resources/AppIcon.icns.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product TokenLedger
BIN="$(swift build -c release --show-bin-path)/TokenLedger" SET="$(mktemp -d)/AppIcon.iconset"; mkdir "$SET"
"$BIN" --render="$SET/full.png" --view=icon --scale=1
for s in 16 32 128 256 512; do sips -z $s $s "$SET/full.png" --out "$SET/icon_${s}x${s}.png" >/dev/null; sips -z $((s*2)) $((s*2)) "$SET/full.png" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null; done
rm "$SET/full.png"; iconutil -c icns "$SET" -o Resources/AppIcon.icns; echo "Wrote Resources/AppIcon.icns"
