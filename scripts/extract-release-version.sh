#!/usr/bin/env bash
# extract-release-version.sh — read a `semantic-release --dry-run` log on stdin and print the one
# release version it decided, or report "no release", or fail closed on anything ambiguous.
#
#   npx semantic-release --dry-run | ./scripts/extract-release-version.sh
#
# Exit codes:
#   0   a release is due: the validated MAJOR.MINOR.PATCH version is printed to stdout (nothing else)
#   10  no release is due for this run (nothing printed)
#   1   the log is ambiguous or malformed, or the version fails the strict check (message on stderr)
#
# Why so strict: this version stamps the app bundle and names the release tag, so it must come from
# the semantic-release CORE logger line only — never a plugin-scoped line, a notes line, or a value
# with any extra text. ANSI colour is stripped first. The strict version validator is shared with
# scripts/build-app.sh (which sources this file for `is_valid_release_version`).
#
# Run `./scripts/extract-release-version.sh --self-test` to exercise the parser against a table of
# real and adversarial inputs (the Linux CI job runs this).
set -euo pipefail

# The one strict semantic-version check: exactly MAJOR.MINOR.PATCH, each a non-negative integer with
# no leading zero, and nothing else (no pre-release/build suffix, no trailing text). Anchored by the
# bash `=~` whole-string match. Shared with build-app.sh so the app version and the release tag are
# validated identically.
is_valid_release_version() {
    [[ "$1" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]
}

# The semantic-release CORE logger prints exactly: `[<time>] [semantic-release] › ℹ  The next release
# version is X.Y.Z`. A plugin-scoped line carries an extra `[@scope]` segment before the `›`, so the
# `\[[^]]*\] \[semantic-release\] ›` prefix (no bracket segment between `[semantic-release]` and `›`)
# matches the core line only.
CORE_VERSION_LINE='^\[[^]]*\] \[semantic-release\] › ℹ +The next release version is ([0-9]+\.[0-9]+\.[0-9]+)$'

# Reads the whole dry-run log from "$1" and applies the rules above.
extract_release_version() {
    local log="$1" esc stripped lines count version next_major last_major
    esc="$(printf '\033')"
    # Strip ANSI CSI sequences (colour) so a coloured log parses the same as a plain one.
    stripped="$(printf '%s' "$log" | sed "s/${esc}\[[0-9;]*[A-Za-z]//g")"

    if printf '%s' "$stripped" | grep -qE 'There is no previous release'; then
        echo "extract-release-version: the dry-run reports 'There is no previous release' — the v0.0.0 baseline tag is missing; refusing to release." >&2
        return 1
    fi

    lines="$(printf '%s\n' "$stripped" | grep -E "$CORE_VERSION_LINE" || true)"
    if [ -z "$lines" ]; then
        # report "no release due" (10) ONLY when semantic-release said so in as many words.
        if printf '%s' "$stripped" | grep -qF 'There are no relevant changes, so no new version is released.'; then
            return 10
        fi
        # semantic-release also declines to publish — on purpose, and with exit 0 — when the
        # local branch is behind the remote, or the run is on a branch it is not configured to publish
        # from. Those are "no release due" (green), not failures. (Messages from semantic-release
        # index.js: "is behind the remote one, therefore a new version won't be published." and
        # "is configured to only publish from …".)
        if printf '%s' "$stripped" | grep -qF 'is behind the remote one'; then
            echo "extract-release-version: semantic-release reports the local branch is behind the remote; no release this run." >&2
            return 10
        fi
        if printf '%s' "$stripped" | grep -qF 'is configured to only publish from'; then
            echo "extract-release-version: this branch is not one semantic-release publishes from; no release this run." >&2
            return 10
        fi
        # Without a core version line AND without any of the markers above the log is truncated or the
        # run broke, so fail closed (1) rather than silently skipping a release that was actually due.
        echo "extract-release-version: no 'next release version' line and no recognised 'no release' marker — the dry-run log is incomplete; refusing to assume no release is due." >&2
        return 1
    fi
    count="$(printf '%s\n' "$lines" | grep -c .)"
    if [ "$count" -ne 1 ]; then
        echo "extract-release-version: found $count core 'next release version' lines; expected exactly one. Refusing to guess." >&2
        return 1
    fi

    version="$(printf '%s' "$lines" | sed -E "s/${CORE_VERSION_LINE}/\1/")"
    if ! is_valid_release_version "$version"; then
        echo "extract-release-version: '$version' is not a strict MAJOR.MINOR.PATCH version." >&2
        return 1
    fi

    # While the last release is still 0.x, a jump to 1.0.0+ is almost always an accidental breaking
    # change. Refuse it unless the operator deliberately opted in via the workflow_dispatch
    # `allow_major` input (which sets ALLOW_MAJOR=1). A push can never set it.
    next_major="${version%%.*}"
    # Derive the last released major ONLY from a semantic-release logger line (the
    # `[<time>] [semantic-release] …` prefix), and take the FIRST such match — never free text from
    # the release notes, where a `BREAKING CHANGE:` footer or a changelog entry can mention a version
    # and would otherwise be mis-read as the baseline.
    last_major="$(printf '%s\n' "$stripped" \
        | grep -E '^\[[^]]*\] \[semantic-release\]' \
        | sed -nE 's/^.*associated with version ([0-9]+)\.[0-9]+\.[0-9]+.*$/\1/p' | head -1)"
    [ -n "$last_major" ] || last_major=0
    if [ "$next_major" -ge 1 ] && [ "$last_major" -eq 0 ] && [ "${ALLOW_MAJOR:-0}" != "1" ]; then
        echo "extract-release-version: next version $version is a 1.0.0+ major bump while the last release is 0.x. Set the workflow_dispatch 'allow_major' input to opt in; a push can never trigger a major bump." >&2
        return 1
    fi

    printf '%s\n' "$version"
    return 0
}

self_test() {
    local fails=0 out code

    # $1 name  $2 expected-code  $3 expected-stdout  $4 input  $5 ALLOW_MAJOR(optional)
    check() {
        local name="$1" exp_code="$2" exp_out="$3" input="$4" am="${5:-0}"
        set +e
        out="$( export ALLOW_MAJOR="$am"; extract_release_version "$input" )"
        code=$?
        set -e
        if [ "$code" != "$exp_code" ] || [ "$out" != "$exp_out" ]; then
            echo "SELF-TEST FAIL: $name — got code=$code out='$out', want code=$exp_code out='$exp_out'" >&2
            fails=1
        else
            echo "ok: $name"
        fi
    }

    local pfx='[11:40:28 AM] [semantic-release] › ℹ  '
    local plugin='[11:40:28 AM] [semantic-release] [@semantic-release/commit-analyzer] › ℹ  '
    local baseline='[11:40:28 AM] [semantic-release] › ℹ  Found git tag v0.0.0 associated with version 0.0.0 on branch main'
    # The exact line semantic-release prints when no release is due.
    local norelease="${pfx}There are no relevant changes, so no new version is released."

    # 1. A normal core line → the release version.
    check "normal line" 0 "0.1.0" "${baseline}
${pfx}The next release version is 0.1.0"

    # 2. The real "no relevant changes" marker and no version line → no release due.
    check "no release due" 10 "" "${baseline}
${norelease}"

    # 3. "There is no previous release…" → fail closed.
    check "no previous release" 1 "" "${pfx}There is no previous release, retrieving all commits
${pfx}The next release version is 0.1.0"

    # 4. Two core matches → ambiguous, fail.
    check "two matching lines" 1 "" "${baseline}
${pfx}The next release version is 0.1.0
${pfx}The next release version is 0.2.0"

    # 5. A plugin-scoped line that mentions a version → ignored; with the no-release marker → 10.
    check "plugin-scoped ignored" 10 "" "${baseline}
${plugin}The next release version is 9.9.9
${norelease}"

    # 6. A free-text notes line without the log prefix → ignored; with the no-release marker → 10.
    check "notes line without prefix" 10 "" "${baseline}
The next release version is 2.0.0 is mentioned in these notes
${norelease}"

    # 6b. neither a core version line NOR any "no release" marker (a truncated/broken log) →
    # fail closed, never a silent "no release due".
    check "incomplete log fails closed" 1 "" "${baseline}
${pfx}Running semantic-release version 25.0.9"

    # 6c. "local branch is behind the remote" → no release due (green).
    check "behind remote is no release" 10 "" "${baseline}
${pfx}The local branch main is behind the remote one, therefore a new version won't be published."

    # 6d. "configured to only publish from …" (wrong branch) → no release due (green).
    check "wrong publish branch is no release" 10 "" "${pfx}This test run was triggered on the branch feature/x, while semantic-release is configured to only publish from main, therefore a new version won't be published."

    # 6e. Info: the major-bump guard reads the baseline ONLY from the logger line, never from the
    # release notes. Next=1.0.0 with a baseline of 0.0.0 and an adversarial "associated with version
    # 1.0.0" buried in a BREAKING CHANGE note → still blocked without ALLOW_MAJOR (it is not fooled
    # into thinking the last release was already 1.x).
    check "major guard ignores release notes" 1 "" "${baseline}
${pfx}The next release version is 1.0.0
## 1.0.0

### BREAKING CHANGES
* The API is now associated with version 1.0.0 and drops the old field."

    # 7. ANSI-coloured input still parses after stripping colour.
    local e; e="$(printf '\033')"
    check "ANSI-coloured input" 0 "0.1.0" "${baseline}
${pfx}The next release version is ${e}[32m0.1.0${e}[39m"

    # 8. Major bump while on 0.x without opt-in → fail.
    check "major bump without ALLOW_MAJOR" 1 "" "${baseline}
${pfx}The next release version is 1.0.0"

    # 9. Major bump while on 0.x WITH opt-in → the version.
    check "major bump with ALLOW_MAJOR" 0 "1.0.0" "${baseline}
${pfx}The next release version is 1.0.0" 1

    # 10/11. The strict version validator rejects a pre-release and a shell-injection attempt, and
    # accepts a plain version.
    for bad in '1.0.0-beta.1' '1.2.3"; evil' '01.2.3' '1.2' ''; do
        if is_valid_release_version "$bad"; then
            echo "SELF-TEST FAIL: validator accepted bad version '$bad'" >&2; fails=1
        else
            echo "ok: validator rejects '$bad'"
        fi
    done
    for good in '0.1.0' '1.2.3' '10.20.30'; do
        if is_valid_release_version "$good"; then
            echo "ok: validator accepts '$good'"
        else
            echo "SELF-TEST FAIL: validator rejected good version '$good'" >&2; fails=1
        fi
    done

    # 12. The committed real dry-run fixture parses to the version it recorded.
    local fixture; fixture="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fixtures/semantic-release-dry-run.log"
    if [ -f "$fixture" ]; then
        check "real recorded fixture" 0 "0.1.0" "$(cat "$fixture")"
    fi

    if [ "$fails" -ne 0 ]; then
        echo "extract-release-version self-test: FAILURES above." >&2
        return 1
    fi
    echo "extract-release-version self-test: all cases passed."
}

# Only run when executed directly; build-app.sh sources this file to reuse is_valid_release_version.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    case "${1:-}" in
        --self-test) self_test ;;
        *) extract_release_version "$(cat)" ;;
    esac
fi
