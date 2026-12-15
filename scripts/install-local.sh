#!/usr/bin/env bash
# Build and install a LOCAL credsd-app from source — for installing a build you made yourself, not a
# CI artifact. It runs the tests, builds the release .app the same way CI does (scripts/build-app.sh:
# ad-hoc signed with the hardened runtime, codesign-verified), quits any running copy, installs it to
# ~/Applications (or /Applications with --system) and opens it. macOS only.
#
# No network beyond `swift package` resolution; writes only inside the repo (.build, dist) and the
# app destination.
#
# Usage:
#   ./scripts/install-local.sh              build from source and install to ~/Applications (no sudo)
#   ./scripts/install-local.sh --system     install to /Applications for all users (one sudo prompt)
#   ./scripts/install-local.sh --skip-tests build without running the tests (required when XCTest is
#                                           unavailable, e.g. a Command-Line-Tools-only Mac)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP_NAME="credsd-app.app"
BUNDLE_ID="io.github.qbandev.credsd-app"
SYSTEM_INSTALL=0
SKIP_TESTS=0

fail() { echo "FAIL: $*" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help)
            echo "Usage: ./scripts/install-local.sh [--system] [--skip-tests]"
            echo "  Build from source, test, install to ~/Applications (or /Applications with --system), and open."
            echo "  --skip-tests: build without running tests (needed when XCTest is unavailable)."
            exit 0 ;;
        --system) SYSTEM_INSTALL=1; shift ;;
        --skip-tests) SKIP_TESTS=1; shift ;;
        *) fail "unknown option: $1" ;;
    esac
done

[ "$(uname)" = "Darwin" ] || fail "install-local.sh builds and installs a macOS .app and must run on macOS."

# choose a buildable SDK (CLT-only Macs need an older SwiftUI without the Xcode State macro
# plugin) and export it so both swift test and scripts/build-app.sh use the same SDK.
# shellcheck source=scripts/sdk-select.sh
# This script resolves and exports SDKROOT itself (and hard-fails on none), so suppress the
# source-time auto-export in sdk-select.sh.
SDK_SELECT_SKIP_AUTO=1
. "$ROOT/scripts/sdk-select.sh"
SDKROOT="$(resolve_build_sdkroot)" || fail "no buildable SDK for the app target (see above)."
export SDKROOT
echo "==> Using SDKROOT=$SDKROOT"
# Drop stale products if the previous build used a different SDK, so tests and the app build use it.
ensure_build_matches_sdk "$ROOT/.build"

if [ "$SYSTEM_INSTALL" -eq 1 ]; then
    INSTALL_DIR="/Applications"
else
    INSTALL_DIR="$HOME/Applications"
fi
APP="$INSTALL_DIR/$APP_NAME"

# tests run on XCTest, an Xcode component. On a CLT-only Mac it is absent; never skip silently —
# require an explicit --skip-tests and say so loudly. (The suite stays XCTest-based: swift-testing is
# not guaranteed under the Command Line Tools either, so migrating would not remove this limitation.)
if [ "$SKIP_TESTS" -eq 1 ]; then
    echo "WARNING: --skip-tests given; building WITHOUT running the test suite." >&2
elif xctest_available; then
    echo "==> Running tests (swift test)"
    swift test
else
    fail "XCTest is not available (Command Line Tools only, no Xcode), so 'swift test' cannot run. Re-run with --skip-tests to build anyway, or install Xcode to run the tests."
fi

echo "==> Building the release app (scripts/build-app.sh)"
# build-app.sh builds CredsdAppApp + the CLI in release, assembles the bundle, ad-hoc signs it with
# the hardened runtime and runs `codesign --verify --strict` (failing the build if it does not pass).
"$ROOT/scripts/build-app.sh" release
BUILT="$ROOT/dist/$APP_NAME"
[ -d "$BUILT" ] || fail "the build did not produce $BUILT."

echo "==> Verifying the built bundle"
codesign --verify --strict --verbose=2 "$BUILT" || fail "the built app failed codesign --verify; nothing was installed."

echo "==> Quitting any running credsd-app"
# ask it to quit NORMALLY first and wait for it to go, so its applicationWillTerminate runs and
# deactivates the managed [default] (leaving no active session behind). Only force-kill as a last
# resort if it has not exited within the timeout. Never fatal if it was not running.
# macOS may show a one-time TCC prompt the first time this script sends Apple events to control
# another app; approving it (or Automation in System Settings > Privacy & Security) lets the clean
# quit run. If you decline, the script still force-kills below, which skips the clean deactivate.
echo "   (macOS may ask to allow controlling credsd-app — approve it for a clean quit)"
osascript -e "tell application id \"$BUNDLE_ID\" to quit" 2>/dev/null || true
QUIT_TIMEOUT=10
for _ in $(seq "$QUIT_TIMEOUT"); do
    pgrep -x CredsdAppApp >/dev/null 2>&1 || break
    sleep 1
done
if pgrep -x CredsdAppApp >/dev/null 2>&1; then
    echo "   (it did not quit within ${QUIT_TIMEOUT}s; forcing)"
    pkill -x CredsdAppApp 2>/dev/null || true
    sleep 1
fi

# Refuse to replace through a symlink: it could redirect the copy outside the destination directory.
[ -L "$INSTALL_DIR" ] && fail "$INSTALL_DIR is a symlink; refusing to install there."
[ -L "$APP" ] && fail "$APP is a symlink; refusing to replace it."

if [ "$SYSTEM_INSTALL" -eq 0 ]; then
    echo "==> Installing to $APP"
    mkdir -p "$INSTALL_DIR"
    rm -rf "${INSTALL_DIR:?}/$APP_NAME"
    ditto "$BUILT" "$APP"
else
    echo "Installing to $INSTALL_DIR needs your admin password once."
    # One sudo call with a FIXED script; only the two positional paths cross the boundary. It
    # re-checks for symlinks, replaces any existing copy, and sets root:admin 755/644 ownership.
    sudo /bin/sh -s -- "$BUILT" "$APP" <<'SUDO_SCRIPT' || fail "the privileged install step failed; nothing was installed."
set -eu
built="$1"; dest="$2"
dest_dir="$(dirname "$dest")"
[ -L "$dest_dir" ] && { echo "FAIL: $dest_dir is a symlink; refusing." >&2; exit 1; }
[ -L "$dest" ] && { echo "FAIL: $dest is a symlink; refusing." >&2; exit 1; }
/bin/mkdir -p "$dest_dir"
/bin/rm -rf "$dest"
/usr/bin/ditto "$built" "$dest"
/usr/sbin/chown -R root:admin "$dest"
/bin/chmod -R u=rwX,go=rX "$dest"
SUDO_SCRIPT
fi

[ -d "$APP" ] || fail "the app was not placed at $APP."
echo "==> Opening $APP"
open "$APP"
echo "PASS: installed a local build to $APP and opened it."
