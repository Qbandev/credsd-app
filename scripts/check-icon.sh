#!/usr/bin/env bash
# check-icon.sh — validates the generated app icon. macOS only: it needs AppKit (swiftc),
# `iconutil` and `sips`. It proves the generator still produces a full 10-size iconset, that the
# symbol actually fills the plate (so a sparse SF-Symbol icon can never slip back in), that the
# iconset round-trips through `iconutil`, and that Info.plist names the icon.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
ICONSET="$WORK/AppIcon.iconset"
BIN="$WORK/makeicon"

echo "==> Compiling icon generator"
swiftc -O "$ROOT/scripts/MakeIcon.swift" -o "$BIN"

echo "==> Rendering iconset"
"$BIN" "$ICONSET"

# Expected pixel size for each iconset file (Apple's layout: 10 files, 16..1024). A plain
# "name:size" list, not an associative array: the macOS runner's /bin/bash is 3.2, which has none.
EXPECTED="icon_16x16.png:16 icon_16x16@2x.png:32 icon_32x32.png:32 icon_32x32@2x.png:64 \
icon_128x128.png:128 icon_128x128@2x.png:256 icon_256x256.png:256 icon_256x256@2x.png:512 \
icon_512x512.png:512 icon_512x512@2x.png:1024"

echo "==> Checking the 10 PNG sizes with sips"
count=0
for pair in $EXPECTED; do
    name="${pair%%:*}"
    want="${pair##*:}"
    file="$ICONSET/$name"
    [ -f "$file" ] || { echo "FAIL: missing $name" >&2; exit 1; }
    w="$(sips -g pixelWidth  "$file" | awk '/pixelWidth/  {print $2}')"
    h="$(sips -g pixelHeight "$file" | awk '/pixelHeight/ {print $2}')"
    if [ "$w" != "$want" ] || [ "$h" != "$want" ]; then
        echo "FAIL: $name is ${w}x${h}, expected ${want}x${want}" >&2
        exit 1
    fi
    count=$((count + 1))
done
[ "$count" -eq 10 ] || { echo "FAIL: expected 10 icon PNGs, found $count" >&2; exit 1; }
echo "OK: 10 PNGs at the expected sizes."

echo "==> Checking the symbol fills the plate (alpha coverage)"
# A full rounded-plate icon covers most of the canvas; a bare SF Symbol covers only a few percent.
# Require >= 60% so a sparse symbol icon fails this gate.
COVERAGE="$("$BIN" --coverage "$ICONSET/icon_512x512.png")"
echo "   coverage=${COVERAGE}"
awk -v c="$COVERAGE" 'BEGIN { if (c + 0 < 0.60) { print "FAIL: icon alpha coverage " c " is below 0.60 — a plate-filling icon is required, not a bare symbol"; exit 1 } print "OK: icon alpha coverage " c }'

echo "==> Round-tripping the iconset through iconutil"
iconutil -c icns "$ICONSET" -o "$WORK/AppIcon.icns"
iconutil -c iconset "$WORK/AppIcon.icns" -o "$WORK/RoundTrip.iconset"
rt=$(find "$WORK/RoundTrip.iconset" -name 'icon_*.png' | wc -l | tr -d ' ')
[ "$rt" -eq 10 ] || { echo "FAIL: round-tripped iconset has $rt PNGs, expected 10" >&2; exit 1; }
echo "OK: iconutil round-trip produced 10 PNGs."

echo "==> Checking Info.plist names the icon"
ICON_NAME="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$ROOT/packaging/Info.plist")"
[ "$ICON_NAME" = "AppIcon" ] || { echo "FAIL: Info.plist CFBundleIconFile is '$ICON_NAME', expected 'AppIcon'" >&2; exit 1; }
echo "OK: Info.plist names AppIcon."

echo "All icon checks passed."
