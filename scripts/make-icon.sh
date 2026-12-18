#!/usr/bin/env bash
# Generates packaging/AppIcon.icns from the key.horizontal.fill SF Symbol. macOS only: it needs
# AppKit (in the macOS SDK shipped with the Command Line Tools) and `iconutil`.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
ICONSET="$WORK/AppIcon.iconset"
OUT="$ROOT/packaging/AppIcon.icns"
BIN="$WORK/makeicon"

mkdir -p "$ICONSET"
echo "==> Compiling icon generator"
swiftc -O "$ROOT/scripts/MakeIcon.swift" -o "$BIN"
echo "==> Rendering iconset"
"$BIN" "$ICONSET"
echo "==> Building $OUT"
iconutil -c icns "$ICONSET" -o "$OUT"
echo "==> Done: $OUT"
