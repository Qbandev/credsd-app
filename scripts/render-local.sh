#!/usr/bin/env bash
# Render every credsd-app screen (light + dark) to PNGs using the SAME debug render path CI uses:
# build the app in debug and run it headless with CREDSDAPP_RENDER_DIR pointing at the output folder,
# so SwiftUI's ImageRenderer draws each screen. Use it to review the UI without opening the app.
# macOS only.
#
# No network beyond `swift package` resolution; writes only inside the repo (.build) and the output
# folder you choose.
#
# Usage:
#   ./scripts/render-local.sh <output-dir>          render all screens into <output-dir>
#   ./scripts/render-local.sh <output-dir> --docs    also render the curated light screens the README
#                                                    references into docs/screenshots/, fit to content
#                                                    height (committed by the owner from a Mac; never
#                                                    from Linux)
#
# Point <output-dir> OUTSIDE the repo (e.g. "$TMPDIR/credsd-screens"): it writes the full set of
# renders there, which must never be committed (.gitignore also ignores /screens as a safety net).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

fail() { echo "FAIL: $*" >&2; exit 1; }

OUT_DIR=""
COPY_DOCS=0
for arg in "$@"; do
    case "$arg" in
        -h|--help)
            echo "Usage: ./scripts/render-local.sh <output-dir> [--docs]"
            echo "  Render every screen (light + dark) to <output-dir> (point it outside the repo)."
            echo "  --docs: also render the README's light screenshots, fit to content, into"
            echo "          docs/screenshots/ (run on a Mac)."
            exit 0 ;;
        --docs) COPY_DOCS=1 ;;
        --*) fail "unknown option: $arg" ;;
        *) [ -z "$OUT_DIR" ] && OUT_DIR="$arg" || fail "unexpected extra argument: $arg" ;;
    esac
done
[ -n "$OUT_DIR" ] || fail "give an output directory outside the repo, e.g. ./scripts/render-local.sh \"\$TMPDIR/credsd-screens\""

[ "$(uname)" = "Darwin" ] || fail "render-local.sh renders SwiftUI screens and must run on macOS."

# on a Command-Line-Tools-only Mac the newest SDK's SwiftUI needs Xcode's State macro plugin.
# Pick a buildable SDK (or stop with guidance) and report the choice.
# shellcheck source=scripts/sdk-select.sh
# This script resolves and exports SDKROOT itself (and hard-fails on none), so suppress the
# source-time auto-export in sdk-select.sh.
SDK_SELECT_SKIP_AUTO=1
. "$ROOT/scripts/sdk-select.sh"
SDKROOT="$(resolve_build_sdkroot)" || fail "no buildable SDK for the app target (see above)."
export SDKROOT
echo "==> Using SDKROOT=$SDKROOT"
# Drop stale products if the previous build used a different SDK, so the render really uses this one.
ensure_build_matches_sdk "$ROOT/.build"

echo "==> Building the app in debug (the same product CI renders from)"
swift build --product CredsdAppApp
BIN="$(swift build --show-bin-path)"

mkdir -p "$OUT_DIR"
# Resolve to an absolute path so the app writes where you meant, regardless of its own cwd.
OUT_ABS="$(cd "$OUT_DIR" && pwd)"

echo "==> Rendering every screen (light + dark) to $OUT_ABS"
if [ "$COPY_DOCS" -eq 1 ]; then
    # The renderer owns the curated docs set (Shot.inDocs in ScreenSnapshots.swift) and writes those
    # light screens fit to content height — no fixed-canvas slack — straight into docs/screenshots/.
    echo "==> Also rendering the curated README light screens (fit to content) into docs/screenshots/"
    CREDSDAPP_RENDER_DIR="$OUT_ABS" CREDSDAPP_DOCS_DIR="$ROOT/docs/screenshots" "$BIN/CredsdAppApp"
else
    CREDSDAPP_RENDER_DIR="$OUT_ABS" "$BIN/CredsdAppApp"
fi
ls -la "$OUT_ABS"/*.png

if [ "$COPY_DOCS" -eq 1 ]; then
    echo "PASS: updated docs/screenshots/ (review and commit these from your Mac)."
fi

echo "PASS: rendered screens to $OUT_ABS."
