#!/usr/bin/env bash
# install-check.sh — prove the README Install and Configure steps work exactly as documented.
#
# FOR CI RUNNERS ONLY. This script builds, installs, LAUNCHES and kills a credsd-app.app, and
# removes credsd-app files under HOME. Do NOT run it on a Mac where you use the real credsd-app: it
# launches the app binary directly and, if it sees a CredsdAppApp process it did not start, it
# refuses to run rather than risk killing your session's app. The macOS CI job runs it.
#
# It is the single source of truth for the install commands: the README Install section shows the
# same command lines (between the <!-- README-INSTALL-COMMANDS --> markers), and the Core test
# InstallDocsParityTests fails if the two ever diverge.
#
# The documented install command lines, mirrored verbatim in README.md:
# README-INSTALL-COMMANDS:BEGIN
#   ./scripts/install-from-release.sh latest
#   swift build -c release --product credsd-app
#   ./scripts/build-app.sh release
# README-INSTALL-COMMANDS:END
#
# Everything runs under a throwaway HOME with a fake `creds` on PATH, so it makes no real AWS calls
# and never touches the runner's real ~/.aws. macOS only.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

if [ "$(uname)" != "Darwin" ]; then
    echo "SKIP: install-check.sh installs and launches a macOS .app; the macOS CI job runs it. Host is $(uname)."
    exit 0
fi

# Refuse to run if a CredsdAppApp this script did not start is already running: this script kills
# the app it launches, and must never kill one a human is using. (Checked before we launch any.)
if pgrep -x CredsdAppApp >/dev/null 2>&1; then
    fail "a CredsdAppApp process is already running; refusing to run (this script would launch and kill the app). Quit it first, or run only on a CI runner."
fi

# --- Isolated environment -------------------------------------------------------------------------
REAL_HOME="$HOME"
export HOME; HOME="$(mktemp -d)"
WORK="$(mktemp -d)"
trap 'rm -rf "$HOME" "$WORK"' EXIT
[ "$HOME" != "$REAL_HOME" ] || fail "refusing to run against the real HOME."
# macOS Foundation resolves the home directory from the user database, not $HOME, so point the
# config at the throwaway HOME with the documented override. This is how the doctor CLI (and the
# app, when launched with this env) read the config written below instead of the real one.
export CREDSDAPP_CONFIG="$HOME/Library/Application Support/credsd-app/config.json"
# macOS Foundation resolves the home from the user database, not $HOME, so the app would write
# its log under the REAL home. Point logging at the throwaway HOME with the app's test-only override
# so the "no log when logging is off" check below inspects the path the app actually uses.
export CREDSDAPP_LOG_DIR="$HOME/Library/Logs/credsd-app"

# A tiny fake `creds` (same shape as the test fake): answers `config path`, `list --format json`,
# `get … --format credential-process` and `boundary show` with dummy, non-secret values.
mkdir -p "$HOME/bin"
FAKE_CREDS="$HOME/bin/creds"
cat > "$FAKE_CREDS" <<'FAKE'
#!/bin/sh
case "$1" in
  --version|-V) echo "creds 0.3.0"; exit 0 ;;
  config) echo "$HOME/.config/creds/config.toml"; exit 0 ;;
  list)   printf '%s\n' '[{"name":"agent","kind":"session_credentials","status":"no session","tags":{}},{"name":"operator","kind":"session_credentials","status":"no session","tags":{}}]'; exit 0 ;;
  boundary) exit 0 ;;
  get)
    for a in "$@"; do
      if [ "$a" = "credential-process" ]; then
        printf '%s' '{"Version":1,"AccessKeyId":"FAKEAKID","SecretAccessKey":"FAKESECRET","SessionToken":"FAKETOKEN","Expiration":"2030-01-01T00:00:00Z"}'
        exit 0
      fi
    done
    printf '%s' '{"AccessKeyId":"FAKEAKID","SecretAccessKey":"FAKESECRET","Token":"FAKETOKEN","Expiration":"2030-01-01T00:00:00Z"}'
    exit 0 ;;
esac
exit 0
FAKE
chmod 0755 "$FAKE_CREDS"
export PATH="$HOME/bin:$PATH"

# --- (a) Build exactly as the README says (Command Line Tools only, no Xcode project) -------------
echo "==> (a) Build"
swift build -c release --product credsd-app >/dev/null
./scripts/build-app.sh release >/dev/null
APP_SRC="$ROOT/dist/credsd-app.app"
[ -d "$APP_SRC" ] || fail "(a) build did not produce dist/credsd-app.app."
pass "(a) built the CLI and dist/credsd-app.app with the Command Line Tools (no Xcode project)."

# Package with the EXACT release zip name and layout CI/release.yml use, through the one packaging
# script, so the from-release install path is exercised byte-for-byte as in a real release:
# dist-release/credsd-app-v<version>-macos-arm64.zip plus its sibling .sha256.
TEST_VERSION="0.0.0"
REL_DIR="$WORK/dist-release"
ZIP_NAME="credsd-app-v${TEST_VERSION}-macos-arm64.zip"
./scripts/package-app.sh "$APP_SRC" "$REL_DIR" "$ZIP_NAME" >/dev/null
ZIP="$REL_DIR/$ZIP_NAME"
[ -f "$ZIP" ] && [ -f "$ZIP.sha256" ] || fail "package-app.sh did not produce the release zip and checksum."
ZIP_SIZE="$(stat -f '%z' "$ZIP")"

# --- (b) Install exactly as the README says (the release install path, verified offline) ----------
echo "==> (b) Install"
./scripts/install-from-release.sh --from-file "$ZIP" >/dev/null
APP="$HOME/Applications/credsd-app.app"
[ -d "$APP" ] || fail "(b) install did not place credsd-app.app in ~/Applications."
pass "(b) installed credsd-app.app to ~/Applications via install-from-release.sh (checksum-verified zip)."

# --- (c) Bundle: id + LSUIElement, codesign verifies, no Apple Events entitlement -----------------
echo "==> (c) Bundle"
PLIST="$APP/Contents/Info.plist"
BID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")"
[ "$BID" = "io.github.qbandev.credsd-app" ] || fail "(c) unexpected CFBundleIdentifier: $BID"
LSUI="$(/usr/libexec/PlistBuddy -c 'Print :LSUIElement' "$PLIST")"
[ "$LSUI" = "true" ] || fail "(c) LSUIElement is not true (menu-bar only): $LSUI"
# the bundle must carry the real icon the Info.plist names, so Finder/Spotlight show artwork.
ICON_NAME="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$PLIST")"
[ "$ICON_NAME" = "AppIcon" ] || fail "(c) CFBundleIconFile is '$ICON_NAME', expected 'AppIcon'."
[ -f "$APP/Contents/Resources/AppIcon.icns" ] || fail "(c) bundle is missing Resources/AppIcon.icns."
codesign --verify --strict --verbose=2 "$APP" 2>/dev/null || fail "(c) codesign --verify failed for the ad-hoc signed app."
ENTS="$(codesign -d --entitlements :- --xml "$APP" 2>/dev/null || true)"
if printf '%s' "$ENTS" | grep -qi 'apple-events'; then
    fail "(c) the app carries an Apple Events / Automation entitlement."
fi
pass "(c) bundle id io.github.qbandev.credsd-app, LSUIElement true, AppIcon.icns present, codesign --verify OK, no Apple Events entitlement."

# --- (d) First-run configure via the documented config file (non-interactive) ---------------------
echo "==> (d) Configure"
CFG="$CREDSDAPP_CONFIG"
CFG_DIR="$(dirname "$CFG")"
mkdir -p "$CFG_DIR"
chmod 700 "$CFG_DIR"
cat > "$CFG" <<JSON
{
  "integration" : {
    "id" : "example-org",
    "displayName" : "Example Org",
    "startURL" : "https://example.awsapps.com/start",
    "ssoRegion" : "us-east-1",
    "defaultRegion" : "us-east-1",
    "ssoSessionName" : "example-org",
    "readOnlyTier" : { "credentialName" : "agent" },
    "operatorTier" : { "credentialName" : "operator" },
    "productionAccountIDs" : [],
    "accountNames" : {}
  },
  "credsBinaryPath" : "$FAKE_CREDS",
  "saveDiagnosticLog" : false
}
JSON
chmod 600 "$CFG"
[ -f "$CFG" ] || fail "(d) config.json was not created."
MODE="$(stat -f '%Lp' "$CFG")"
[ "$MODE" = "600" ] || fail "(d) config.json mode is $MODE, expected 600."
# Only the known, non-secret config fields are present (no token/secret/key values).
python3 - "$CFG" <<'PY' || fail "(d) config.json contains unexpected or secret-looking fields."
import json, sys
cfg = json.load(open(sys.argv[1]))
allowed_top = {"integration","credsBinaryPath","awsBinaryPath","saveDiagnosticLog","lastRoleRefreshAt"}
allowed_integ = {"id","displayName","startURL","ssoRegion","defaultRegion","ssoSessionName","readOnlyTier","operatorTier","productionAccountIDs","accountNames","agentBoundaryDigest"}
assert set(cfg) <= allowed_top, f"unexpected top-level keys: {set(cfg)-allowed_top}"
assert set(cfg.get("integration", {})) <= allowed_integ, "unexpected integration keys"
blob = json.dumps(cfg).lower()
for bad in ("accesskey","secretaccesskey","sessiontoken","password","token"):
    assert bad not in blob, f"secret-looking field present: {bad}"
PY
[ ! -e "$HOME/.aws/config" ] || fail "(d) configure must not create ~/.aws/config."
pass "(d) config.json written mode 0600 with only the documented fields; ~/.aws/config was not created."

# --- (e) Launch, check alive after 5s, no unexpected log, then quit cleanly -----------------------
echo "==> (e) Launch"
# launch the app binary DIRECTLY (not `open`), keep its PID from $!, and only ever signal that
# PID — so this script can never touch another CredsdAppApp. The config/log overrides are inherited.
CREDSDAPP_CONFIG="$CREDSDAPP_CONFIG" CREDSDAPP_LOG_DIR="$CREDSDAPP_LOG_DIR" \
    "$APP/Contents/MacOS/CredsdAppApp" >/dev/null 2>&1 &
APP_PID=$!
sleep 5
kill -0 "$APP_PID" 2>/dev/null || fail "(e) the app was not alive 5s after launch."
LOG="$CREDSDAPP_LOG_DIR/credsd-app.log"
if [ -e "$LOG" ]; then
    LOGMODE="$(stat -f '%Lp' "$LOG")"
    [ "$LOGMODE" = "600" ] || fail "(e) a diagnostic log exists with mode $LOGMODE (expected 600)."
    fail "(e) a diagnostic log was created even though saveDiagnosticLog is off."
fi
kill "$APP_PID" 2>/dev/null || true
sleep 1
kill -0 "$APP_PID" 2>/dev/null && fail "(e) the app did not quit after SIGTERM." || true
pass "(e) app launched, was alive after 5s, wrote no log (logging off), and quit cleanly."

# --- (f) doctor passes against the fake creds -----------------------------------------------------
echo "==> (f) doctor"
if .build/release/credsd-app doctor > "$WORK/doctor.out" 2>&1; then
    grep -q '\[ok  \]' "$WORK/doctor.out" || fail "(f) doctor produced no ok checks."
    ! grep -q '\[FAIL\]' "$WORK/doctor.out" || { cat "$WORK/doctor.out"; fail "(f) doctor reported a failed check."; }
    pass "(f) credsd-app doctor passed against the fake creds."
else
    cat "$WORK/doctor.out"; fail "(f) credsd-app doctor exited non-zero."
fi

# --- tamper test: a modified zip must fail the checksum and never install -------------------------
echo "==> tamper"
rm -rf "$APP"
cp "$ZIP" "$WORK/tampered.zip"
printf 'tampered' >> "$WORK/tampered.zip"
sed "s/$(basename "$ZIP")/tampered.zip/" "$ZIP.sha256" > "$WORK/tampered.zip.sha256"
if ./scripts/install-from-release.sh --from-file "$WORK/tampered.zip" >/dev/null 2>&1; then
    fail "tamper: a modified zip was installed despite a checksum mismatch."
fi
[ ! -d "$APP" ] || fail "tamper: credsd-app.app was installed from a tampered zip."
pass "tamper: a modified zip failed the checksum and was not installed."

# --- (h) --system install to a hermetic system dir (one sudo), owned root:admin -------------------
# CREDSDAPP_SYSTEM_DIR keeps this off the runner's real /Applications. GitHub macOS runners have
# passwordless sudo, so the single privileged step runs non-interactively.
echo "==> (h) --system install"
SYSAPPS="$WORK/sysapps"
mkdir -p "$SYSAPPS"
CREDSDAPP_SYSTEM_DIR="$SYSAPPS" ./scripts/install-from-release.sh --system --from-file "$ZIP" >/dev/null
SYSAPP="$SYSAPPS/credsd-app.app"
[ -d "$SYSAPP" ] || fail "(h) --system did not place credsd-app.app in the system dir."
OWNER="$(stat -f '%Su:%Sg' "$SYSAPP")"
[ "$OWNER" = "root:admin" ] || fail "(h) system app owner is $OWNER, expected root:admin."
codesign --verify --strict "$SYSAPP" 2>/dev/null || fail "(h) system app failed codesign --verify after the privileged install."
pass "(h) --system installed to the system dir owned root:admin with its signature intact."

# --- (h2) both-copies warning: a user copy plus a system copy must warn ----------------------------
echo "==> (h2) both-copies warning"
./scripts/install-from-release.sh --from-file "$ZIP" >/dev/null   # a user copy now also exists
WARN_OUT="$(CREDSDAPP_SYSTEM_DIR="$SYSAPPS" ./scripts/install-from-release.sh --system --from-file "$ZIP" 2>&1 >/dev/null || true)"
printf '%s' "$WARN_OUT" | grep -q 'WARNING: a second copy exists' || fail "(h2) expected a both-copies warning when a user and a system copy coexist."
pass "(h2) a second copy triggers the both-copies warning."
sudo rm -rf "$SYSAPP" 2>/dev/null || true
rm -rf "$APP"

# --- (i) --system refuses to write through a symlinked destination directory -----------------------
echo "==> (i) --system symlink refusal"
REAL_SYS="$WORK/real-sys"; mkdir -p "$REAL_SYS"
LINK_SYS="$WORK/link-sys"; ln -s "$REAL_SYS" "$LINK_SYS"
if CREDSDAPP_SYSTEM_DIR="$LINK_SYS" ./scripts/install-from-release.sh --system --from-file "$ZIP" >/dev/null 2>&1; then
    fail "(i) --system installed through a symlinked destination directory; it must refuse."
fi
[ ! -e "$REAL_SYS/credsd-app.app" ] || fail "(i) --system wrote through the symlink despite refusing."
pass "(i) --system refused a symlinked destination directory and wrote nothing."

# --- (g) Uninstall exactly as docs/install.md says -----------------------------------------------------
echo "==> (g) Uninstall"
./scripts/install-from-release.sh --from-file "$ZIP" >/dev/null   # reinstall so uninstall has something to remove
rm -rf "$HOME/Applications/credsd-app.app"
rm -rf "$HOME/Library/Application Support/credsd-app" "$HOME/.config/credsd-app" "$HOME/Library/Logs/credsd-app"
[ ! -e "$HOME/Applications/credsd-app.app" ] || fail "(g) credsd-app.app remained after uninstall."
[ ! -e "$HOME/Library/Application Support/credsd-app" ] || fail "(g) config remained after uninstall."
[ ! -e "$HOME/Library/Logs/credsd-app" ] || fail "(g) logs remained after uninstall."
LEFTOVERS="$(find "$HOME" -iname '*credsd-app*' ! -path "$HOME/bin/*" 2>/dev/null || true)"
[ -z "$LEFTOVERS" ] || fail "(g) credsd-app files remained under HOME: $LEFTOVERS"
pass "(g) app, config and logs removed; no credsd-app files left in HOME."

echo "install-check: all steps passed (artifact under test: $(basename "$ZIP"), ${ZIP_SIZE} bytes)."
