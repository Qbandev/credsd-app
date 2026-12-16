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
#
# Steps: needs a clean tree on main, up to date with origin/main. Computes the version with
# scripts/next-release.sh, shows it with the notes, checks that your signing key is one of the
# repository's RELEASE_SIGNING_KEYS (when gh can read the variable), asks before it creates the tag
# with git tag -s, shows git verify-tag, and asks again before git push origin <tag>.
# It never forces, never moves and never deletes a tag.
set -euo pipefail

DRY_RUN=0
ALLOW_MAJOR=0
for arg in "$@"; do
    case "$arg" in
        --dry-run) DRY_RUN=1 ;;
        --allow-major) ALLOW_MAJOR=1 ;;
        -h|--help) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $arg (use --dry-run, --allow-major or --help)" >&2; exit 1 ;;
    esac
done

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
if command -v gh >/dev/null 2>&1 && TRUSTED="$(gh variable get RELEASE_SIGNING_KEYS --repo "$REPO" 2>/dev/null)"; then
    TRUSTED_STATE="missing"
    while IFS= read -r line; do
        line="${line%$'\r'}"
        read -r t b _ <<<"$line" || true
        if [ "${t:-}" = "$KEY_TYPE" ] && [ "${b:-}" = "$KEY_BLOB" ]; then TRUSTED_STATE="listed"; fi
    done <<<"$TRUSTED"
fi
case "$TRUSTED_STATE" in
    listed) echo "OK: your signing key is listed in RELEASE_SIGNING_KEYS." ;;
    missing) die "your signing key is not in the RELEASE_SIGNING_KEYS variable of ${REPO}. The release would fail and burn ${TAG}. Add the key first (docs/releasing.md)." ;;
    *) echo "WARNING: could not read RELEASE_SIGNING_KEYS with gh. Make sure your signing key is listed there, or the release fails and burns ${TAG}." ;;
esac

# 4. Show what would be released.
echo
echo "Release:  ${TAG}"
echo "Commit:   ${COMMIT}"
[ "$ALLOW_MAJOR" = "1" ] && echo "Allow-Major: yes (major bump while on 0.x)"
echo
echo "Release notes:"
echo "--------------"
GITHUB_REPOSITORY="$REPO" "$NEXT_RELEASE" notes "$VERSION"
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
