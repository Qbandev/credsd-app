#!/usr/bin/env bash
# package-app.sh — the one place that zips a built credsd-app.app and writes its checksum.
#
#   package-app.sh <app-dir> <out-dir> <zip-name>
#
# Zips <app-dir> into <out-dir>/<zip-name> with `ditto -c -k --keepParent`, then writes
# <out-dir>/<zip-name>.sha256 computed from INSIDE <out-dir> so the checksum names the bare zip
# (e.g. `<hash>  credsd-app-v1.2.3-macos-arm64.zip`), never a path. install-from-release.sh binds
# the checksum to that bare name, so the two must agree. The zip name must be a plain file name:
# a name containing `/` is refused. macOS only (uses ditto/shasum). CI, release.yml and
# install-check.sh all package through this script so the archive and checksum are produced one way.
set -euo pipefail

fail() { echo "FAIL: $*" >&2; exit 1; }

[ "$(uname)" = "Darwin" ] || fail "package-app.sh zips a macOS .app and must run on macOS."

APP_DIR="${1:-}"
OUT_DIR="${2:-}"
ZIP_NAME="${3:-}"
[ -n "$APP_DIR" ] && [ -n "$OUT_DIR" ] && [ -n "$ZIP_NAME" ] || fail "usage: package-app.sh <app-dir> <out-dir> <zip-name>"
[ -d "$APP_DIR" ] || fail "no such app directory: $APP_DIR"
case "$ZIP_NAME" in
    */*) fail "the zip name must be a bare file name, not a path: $ZIP_NAME" ;;
esac

mkdir -p "$OUT_DIR"
ditto -c -k --keepParent "$APP_DIR" "$OUT_DIR/$ZIP_NAME"
# Compute the checksum from inside <out-dir> so the .sha256 lists the bare zip name only.
( cd "$OUT_DIR" && shasum -a 256 "$ZIP_NAME" > "$ZIP_NAME.sha256" )
echo "Packaged $APP_DIR -> $OUT_DIR/$ZIP_NAME"
ls -lh "$OUT_DIR/$ZIP_NAME" "$OUT_DIR/$ZIP_NAME.sha256"
