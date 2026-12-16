#!/usr/bin/env bash
# verify-release-tag.sh: the release workflow's tag authorization. A release is published only for a
# v* tag that the owner signed with one of the trusted SSH signing keys, on a commit of main's
# first-parent history, whose name equals the version scripts/next-release.sh computes for it.
#
# Checks, all fail closed:
#   1. the tag name is a strict vMAJOR.MINOR.PATCH
#   2. the ref is an annotated tag object whose own "tag" header carries the same name, so a signed
#      tag object cannot be re-used under another ref name
#   3. the tag carries an SSH signature and git verify-tag accepts it against an allowed_signers file
#      built from RELEASE_SIGNING_KEYS, with gpg.minTrustLevel=fully so an unknown key never passes.
#      The trusted keys come from that environment variable (the Actions variable of the same name),
#      never from the commit being released. The allowed_signers file lives in a temp directory
#      outside the repository and is deleted right after the check.
#   4. the tagged commit is the checked-out HEAD, and it is on MAIN_REF's first-parent chain
#   5. the tag name equals RELEASE_TAG=<tag> scripts/next-release.sh version for that commit. A major
#      bump while on 0.x needs an "Allow-Major: yes" line in the signed tag message
#      (scripts/release-tag.sh --allow-major writes it).
#
# RELEASE_SIGNING_KEYS holds one SSH public key per line ("ssh-ed25519 AAAA... optional comment").
# Blank lines and lines starting with # are ignored. Any other line that is not a plain public key
# (for example one with allowed_signers options) fails the check, so a typo is never silently dropped.
#
# Usage:
#   ./scripts/verify-release-tag.sh vX.Y.Z      verify the tag (needs git, ssh-keygen, the tag and MAIN_REF)
#   ./scripts/verify-release-tag.sh --signature-only vX.Y.Z   only check 1 to 3 (used by the commit gate)
#   ./scripts/verify-release-tag.sh --check-keys  validate RELEASE_SIGNING_KEYS and print the allowed
#                                                 signers lines (used by scripts/release-tag.sh)
#   ./scripts/verify-release-tag.sh --self-test run the offline table with throwaway keys (no network)
#
# Env:
#   RELEASE_SIGNING_KEYS  required, the trusted SSH public keys
#   MAIN_REF              the ref holding main (default refs/remotes/origin/main)
#   GITHUB_OUTPUT         when set, version=X.Y.Z and allow_major=0|1 are appended to it
#
# Refs (official):
#   git verify-tag and gpg.ssh.allowedSignersFile, gpg.minTrustLevel:
#     https://git-scm.com/docs/git-verify-tag
#     https://git-scm.com/docs/git-config#Documentation/git-config.txt-gpgsshallowedSignersFile
#   ssh-keygen ALLOWED SIGNERS format:
#     https://man.openbsd.org/ssh-keygen#ALLOWED_SIGNERS
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly NEXT_RELEASE="${SCRIPT_DIR}/next-release.sh"
# The one principal every trusted key maps to. git finds the principal from the signing key, so the
# name is only a label in the allowed_signers file.
readonly RELEASE_PRINCIPAL="credsd-app-release"
readonly KEY_TYPES_RE='^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp256|ecdsa-sha2-nistp384|ecdsa-sha2-nistp521|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)$'

is_valid_release_version() {
    [[ "$1" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]
}

# allowed_signers_from_keys: read RELEASE_SIGNING_KEYS text on stdin and print allowed_signers lines.
# Fails on any line that is not blank, a # comment, or "type base64 [comment]". Fails when no key is
# left.
allowed_signers_from_keys() {
    local line type blob n=0
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%$'\r'}"
        line="${line#"${line%%[![:space:]]*}"}"
        [ -z "$line" ] && continue
        [ "${line:0:1}" = "#" ] && continue
        read -r type blob _ <<<"$line"
        if ! [[ "$type" =~ $KEY_TYPES_RE ]] || ! [[ "${blob:-}" =~ ^[A-Za-z0-9+/]+={0,3}$ ]]; then
            echo "FAIL: RELEASE_SIGNING_KEYS has a line that is not an SSH public key (type '${type}'). Use one 'ssh-ed25519 AAAA...' key per line." >&2
            return 1
        fi
        # The pattern above only checks the shape. ssh-keygen must also parse the key, so a truncated
        # or corrupt key fails here instead of being skipped by ssh-keygen during verification.
        if ! printf '%s %s\n' "$type" "$blob" | ssh-keygen -l -f - >/dev/null 2>&1; then
            echo "FAIL: RELEASE_SIGNING_KEYS has a '${type}' line that ssh-keygen cannot parse. Fix or remove it." >&2
            return 1
        fi
        printf '%s namespaces="git" %s %s\n' "$RELEASE_PRINCIPAL" "$type" "$blob"
        n=$((n + 1))
    done
    [ "$n" -gt 0 ] || { echo "FAIL: RELEASE_SIGNING_KEYS holds no SSH public key. Set the Actions variable (see docs/releasing.md)." >&2; return 1; }
}

# tag_message TAG: the signed tag message without the signature block.
tag_message() {
    git cat-file tag "$1" | sed '1,/^$/d' | sed '/^-----BEGIN SSH SIGNATURE-----$/,$d'
}

# verify_tag_signature TAG: TAG is a strict vX.Y.Z annotated tag, its tag object carries the same
# name, and it has an SSH signature from a key in RELEASE_SIGNING_KEYS. The commit gate also uses this
# (--signature-only) to decide whether an earlier release tag may serve as its base.
verify_tag_signature() {
    local tag="$1" kind name signers out rc want tmpdir
    want="${tag#v}"
    if ! [[ "$tag" == v* ]] || ! is_valid_release_version "$want"; then
        echo "FAIL: '${tag}' is not a strict vMAJOR.MINOR.PATCH release tag." >&2; return 1
    fi
    kind="$(git cat-file -t "refs/tags/${tag}" 2>/dev/null)" || { echo "FAIL: tag ${tag} does not exist locally." >&2; return 1; }
    [ "$kind" = "tag" ] || { echo "FAIL: ${tag} is a lightweight tag. Releases need an annotated, signed tag (git tag -s)." >&2; return 1; }
    name="$(git cat-file tag "refs/tags/${tag}" | sed -n 's/^tag //p' | head -n1)"
    [ "$name" = "$tag" ] || { echo "FAIL: the ref ${tag} points at a tag object named '${name}'. A tag object cannot be re-used under another name." >&2; return 1; }
    local raw
    raw="$(git cat-file tag "refs/tags/${tag}")"
    grep -qx -- '-----BEGIN SSH SIGNATURE-----' <<<"$raw" \
        || { echo "FAIL: ${tag} has no SSH signature. Sign it with your SSH signing key (git tag -s, gpg.format ssh)." >&2; return 1; }

    signers="$(printf '%s\n' "${RELEASE_SIGNING_KEYS:-}" | allowed_signers_from_keys)" || return 1
    tmpdir="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/release-signers.XXXXXX")"
    printf '%s\n' "$signers" > "${tmpdir}/allowed_signers"
    out="$(git -c gpg.format=ssh -c gpg.ssh.program=ssh-keygen -c gpg.ssh.allowedSignersFile="${tmpdir}/allowed_signers" \
        -c gpg.minTrustLevel=fully verify-tag "refs/tags/${tag}" 2>&1)" && rc=0 || rc=$?
    rm -rf "$tmpdir"
    if [ "$rc" -ne 0 ] || ! grep -q "Good \"git\" signature for ${RELEASE_PRINCIPAL}" <<<"$out"; then
        echo "FAIL: ${tag} is not signed by any key in RELEASE_SIGNING_KEYS." >&2
        printf '%s\n' "$out" | sed 's/^/       /' >&2
        return 1
    fi
    echo "OK: ${tag} is signed by a trusted release key."
}

verify_tag() {
    local tag="$1" commit head main out rc allow_major=0 want got
    want="${tag#v}"
    verify_tag_signature "$tag" || return 1

    commit="$(git rev-parse --verify "refs/tags/${tag}^{commit}")"
    head="$(git rev-parse --verify HEAD)"
    [ "$head" = "$commit" ] || { echo "FAIL: HEAD (${head}) is not the tagged commit ${commit}. Check out the tag first." >&2; return 1; }
    main="${MAIN_REF:-refs/remotes/origin/main}"
    git rev-parse --verify --quiet "${main}^{commit}" >/dev/null || { echo "FAIL: ${main} does not exist. Fetch main first." >&2; return 1; }
    git merge-base --is-ancestor "$commit" "$main" || { echo "FAIL: ${tag} (${commit}) is not on main." >&2; return 1; }
    local chain
    chain="$(git rev-list --first-parent "$main")"
    grep -qx "$commit" <<<"$chain" || { echo "FAIL: ${tag} (${commit}) is on main only through a merged branch, not on main's first-parent history. Tag a commit of main itself." >&2; return 1; }
    echo "OK: ${commit} is on main's first-parent history."

    local message
    message="$(tag_message "refs/tags/${tag}")"
    if grep -qx 'Allow-Major: yes' <<<"$message"; then allow_major=1; fi
    got="$(RELEASE_TAG="$tag" ALLOW_MAJOR="$allow_major" "$NEXT_RELEASE" version)" && rc=0 || rc=$?
    if [ "$rc" -ne 0 ] || [ "$got" != "$want" ]; then
        echo "FAIL: ${tag} does not match the version scripts/next-release.sh computes for ${commit} ('${got:-none}', exit ${rc})." >&2
        return 1
    fi
    echo "OK: ${tag} matches the computed version ${want} (allow_major=${allow_major})."
    if [ -n "${GITHUB_OUTPUT:-}" ]; then
        { echo "version=${want}"; echo "allow_major=${allow_major}"; } >> "$GITHUB_OUTPUT"
    fi
}

# --- self-test (offline: throwaway repositories and throwaway SSH keys, all deleted on return) ----

self_test() {
    local tmp fails=0
    tmp="$(mktemp -d)"
    if (
        set -euo pipefail
        export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_NOSYSTEM=1
        export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
        unset GITHUB_OUTPUT RELEASE_TAG ALLOW_MAJOR
        cd "$tmp"
        ssh-keygen -q -t ed25519 -N '' -C test-a -f "$tmp/key-a"
        ssh-keygen -q -t ed25519 -N '' -C test-b -f "$tmp/key-b"
        KA="$(cat "$tmp/key-a.pub")"; KB="$(cat "$tmp/key-b.pub")"
        tfail=0
        n=0
        # fresh: a new repo with an empty root tagged v0.0.0 and "feat: first" on main (next is 0.1.0).
        fresh() {
            n=$((n + 1)); rm -rf "$tmp/r"; mkdir "$tmp/r"; cd "$tmp/r"
            git init -q -b main .
            git commit -q --allow-empty -m 'chore: root'; git tag v0.0.0
            git commit -q --allow-empty -m 'feat: first'
        }
        stag() { git -c gpg.format=ssh -c user.signingkey="$tmp/$1" tag -s "$2" "${@:3}"; }
        expect() {  # desc expected(0 accept, 1 reject) tag keys
            local got
            if ( RELEASE_SIGNING_KEYS="$4" MAIN_REF=refs/heads/main verify_tag "$3" ) >/dev/null 2>&1; then got=0; else got=1; fi
            if [ "$got" -ne "$2" ]; then
                echo "SELF-TEST FAIL: $1 -- expected=$2 got=$got [0=accept,1=reject]" >&2; tfail=1
            else
                echo "ok: $1"
            fi
        }

        fresh; stag key-a v0.1.0 -m v0.1.0
        expect "accept: tag signed by the trusted key" 0 v0.1.0 "$KA"
        expect "accept: several keys with comments and blank lines, signer listed second" 0 v0.1.0 "$(printf '# work laptop\n%s\n\n# personal laptop\n%s\n' "$KB" "$KA")"
        expect "accept: Windows line endings in the variable" 0 v0.1.0 "$(printf '%s\r\n' "$KA")"
        expect "reject: RELEASE_SIGNING_KEYS empty" 1 v0.1.0 ""
        expect "reject: RELEASE_SIGNING_KEYS holds only comments" 1 v0.1.0 "$(printf '# no key yet\n\n')"
        expect "reject: tag signed by a key that is not trusted" 1 v0.1.0 "$KB"
        expect "reject: a malformed line next to a valid key fails closed" 1 v0.1.0 "$(printf '%s\nnot-a-key AAAA\n' "$KA")"
        expect "reject: allowed_signers options are not accepted in the variable" 1 v0.1.0 "cert-authority $KA"
        expect "reject: a valid key plus a truncated key of the right shape fails closed" 1 v0.1.0 "$(printf '%s\nssh-ed25519 AAAA\n' "$KA")"
        expect "reject: a corrupt key of the right shape alone fails closed" 1 v0.1.0 "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBroken"
        sig() {  # desc expected tag keys: the --signature-only check the commit gate uses
            local got
            if ( RELEASE_SIGNING_KEYS="$4" verify_tag_signature "$3" ) >/dev/null 2>&1; then got=0; else got=1; fi
            if [ "$got" -ne "$2" ]; then
                echo "SELF-TEST FAIL: $1 -- expected=$2 got=$got [0=accept,1=reject]" >&2; tfail=1
            else
                echo "ok: $1"
            fi
        }
        git commit -q --allow-empty -m 'docs: later'
        sig "accept: signature-only check passes for a trusted tag off HEAD" 0 v0.1.0 "$KA"
        sig "reject: signature-only check fails for an untrusted signer" 1 v0.1.0 "$KB"
        expect "reject: malformed tag name" 1 v0.1 "$KA"

        fresh; git tag -a v0.1.0 -m v0.1.0
        expect "reject: unsigned annotated tag" 1 v0.1.0 "$KA"
        fresh; git tag v0.1.0
        expect "reject: lightweight tag" 1 v0.1.0 "$KA"
        fresh; stag key-a other -m other; git update-ref refs/tags/v0.1.0 "$(git rev-parse refs/tags/other)"
        expect "reject: signed tag object re-used under another ref name" 1 v0.1.0 "$KA"
        fresh; stag key-a v0.2.0 -m v0.2.0
        expect "reject: tag name differs from the computed version" 1 v0.2.0 "$KA"
        fresh; stag key-a v0.1.0 -m v0.1.0; git commit -q --allow-empty -m 'docs: later'
        expect "reject: HEAD is not the tagged commit" 1 v0.1.0 "$KA"

        fresh; git checkout -q -b side; git commit -q --allow-empty -m 'feat: side'; stag key-a v0.1.0 -m v0.1.0
        expect "reject: tagged commit is not on main" 1 v0.1.0 "$KA"
        git checkout -q main; git merge -q --no-ff -m 'Merge pull request #1 from owner/side' side; git checkout -q v0.1.0 2>/dev/null
        expect "reject: tagged commit reached main only through a merged branch" 1 v0.1.0 "$KA"

        fresh; git tag v0.1.0; git commit -q --allow-empty -m $'feat!: drop the old flag\n\nBREAKING CHANGE: gone'
        stag key-a v1.0.0 -m v1.0.0
        expect "reject: 1.0.0 on 0.x without Allow-Major in the signed tag" 1 v1.0.0 "$KA"
        git tag -d v1.0.0 >/dev/null; stag key-a v1.0.0 -m v1.0.0 -m 'Allow-Major: yes'
        expect "accept: 1.0.0 on 0.x with Allow-Major in the signed tag" 0 v1.0.0 "$KA"
        expect "reject: Allow-Major tag signed with an untrusted key" 1 v1.0.0 "$KB"
        [ "$tfail" -eq 0 ]
    ); then :; else fails=1; fi
    rm -rf "$tmp"
    if [ "$fails" -ne 0 ]; then
        echo "verify-release-tag self-test: FAILURES above." >&2
        return 1
    fi
    echo "verify-release-tag self-test: all cases passed."
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    case "${1:-}" in
        --self-test) self_test ;;
        --check-keys) printf '%s\n' "${RELEASE_SIGNING_KEYS:-}" | allowed_signers_from_keys ;;
        --signature-only) [ -n "${2:-}" ] || { echo "usage: $0 --signature-only vX.Y.Z" >&2; exit 1; }; verify_tag_signature "$2" ;;
        v*) verify_tag "$1" ;;
        *) echo "usage: $0 vX.Y.Z | --signature-only vX.Y.Z | --check-keys | --self-test" >&2; exit 1 ;;
    esac
fi
