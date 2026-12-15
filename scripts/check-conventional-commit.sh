#!/usr/bin/env bash
# Validate that a single line (a PR title) follows Conventional Commits, so the merge commit reads
# consistently. scripts/next-release.sh derives the version from the commits that reach main.
# No third-party action or dependency: a POSIX bash regex and a built-in table self-test.
#
# Usage:
#   check-conventional-commit.sh "<title>"     # validate; exit 0 if valid, 1 otherwise
#   check-conventional-commit.sh --self-test    # run the table test; exit 0 if all cases pass
set -euo pipefail

# Allowed types mirror the conventionalcommits preset that scripts/next-release.sh follows. feat -> minor,
# fix/perf -> patch, others -> no release; a trailing "!" (or BREAKING CHANGE) -> major.
TYPES='feat|fix|perf|refactor|docs|style|test|build|ci|chore|revert'
# type, optional kebab/slash scope in parens, optional "!", then ": " and a non-empty description.
PATTERN="^(${TYPES})(\([a-z0-9][a-z0-9/_-]*\))?(!)?: .+"

is_conventional() {
    local title="$1"
    [[ "$title" =~ $PATTERN ]]
}

self_test() {
    # (title, expected: 1 = valid, 0 = invalid)
    local -a cases=(
        "feat: add refresh-roles button|1"
        "fix: reject a relative credsBinaryPath|1"
        "fix(creds-path): follow symlinks to the target|1"
        "feat!: drop the config migration|1"
        "docs: document the Releasing section|1"
        "chore(release): 0.1.0|1"
        "revert: feat(x): y|1"
        "Add refresh-roles button|0"
        "feat add a thing|0"
        "feat:|0"
        "feat: |0"
        "wip: something|0"
        "FEAT: shouting|0"
        "fix(Scope): uppercase scope|0"
        " feat: leading space|0"
    )
    local failures=0
    for entry in "${cases[@]}"; do
        local title="${entry%|*}"
        local expected="${entry##*|}"
        local got=0
        if is_conventional "$title"; then got=1; fi
        if [ "$got" != "$expected" ]; then
            echo "FAIL: '$title' -> got $got, expected $expected" >&2
            failures=$((failures + 1))
        fi
    done
    if [ "$failures" -ne 0 ]; then
        echo "self-test: $failures case(s) failed" >&2
        return 1
    fi
    echo "self-test: all cases passed"
}

main() {
    if [ "${1:-}" = "--self-test" ]; then
        self_test
        return
    fi
    local title="${1:-${PR_TITLE:-}}"
    if [ -z "$title" ]; then
        echo "No PR title provided (pass it as an argument or set PR_TITLE)." >&2
        return 2
    fi
    if is_conventional "$title"; then
        echo "OK: PR title follows Conventional Commits."
        return 0
    fi
    echo "FAIL: PR title must follow Conventional Commits, e.g. 'feat: ...' or 'fix(scope): ...'." >&2
    echo "  Allowed types: ${TYPES//|/, }" >&2
    echo "  Got: '$title'" >&2
    return 1
}

main "$@"
