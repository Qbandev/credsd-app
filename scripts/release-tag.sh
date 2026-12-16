#!/usr/bin/env bash
# release-tag.sh: cut a release by creating and pushing the owner-signed vX.Y.Z tag. Pushing the tag is
# the only step that authorizes a release. The release workflow then verifies the tag, gates the
# commits, builds, attests and publishes. See docs/releasing.md.
#
# Usage:
#   ./scripts/release-tag.sh [--dry-run] [--allow-major]
#
#   --dry-run      run every local check and show the version and notes, then stop (no tag)
#   --allow-major  allow a 1.0.0+ major bump while on 0.x. This writes "Allow-Major: yes" into the
#                  signed tag message, which is the only way a tag push can opt in.
#   --self-test    run the signing-key preflight table with throwaway keys (no network, no tag)
#
# Steps: needs a clean tree on main, up to date with origin/main. Computes the version with
# scripts/next-release.sh, shows it with the notes, checks that your signing key is one of the
# repository's RELEASE_SIGNING_KEYS (when gh can read the variable, parsed by the same strict parser as
# scripts/verify-release-tag.sh, so a list the workflow would reject stops here), asks before it creates the tag
# with git tag -s, shows git verify-tag, and asks again before git push origin <tag>.
# It never forces, never moves and never deletes a tag.
set -euo pipefail

DRY_RUN=0
ALLOW_MAJOR=0
SELF_TEST=0
for arg in "$@"; do
    case "$arg" in
        --dry-run) DRY_RUN=1 ;;
        --allow-major) ALLOW_MAJOR=1 ;;
        --self-test) SELF_TEST=1 ;;
        -h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $arg (use --dry-run, --allow-major, --self-test or --help)" >&2; exit 1 ;;
    esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly VERIFY_RELEASE_TAG="${SCRIPT_DIR}/verify-release-tag.sh"

# signing_key_state TYPE BLOB TRUSTED: "listed" when TYPE BLOB is one of the keys in TRUSTED,
# "missing" when it is not, and "invalid" when TRUSTED fails the strict parser in
# scripts/verify-release-tag.sh (--check-keys), which the release workflow uses too. A list with a
# valid key plus a malformed line is invalid, because the workflow would reject it and burn the tag.
signing_key_state() {
    local signers
    if ! signers="$(RELEASE_SIGNING_KEYS="$3" "$VERIFY_RELEASE_TAG" --check-keys 2>/dev/null)"; then
        echo "invalid"; return 0
    fi
    if grep -qxF "credsd-app-release namespaces=\"git\" $1 $2" <<<"$signers"; then echo "listed"; else echo "missing"; fi
}

self_test() {
    local tmp fails=0 ka kb ta ba tb bb
    tmp="$(mktemp -d)"
    ssh-keygen -q -t ed25519 -N '' -C test-a -f "${tmp}/a" >/dev/null
    ssh-keygen -q -t ed25519 -N '' -C test-b -f "${tmp}/b" >/dev/null
    ka="$(cat "${tmp}/a.pub")"; kb="$(cat "${tmp}/b.pub")"
    rm -rf "$tmp"
    read -r ta ba _ <<<"$ka"; read -r tb bb _ <<<"$kb"
    expect() {  # desc expected trusted-text
        local got
        got="$(signing_key_state "$ta" "$ba" "$3")"
        if [ "$got" = "$2" ]; then echo "ok: $1"; else echo "SELF-TEST FAIL: $1 -- expected '$2', got '$got'" >&2; fails=1; fi
    }
    expect "your key alone is listed" listed "$ka"
    expect "your key among comments, blank lines and a second key is listed" listed $'# keys\n\n'"${kb}"$'\n'"${ka}"
    expect "another key only is missing" missing "$kb"
    expect "your key plus a truncated key line is rejected" invalid "${ka}"$'\nssh-ed25519 AAAA'
    expect "your key plus a line that is not a key is rejected" invalid "${ka}"$'\nnot a key'
    expect "an empty list is rejected" invalid ""
    [ "$tb" = "ssh-ed25519" ] && [ -n "$bb" ] || { echo "SELF-TEST FAIL: could not create the second test key" >&2; fails=1; }
    if [ "$fails" -ne 0 ]; then echo "release-tag self-test: FAILURES above." >&2; return 1; fi
    echo "release-tag self-test: all cases passed."
}

if [ "$SELF_TEST" = "1" ]; then self_test; exit $?; fi

die() { echo "ERROR: $*" >&2; exit 1; }
confirm() {  # prompt
    local answer
    read -r -p "$1 [y/N] " answer || answer=""
    [ "$answer" = "y" ] || [ "$answer" = "Y" ]
}

cd "$(git rev-parse --show-toplevel)"
NEXT_RELEASE="./scripts/next-release.sh"
[ -x "$NEXT_RELEASE" ] || die "scripts/next-release.sh not found. Run this from the credsd-app repository."

# owner/repo from the origin URL (https or ssh form).
ORIGIN_URL="$(git remote get-url origin)"
REPO="$(printf '%s' "$ORIGIN_URL" | sed -E 's#^(https://github\.com/|git@github\.com:|ssh://git@github\.com/)##; s#\.git$##')"
[[ "$REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die "could not read owner/repo from the origin remote."

# 1. A clean tree on main, up to date with origin/main.
[ "$(git rev-parse --abbrev-ref HEAD)" = "main" ] || die "check out main first (git switch main)."
[ -z "$(git status --porcelain)" ] || die "the working tree is not clean. Commit or stash your changes first."
echo "Fetching origin/main and tags..."
git fetch --quiet origin main
git fetch --quiet --tags origin
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] \
    || die "main is not the same as origin/main. Run git pull --ff-only first."
COMMIT="$(git rev-parse HEAD)"

# 2. The next version.
set +e
VERSION="$(ALLOW_MAJOR="$ALLOW_MAJOR" "$NEXT_RELEASE" version)"
CODE=$?
set -e
case "$CODE" in
    0) ;;
    10) echo "No release is due: no feat, fix, perf, revert or breaking commit since the last tag."; exit 0 ;;
    *) die "scripts/next-release.sh could not compute the next version (exit ${CODE})." ;;
esac
TAG="v${VERSION}"
if git rev-parse --verify --quiet "refs/tags/${TAG}" >/dev/null; then die "tag ${TAG} already exists locally."; fi
if git ls-remote --exit-code --tags origin "refs/tags/${TAG}" >/dev/null 2>&1; then die "tag ${TAG} already exists on origin."; fi

# 3. The signing key: SSH format, and one of the repository's trusted release keys.
[ "$(git config --get gpg.format || true)" = "ssh" ] || die "git gpg.format is not ssh. Releases need an SSH-signed tag."
SIGNING_KEY="$(git config --get user.signingkey || true)"
[ -n "$SIGNING_KEY" ] || die "git user.signingkey is not set."
SIGNING_KEY="${SIGNING_KEY#key::}"
if [[ "$SIGNING_KEY" =~ ^(ssh-|ecdsa-|sk-) ]]; then
    PUBKEY="$SIGNING_KEY"
else
    KEY_PATH="${SIGNING_KEY/#\~/$HOME}"
    if [[ "$KEY_PATH" == *.pub ]] && [ -f "$KEY_PATH" ]; then PUBKEY="$(cat "$KEY_PATH")"
    elif [ -f "${KEY_PATH}.pub" ]; then PUBKEY="$(cat "${KEY_PATH}.pub")"
    else die "cannot find the public key for user.signingkey (${KEY_PATH}). Point it at the .pub file."
    fi
fi
read -r KEY_TYPE KEY_BLOB _ <<<"$PUBKEY"
[ -n "${KEY_BLOB:-}" ] || die "user.signingkey is not an SSH public key."

TRUSTED_STATE="unknown"
TRUSTED=""
if command -v gh >/dev/null 2>&1 && TRUSTED="$(gh variable get RELEASE_SIGNING_KEYS --repo "$REPO" 2>/dev/null)"; then
    TRUSTED_STATE="$(signing_key_state "$KEY_TYPE" "$KEY_BLOB" "$TRUSTED")"
fi
case "$TRUSTED_STATE" in
    listed) echo "OK: your signing key is listed in RELEASE_SIGNING_KEYS." ;;
    invalid)
        RELEASE_SIGNING_KEYS="$TRUSTED" "$VERIFY_RELEASE_TAG" --check-keys >/dev/null || true
        die "the RELEASE_SIGNING_KEYS variable of ${REPO} fails the release workflow's key check (see above). The release would fail and burn ${TAG}. Fix the variable first (docs/releasing.md)." ;;
    missing) die "your signing key is not in the RELEASE_SIGNING_KEYS variable of ${REPO}. The release would fail and burn ${TAG}. Add the key first (docs/releasing.md)." ;;
    *) echo "WARNING: could not read RELEASE_SIGNING_KEYS with gh. Make sure your signing key is listed there, or the release fails and burns ${TAG}." ;;
esac

# 4. Show what would be released.
echo
echo "Release:  ${TAG}"
echo "Commit:   ${COMMIT}"
[ "$ALLOW_MAJOR" = "1" ] && echo "Allow-Major: yes (major bump while on 0.x)"
echo
# The workflow builds the notes from the commit gate's base (the last release that was really
# published). Preview the same base when the gate can compute it here, else fall back to the latest tag.
NOTES_BASE=""
if [ "$TRUSTED_STATE" = "listed" ]; then
    NOTES_BASE="$(GITHUB_REPOSITORY="$REPO" RELEASE_SIGNING_KEYS="$TRUSTED" ./scripts/gate-release-commits.sh --previous-tag 2>/dev/null)" || NOTES_BASE=""
fi
[ -n "$NOTES_BASE" ] || echo "NOTE: could not compute the gate's base here, so these notes start at the latest tag."
echo "Release notes:"
echo "--------------"
GITHUB_REPOSITORY="$REPO" NOTES_BASE="$NOTES_BASE" "$NEXT_RELEASE" notes "$VERSION"
echo "--------------"
echo

if [ "$DRY_RUN" = "1" ]; then
    echo "Dry run: no tag created. Run again without --dry-run to cut ${TAG}."
    exit 0
fi

# 5. Create the signed tag.
confirm "Create the signed tag ${TAG} on ${COMMIT:0:8}?" || { echo "Stopped. No tag created."; exit 0; }
if [ "$ALLOW_MAJOR" = "1" ]; then
    git tag -s "$TAG" -m "$TAG" -m "Allow-Major: yes"
else
    git tag -s "$TAG" -m "$TAG"
fi

# 6. Verify it locally against your own key (temp allowed_signers file, deleted right after).
TMPDIR_SIGNERS="$(mktemp -d)"
printf 'credsd-app-release namespaces="git" %s %s\n' "$KEY_TYPE" "$KEY_BLOB" > "${TMPDIR_SIGNERS}/allowed_signers"
set +e
git -c gpg.ssh.allowedSignersFile="${TMPDIR_SIGNERS}/allowed_signers" -c gpg.minTrustLevel=fully verify-tag "$TAG"
VERIFY=$?
set -e
rm -rf "$TMPDIR_SIGNERS"
if [ "$VERIFY" -ne 0 ]; then
    echo "ERROR: git verify-tag failed for ${TAG}. It was not pushed, so nothing is burned." >&2
    echo "       Remove the local tag with: git tag -d ${TAG}" >&2
    exit 1
fi
echo "OK: ${TAG} verifies against your signing key."

# 7. Push it. This is the step that starts the release.
if ! confirm "Push ${TAG} to origin and start the release? A pushed v* tag cannot be deleted or moved."; then
    echo "Not pushed. Remove the local tag with: git tag -d ${TAG}"
    exit 0
fi
git push origin "refs/tags/${TAG}"
echo "Pushed ${TAG}. Follow the release at https://github.com/${REPO}/actions/workflows/release.yml"
