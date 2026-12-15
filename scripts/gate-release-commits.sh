#!/usr/bin/env bash
# gate-release-commits.sh — the release workflow's signature gate. It accepts exactly the commit
# shapes the maintainer's workflow produces on `main` and nothing looser.
#
# The maintainer lands changes on `main` by clicking GitHub's **"Create a merge commit"** button on a PR (not
# rebase- or squash-merge). So `main`'s first-parent history is a chain of either:
#
#   (a) a NON-merge commit (one parent, or the root commit) — must be a GitHub-**verified** signature
#       whose author AND committer both resolve to the GitHub account RELEASE_OWNER_LOGIN (the API's
#       `author.login` and `committer.login`), with no `Co-authored-by` trailer; or
#   (b) a GitHub **merge commit** — accepted only if GitHub reports it verified, its committer is
#       GitHub web-flow (login `web-flow`, email noreply@github.com), its author is
#       RELEASE_OWNER_LOGIN, it has exactly two parents, AND every commit it brings in
#       (first-parent..second-parent) passes rule (a).
#
# Identity is matched by GitHub login, not by email address. GitHub links a commit to an account only
# through an email address verified on that account, so the check needs no address in this
# repository. The release workflow passes `github.repository_owner` as RELEASE_OWNER_LOGIN.
#
# Verification uses the GitHub API `commit.verification.verified` field for BOTH rules, never local
# gpg. That is what makes a **rebase-merged** commit fail (GitHub rewrites it unsigned with a replaced
# committer), a merge with a **non-GitHub committer** fail, and a merge that brings in an **unsigned**
# or **non-owner** commit fail. The feat/fix commits a merge brings in stay in history, so
# scripts/next-release.sh still sees them and computes the right version from the v0.0.0 baseline.
#
# Bootstrap baseline. The repository starts with a parentless, **empty**, owner-signed root commit
# tagged **v0.0.0**; the first `feat:` commit then lands straight on `main` (no merge needed) and
# the release workflow cuts **v0.1.0** from that baseline. `run_gate` verifies this baseline in addition
# to the first-parent walk: `main` has exactly one root commit, the `v0.0.0` tag points at it, that
# root is parentless with the empty tree, and it passes rule (a) (verified, owner-authored-and-
# committed, no `Co-authored-by`). An unsigned, non-empty, non-owner, or mis-tagged root fails the
# gate. Everything after the root follows rules (a)/(b) above unchanged, so the first feat commit may
# sit directly on `main` while every later change still lands as a GitHub merge commit.
#
# Usage:
#   ./scripts/gate-release-commits.sh              gate main (reads the repo via git + the GitHub API)
#   ./scripts/gate-release-commits.sh --self-test  run the embedded accept/reject table (no network)
#
# Env (real run): RELEASE_OWNER_LOGIN (required), GITHUB_REPOSITORY and GITHUB_TOKEN (for `gh api`).
#
# Refs (official):
#   GitHub Docs — About merge methods on GitHub:
#     https://docs.github.com/en/pull-requests/collaborating-with-pull-requests/incorporating-changes-from-a-pull-request/about-merge-methods-on-github
#   GitHub Docs — About commit signature verification:
#     https://docs.github.com/en/authentication/managing-commit-signature-verification/about-commit-signature-verification
set -euo pipefail

# GitHub's web-flow identity: every commit the web UI creates (including a "Create a merge commit"
# merge) is committed by "GitHub <noreply@github.com>" and signed by GitHub's web-flow key, so a
# genuine merge reports verified=true with this committer. A local actor cannot forge both.
readonly GITHUB_WEBFLOW_EMAIL="noreply@github.com"
readonly GITHUB_WEBFLOW_LOGIN="web-flow"

# The well-known empty git tree object (`git hash-object -t tree /dev/null` on a SHA-1 repo). The
# bootstrap root commit has no files, so its tree is this constant.
readonly EMPTY_TREE_OID="4b825dc642cb6eb9a060e54bf8d69288fbee4904"

# --- pure decisions (operate only on already-fetched fields; no I/O, so the self-test drives them) -

# rule (a): a non-merge commit must be verified, owner-authored-and-committed, no Co-authored-by.
#   $1 verified(true/false)  $2 author-login  $3 committer-login  $4 has-coauthor(yes/no)
# An empty login (the commit email is not linked to any GitHub account) never matches.
rule_a_ok() {
    [ -n "$RELEASE_OWNER_LOGIN" ] \
        && [ "$1" = "true" ] \
        && [ "$2" = "$RELEASE_OWNER_LOGIN" ] \
        && [ "$3" = "$RELEASE_OWNER_LOGIN" ] \
        && [ "$4" = "no" ]
}

# bootstrap baseline: the v0.0.0 root must be a parentless, empty, owner-signed commit (rule (a)),
# and the v0.0.0 tag must point at exactly that commit.
#   $1 verified  $2 author-login  $3 committer-login  $4 has-coauthor(yes/no)
#   $5 parent-count  $6 tree-oid  $7 v0.0.0-target-sha  $8 root-sha
bootstrap_root_ok() {
    [ "$5" = "0" ] \
        && rule_a_ok "$1" "$2" "$3" "$4" \
        && [ "$6" = "$EMPTY_TREE_OID" ] \
        && [ -n "$7" ] \
        && [ "$7" = "$8" ]
}

# rule (b) merge envelope: verified, GitHub web-flow committer (login AND email), owner author,
# exactly two parents. (The brought-in commits are gated separately, each by rule (a).)
#   $1 verified(true/false)  $2 author-login  $3 committer-login  $4 parent-count  $5 committer-email
merge_envelope_ok() {
    [ -n "$RELEASE_OWNER_LOGIN" ] \
        && [ "$1" = "true" ] \
        && [ "$3" = "$GITHUB_WEBFLOW_LOGIN" ] \
        && [ "$5" = "$GITHUB_WEBFLOW_EMAIL" ] \
        && [ "$2" = "$RELEASE_OWNER_LOGIN" ] \
        && [ "$4" = "2" ]
}

# --- data access (default: real git + GitHub API; the self-test overrides both with fixtures) ------

# fetch_commit SHA — sets C_VERIFIED C_AUTHOR C_COMMITTER C_COMMITTER_EMAIL C_COAUTHOR C_NPARENTS
# C_PARENT1 C_PARENT2. C_AUTHOR and C_COMMITTER are GitHub logins (empty when the commit email is not
# linked to an account).
# Returns non-zero on an API error so callers can fail closed.
fetch_commit() {
    local sha="$1" json
    json="$(gh api "repos/${GITHUB_REPOSITORY}/commits/${sha}")" || return 2
    C_VERIFIED="$(printf '%s' "$json" | jq -r '.commit.verification.verified')"
    C_AUTHOR="$(printf '%s' "$json" | jq -r '.author.login // empty')"
    C_COMMITTER="$(printf '%s' "$json" | jq -r '.committer.login // empty')"
    C_COMMITTER_EMAIL="$(printf '%s' "$json" | jq -r '.commit.committer.email // empty')"
    # grep reads a here-string, not a pipe: under pipefail an early-exiting grep -q could fail the
    # pipeline and hide a match.
    local message
    message="$(printf '%s' "$json" | jq -r '.commit.message')"
    if grep -qiE '^Co-authored-by:' <<<"$message"; then
        C_COAUTHOR="yes"
    else
        C_COAUTHOR="no"
    fi
    C_NPARENTS="$(printf '%s' "$json" | jq -r '.parents | length')"
    C_PARENT1="$(printf '%s' "$json" | jq -r '.parents[0].sha // empty')"
    C_PARENT2="$(printf '%s' "$json" | jq -r '.parents[1].sha // empty')"
}

# brought_in_commits PARENT1 PARENT2 — SHAs a merge brings in (first-parent..second-parent), i.e. the
# PR branch's commits. GitHub's three-dot compare lists exactly base..head from their merge base.
brought_in_commits() {
    gh api --paginate "repos/${GITHUB_REPOSITORY}/compare/${1}...${2}" --jq '.commits[].sha'
}

# mainline_commits — the first-parent chain of main (root..HEAD). Each merge's second-parent side is
# gated via brought_in_commits, so together they cover every commit reachable from HEAD exactly once.
mainline_commits() {
    git rev-list --first-parent HEAD
}

# commit_tree SHA — the tree object a commit points at.
commit_tree() {
    git rev-parse "${1}^{tree}"
}

# root_commits — every parentless commit reachable from HEAD. A healthy bootstrap has exactly one;
# more than one means a grafted/unrelated history, which the caller refuses.
root_commits() {
    git rev-list --max-parents=0 HEAD
}

# v000_commit — the commit the v0.0.0 tag resolves to (annotated or lightweight), or empty if absent.
v000_commit() {
    git rev-list -n 1 v0.0.0 2>/dev/null || true
}

# merge_result_tree P1 P2 — the tree `git merge-tree --write-tree` produces for merging P2 into P1.
# Exit 0 on a clean merge (stdout's first line is the tree oid), non-zero when the merge conflicts.
# Needs git >= 2.38 (--write-tree); GitHub-hosted runners ship a newer git.
merge_result_tree() {
    local out rc
    out="$(git merge-tree --write-tree "$1" "$2" 2>/dev/null)" && rc=0 || rc=$?
    printf '%s\n' "$out" | head -n1
    return "$rc"
}

# --- gating -----------------------------------------------------------------------------------------

# Gate one commit strictly by rule (a). Used for non-merge mainline commits and for every commit a
# merge brings in.
gate_rule_a() {
    local sha="$1"
    fetch_commit "$sha" || { echo "FAIL: GitHub API error fetching commit ${sha}." >&2; return 1; }
    if rule_a_ok "$C_VERIFIED" "$C_AUTHOR" "$C_COMMITTER" "$C_COAUTHOR"; then
        return 0
    fi
    echo "FAIL: ${sha} must be a verified signed commit authored and committed by GitHub user ${RELEASE_OWNER_LOGIN} with no Co-authored-by trailer (verified=${C_VERIFIED}, author=${C_AUTHOR}, committer=${C_COMMITTER}, co-authored=${C_COAUTHOR})." >&2
    return 1
}

# Gate one first-parent commit of main: a non-merge by rule (a); a two-parent GitHub merge by rule
# (b) plus rule (a) on each brought-in commit; anything else (e.g. an octopus merge) is refused.
gate_mainline_commit() {
    local sha="$1"
    fetch_commit "$sha" || { echo "FAIL: GitHub API error fetching commit ${sha}." >&2; return 1; }

    if [ "${C_NPARENTS}" -le 1 ]; then
        gate_rule_a "$sha"
        return
    fi

    if [ "${C_NPARENTS}" -ne 2 ]; then
        echo "FAIL: ${sha} has ${C_NPARENTS} parents; only a two-parent GitHub merge commit is allowed on main." >&2
        return 1
    fi

    if ! merge_envelope_ok "$C_VERIFIED" "$C_AUTHOR" "$C_COMMITTER" "$C_NPARENTS" "$C_COMMITTER_EMAIL"; then
        echo "FAIL: merge ${sha} must be GitHub-verified, committed by GitHub web-flow (${GITHUB_WEBFLOW_LOGIN}, ${GITHUB_WEBFLOW_EMAIL}), authored by GitHub user ${RELEASE_OWNER_LOGIN}, with exactly two parents (verified=${C_VERIFIED}, author=${C_AUTHOR}, committer=${C_COMMITTER}, committer-email=${C_COMMITTER_EMAIL}, parents=${C_NPARENTS})." >&2
        return 1
    fi

    local p1="$C_PARENT1" p2="$C_PARENT2" brought b
    brought="$(brought_in_commits "$p1" "$p2")" \
        || { echo "FAIL: could not list the commits brought in by merge ${sha}." >&2; return 1; }
    [ -n "$brought" ] \
        || { echo "FAIL: merge ${sha} brings in no commits; a merge that adds nothing cannot be gated." >&2; return 1; }
    for b in $brought; do
        gate_rule_a "$b" || { echo "       (brought in by merge ${sha})" >&2; return 1; }
    done

    # the merge must be a plain merge — its tree equals what git computes when it merges the
    # two parents. This refuses a hand-edited ("evil") merge that changed content the parents never
    # had, and a hand-resolved conflicting merge, either of which could smuggle in unsigned changes
    # that no brought-in commit accounts for.
    local want got
    want="$(commit_tree "$sha")" || { echo "FAIL: could not read the tree of merge ${sha}." >&2; return 1; }
    if got="$(merge_result_tree "$p1" "$p2")"; then
        if [ "$got" != "$want" ]; then
            echo "FAIL: merge ${sha} has tree ${want}, but a clean merge of its parents yields ${got}; the merge was edited and cannot be gated." >&2
            return 1
        fi
    else
        echo "FAIL: merge ${sha} does not merge cleanly (git merge-tree reports conflicts); a hand-resolved merge is not allowed on main." >&2
        return 1
    fi
    return 0
}

# Verify the v0.0.0 bootstrap baseline: main has exactly one root commit, the v0.0.0 tag points at
# it, and it is a parentless empty owner-signed commit. scripts/next-release.sh computes every version
# from the latest v* tag and refuses to run without one, so this both anchors the 0.x line and pins the
# tag to a commit the signature gate covers.
gate_bootstrap_baseline() {
    local roots root v000 tree
    roots="$(root_commits)"
    [ -n "$roots" ] || { echo "FAIL: main has no root commit; nothing to gate." >&2; return 1; }
    if [ "$(printf '%s\n' "$roots" | grep -c .)" -ne 1 ]; then
        echo "FAIL: main has more than one root commit; the release history must be a single chain from the v0.0.0 root." >&2
        return 1
    fi
    root="$roots"
    v000="$(v000_commit)"
    if [ -z "$v000" ]; then
        echo "FAIL: the v0.0.0 baseline tag does not exist. Create it once on the empty root commit" >&2
        echo "      (see docs/releasing.md); the version computation needs it as its baseline." >&2
        return 1
    fi
    fetch_commit "$root" || { echo "FAIL: GitHub API error fetching the root commit ${root}." >&2; return 1; }
    tree="$(commit_tree "$root")" || { echo "FAIL: could not read the tree of the root commit ${root}." >&2; return 1; }
    if bootstrap_root_ok "$C_VERIFIED" "$C_AUTHOR" "$C_COMMITTER" "$C_COAUTHOR" "$C_NPARENTS" "$tree" "$v000" "$root"; then
        echo "OK: v0.0.0 points at the empty, owner-signed root commit ${root}."
        return 0
    fi
    echo "FAIL: the v0.0.0 baseline must be a parentless, empty, verified root commit signed by GitHub user ${RELEASE_OWNER_LOGIN} that the v0.0.0 tag points at (verified=${C_VERIFIED}, author=${C_AUTHOR}, committer=${C_COMMITTER}, co-authored=${C_COAUTHOR}, parents=${C_NPARENTS}, tree=${tree}, v0.0.0->${v000}, root=${root})." >&2
    return 1
}

run_gate() {
    : "${RELEASE_OWNER_LOGIN:?RELEASE_OWNER_LOGIN must be set to the release owner GitHub login}"
    gate_bootstrap_baseline || exit 1
    local shas n sha
    shas="$(mainline_commits)"
    [ -n "$shas" ] || { echo "FAIL: no commits reachable from HEAD; nothing to gate." >&2; exit 1; }
    n="$(printf '%s\n' "$shas" | grep -c .)"
    echo "Gating ${n} first-parent commit(s) on main; each merge also gates the commits it brings in."
    for sha in $shas; do
        gate_mainline_commit "$sha" || exit 1
        echo "OK: ${sha}"
    done
    echo "All commits pass the release signature gate."
}

# --- self-test (no network: fixtures replace fetch_commit / brought_in_commits) ---------------------

self_test() {
    RELEASE_OWNER_LOGIN="owner-login"
    local OWNER="owner-login" STRANGER="someone-else" fails=0

    declare -A V A C CE CO NP P2 BR TREE RTREE RCONF

    # reg SHA verified author-login committer-login coauthor nparents [second-parent]
    # The committer email is GitHub's web-flow address for a web-flow committer and a placeholder
    # otherwise. A case overrides CE[sha] to test a mismatch.
    reg() {
        V["$1"]="$2"; A["$1"]="$3"; C["$1"]="$4"; CO["$1"]="$5"; NP["$1"]="$6"; P2["$1"]="${7:-}"
        if [ "$4" = "$GITHUB_WEBFLOW_LOGIN" ]; then CE["$1"]="$GITHUB_WEBFLOW_EMAIL"; else CE["$1"]="dev@example.com"; fi
    }

    fetch_commit() {
        local sha="$1"
        [ -n "${V[$sha]+x}" ] || return 2
        C_VERIFIED="${V[$sha]}"; C_AUTHOR="${A[$sha]}"; C_COMMITTER="${C[$sha]}"
        C_COMMITTER_EMAIL="${CE[$sha]}"
        C_COAUTHOR="${CO[$sha]}"; C_NPARENTS="${NP[$sha]}"
        C_PARENT1="base"; C_PARENT2="${P2[$sha]}"
    }
    # The brought-in set is keyed by the merge's second parent (the PR tip).
    brought_in_commits() { printf '%s\n' ${BR["$2"]:-}; }

    # Tree fixtures: TREE is keyed by the merge sha (what the merge commit points at);
    # RTREE/RCONF are keyed by the second parent (the recomputed clean-merge result or a conflict).
    commit_tree() { printf '%s\n' "${TREE[$1]:-}"; }
    merge_result_tree() {
        local key="$2"
        if [ -n "${RCONF[$key]+x}" ]; then printf 'conflict\n'; return 1; fi
        printf '%s\n' "${RTREE[$key]:-}"; return 0
    }

    # expected/got: 0 = accept, 1 = reject.
    check() {  # desc expected sha
        local desc="$1" expected="$2" sha="$3" got
        if gate_mainline_commit "$sha" >/dev/null 2>&1; then got=0; else got=1; fi
        if [ "$got" -ne "$expected" ]; then
            echo "SELF-TEST FAIL: ${desc} -- expected=${expected} got=${got} [0=accept,1=reject]" >&2
            fails=1
        else
            echo "ok: ${desc}"
        fi
    }

    # ACCEPT 1: a signed direct (non-merge) commit by the owner.
    reg direct "true" "$OWNER" "$OWNER" "no" 1
    check "accept: signed direct owner commit" 0 direct

    # ACCEPT 2: a GitHub merge commit that brings in one signed owner commit (clean, matching tree).
    reg feat "true" "$OWNER" "$OWNER" "no" 1
    reg merge_ok "true" "$OWNER" "$GITHUB_WEBFLOW_LOGIN" "no" 2 feat; BR["feat"]="feat"
    RTREE["feat"]="tree-ok"; TREE["merge_ok"]="tree-ok"
    check "accept: GitHub merge of a signed owner commit" 0 merge_ok

    # ACCEPT 3: the root commit (zero parents), signed by the owner, is gated by rule (a).
    reg root "true" "$OWNER" "$OWNER" "no" 0
    check "accept: signed owner root commit" 0 root

    # REJECT 1: a rebase-merged commit (GitHub rewrites it unsigned, committer replaced).
    reg rebased "false" "$OWNER" "$STRANGER" "no" 1
    check "reject: rebase-merged commit (unsigned, committer replaced)" 1 rebased

    # REJECT 2: a merge that brings in an UNSIGNED commit.
    reg unsigned "false" "$OWNER" "$OWNER" "no" 1
    reg merge_unsigned "true" "$OWNER" "$GITHUB_WEBFLOW_LOGIN" "no" 2 unsigned; BR["unsigned"]="unsigned"
    check "reject: merge bringing in an unsigned commit" 1 merge_unsigned

    # REJECT 3: a merge that brings in a NON-OWNER commit.
    reg foreign "true" "$STRANGER" "$STRANGER" "no" 1
    reg merge_foreign "true" "$OWNER" "$GITHUB_WEBFLOW_LOGIN" "no" 2 foreign; BR["foreign"]="foreign"
    check "reject: merge bringing in a non-owner commit" 1 merge_foreign

    # REJECT 4: a merge with a NON-GITHUB committer (so not a genuine web-flow merge).
    reg clean "true" "$OWNER" "$OWNER" "no" 1
    reg merge_badcommitter "true" "$OWNER" "$STRANGER" "no" 2 clean; BR["clean"]="clean"
    check "reject: merge with a non-GitHub committer" 1 merge_badcommitter

    # REJECT 5: a merge that is itself not GitHub-verified.
    reg c5 "true" "$OWNER" "$OWNER" "no" 1
    reg merge_unverified "false" "$OWNER" "$GITHUB_WEBFLOW_LOGIN" "no" 2 c5; BR["c5"]="c5"
    check "reject: unverified merge commit" 1 merge_unverified

    # REJECT 6: a merge authored by someone other than the owner.
    reg c6 "true" "$OWNER" "$OWNER" "no" 1
    reg merge_badauthor "true" "$STRANGER" "$GITHUB_WEBFLOW_LOGIN" "no" 2 c6; BR["c6"]="c6"
    check "reject: merge authored by a non-owner" 1 merge_badauthor

    # REJECT 7: a merge bringing in a commit that carries a Co-authored-by trailer.
    reg coauthored "true" "$OWNER" "$OWNER" "yes" 1
    reg merge_coauthored "true" "$OWNER" "$GITHUB_WEBFLOW_LOGIN" "no" 2 coauthored; BR["coauthored"]="coauthored"
    check "reject: merge bringing in a co-authored commit" 1 merge_coauthored

    # REJECT 8: an octopus merge (more than two parents) is never allowed.
    reg octopus "true" "$OWNER" "$GITHUB_WEBFLOW_LOGIN" "no" 3
    check "reject: octopus merge (>2 parents)" 1 octopus

    # REJECT 9: a non-merge commit committed by someone other than the owner.
    reg badcommitter "true" "$OWNER" "$STRANGER" "no" 1
    check "reject: non-merge commit committed by a non-owner" 1 badcommitter

    # REJECT 10: an "evil" merge whose tree differs from a clean merge of its parents.
    reg feat_evil "true" "$OWNER" "$OWNER" "no" 1
    reg merge_evil "true" "$OWNER" "$GITHUB_WEBFLOW_LOGIN" "no" 2 feat_evil; BR["feat_evil"]="feat_evil"
    RTREE["feat_evil"]="tree-clean"; TREE["merge_evil"]="tree-tampered"
    check "reject: merge whose tree was edited (evil merge)" 1 merge_evil

    # REJECT 11: a hand-resolved conflicting merge (git merge-tree reports a conflict).
    reg feat_conflict "true" "$OWNER" "$OWNER" "no" 1
    reg merge_conflict "true" "$OWNER" "$GITHUB_WEBFLOW_LOGIN" "no" 2 feat_conflict; BR["feat_conflict"]="feat_conflict"
    RCONF["feat_conflict"]=1; TREE["merge_conflict"]="tree-whatever"
    check "reject: hand-resolved conflicting merge" 1 merge_conflict

    # REJECT 12: the fresh-repo baseline must still fail closed — an UNSIGNED root commit (zero
    # parents) is rejected, so a brand-new repo cannot release from an unverified root.
    reg root_unsigned "false" "$OWNER" "$OWNER" "no" 0
    check "reject: unsigned root commit" 1 root_unsigned

    # REJECT 13: a root commit authored/committed by someone other than the owner is rejected.
    reg root_foreign "true" "$STRANGER" "$STRANGER" "no" 0
    check "reject: non-owner root commit" 1 root_foreign

    # REJECT 14: a signed owner root commit that still carries a Co-authored-by trailer.
    reg root_coauthored "true" "$OWNER" "$OWNER" "yes" 0
    check "reject: root commit with a Co-authored-by trailer" 1 root_coauthored

    # REJECT 15: a commit whose email is not linked to any GitHub account has an empty login.
    reg unlinked "true" "" "" "no" 1
    check "reject: commit with no linked GitHub account (empty login)" 1 unlinked

    # REJECT 16: a merge whose committer login is web-flow but whose committer email is not GitHub's.
    reg c16 "true" "$OWNER" "$OWNER" "no" 1
    reg merge_bademail "true" "$OWNER" "$GITHUB_WEBFLOW_LOGIN" "no" 2 c16; BR["c16"]="c16"
    CE["merge_bademail"]="someone@example.com"; RTREE["c16"]="tree-16"; TREE["merge_bademail"]="tree-16"
    check "reject: web-flow login with a non-GitHub committer email" 1 merge_bademail

    # REJECT 17: an empty owner login never matches, not even a commit with an empty login.
    RELEASE_OWNER_LOGIN=""
    reg empty_owner "true" "" "" "no" 1
    check "reject: empty RELEASE_OWNER_LOGIN" 1 empty_owner
    RELEASE_OWNER_LOGIN="$OWNER"

    # --- bootstrap baseline (v0.0.0 on the empty, owner-signed root) -------------------------------
    # check_bootstrap DESC EXPECTED VERIFIED AUTHOR COMMITTER COAUTHOR NPARENTS TREE V000_TARGET ROOT
    local NONEMPTY_TREE="1111111111111111111111111111111111111111"
    check_bootstrap() {
        local desc="$1" expected="$2"; shift 2
        local got
        if bootstrap_root_ok "$@"; then got=0; else got=1; fi
        if [ "$got" -ne "$expected" ]; then
            echo "SELF-TEST FAIL: ${desc} -- expected=${expected} got=${got} [0=accept,1=reject]" >&2
            fails=1
        else
            echo "ok: ${desc}"
        fi
    }

    # BOOTSTRAP ACCEPT: an empty, owner-signed, parentless root that the v0.0.0 tag points at.
    check_bootstrap "accept: empty signed owner root tagged v0.0.0" 0 \
        "true" "$OWNER" "$OWNER" "no" 0 "$EMPTY_TREE_OID" "root1" "root1"
    # BOOTSTRAP REJECT: the root is not GitHub-verified (unsigned or an unverifiable signature).
    check_bootstrap "reject: unsigned bootstrap root" 1 \
        "false" "$OWNER" "$OWNER" "no" 0 "$EMPTY_TREE_OID" "root1" "root1"
    # BOOTSTRAP REJECT: the root carries a tree (not the empty bootstrap commit).
    check_bootstrap "reject: non-empty bootstrap root" 1 \
        "true" "$OWNER" "$OWNER" "no" 0 "$NONEMPTY_TREE" "root1" "root1"
    # BOOTSTRAP REJECT: v0.0.0 points at some other commit, not the root.
    check_bootstrap "reject: v0.0.0 tag on the wrong commit" 1 \
        "true" "$OWNER" "$OWNER" "no" 0 "$EMPTY_TREE_OID" "someother" "root1"
    # BOOTSTRAP REJECT: the root is authored by a third party, not the release owner.
    check_bootstrap "reject: third-party author on the bootstrap root" 1 \
        "true" "$STRANGER" "$STRANGER" "no" 0 "$EMPTY_TREE_OID" "root1" "root1"

    if [ "$fails" -ne 0 ]; then
        echo "gate-release-commits self-test: FAILURES above." >&2
        return 1
    fi
    echo "gate-release-commits self-test: all cases passed."
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    case "${1:-}" in
        --self-test) self_test ;;
        *) run_gate ;;
    esac
fi
