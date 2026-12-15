#!/usr/bin/env bash
# Builds credsd-app.app (menu bar app) from SwiftPM, ad-hoc signs it with the hardened runtime,
# and zips it. macOS only; requires the Command Line Tools (swift) at minimum.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP_NAME="credsd-app"
BUNDLE="$APP_NAME.app"
DIST="$ROOT/dist"
APP_DIR="$DIST/$BUNDLE"
CONFIG="${1:-release}"
# The release version comes from the git tag at build time, never hard-coded. release.yml sets
# VERSION to the tag semantic-release computed; a plain local build leaves it empty (dev build).
VERSION="${VERSION:-}"

# Share the one strict MAJOR.MINOR.PATCH validator with extract-release-version.sh, so the app
# bundle version and the release tag are checked identically. Sourcing only defines functions.
# shellcheck source=scripts/extract-release-version.sh
. "$ROOT/scripts/extract-release-version.sh"

if [ -n "$VERSION" ]; then
    # never feed an unvalidated version to the bundle or Info.plist. Fail fast on anything that
    # is not a strict MAJOR.MINOR.PATCH value.
    if ! is_valid_release_version "$VERSION"; then
        echo "FAIL: VERSION='$VERSION' is not a strict MAJOR.MINOR.PATCH version; refusing to stamp it." >&2
        exit 1
    fi
    echo "==> Stamping build version $VERSION into the CLI"
    # Rewrite the CLI's build-version constant from a template (working-tree only; CI never commits
    # this). The value is escaped for a Swift string literal; a strict version has no `\`/`"`, but the
    # escaping keeps the template safe regardless of what reaches it.
    ESCAPED="${VERSION//\\/\\\\}"
    ESCAPED="${ESCAPED//\"/\\\"}"
    cat > "$ROOT/Sources/CredsdAppCLI/BuildInfo.swift" <<SWIFT
import Foundation

/// The build version, stamped from the release git tag at build time by \`scripts/build-app.sh\`
/// (which semantic-release drives in \`release.yml\`). The committed default marks an unversioned
/// local or development build; it is never the version of a published release.
enum BuildInfo {
    static let version = "$ESCAPED"
}
SWIFT
fi

echo "==> Building CredsdAppApp and credsd-app CLI ($CONFIG)"
swift build -c "$CONFIG" --product CredsdAppApp
swift build -c "$CONFIG" --product credsd-app
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

echo "==> Generating app icon"
"$ROOT/scripts/make-icon.sh"

echo "==> Assembling $BUNDLE"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BIN_DIR/CredsdAppApp" "$APP_DIR/Contents/MacOS/CredsdAppApp"
# Ship the CLI inside the bundle so `credsd-app` can be symlinked to it from the app.
cp "$BIN_DIR/credsd-app" "$APP_DIR/Contents/Resources/credsd-app"
cp "$ROOT/packaging/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
cp "$ROOT/packaging/Info.plist" "$APP_DIR/Contents/Info.plist"
if [ -n "$VERSION" ]; then
    # Stamp the app bundle's marketing version from the tag; CFBundleVersion stays a build counter.
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP_DIR/Contents/Info.plist"
fi
printf 'APPL????' > "$APP_DIR/Contents/PkgInfo"

echo "==> Ad-hoc codesigning with the hardened runtime (inside-out, no --deep)"
# Sign nested code first, then the app. Apple deprecates --deep; sign each binary explicitly.
codesign --force --options runtime --sign - "$APP_DIR/Contents/Resources/credsd-app"
codesign --force --options runtime \
    --entitlements "$ROOT/packaging/credsd-app.entitlements" \
    --sign - "$APP_DIR"
# Fail the build if verification fails (no `|| true`).
codesign --verify --strict --verbose=2 "$APP_DIR"

echo "==> Zipping"
ZIP="$DIST/$APP_NAME.zip"
rm -f "$ZIP"
( cd "$DIST" && /usr/bin/ditto -c -k --keepParent "$BUNDLE" "$ZIP" )

echo "==> Done: $APP_DIR"
echo "    $ZIP"
echo "Note: ad-hoc signed (not notarised). First launch: right-click > Open, or clear quarantine:"
echo "  xattr -dr com.apple.quarantine \"$APP_DIR\""
