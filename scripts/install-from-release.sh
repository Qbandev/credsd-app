#!/usr/bin/env bash
# Install a credsd-app build safely: fetch the signed .zip and its .sha256, verify the checksum, and
# only then extract the app to the install location. By default this is the per-user location
# (~/Applications/credsd-app.app) and needs no sudo. With --system the app goes to /Applications for
# every user; everything except the final placement still runs unprivileged, and exactly one sudo
# call (a fixed inline script taking only positional paths) moves the verified copy into place and
# sets root:admin ownership. The quarantine attribute is cleared only on the app and only after the
# checksum passes. No leftover temp files. macOS only (uses ditto/xattr).
#
# Sources (pick one):
#   install-from-release.sh [<tag>|latest]   download a published GitHub Release (default: latest)
#   install-from-release.sh --run <run-id>   download the artifact from a CI run (a PR/branch build)
#   install-from-release.sh --from-file <zip>  use a local <zip> plus its sibling <zip>.sha256
#                                               (offline; used by scripts/install-check.sh in CI)
# Location:
#   --system   install to /Applications for all users (one sudo prompt). Default: ~/Applications.
set -euo pipefail

APP_NAME="credsd-app.app"
# pin every gh call to this one repository, with no override, so it can never
# resolve to a fork or another repo in the directory. A CI `--run` build is accepted only from a
# push or workflow_dispatch run whose head repository is this repo and whose branch is expected.
REPO="Qbandev/credsd-app"
EXPECTED_BRANCH="${CREDSDAPP_EXPECTED_BRANCH:-main}"
USER_DIR="${CREDSDAPP_INSTALL_DIR:-$HOME/Applications}"
# The system target is /Applications; CREDSDAPP_SYSTEM_DIR overrides it only so install-check.sh can
# exercise --system hermetically in CI without touching the runner's real /Applications.
SYSTEM_DIR="${CREDSDAPP_SYSTEM_DIR:-/Applications}"

usage() {
    sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
}

fail() { echo "FAIL: $*" >&2; exit 1; }

MODE="release"
TAG="latest"
RUN_ID=""
FROM_FILE=""
SYSTEM_INSTALL=0

while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --system) SYSTEM_INSTALL=1; shift ;;
        --run) MODE="run"; RUN_ID="${2:-}"; [ -n "$RUN_ID" ] || fail "--run needs a run id"; shift 2 ;;
        --from-file) MODE="file"; FROM_FILE="${2:-}"; [ -n "$FROM_FILE" ] || fail "--from-file needs a path"; shift 2 ;;
        --*) fail "unknown option: $1" ;;
        *) TAG="$1"; shift ;;
    esac
done

if [ "$SYSTEM_INSTALL" -eq 1 ]; then
    INSTALL_DIR="$SYSTEM_DIR"
    OTHER_DIR="$USER_DIR"
else
    INSTALL_DIR="$USER_DIR"
    OTHER_DIR="$SYSTEM_DIR"
fi

[ "$(uname)" = "Darwin" ] || fail "install-from-release.sh installs a macOS .app and must run on macOS."

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "==> Fetching credsd-app build ($MODE)"
case "$MODE" in
    release)
        command -v gh >/dev/null 2>&1 || fail "the GitHub CLI (gh) is required to download a release."
        if [ "$TAG" = "latest" ]; then
            gh release download --repo "$REPO" --dir "$TMP" --pattern '*.zip' --pattern '*.zip.sha256' \
                || fail "could not download the latest release from $REPO."
        else
            gh release download "$TAG" --repo "$REPO" --dir "$TMP" --pattern '*.zip' --pattern '*.zip.sha256' \
                || fail "could not download release $TAG from $REPO."
        fi
        ;;
    run)
        command -v gh >/dev/null 2>&1 || fail "the GitHub CLI (gh) is required to download a CI build."
        # only install a CI artifact from a TRUSTED run. A pull_request run builds
        # unreviewed code, and a fork's run builds code outside this repo, so require ALL of:
        #   - event is `push` or `workflow_dispatch` (never `pull_request`),
        #   - the run's head repository is this repo (never a fork),
        #   - the head branch is `main` (or $CREDSDAPP_EXPECTED_BRANCH).
        # Read all of that plus the head sha from the REST API in one call; the head sha is printed so
        # the operator sees exactly which commit is being installed. Anything that fails is refused.
        META="$(gh api "repos/$REPO/actions/runs/$RUN_ID" \
            --jq '[.event, .head_branch, .head_repository.full_name, .head_sha] | @tsv' 2>/dev/null)" \
            || fail "could not read run $RUN_ID from $REPO."
        RUN_EVENT="$(printf '%s' "$META" | cut -f1)"
        RUN_BRANCH="$(printf '%s' "$META" | cut -f2)"
        RUN_HEAD_REPO="$(printf '%s' "$META" | cut -f3)"
        RUN_SHA="$(printf '%s' "$META" | cut -f4)"
        echo "    run $RUN_ID: event='$RUN_EVENT' branch='$RUN_BRANCH' head-repo='$RUN_HEAD_REPO' sha='$RUN_SHA'"
        [ "$RUN_EVENT" = "push" ] || [ "$RUN_EVENT" = "workflow_dispatch" ] \
            || fail "run $RUN_ID was triggered by '$RUN_EVENT', not push or workflow_dispatch; refusing."
        [ "$RUN_HEAD_REPO" = "$REPO" ] \
            || fail "run $RUN_ID's head repository is '$RUN_HEAD_REPO', not $REPO (a fork?); refusing."
        [ -n "$RUN_SHA" ] || fail "run $RUN_ID has no head sha; refusing."
        [ -n "$RUN_BRANCH" ] || fail "run $RUN_ID has no head branch; refusing."
        if [ "$RUN_BRANCH" != "main" ] && [ "$RUN_BRANCH" != "$EXPECTED_BRANCH" ]; then
            fail "run $RUN_ID is from '$RUN_BRANCH', not 'main' or CREDSDAPP_EXPECTED_BRANCH ('$EXPECTED_BRANCH'); refusing. Set CREDSDAPP_EXPECTED_BRANCH='$RUN_BRANCH' to allow it."
        fi
        gh run download "$RUN_ID" --repo "$REPO" --dir "$TMP" || fail "could not download artifacts from run $RUN_ID in $REPO."
        ;;
    file)
        [ -f "$FROM_FILE" ] || fail "no such file: $FROM_FILE"
        [ -f "$FROM_FILE.sha256" ] || fail "missing checksum file: $FROM_FILE.sha256"
        cp "$FROM_FILE" "$FROM_FILE.sha256" "$TMP/"
        ;;
esac

ZIP="$(find "$TMP" -type f -name '*.zip' ! -name '*.sha256' | head -n 1)"
[ -n "$ZIP" ] || fail "no .zip found in the downloaded files."
SHA="$ZIP.sha256"
[ -f "$SHA" ] || SHA="$(find "$TMP" -type f -name '*.zip.sha256' | head -n 1)"
[ -f "$SHA" ] || fail "no .sha256 checksum found for $(basename "$ZIP")."

echo "==> Verifying checksum of $(basename "$ZIP")"
# bind the checksum to the exact zip we extract. Read the hash and filename the .sha256 lists,
# require that filename to match the zip we picked, then compare a hash we compute ourselves —
# instead of trusting `shasum -c` to choose the file by whatever name the .sha256 happens to carry.
EXPECTED_HASH="$(awk 'NR==1 {print $1}' "$SHA")"
EXPECTED_NAME="$(awk 'NR==1 {print $2}' "$SHA" | sed 's/^[*]//')"
[ -n "$EXPECTED_HASH" ] || fail "no checksum found in $(basename "$SHA")."
[ "$EXPECTED_NAME" = "$(basename "$ZIP")" ] \
    || fail "the checksum file names '$EXPECTED_NAME', not $(basename "$ZIP"); refusing to install."
ACTUAL_HASH="$(shasum -a 256 "$ZIP" | awk '{print $1}')"
if [ "$ACTUAL_HASH" = "$EXPECTED_HASH" ]; then
    echo "PASS: checksum verified for $(basename "$ZIP")."
else
    fail "checksum verification failed for $(basename "$ZIP"); nothing was installed."
fi

APP="$INSTALL_DIR/$APP_NAME"

if [ "$SYSTEM_INSTALL" -eq 0 ]; then
    # verify the NEW bundle BEFORE touching the installed one, so a failed verification never
    # leaves the machine without its previous working app. Extract and verify in a staging dir first,
    # then swap. (the per-user path verifies the signature too, not only --system.)
    echo "==> Staging and verifying the app"
    STAGE="$TMP/stage"
    mkdir -p "$STAGE"
    ditto -x -k "$ZIP" "$STAGE"
    STAGED_APP="$STAGE/$APP_NAME"
    [ -d "$STAGED_APP" ] || fail "the archive did not contain $APP_NAME."
    codesign --verify --strict "$STAGED_APP" 2>/dev/null \
        || fail "the app failed codesign --verify; nothing was installed."
    # Clear quarantine on the verified staged copy (checksum and signature verified first).
    xattr -dr com.apple.quarantine "$STAGED_APP" 2>/dev/null || true
    # Refuse to replace through a symlink, exactly as the --system path does.
    [ -L "$INSTALL_DIR" ] && fail "$INSTALL_DIR is a symlink; refusing to install there."
    [ -L "$APP" ] && fail "$APP is a symlink; refusing to replace it."
    echo "==> Installing to $APP"
    mkdir -p "$INSTALL_DIR"
    rm -rf "${INSTALL_DIR:?}/$APP_NAME"
    ditto "$STAGED_APP" "$APP"
    [ -d "$APP" ] || fail "the app was not placed at $APP."
    echo "Cleared the quarantine attribute on the installed app (checksum and signature verified first)."
    echo "PASS: installed $APP_NAME to $INSTALL_DIR."
else
    # --system: do everything we can unprivileged, then hand a fully verified copy to one sudo call.
    echo "==> Staging the verified app"
    STAGE="$TMP/stage"
    mkdir -p "$STAGE"
    ditto -x -k "$ZIP" "$STAGE"
    STAGED_APP="$STAGE/$APP_NAME"
    [ -d "$STAGED_APP" ] || fail "the archive did not contain $APP_NAME."
    # Verify the signature and clear quarantine on the staged copy, all as the unprivileged user.
    codesign --verify --strict "$STAGED_APP" 2>/dev/null \
        || fail "the staged app failed codesign --verify; nothing was installed."
    xattr -dr com.apple.quarantine "$STAGED_APP" 2>/dev/null || true

    # Refuse to follow a symlink at the destination directory or app: a symlink there could redirect
    # a root-owned write outside /Applications. Re-checked inside the sudo script too.
    [ -L "$INSTALL_DIR" ] && fail "$INSTALL_DIR is a symlink; refusing to install there as root."
    [ -L "$APP" ] && fail "$APP is a symlink; refusing to replace it as root."

    echo "Installing to $INSTALL_DIR needs your admin password once."
    # One sudo call with a FIXED script read from stdin; the only data crossing the boundary are the
    # two positional paths. The script re-checks for symlinks, replaces any existing copy, copies the
    # staged app in, and sets root:admin ownership with 755 dirs / 644 files (secure: only root can
    # write, signature-preserving) — the sensible reading of "root:admin 755" for a signed bundle.
    sudo /bin/sh -s -- "$STAGED_APP" "$APP" <<'SUDO_SCRIPT' || fail "the privileged install step failed; nothing was installed."
set -eu
staged="$1"; dest="$2"
dest_dir="$(dirname "$dest")"
[ -L "$dest_dir" ] && { echo "FAIL: $dest_dir is a symlink; refusing." >&2; exit 1; }
[ -L "$dest" ] && { echo "FAIL: $dest is a symlink; refusing." >&2; exit 1; }
/bin/mkdir -p "$dest_dir"
/bin/rm -rf "$dest"
/usr/bin/ditto "$staged" "$dest"
/usr/sbin/chown -R root:admin "$dest"
/bin/chmod -R u=rwX,go=rX "$dest"
SUDO_SCRIPT
    [ -d "$APP" ] || fail "the app was not placed at $APP."
    echo "PASS: installed $APP_NAME to $INSTALL_DIR (owned root:admin)."
fi

# Warn when both a per-user and a system copy exist: the menu bar would otherwise show whichever
# macOS launches, which is confusing. `credsd-app doctor` lists both locations too.
if [ -e "$OTHER_DIR/$APP_NAME" ]; then
    echo "WARNING: a second copy exists at $OTHER_DIR/$APP_NAME. Keep only one to avoid confusion; run 'credsd-app doctor' to see both." >&2
fi
