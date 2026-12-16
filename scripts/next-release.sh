#!/usr/bin/env bash
# next-release.sh — compute the next release version, and its release notes, from the Conventional
# Commits on main since the latest v* tag. It needs only bash, git and coreutils: no package manager
# and no third-party code.
#
# Usage:
#   ./scripts/next-release.sh version          print the next version, or report that no release is due
#   ./scripts/next-release.sh notes VERSION    print the release notes for VERSION (needs GITHUB_REPOSITORY)
#
# The version counts every v* tag, including a burned one whose release failed, so a version number
# is never reused. The notes can start from another tag: NOTES_BASE=vX.Y.Z (the release workflow sets
# it to the commit gate's base, the last release that was really published), so a feature behind a
# burned tag still appears in the next release's notes. NOTES_BASE must be a strict tag reachable from
# HEAD and must not be RELEASE_TAG.
#   ./scripts/next-release.sh --self-test      run the rule table and a throwaway-repo test (no network)
#
# Exit codes for "version":
#   0   a release is due: the validated MAJOR.MINOR.PATCH version is printed to stdout (nothing else)
#   10  no release is due (nothing printed)
#   1   error, for example no v* baseline tag or a refused 1.0.0 bump (message on stderr)
#
# Version rules. These are the default release rules of @semantic-release/commit-analyzer, which this
# script replaces, so versions are computed the same way as before:
#   - a "type(scope)!: subject" header, or a "BREAKING CHANGE:" / "BREAKING-CHANGE:" footer: major
#   - "feat": minor
#   - "fix" and "perf": patch, and so is a revert ("Revert ..." with "This reverts commit <sha>.")
#   - any other type (docs, chore, ci, build, refactor, style, test) and any message that is not a
#     Conventional Commit, such as GitHub's "Merge pull request ..." subject: no release
# The highest bump among the commits since the latest v* tag wins. The latest tag is the highest
# strict vMAJOR.MINOR.PATCH tag reachable from HEAD. When RELEASE_TAG is set (the release workflow sets it
# to the signed tag it is publishing), that tag is skipped, so the version is computed for the tagged
# commit as if the tag did not exist yet and must equal the tag name.
#
# 0.x guard. While the latest tag is 0.x, a major bump would go to 1.0.0. That is refused unless the
# operator opts in with ALLOW_MAJOR=1. The release workflow sets it only from the dry run's allow_major
# input or from an "Allow-Major: yes" line inside the owner's signed tag (scripts/release-tag.sh
# --allow-major writes it).
#
# Notes follow the layout of the conventionalcommits preset: a "## [X.Y.Z](compare-url) (date)"
# header, a "### ⚠ BREAKING CHANGES" section, then Features, Bug Fixes, Performance Improvements and
# Reverts. Each line is "* **scope:** subject ([sha7](commit-url))", sorted by scope then subject, and
# "#123" in a subject links to the issue. The date is UTC.
set -euo pipefail

# The one strict semantic-version check: exactly MAJOR.MINOR.PATCH, each a non-negative integer with
# no leading zero, and nothing else (no pre-release/build suffix, no trailing text). Shared with
# scripts/build-app.sh, so the app version and the release tag are validated the same way.
is_valid_release_version() {
    [[ "$1" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]
}

# Conventional Commit header: type, optional (scope), optional "!", ": ", subject.
readonly HEADER_RE='^([A-Za-z0-9_]*)(\((.*)\))?(!)?: (.*)$'
# A breaking-change footer line (matched case-insensitively, like the conventionalcommits parser).
readonly BREAKING_RE='^[[:space:]|*]*(BREAKING CHANGE|BREAKING-CHANGE)[:[:space:]]+(.*)$'
# Section titles in display order. A type outside this list sorts first under its own name.
readonly SECTIONS=("feat:Features" "fix:Bug Fixes" "perf:Performance Improvements" "revert:Reverts" \
    "docs:Documentation" "style:Styles" "chore:Miscellaneous Chores" "refactor:Code Refactoring" \
    "test:Tests" "build:Build System" "ci:Continuous Integration")
# Types listed in the notes even without a breaking change.
readonly VISIBLE_TYPES=" feat fix perf revert "

# --- pure helpers (no git; the self-test drives them directly) ---------------------------------

# is_revert MESSAGE: a "Revert ..." or "revert: ..." header with a "This reverts commit X." line.
is_revert() {
    local msg="$1" header rc=1
    header="$(printf '%s\n' "$msg" | head -n1)"
    shopt -s nocasematch
    if [[ "$header" =~ ^(Revert|revert:)[[:space:]] ]] && [[ "$msg" =~ This\ reverts\ commit\ [A-Za-z0-9_]*\. ]]; then
        rc=0
    fi
    shopt -u nocasematch
    return "$rc"
}

# has_breaking_footer MESSAGE: a BREAKING CHANGE footer in the body (never on the header line).
has_breaking_footer() {
    local line first=1 rc=1
    shopt -s nocasematch
    while IFS= read -r line; do
        if [ "$first" = 1 ]; then first=0; continue; fi
        if [[ "$line" =~ $BREAKING_RE ]]; then rc=0; break; fi
    done <<<"$1"
    shopt -u nocasematch
    return "$rc"
}

# commit_bump MESSAGE: prints 3 (major), 2 (minor), 1 (patch) or 0 (no release).
commit_bump() {
    local msg="$1" header
    header="$(printf '%s\n' "$msg" | head -n1)"
    if [[ "$header" =~ $HEADER_RE ]] && [ -n "${BASH_REMATCH[4]}" ]; then echo 3; return; fi
    if has_breaking_footer "$msg"; then echo 3; return; fi
    if is_revert "$msg"; then echo 1; return; fi
    if [[ "$header" =~ $HEADER_RE ]]; then
        case "${BASH_REMATCH[1]}" in
            feat) echo 2; return ;;
            fix|perf) echo 1; return ;;
        esac
    fi
    echo 0
}

# bump_version VERSION LEVEL: apply a 3, 2 or 1 bump to MAJOR.MINOR.PATCH.
bump_version() {
    local major minor patch
    IFS=. read -r major minor patch <<<"$1"
    case "$2" in
        3) echo "$((major + 1)).0.0" ;;
        2) echo "${major}.$((minor + 1)).0" ;;
        1) echo "${major}.${minor}.$((patch + 1))" ;;
        *) return 1 ;;
    esac
}

# section_title TYPE: the notes heading for a commit type (the raw type when it is unknown).
section_title() {
    local entry
    for entry in "${SECTIONS[@]}"; do
        if [ "${entry%%:*}" = "$1" ]; then echo "${entry#*:}"; return; fi
    done
    echo "$1"
}

# section_rank TITLE: display order of a heading (-1 for an unknown type, so it sorts first).
section_rank() {
    local i=0 entry
    for entry in "${SECTIONS[@]}"; do
        if [ "${entry#*:}" = "$1" ]; then echo "$i"; return; fi
        i=$((i + 1))
    done
    echo -1
}

# --- git access ---------------------------------------------------------------------------------

# latest_tag: the highest strict vX.Y.Z tag reachable from HEAD, or nothing. RELEASE_TAG is skipped.
latest_tag() {
    local t
    git tag --merged HEAD --list 'v*' | while IFS= read -r t; do
        [ "$t" = "${RELEASE_TAG:-}" ] && continue
        if is_valid_release_version "${t#v}"; then printf '%s\n' "$t"; fi
    done | sort -V | tail -n1
}

# commits_since TAG: full SHAs of every commit in TAG..HEAD, newest first (merges included).
commits_since() {
    git rev-list "${1}..HEAD"
}

message_of() {
    git log -1 --format=%B "$1"
}

# --- commands -----------------------------------------------------------------------------------

next_version() {
    local tag last level=0 sha b next
    tag="$(latest_tag)"
    if [ -z "$tag" ]; then
        echo "next-release: no vX.Y.Z tag is reachable from HEAD. The v0.0.0 baseline tag is missing; refusing to release." >&2
        return 1
    fi
    last="${tag#v}"
    for sha in $(commits_since "$tag"); do
        b="$(commit_bump "$(message_of "$sha")")"
        if [ "$b" -gt "$level" ]; then level="$b"; fi
    done
    if [ "$level" -eq 0 ]; then
        echo "next-release: no feat, fix, perf, revert or breaking commit since ${tag}; no release is due." >&2
        return 10
    fi
    next="$(bump_version "$last" "$level")"
    if ! is_valid_release_version "$next"; then
        echo "next-release: computed '${next}', which is not a strict MAJOR.MINOR.PATCH version." >&2
        return 1
    fi
    if [ "${next%%.*}" -ge 1 ] && [ "${last%%.*}" -eq 0 ] && [ "${ALLOW_MAJOR:-0}" != "1" ]; then
        echo "next-release: next version ${next} is a 1.0.0+ major bump while the last release (${tag}) is 0.x. Opt in with ALLOW_MAJOR=1 (scripts/release-tag.sh --allow-major, or the dry run's allow_major input)." >&2
        return 1
    fi
    printf '%s\n' "$next"
}

# notes_base: the tag the notes start from. NOTES_BASE when set (validated), else the latest tag.
notes_base() {
    local tag="${NOTES_BASE:-}"
    if [ -z "$tag" ]; then latest_tag; return 0; fi
    if [[ "$tag" != v* ]] || ! is_valid_release_version "${tag#v}"; then
        echo "next-release: NOTES_BASE '${tag}' is not a strict vX.Y.Z tag." >&2; return 1
    fi
    [ "$tag" != "${RELEASE_TAG:-}" ] || { echo "next-release: NOTES_BASE cannot be the tag being released." >&2; return 1; }
    git merge-base --is-ancestor "refs/tags/${tag}" HEAD 2>/dev/null \
        || { echo "next-release: NOTES_BASE ${tag} is not a tag reachable from HEAD." >&2; return 1; }
    printf '%s\n' "$tag"
}

# release_notes VERSION: release notes for VERSION, from the commits since notes_base.
release_notes() {
    local version="$1" tag url date sha msg header type scope subject title line
    is_valid_release_version "$version" || { echo "next-release: '${version}' is not a strict version." >&2; return 1; }
    : "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY must be set (owner/repo) to build the notes links}"
    tag="$(notes_base)" || return 1
    [ -n "$tag" ] || { echo "next-release: no vX.Y.Z baseline tag is reachable from HEAD." >&2; return 1; }
    url="${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY}"
    date="${RELEASE_DATE:-$(date -u +%Y-%m-%d)}"

    local breaking=() entries=()
    for sha in $(commits_since "$tag"); do
        msg="$(message_of "$sha")"
        header="$(printf '%s\n' "$msg" | head -n1)"
        type=""; scope=""; subject=""
        local is_breaking=0
        if [[ "$header" =~ $HEADER_RE ]]; then
            type="${BASH_REMATCH[1]}"; scope="${BASH_REMATCH[3]}"; subject="${BASH_REMATCH[5]}"
            if [ -n "${BASH_REMATCH[4]}" ]; then is_breaking=1; fi
        fi
        # Breaking notes: each footer's text with its continuation lines, else the header subject.
        local found=0 first=1 collecting=0 cur=""
        shopt -s nocasematch
        while IFS= read -r line; do
            if [ "$first" = 1 ]; then first=0; continue; fi
            if [[ "$line" =~ $BREAKING_RE ]]; then
                if [ "$collecting" = 1 ]; then breaking+=("${scope}"$'\x1f'"${cur}"); fi
                cur="${BASH_REMATCH[2]}"; collecting=1; found=1
            elif [ "$collecting" = 1 ] && [ -n "$line" ]; then
                cur="${cur} ${line}"
            else
                if [ "$collecting" = 1 ]; then breaking+=("${scope}"$'\x1f'"${cur}"); fi
                collecting=0; cur=""
            fi
        done <<<"$msg"
        shopt -u nocasematch
        if [ "$collecting" = 1 ]; then breaking+=("${scope}"$'\x1f'"${cur}"); fi
        if [ "$found" = 0 ] && [ "$is_breaking" = 1 ]; then breaking+=("${scope}"$'\x1f'"${subject}"); found=1; fi

        if is_revert "$msg"; then type="revert"; scope=""; subject="$header"; fi
        [ -n "$type" ] || continue
        if [[ "$VISIBLE_TYPES" != *" ${type} "* ]] && [ "$found" = 0 ]; then continue; fi
        title="$(section_title "$type")"
        entries+=("$(section_rank "$title")"$'\x1f'"${title}"$'\x1f'"${scope}"$'\x1f'"${subject}"$'\x1f'"${sha}")
    done

    printf '## [%s](%s/compare/%s...v%s) (%s)\n' "$version" "$url" "$tag" "$version" "$date"
    if [ "${#breaking[@]}" -gt 0 ]; then
        printf '\n### ⚠ BREAKING CHANGES\n\n'
        printf '%s\n' "${breaking[@]}" | LC_ALL=C sort -t $'\x1f' -k1,1 -k2,2 | while IFS=$'\x1f' read -r scope text; do
            if [ -n "$scope" ]; then printf '* **%s:** %s\n' "$scope" "$text"; else printf '* %s\n' "$text"; fi
        done
    fi
    if [ "${#entries[@]}" -gt 0 ]; then
        local last_title=""
        while IFS=$'\x1f' read -r _ title scope subject sha; do
            if [ "$title" != "$last_title" ]; then printf '\n### %s\n\n' "$title"; last_title="$title"; fi
            subject="$(printf '%s' "$subject" | sed -E "s|#([a-z0-9]+)|[#\1](${url}/issues/\1)|g")"
            if [ -n "$scope" ]; then
                printf '* **%s:** %s ([%s](%s/commit/%s))\n' "$scope" "$subject" "${sha:0:7}" "$url" "$sha"
            else
                printf '* %s ([%s](%s/commit/%s))\n' "$subject" "${sha:0:7}" "$url" "$sha"
            fi
        done < <(printf '%s\n' "${entries[@]}" | LC_ALL=C sort -t $'\x1f' -k1,1n -k3,3 -k4,4)
    fi
}

# --- self-test ----------------------------------------------------------------------------------

self_test() {
    local fails=0

    expect() {  # desc expected got
        if [ "$2" != "$3" ]; then
            echo "SELF-TEST FAIL: $1 -- expected '$2', got '$3'" >&2
            fails=1
        else
            echo "ok: $1"
        fi
    }

    # Rule table: message -> bump level.
    expect "feat is minor" 2 "$(commit_bump 'feat: add a button')"
    expect "scoped feat is minor" 2 "$(commit_bump 'feat(ui): add a button')"
    expect "fix is patch" 1 "$(commit_bump 'fix: handle a missing file')"
    expect "perf is patch" 1 "$(commit_bump 'perf: cache the profile list')"
    expect "docs is no release" 0 "$(commit_bump 'docs: explain the gate')"
    expect "chore is no release" 0 "$(commit_bump 'chore: prepare repository for public release')"
    expect "ci, build, refactor, style, test are no release" "0 0 0 0 0" \
        "$(for t in ci build refactor style test; do commit_bump "${t}: x"; done | tr '\n' ' ' | sed 's/ $//')"
    expect "bang header is major" 3 "$(commit_bump 'feat!: drop the old config')"
    expect "scoped bang header is major" 3 "$(commit_bump 'fix(core)!: change the default')"
    expect "BREAKING CHANGE footer is major" 3 "$(commit_bump $'fix: x\n\nBREAKING CHANGE: the flag is gone')"
    expect "BREAKING-CHANGE footer is major" 3 "$(commit_bump $'chore: x\n\nBREAKING-CHANGE: gone')"
    expect "lower-case breaking footer is major" 3 "$(commit_bump $'docs: x\n\nbreaking change: gone')"
    expect "BREAKING CHANGE on the header line is not a footer" 0 "$(commit_bump 'docs: BREAKING CHANGE: words')"
    expect "revert with its reverts line is patch" 1 "$(commit_bump $'Revert "feat: a"\n\nThis reverts commit abc123.')"
    expect "revert header without the reverts line is no release" 0 "$(commit_bump 'Revert "feat: a"')"
    expect "GitHub merge subject is no release" 0 "$(commit_bump $'Merge pull request #3 from owner/branch\n\nfeat: title')"
    expect "upper-case type is no release" 0 "$(commit_bump 'Feat: x')"
    expect "missing space after the colon is no release" 0 "$(commit_bump 'feat:x')"
    expect "bump 0.1.0 patch" "0.1.1" "$(bump_version 0.1.0 1)"
    expect "bump 0.1.9 minor" "0.2.0" "$(bump_version 0.1.9 2)"
    expect "bump 0.4.2 major" "1.0.0" "$(bump_version 0.4.2 3)"
    expect "bump 1.2.3 major" "2.0.0" "$(bump_version 1.2.3 3)"
    expect "strict version accepts 10.0.1" "yes" "$(is_valid_release_version 10.0.1 && echo yes || echo no)"
    expect "strict version rejects 01.0.0" "no" "$(is_valid_release_version 01.0.0 && echo yes || echo no)"
    expect "strict version rejects 1.0.0-rc.1" "no" "$(is_valid_release_version 1.0.0-rc.1 && echo yes || echo no)"
    expect "strict version rejects 1.0" "no" "$(is_valid_release_version 1.0 && echo yes || echo no)"

    # Throwaway repository: real git history, isolated from the user's git config, removed on return.
    local tmp
    tmp="$(mktemp -d)"
    if (
        set -euo pipefail
        export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_NOSYSTEM=1
        export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
        export GITHUB_REPOSITORY=owner/repo RELEASE_DATE=2026-01-02 GITHUB_SERVER_URL=https://github.com
        cd "$tmp"
        git init -q -b main .
        c() { git commit -q --allow-empty -m "$1"; }
        run() { local out rc; out="$(next_version 2>/dev/null)" && rc=0 || rc=$?; echo "${rc}:${out}"; }
        h7() { git rev-parse --short=7 "$1"; }
        h() { git rev-parse "$1"; }

        c 'chore: root'
        expect "no tag at all fails closed" "1:" "$(run)"
        git tag v0.0.0
        expect "nothing since v0.0.0 is no release" "10:" "$(run)"
        c 'feat: first'
        expect "feat after v0.0.0 is 0.1.0" "0:0.1.0" "$(run)"
        git tag v0.1.0
        c 'docs: readme'; c 'chore: tidy'; c 'ci: pin'
        expect "docs, chore and ci after v0.1.0 is no release" "10:" "$(run)"
        git tag v9.9; git tag v5.0.0-rc.1
        expect "malformed tags are ignored" "10:" "$(run)"
        git checkout -q -b side; c 'fix: on another branch'; git tag v7.0.0; git checkout -q main
        expect "tags not reachable from HEAD are ignored" "10:" "$(run)"
        c 'fix: a bug'
        expect "fix after v0.1.0 is 0.1.1" "0:0.1.1" "$(run)"
        c 'feat(ui): a thing #12'
        expect "feat wins over fix: 0.2.0" "0:0.2.0" "$(run)"
        expect "notes for 0.2.0" "$(printf '%s\n' \
            '## [0.2.0](https://github.com/owner/repo/compare/v0.1.0...v0.2.0) (2026-01-02)' '' \
            '### Features' '' \
            "* **ui:** a thing [#12](https://github.com/owner/repo/issues/12) ([$(h7 HEAD)](https://github.com/owner/repo/commit/$(h HEAD)))" '' \
            '### Bug Fixes' '' \
            "* a bug ([$(h7 HEAD~1)](https://github.com/owner/repo/commit/$(h HEAD~1)))")" \
            "$(release_notes 0.2.0)"
        git tag v0.2.0
        git checkout -q -b pr; c 'fix: brought in by a merge'; git checkout -q main
        git merge -q --no-ff -m $'Merge pull request #4 from owner/pr\n\nfix: brought in by a merge' pr
        expect "a commit brought in by a merge counts: 0.2.1" "0:0.2.1" "$(run)"
        git tag v0.2.1
        c $'refactor!: rename the config key\n\nBREAKING CHANGE: the key is now "profile"'
        expect "breaking on 0.x without ALLOW_MAJOR fails" "1:" "$(ALLOW_MAJOR=0 run)"
        expect "breaking on 0.x with ALLOW_MAJOR is 1.0.0" "0:1.0.0" "$(ALLOW_MAJOR=1 run)"
        expect "breaking notes list the footer text" "$(printf '%s\n' \
            '## [1.0.0](https://github.com/owner/repo/compare/v0.2.1...v1.0.0) (2026-01-02)' '' \
            '### ⚠ BREAKING CHANGES' '' \
            '* the key is now "profile"' '' \
            '### Code Refactoring' '' \
            "* rename the config key ([$(h7 HEAD)](https://github.com/owner/repo/commit/$(h HEAD)))")" \
            "$(release_notes 1.0.0)"
        git tag v1.0.0
        c 'feat!: drop the old flag'
        expect "breaking after 1.x needs no opt-in: 2.0.0" "0:2.0.0" "$(run)"
        git tag v2.0.0
        expect "a tag on HEAD means no release is due" "10:" "$(run)"
        expect "RELEASE_TAG skips the tag being released: 2.0.0" "0:2.0.0" "$(RELEASE_TAG=v2.0.0 run)"
        expect "RELEASE_TAG notes compare against the previous tag" \
            '## [2.0.0](https://github.com/owner/repo/compare/v1.0.0...v2.0.0) (2026-01-02)' \
            "$(RELEASE_TAG=v2.0.0 release_notes 2.0.0 | head -n1)"
        expect "RELEASE_TAG naming another tag changes nothing" "10:" "$(RELEASE_TAG=v1.0.0 run)"
        # v1.0.0 stands for a burned tag here: NOTES_BASE (the gate's base) starts the notes at v0.2.1.
        expect "NOTES_BASE starts the notes at the last published release" \
            '## [2.0.0](https://github.com/owner/repo/compare/v0.2.1...v2.0.0) (2026-01-02)' \
            "$(NOTES_BASE=v0.2.1 RELEASE_TAG=v2.0.0 release_notes 2.0.0 | head -n1)"
        expect "NOTES_BASE notes keep the breaking change behind a burned tag" "1" \
            "$(NOTES_BASE=v0.2.1 RELEASE_TAG=v2.0.0 release_notes 2.0.0 | grep -c 'the key is now')"
        expect "without NOTES_BASE that breaking change is missing" "0" \
            "$(RELEASE_TAG=v2.0.0 release_notes 2.0.0 | grep -c 'the key is now' || true)"
        expect "NOTES_BASE does not change the version (burned tags still count)" "0:2.0.0" \
            "$(NOTES_BASE=v0.2.1 RELEASE_TAG=v2.0.0 run)"
        expect "NOTES_BASE off HEAD's history fails" "fail" \
            "$(NOTES_BASE=v7.0.0 RELEASE_TAG=v2.0.0 release_notes 2.0.0 >/dev/null 2>&1 && echo ok || echo fail)"
        expect "NOTES_BASE equal to the tag being released fails" "fail" \
            "$(NOTES_BASE=v2.0.0 RELEASE_TAG=v2.0.0 release_notes 2.0.0 >/dev/null 2>&1 && echo ok || echo fail)"
        expect "malformed NOTES_BASE fails" "fail" \
            "$(NOTES_BASE=v9.9 RELEASE_TAG=v2.0.0 release_notes 2.0.0 >/dev/null 2>&1 && echo ok || echo fail)"
        [ "$fails" -eq 0 ]
    ); then :; else fails=1; fi
    rm -rf "$tmp"

    if [ "$fails" -ne 0 ]; then
        echo "next-release self-test: FAILURES above." >&2
        return 1
    fi
    echo "next-release self-test: all cases passed."
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    case "${1:-}" in
        version) next_version ;;
        notes) [ -n "${2:-}" ] || { echo "usage: $0 notes VERSION" >&2; exit 1; }; release_notes "$2" ;;
        --self-test) self_test ;;
        *) echo "usage: $0 version | notes VERSION | --self-test" >&2; exit 1 ;;
    esac
fi
