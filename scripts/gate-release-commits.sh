#!/usr/bin/env bash
# gate-release-commits.sh: the release workflow's commit gate. It checks every commit that a release
# adds since the previous release, and accepts only the shapes the maintainer's workflow produces.
#
# A release is authorized by the owner's signed v* tag (scripts/verify-release-tag.sh). This gate
# checks the commits that tag would publish. The range is
#
#   (highest vX.Y.Z tag reachable from the release commit that has a PUBLISHED GitHub release, an
#    SSH signature from a key in RELEASE_SIGNING_KEYS and a release zip with a build provenance
#    attestation from this repository's release workflow for that tag and commit, or a listed
#    pre-signing release such as v0.0.0 or v0.1.0) .. (release commit)
#
# An unsigned tag, a tag whose release failed or was never published, or a release published by hand
# outside the workflow (no attested zip) does not count as a base, so none of them lets later releases
# skip the commits behind it. The attestation is the evidence that the release workflow, and so this
# gate, ran and passed for that tag.
#
# and it walks the first-parent chain of that range. Each first-parent commit must be one of:
#
#   (a) a DIRECT non-merge commit (one parent, or the root): GitHub-verified, authored AND committed by
#       the GitHub account RELEASE_OWNER_LOGIN (the API's author.login and committer.login), with no
#       Co-authored-by trailer. Changes normally land through pull requests, so this only covers the
#       bootstrap commits and anything the owner pushed directly before the main ruleset existed.
#   (b) a GitHub MERGE commit from the "Create a merge commit" button: GitHub-verified, committed by
#       GitHub web-flow (login web-flow, email noreply@github.com), authored by RELEASE_OWNER_LOGIN,
#       exactly two parents, linked to a MERGED pull request into main whose merge commit is this
#       commit and whose head is the second parent, with every required status check of main green
#       on that head, and a tree equal to a clean merge of its parents (no hand-edited merge).
#       Every commit the merge brings in (first parent ... second parent) must be GitHub-verified.
#       Any signer is fine: a contributor, a coding agent or the owner. Review of the pull request
#       and the owner's signed tag are what authorize the change, not commit authorship.
#
# Required checks come from the rules that apply to main today (GET /repos/{repo}/rules/branches/main).
# Every report of a required check on the PR head counts: check runs (only the pinned app's when the
# rule sets an integration_id) and, for a check with no pinned app, commit statuses. It passes only if
# at least one report passed and none failed or is pending. The gate fails closed when main has no
# required checks.
#
# Identity is matched by GitHub login, never by email address, and no email is printed. GitHub links a
# commit to an account only through an email address verified on that account. The release workflow
# passes github.repository_owner as RELEASE_OWNER_LOGIN.
#
# Verification uses the GitHub API commit.verification.verified field, never local gpg. That is what
# makes a rebase-merged commit (rewritten unsigned, committer replaced) and an unsigned brought-in
# commit fail.
#
# Bootstrap baseline. The repository starts with a parentless, empty, owner-signed root commit tagged
# v0.0.0. On every run the gate also checks that the history has exactly one root commit, that v0.0.0
# points at it, and that it is parentless, has the empty tree and passes rule (a). The previous release
# tag must sit on the release commit's first-parent chain, so a tag on a side branch cannot shrink the
# range.
#
# Usage:
#   ./scripts/gate-release-commits.sh              gate the release (git + the GitHub API)
#   ./scripts/gate-release-commits.sh --self-test  run the embedded accept/reject table (no network)
#   ./scripts/gate-release-commits.sh --previous-tag  print the base tag (the previous release) only
#
# A dry run (RELEASE_TAG empty) whose range is empty passes with "Nothing to release". A tag release
# with an empty range fails. When GITHUB_OUTPUT is set, the gate writes base_tag=<previous release>,
# which the release workflow passes to scripts/next-release.sh as NOTES_BASE for the release notes.
#
# Env (real run):
#   RELEASE_OWNER_LOGIN  required, the owner's GitHub login
#   GITHUB_REPOSITORY    owner/repo, plus GITHUB_TOKEN (or GH_TOKEN) for gh api. The token needs
#                        contents: read, pull-requests: read and checks: read.
#   RELEASE_COMMIT       the commit to release (default HEAD)
#   RELEASE_TAG          the tag being released, if any. It is never used as the previous tag.
#   RELEASE_SIGNING_KEYS the trusted SSH public keys, used to check that an earlier tag is signed
#   The token also needs attestations: read for gh attestation verify on an earlier release's zip.
#
# Refs (official):
#   GitHub Docs, About merge methods on GitHub:
#     https://docs.github.com/en/pull-requests/collaborating-with-pull-requests/incorporating-changes-from-a-pull-request/about-merge-methods-on-github
#   GitHub Docs, About commit signature verification:
#     https://docs.github.com/en/authentication/managing-commit-signature-verification/about-commit-signature-verification
#   GitHub REST API, rules for a branch, pull requests for a commit, check runs for a ref:
#     https://docs.github.com/en/rest/repos/rules#get-rules-for-a-branch
#     https://docs.github.com/en/rest/commits/commits#list-pull-requests-associated-with-a-commit
#     https://docs.github.com/en/rest/checks/runs#list-check-runs-for-a-git-reference
#   GitHub CLI manual, gh attestation verify, and REST API, list attestations (attestations: read):
#     https://cli.github.com/manual/gh_attestation_verify
#     https://docs.github.com/en/rest/repos/attestations#list-attestations
set -euo pipefail

# GitHub's web-flow identity: every commit the web UI creates (including a "Create a merge commit"
# merge) is committed by "GitHub <noreply@github.com>" and signed by GitHub's web-flow key, so a
# genuine merge reports verified=true with this committer.
readonly GITHUB_WEBFLOW_EMAIL="noreply@github.com"
readonly GITHUB_WEBFLOW_LOGIN="web-flow"
# The branch releases come from.
readonly RELEASE_BRANCH="main"

# The well-known empty git tree object (git hash-object -t tree /dev/null on a SHA-1 repo).
readonly EMPTY_TREE_OID="4b825dc642cb6eb9a060e54bf8d69288fbee4904"

# Releases cut before signed release tags existed. They may serve as the gate's base without a
# signature. Never add a tag here that was created after signed tags were introduced.
readonly LEGACY_RELEASE_TAGS=" v0.0.0 v0.1.0 "

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR

is_legacy_release_tag() {
    [[ "$LEGACY_RELEASE_TAGS" == *" $1 "* ]]
}

is_valid_release_version() {
    [[ "$1" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]
}

# --- pure decisions (operate only on already-fetched fields, no I/O, so the self-test drives them) --

# rule (a): a direct non-merge commit must be verified, owner-authored-and-committed, no Co-authored-by.
#   $1 verified(true/false)  $2 author-login  $3 committer-login  $4 has-coauthor(yes/no)
# An empty login (the commit email is not linked to any GitHub account) never matches.
rule_a_ok() {
    [ -n "$RELEASE_OWNER_LOGIN" ] \
        && [ "$1" = "true" ] \
        && [ "$2" = "$RELEASE_OWNER_LOGIN" ] \
        && [ "$3" = "$RELEASE_OWNER_LOGIN" ] \
        && [ "$4" = "no" ]
}

# brought-in rule: a commit a merged pull request brings in only has to be GitHub-verified.
#   $1 verified(true/false)
brought_in_ok() {
    [ "$1" = "true" ]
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
# exactly two parents.
#   $1 verified(true/false)  $2 author-login  $3 committer-login  $4 parent-count  $5 committer-email
merge_envelope_ok() {
    [ -n "$RELEASE_OWNER_LOGIN" ] \
        && [ "$1" = "true" ] \
        && [ "$3" = "$GITHUB_WEBFLOW_LOGIN" ] \
        && [ "$5" = "$GITHUB_WEBFLOW_EMAIL" ] \
        && [ "$2" = "$RELEASE_OWNER_LOGIN" ] \
        && [ "$4" = "2" ]
}

# the pull request behind a merge: merged, into main, merge commit is this commit, head is parent 2.
#   $1 merged_at (empty if not merged)  $2 base ref  $3 PR merge_commit_sha  $4 PR head sha
#   $5 merge sha  $6 second parent
pr_link_ok() {
    [ -n "$1" ] && [ "$1" != "null" ] \
        && [ "$2" = "$RELEASE_BRANCH" ] \
        && [ -n "$3" ] && [ "$3" = "$5" ] \
        && [ -n "$4" ] && [ "$4" = "$6" ]
}

# required_check_ok CTX INTEG RUNS STATUSES: one required check passed on a pull request head.
#   RUNS     lines "name<TAB>conclusion<TAB>app id" (latest check runs)
#   STATUSES lines "context<TAB>state" (latest commit status per context)
# Every report with that name counts. A check run counts when it concluded success, neutral or
# skipped (GitHub's own rule for required checks). When the rule pins an app (INTEG), only that app's
# runs count. When it does not, commit statuses with that context count too, and success is their
# only passing state. The check passes only if at least one report passed and none failed or is still
# pending, so one passing reporter can never hide a failing one.
required_check_ok() {
    local ctx="$1" integ="$2" runs="$3" statuses="$4" passed=0 bad=0 name concl app state
    while IFS=$'\t' read -r name concl app; do
        [ "$name" = "$ctx" ] || continue
        if [ -n "$integ" ] && [ "$app" != "$integ" ]; then continue; fi
        case "$concl" in success|neutral|skipped) passed=1 ;; *) bad=1 ;; esac
    done <<<"$runs"
    if [ -z "$integ" ]; then
        while IFS=$'\t' read -r name state; do
            [ "$name" = "$ctx" ] || continue
            if [ "$state" = "success" ]; then passed=1; else bad=1; fi
        done <<<"$statuses"
    fi
    [ "$passed" -eq 1 ] && [ "$bad" -eq 0 ]
}

# --- data access (default: real git + GitHub API, the self-test overrides these with fixtures) -----

# fetch_commit SHA sets C_VERIFIED C_AUTHOR C_COMMITTER C_COMMITTER_EMAIL C_COAUTHOR C_NPARENTS
# C_PARENT1 C_PARENT2. C_AUTHOR and C_COMMITTER are GitHub logins (empty when the commit email is not
# linked to an account). C_COMMITTER_EMAIL is only compared with GitHub's web-flow address, never
# printed. Returns non-zero on an API error so callers can fail closed.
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

# fetch_pr MERGE_SHA sets PR_NUMBER PR_MERGED_AT PR_BASE PR_MERGE_SHA PR_HEAD for the pull request
# whose merge commit is MERGE_SHA (empty fields when there is none). Non-zero on an API error.
fetch_pr() {
    local sha="$1" row
    row="$(gh api "repos/${GITHUB_REPOSITORY}/commits/${sha}/pulls" \
        --jq "[.[] | select(.merge_commit_sha == \"${sha}\")] | (first // {}) | [(.number // \"\" | tostring), (.merged_at // \"\"), (.base.ref // \"\"), (.merge_commit_sha // \"\"), (.head.sha // \"\")] | @tsv")" || return 2
    PR_NUMBER=""; PR_MERGED_AT=""; PR_BASE=""; PR_MERGE_SHA=""; PR_HEAD=""
    IFS=$'\t' read -r PR_NUMBER PR_MERGED_AT PR_BASE PR_MERGE_SHA PR_HEAD <<<"$row" || true
}

# required_checks prints one "context<TAB>integration_id" line per required status check on main
# (integration_id empty when the rule does not pin an app). Non-zero on an API error.
required_checks() {
    gh api "repos/${GITHUB_REPOSITORY}/rules/branches/${RELEASE_BRANCH}" \
        --jq '.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[] | [.context, ((.integration_id // "") | tostring)] | @tsv'
}

# check_runs HEAD prints "name<TAB>conclusion<TAB>app id" for the latest check runs on HEAD.
check_runs() {
    gh api --paginate "repos/${GITHUB_REPOSITORY}/commits/${1}/check-runs?filter=latest&per_page=100" \
        --jq '.check_runs[] | [.name, (.conclusion // "pending"), (.app.id | tostring)] | @tsv'
}

# commit_statuses HEAD prints "context<TAB>state" for the latest commit status of each context.
commit_statuses() {
    gh api "repos/${GITHUB_REPOSITORY}/commits/${1}/status" --jq '.statuses[] | [.context, .state] | @tsv'
}

# brought_in_commits PARENT1 PARENT2: SHAs a merge brings in (first-parent...second-parent), the PR
# branch's commits. GitHub's three-dot compare lists exactly base..head from their merge base.
brought_in_commits() {
    gh api --paginate "repos/${GITHUB_REPOSITORY}/compare/${1}...${2}" --jq '.commits[].sha'
}

# mainline_commits BASE REL: the first-parent chain BASE..REL.
mainline_commits() {
    git rev-list --first-parent "${1}..${2}"
}

commit_tree() {
    git rev-parse "${1}^{tree}"
}

# root_commits REL: every parentless commit reachable from REL. A healthy bootstrap has exactly one.
root_commits() {
    git rev-list --max-parents=0 "$1"
}

# v000_commit: the commit the v0.0.0 tag resolves to (annotated or lightweight), or empty if absent.
v000_commit() {
    git rev-list -n 1 v0.0.0 2>/dev/null || true
}

# candidate_tags REL: strict vX.Y.Z tags reachable from REL, highest first, never RELEASE_TAG itself.
candidate_tags() {
    local t
    git tag --merged "$1" --list 'v*' | while IFS= read -r t; do
        [ "$t" = "${RELEASE_TAG:-}" ] && continue
        if is_valid_release_version "${t#v}"; then printf '%s\n' "$t"; fi
    done | sort -rV
}

# release_published TAG: TAG has a published (non-draft) GitHub release. A draft is not linked to its
# tag, so the API answers 404 for it. Any API error counts as "not published", which only moves the
# base further back and makes the gate check more commits, never fewer.
release_published() {
    local draft
    draft="$(gh api "repos/${GITHUB_REPOSITORY}/releases/tags/$1" --jq '.draft' 2>/dev/null)" || return 1
    [ "$draft" = "false" ]
}

# tag_signed_ok TAG: TAG carries an SSH signature from a key in RELEASE_SIGNING_KEYS
# (scripts/verify-release-tag.sh --signature-only). A missing variable or any error counts as "not
# signed", which again only moves the base further back.
tag_signed_ok() {
    RELEASE_SIGNING_KEYS="${RELEASE_SIGNING_KEYS:-}" "${SCRIPT_DIR}/verify-release-tag.sh" --signature-only "$1" >/dev/null 2>&1
}

# release_attested TAG: the published release of TAG has its zip asset, and gh attestation verify
# accepts that zip as built by this repository's release workflow from refs/tags/TAG at the commit
# TAG points to. The zip is downloaded into a temporary directory that is always removed. A missing
# asset, a failed download or a failed verification counts as "not attested", which only moves the
# base further back.
release_attested() {
    local tag="$1" zip commit dir rc=0
    zip="credsd-app-${tag}-macos-arm64.zip"
    commit="$(git rev-list -n 1 "$tag" 2>/dev/null)" || return 1
    [ -n "$commit" ] || return 1
    dir="$(mktemp -d)" || return 1
    if gh release download "$tag" --repo "$GITHUB_REPOSITORY" --pattern "$zip" --dir "$dir" >/dev/null 2>&1 &&
        [ -f "${dir}/${zip}" ] &&
        gh attestation verify "${dir}/${zip}" --repo "$GITHUB_REPOSITORY" \
            --source-ref "refs/tags/${tag}" --source-digest "$commit" \
            --signer-workflow "${GITHUB_REPOSITORY}/.github/workflows/release.yml" \
            --deny-self-hosted-runners >/dev/null 2>&1; then
        rc=0
    else
        rc=1
    fi
    rm -rf "$dir"
    return "$rc"
}

# previous_tag REL: the base of the release range, the highest candidate tag that is either
#   - one of LEGACY_RELEASE_TAGS: the v0.0.0 bootstrap tag, or a release cut before signed tags existed
#     (it must still have a published release, except v0.0.0), or
#   - a tag with a published release, an SSH signature from a key in RELEASE_SIGNING_KEYS AND an
#     attested release zip (release_attested).
# A published release alone proves nothing: anyone with write access can publish one by API, even for
# an owner-signed tag that failed this gate. Only the release workflow can produce the attestation. So
# an unsigned tag, a signed tag whose release failed or was never published, and a hand-published
# release are skipped, and the commits behind them are still checked.
previous_tag() {
    local t
    while IFS= read -r t; do
        [ -n "$t" ] || continue
        if [ "$t" = "v0.0.0" ]; then
            printf '%s\n' "$t"; return 0
        fi
        if is_legacy_release_tag "$t"; then
            if release_published "$t"; then printf '%s\n' "$t"; return 0; fi
            continue
        fi
        if release_published "$t" && tag_signed_ok "$t" && release_attested "$t"; then
            printf '%s\n' "$t"; return 0
        fi
    done < <(candidate_tags "$1")
}

# on_first_parent COMMIT REL: COMMIT is REL or one of REL's first-parent ancestors.
on_first_parent() {
    local list
    list="$(git rev-list --first-parent "$2")" || return 1
    grep -qx "$1" <<<"$list"
}

# merge_result_tree P1 P2: the tree git merge-tree --write-tree produces for merging P2 into P1.
# Exit 0 on a clean merge (stdout's first line is the tree oid), non-zero when the merge conflicts.
merge_result_tree() {
    local out rc
    out="$(git merge-tree --write-tree "$1" "$2" 2>/dev/null)" && rc=0 || rc=$?
    printf '%s\n' "$out" | head -n1
    return "$rc"
}

# --- gating -----------------------------------------------------------------------------------------

gate_rule_a() {
    local sha="$1"
    fetch_commit "$sha" || { echo "FAIL: GitHub API error fetching commit ${sha}." >&2; return 1; }
    if rule_a_ok "$C_VERIFIED" "$C_AUTHOR" "$C_COMMITTER" "$C_COAUTHOR"; then
        return 0
    fi
    echo "FAIL: direct commit ${sha} on ${RELEASE_BRANCH} must be a verified signed commit authored and committed by GitHub user ${RELEASE_OWNER_LOGIN} with no Co-authored-by trailer (verified=${C_VERIFIED}, author=${C_AUTHOR}, committer=${C_COMMITTER}, co-authored=${C_COAUTHOR}). Land changes through a pull request." >&2
    return 1
}

gate_brought_in() {
    local sha="$1"
    fetch_commit "$sha" || { echo "FAIL: GitHub API error fetching commit ${sha}." >&2; return 1; }
    if brought_in_ok "$C_VERIFIED"; then
        return 0
    fi
    echo "FAIL: ${sha} is not GitHub-verified (verified=${C_VERIFIED}). Every commit a pull request brings in must carry a signature GitHub verifies." >&2
    return 1
}

# gate_required_checks HEAD: every required check of main passed on the PR head.
gate_required_checks() {
    local head="$1" req runs statuses ctx integ
    req="$(required_checks)" || { echo "FAIL: could not read the required status checks of ${RELEASE_BRANCH}." >&2; return 1; }
    [ -n "$req" ] || { echo "FAIL: ${RELEASE_BRANCH} has no required status checks, so a merged pull request cannot be shown green. Restore the required checks in the ${RELEASE_BRANCH} ruleset." >&2; return 1; }
    runs="$(check_runs "$head")" || { echo "FAIL: could not list the check runs on ${head}." >&2; return 1; }
    statuses="$(commit_statuses "$head")" || { echo "FAIL: could not read the commit statuses on ${head}." >&2; return 1; }
    while IFS=$'\t' read -r ctx integ; do
        [ -n "$ctx" ] || continue
        if ! required_check_ok "$ctx" "$integ" "$runs" "$statuses"; then
            echo "FAIL: required check '${ctx}' did not pass on pull request head ${head} (a report failed, is pending, or none passed)." >&2
            return 1
        fi
    done <<<"$req"
    return 0
}

# Gate one first-parent commit: a non-merge by rule (a), a two-parent GitHub merge by rule (b).
gate_mainline_commit() {
    local sha="$1"
    fetch_commit "$sha" || { echo "FAIL: GitHub API error fetching commit ${sha}." >&2; return 1; }

    if [ "${C_NPARENTS}" -le 1 ]; then
        gate_rule_a "$sha"
        return
    fi

    if [ "${C_NPARENTS}" -ne 2 ]; then
        echo "FAIL: ${sha} has ${C_NPARENTS} parents. Only a two-parent GitHub merge commit is allowed on ${RELEASE_BRANCH}." >&2
        return 1
    fi

    if ! merge_envelope_ok "$C_VERIFIED" "$C_AUTHOR" "$C_COMMITTER" "$C_NPARENTS" "$C_COMMITTER_EMAIL"; then
        local webflow="no"
        [ "$C_COMMITTER_EMAIL" = "$GITHUB_WEBFLOW_EMAIL" ] && webflow="yes"
        echo "FAIL: merge ${sha} must be GitHub-verified, committed by GitHub web-flow, authored by GitHub user ${RELEASE_OWNER_LOGIN}, with exactly two parents (verified=${C_VERIFIED}, author=${C_AUTHOR}, committer=${C_COMMITTER}, web-flow-email=${webflow}, parents=${C_NPARENTS})." >&2
        return 1
    fi

    local p1="$C_PARENT1" p2="$C_PARENT2" brought b
    fetch_pr "$sha" || { echo "FAIL: GitHub API error listing the pull request for merge ${sha}." >&2; return 1; }
    if ! pr_link_ok "$PR_MERGED_AT" "$PR_BASE" "$PR_MERGE_SHA" "$PR_HEAD" "$sha" "$p2"; then
        echo "FAIL: merge ${sha} is not the merge commit of a merged pull request into ${RELEASE_BRANCH} whose head is its second parent (pr=${PR_NUMBER:-none}, base=${PR_BASE:-none}, head=${PR_HEAD:-none})." >&2
        return 1
    fi
    gate_required_checks "$PR_HEAD" || { echo "       (pull request #${PR_NUMBER}, merge ${sha})" >&2; return 1; }

    brought="$(brought_in_commits "$p1" "$p2")" \
        || { echo "FAIL: could not list the commits brought in by merge ${sha}." >&2; return 1; }
    [ -n "$brought" ] \
        || { echo "FAIL: merge ${sha} brings in no commits, and a merge that adds nothing cannot be gated." >&2; return 1; }
    for b in $brought; do
        gate_brought_in "$b" || { echo "       (brought in by merge ${sha}, pull request #${PR_NUMBER})" >&2; return 1; }
    done

    # The merge must be a plain merge: its tree equals what git computes when it merges the two
    # parents. This refuses a hand-edited ("evil") merge and a hand-resolved conflicting merge, either
    # of which could smuggle in changes that no reviewed commit accounts for.
    local want got
    want="$(commit_tree "$sha")" || { echo "FAIL: could not read the tree of merge ${sha}." >&2; return 1; }
    if got="$(merge_result_tree "$p1" "$p2")"; then
        if [ "$got" != "$want" ]; then
            echo "FAIL: merge ${sha} has tree ${want}, but a clean merge of its parents yields ${got}. The merge was edited and cannot be gated." >&2
            return 1
        fi
    else
        echo "FAIL: merge ${sha} does not merge cleanly (git merge-tree reports conflicts). A hand-resolved merge is not allowed on ${RELEASE_BRANCH}." >&2
        return 1
    fi
    return 0
}

# Verify the v0.0.0 bootstrap baseline.
gate_bootstrap_baseline() {
    local rel="$1" roots root v000 tree
    roots="$(root_commits "$rel")"
    [ -n "$roots" ] || { echo "FAIL: the release commit has no root commit, so there is nothing to gate." >&2; return 1; }
    if [ "$(printf '%s\n' "$roots" | grep -c .)" -ne 1 ]; then
        echo "FAIL: the release history has more than one root commit. It must be a single chain from the v0.0.0 root." >&2
        return 1
    fi
    root="$roots"
    v000="$(v000_commit)"
    if [ -z "$v000" ]; then
        echo "FAIL: the v0.0.0 baseline tag does not exist. Create it once on the empty root commit" >&2
        echo "      (see docs/releasing.md). The version computation needs it as its baseline." >&2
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

# release_range_base REL prints the commit the previous release tag points at. It fails when there is
# no previous tag or when that tag is not on REL's first-parent chain.
release_range_base() {
    local prev
    prev="$(previous_tag "$1")"
    range_base_for_tag "$1" "$prev"
}

# range_base_for_tag REL PREV prints the commit PREV points at, after checking that PREV is set and on
# REL's first-parent chain.
range_base_for_tag() {
    local rel="$1" prev="$2" base
    [ -n "$prev" ] || { echo "FAIL: no previous vX.Y.Z tag is reachable from ${rel}. The v0.0.0 baseline tag is missing." >&2; return 1; }
    base="$(git rev-list -n 1 "$prev")" || { echo "FAIL: could not resolve ${prev}." >&2; return 1; }
    if ! on_first_parent "$base" "$rel"; then
        echo "FAIL: the previous release tag ${prev} is not on the first-parent chain of ${rel}. A release must follow the previous one on ${RELEASE_BRANCH}." >&2
        return 1
    fi
    echo "Previous release: ${prev} (${base})." >&2
    printf '%s\n' "$base"
}

# write_base_output PREV: when GITHUB_OUTPUT is set, record base_tag=PREV. The release workflow builds
# the release notes from this tag, so the notes cover every commit since the last release that was
# really published, not since a burned tag.
write_base_output() {
    if [ -n "${GITHUB_OUTPUT:-}" ]; then printf 'base_tag=%s\n' "$1" >>"$GITHUB_OUTPUT"; fi
}

run_gate() {
    : "${RELEASE_OWNER_LOGIN:?RELEASE_OWNER_LOGIN must be set to the release owner GitHub login}"
    local rel prev base shas n sha
    rel="$(git rev-parse --verify "${RELEASE_COMMIT:-HEAD}^{commit}")" \
        || { echo "FAIL: cannot resolve the release commit ${RELEASE_COMMIT:-HEAD}." >&2; exit 1; }
    gate_bootstrap_baseline "$rel" || exit 1
    prev="$(previous_tag "$rel")"
    base="$(range_base_for_tag "$rel" "$prev")" || exit 1
    shas="$(mainline_commits "$base" "$rel")"
    if [ -z "$shas" ]; then
        # An empty range is fine for a dry run (no tag is being released): the previous release is the
        # commit itself, so there is nothing to release. A tag release with nothing new is rejected.
        if [ -z "${RELEASE_TAG:-}" ]; then
            echo "Nothing to release: no commits since the previous release ${prev}. Dry run passes."
            write_base_output "$prev"
            exit 0
        fi
        echo "FAIL: no commits since the previous release ${prev}, so ${RELEASE_TAG} has nothing to release." >&2
        exit 1
    fi
    n="$(printf '%s\n' "$shas" | grep -c .)"
    echo "Gating ${n} first-parent commit(s) since the previous release. Each merge also gates its pull request and the commits it brings in."
    for sha in $shas; do
        gate_mainline_commit "$sha" || exit 1
        echo "OK: ${sha}"
    done
    echo "All commits since the previous release pass the release gate."
    write_base_output "$prev"
}

# --- self-test (no network: fixtures replace the GitHub API and git calls) -------------------------

self_test() {
    RELEASE_OWNER_LOGIN="owner-login"
    local OWNER="owner-login" STRANGER="someone-else" AGENT="agent-bot" fails=0
    local ACTIONS_APP="15368" OTHER_APP="99999"

    declare -A V A C CE CO NP P2 BR TREE RTREE RCONF PRM PRB PRS PRH RUNS STAT
    local REQ

    # reg SHA verified author-login committer-login coauthor nparents [second-parent]
    reg() {
        V["$1"]="$2"; A["$1"]="$3"; C["$1"]="$4"; CO["$1"]="$5"; NP["$1"]="$6"; P2["$1"]="${7:-}"
        if [ "$4" = "$GITHUB_WEBFLOW_LOGIN" ]; then CE["$1"]="$GITHUB_WEBFLOW_EMAIL"; else CE["$1"]="dev@example.com"; fi
    }
    green() { printf 'Linux\tsuccess\t%s\nmacOS\tsuccess\t%s\nPR title\tsuccess\t%s' "$ACTIONS_APP" "$ACTIONS_APP" "$ACTIONS_APP"; }
    # merge MERGE_SHA HEAD_SHA: a well-formed merge of HEAD with its merged PR, a clean tree and green
    # required checks. Each case then breaks one thing.
    merge() {
        reg "$1" "true" "$OWNER" "$GITHUB_WEBFLOW_LOGIN" "no" 2 "$2"
        PRM["$1"]="2026-01-02T00:00:00Z"; PRB["$1"]="main"; PRS["$1"]="$1"; PRH["$1"]="$2"
        RTREE["$2"]="tree-$1"; TREE["$1"]="tree-$1"
        RUNS["$2"]="$(green)"
    }

    fetch_commit() {
        local sha="$1"
        [ -n "${V[$sha]+x}" ] || return 2
        C_VERIFIED="${V[$sha]}"; C_AUTHOR="${A[$sha]}"; C_COMMITTER="${C[$sha]}"
        C_COMMITTER_EMAIL="${CE[$sha]}"
        C_COAUTHOR="${CO[$sha]}"; C_NPARENTS="${NP[$sha]}"
        C_PARENT1="base"; C_PARENT2="${P2[$sha]}"
    }
    fetch_pr() {
        PR_NUMBER=""; PR_MERGED_AT="${PRM[$1]:-}"; PR_BASE="${PRB[$1]:-}"; PR_MERGE_SHA="${PRS[$1]:-}"; PR_HEAD="${PRH[$1]:-}"
        [ -z "$PR_MERGE_SHA" ] || PR_NUMBER="7"
    }
    required_checks() { printf '%s\n' "$REQ"; }
    check_runs() { printf '%s\n' "${RUNS[$1]:-}"; }
    commit_statuses() { printf '%s\n' "${STAT[$1]:-}"; }
    # shellcheck disable=SC2086 # the fixture is a space-separated list, split on purpose
    brought_in_commits() { printf '%s\n' ${BR["$2"]:-}; }
    commit_tree() { printf '%s\n' "${TREE[$1]:-}"; }
    merge_result_tree() {
        local key="$2"
        if [ -n "${RCONF[$key]+x}" ]; then printf 'conflict\n'; return 1; fi
        printf '%s\n' "${RTREE[$key]:-}"; return 0
    }

    REQ="$(printf 'Linux\t%s\nmacOS\t%s\nPR title\t' "$ACTIONS_APP" "$ACTIONS_APP")"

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

    # --- direct (non-merge) commits on the first-parent chain: the strict owner rule ---------------
    reg direct "true" "$OWNER" "$OWNER" "no" 1
    check "accept: signed direct owner commit" 0 direct
    reg root "true" "$OWNER" "$OWNER" "no" 0
    check "accept: signed owner root commit" 0 root
    reg rebased "false" "$OWNER" "$STRANGER" "no" 1
    check "reject: rebase-merged commit (unsigned, committer replaced)" 1 rebased
    reg badcommitter "true" "$OWNER" "$STRANGER" "no" 1
    check "reject: direct commit committed by a non-owner" 1 badcommitter
    reg direct_agent "true" "$AGENT" "$AGENT" "no" 1
    check "reject: verified direct commit by a non-owner (pushed straight to main)" 1 direct_agent
    reg direct_coauthored "true" "$OWNER" "$OWNER" "yes" 1
    check "reject: direct owner commit with a Co-authored-by trailer" 1 direct_coauthored
    reg root_unsigned "false" "$OWNER" "$OWNER" "no" 0
    check "reject: unsigned root commit" 1 root_unsigned
    reg root_foreign "true" "$STRANGER" "$STRANGER" "no" 0
    check "reject: non-owner root commit" 1 root_foreign
    reg root_coauthored "true" "$OWNER" "$OWNER" "yes" 0
    check "reject: root commit with a Co-authored-by trailer" 1 root_coauthored
    reg unlinked "true" "" "" "no" 1
    check "reject: direct commit with no linked GitHub account (empty login)" 1 unlinked

    # --- merges: what a pull request may bring in ---------------------------------------------------
    reg feat "true" "$OWNER" "$OWNER" "no" 1; merge merge_ok feat; BR["feat"]="feat"
    check "accept: merge of a signed owner commit" 0 merge_ok
    reg agentc "true" "$AGENT" "$AGENT" "yes" 1; merge merge_agent agentc; BR["agentc"]="agentc"
    check "accept: merge of a verified agent commit with a Co-authored-by trailer" 0 merge_agent
    reg foreign "true" "$STRANGER" "$STRANGER" "no" 1; merge merge_foreign foreign; BR["foreign"]="foreign"
    check "accept: merge of a verified contributor commit" 0 merge_foreign
    reg mixa "true" "$OWNER" "$OWNER" "no" 1; reg mixb "true" "$AGENT" "$AGENT" "yes" 1
    merge merge_mixed mixb; BR["mixb"]="mixa mixb"
    check "accept: merge of owner and agent commits, all verified" 0 merge_mixed
    reg unsigned "false" "$OWNER" "$OWNER" "no" 1; merge merge_unsigned unsigned; BR["unsigned"]="unsigned"
    check "reject: merge bringing in an unsigned commit" 1 merge_unsigned
    reg mixc "true" "$OWNER" "$OWNER" "no" 1; reg mixd "false" "$AGENT" "$AGENT" "no" 1
    merge merge_mixbad mixd; BR["mixd"]="mixc mixd"
    check "reject: merge bringing in one unverified commit among verified ones" 1 merge_mixbad
    reg empty_pr "true" "$OWNER" "$OWNER" "no" 1; merge merge_empty empty_pr; BR["empty_pr"]=""
    check "reject: merge that brings in no commits" 1 merge_empty

    # --- merges: the merge commit itself --------------------------------------------------------------
    reg clean "true" "$OWNER" "$OWNER" "no" 1; merge merge_badcommitter clean; BR["clean"]="clean"
    C["merge_badcommitter"]="$STRANGER"; CE["merge_badcommitter"]="dev@example.com"
    check "reject: merge with a non-GitHub committer" 1 merge_badcommitter
    reg c5 "true" "$OWNER" "$OWNER" "no" 1; merge merge_unverified c5; BR["c5"]="c5"; V["merge_unverified"]="false"
    check "reject: unverified merge commit" 1 merge_unverified
    reg c6 "true" "$OWNER" "$OWNER" "no" 1; merge merge_badauthor c6; BR["c6"]="c6"; A["merge_badauthor"]="$STRANGER"
    check "reject: merge authored by a non-owner" 1 merge_badauthor
    reg octopus "true" "$OWNER" "$GITHUB_WEBFLOW_LOGIN" "no" 3
    check "reject: octopus merge (>2 parents)" 1 octopus
    reg c16 "true" "$OWNER" "$OWNER" "no" 1; merge merge_bademail c16; BR["c16"]="c16"; CE["merge_bademail"]="someone@example.com"
    check "reject: web-flow login with a non-GitHub committer email" 1 merge_bademail
    reg feat_evil "true" "$OWNER" "$OWNER" "no" 1; merge merge_evil feat_evil; BR["feat_evil"]="feat_evil"; TREE["merge_evil"]="tree-tampered"
    check "reject: merge whose tree was edited (evil merge)" 1 merge_evil
    reg feat_conflict "true" "$OWNER" "$OWNER" "no" 1; merge merge_conflict feat_conflict; BR["feat_conflict"]="feat_conflict"; RCONF["feat_conflict"]=1
    check "reject: hand-resolved conflicting merge" 1 merge_conflict

    # --- merges: the linked pull request ------------------------------------------------------------
    reg p1 "true" "$OWNER" "$OWNER" "no" 1; merge merge_nopr p1; BR["p1"]="p1"; PRS["merge_nopr"]=""; PRM["merge_nopr"]=""; PRH["merge_nopr"]=""
    check "reject: merge with no linked pull request" 1 merge_nopr
    reg p2 "true" "$OWNER" "$OWNER" "no" 1; merge merge_unmerged p2; BR["p2"]="p2"; PRM["merge_unmerged"]=""
    check "reject: pull request that is not merged" 1 merge_unmerged
    reg p3 "true" "$OWNER" "$OWNER" "no" 1; merge merge_otherbase p3; BR["p3"]="p3"; PRB["merge_otherbase"]="develop"
    check "reject: pull request merged into another branch" 1 merge_otherbase
    reg p4 "true" "$OWNER" "$OWNER" "no" 1; merge merge_othersha p4; BR["p4"]="p4"; PRS["merge_othersha"]="somethingelse"
    check "reject: pull request whose merge commit is a different commit" 1 merge_othersha
    reg p5 "true" "$OWNER" "$OWNER" "no" 1; merge merge_otherhead p5; BR["p5"]="p5"; PRH["merge_otherhead"]="notparent2"
    check "reject: pull request head is not the merge's second parent" 1 merge_otherhead

    # --- merges: required checks on the pull request head -------------------------------------------
    reg k1 "true" "$OWNER" "$OWNER" "no" 1; merge merge_failcheck k1; BR["k1"]="k1"
    RUNS["k1"]="$(printf 'Linux\tfailure\t%s\nmacOS\tsuccess\t%s\nPR title\tsuccess\t%s' "$ACTIONS_APP" "$ACTIONS_APP" "$ACTIONS_APP")"
    check "reject: a required check failed on the pull request head" 1 merge_failcheck
    reg k2 "true" "$OWNER" "$OWNER" "no" 1; merge merge_missing k2; BR["k2"]="k2"
    RUNS["k2"]="$(printf 'Linux\tsuccess\t%s\nPR title\tsuccess\t%s' "$ACTIONS_APP" "$ACTIONS_APP")"
    check "reject: a required check never ran on the pull request head" 1 merge_missing
    reg k3 "true" "$OWNER" "$OWNER" "no" 1; merge merge_wrongapp k3; BR["k3"]="k3"
    RUNS["k3"]="$(printf 'Linux\tsuccess\t%s\nmacOS\tsuccess\t%s\nPR title\tsuccess\t%s' "$OTHER_APP" "$ACTIONS_APP" "$ACTIONS_APP")"
    check "reject: a pinned required check reported by a different app" 1 merge_wrongapp
    reg k4 "true" "$OWNER" "$OWNER" "no" 1; merge merge_pending k4; BR["k4"]="k4"
    RUNS["k4"]="$(printf 'Linux\tsuccess\t%s\nmacOS\tpending\t%s\nPR title\tsuccess\t%s' "$ACTIONS_APP" "$ACTIONS_APP" "$ACTIONS_APP")"
    check "reject: a required check still pending on the pull request head" 1 merge_pending
    reg k5 "true" "$OWNER" "$OWNER" "no" 1; merge merge_status k5; BR["k5"]="k5"
    RUNS["k5"]="$(printf 'Linux\tsuccess\t%s\nmacOS\tsuccess\t%s' "$ACTIONS_APP" "$ACTIONS_APP")"; STAT["k5"]="$(printf 'PR title\tsuccess')"
    check "accept: an unpinned required check satisfied by a commit status" 0 merge_status
    reg k6 "true" "$OWNER" "$OWNER" "no" 1; merge merge_skipped k6; BR["k6"]="k6"
    RUNS["k6"]="$(printf 'Linux\tsuccess\t%s\nmacOS\tskipped\t%s\nPR title\tsuccess\t%s' "$ACTIONS_APP" "$ACTIONS_APP" "$ACTIONS_APP")"
    check "accept: a skipped required check counts as passing" 0 merge_skipped
    reg k7 "true" "$OWNER" "$OWNER" "no" 1; merge merge_runfail_statusok k7; BR["k7"]="k7"
    RUNS["k7"]="$(printf 'Linux\tsuccess\t%s\nmacOS\tsuccess\t%s\nPR title\tfailure\t%s' "$ACTIONS_APP" "$ACTIONS_APP" "$ACTIONS_APP")"; STAT["k7"]="$(printf 'PR title\tsuccess')"
    check "reject: unpinned check with a failed run and a successful status" 1 merge_runfail_statusok
    reg k8 "true" "$OWNER" "$OWNER" "no" 1; merge merge_runok_statusfail k8; BR["k8"]="k8"
    STAT["k8"]="$(printf 'PR title\tfailure')"
    check "reject: unpinned check with a successful run and a failed status" 1 merge_runok_statusfail
    reg k9 "true" "$OWNER" "$OWNER" "no" 1; merge merge_runok_statuspending k9; BR["k9"]="k9"
    STAT["k9"]="$(printf 'PR title\tpending')"
    check "reject: unpinned check with a successful run and a pending status" 1 merge_runok_statuspending
    reg k10 "true" "$OWNER" "$OWNER" "no" 1; merge merge_twofail k10; BR["k10"]="k10"
    RUNS["k10"]="$(green; printf '\nLinux\tfailure\t%s' "$ACTIONS_APP")"
    check "reject: a pinned check with one passing and one failing run" 1 merge_twofail
    reg k11 "true" "$OWNER" "$OWNER" "no" 1; merge merge_otherapp_fail k11; BR["k11"]="k11"
    RUNS["k11"]="$(green; printf '\nLinux\tfailure\t%s' "$OTHER_APP")"
    check "accept: a pinned check ignores a same-named run from another app" 0 merge_otherapp_fail
    reg k12 "true" "$OWNER" "$OWNER" "no" 1; merge merge_status_only_fail k12; BR["k12"]="k12"
    RUNS["k12"]="$(printf 'Linux\tsuccess\t%s\nmacOS\tsuccess\t%s' "$ACTIONS_APP" "$ACTIONS_APP")"; STAT["k12"]="$(printf 'PR title\terror')"
    check "reject: unpinned check reported only by a status in error" 1 merge_status_only_fail
    local save_req="$REQ"; REQ=""
    check "reject: main has no required checks (fail closed)" 1 merge_ok
    REQ="$save_req"

    # --- empty owner login ----------------------------------------------------------------------------
    RELEASE_OWNER_LOGIN=""
    reg empty_owner "true" "" "" "no" 1
    check "reject: empty RELEASE_OWNER_LOGIN" 1 empty_owner
    RELEASE_OWNER_LOGIN="$OWNER"

    # --- bootstrap baseline (v0.0.0 on the empty, owner-signed root) -------------------------------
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
    check_bootstrap "accept: empty signed owner root tagged v0.0.0" 0 \
        "true" "$OWNER" "$OWNER" "no" 0 "$EMPTY_TREE_OID" "root1" "root1"
    check_bootstrap "reject: unsigned bootstrap root" 1 \
        "false" "$OWNER" "$OWNER" "no" 0 "$EMPTY_TREE_OID" "root1" "root1"
    check_bootstrap "reject: non-empty bootstrap root" 1 \
        "true" "$OWNER" "$OWNER" "no" 0 "$NONEMPTY_TREE" "root1" "root1"
    check_bootstrap "reject: v0.0.0 tag on the wrong commit" 1 \
        "true" "$OWNER" "$OWNER" "no" 0 "$EMPTY_TREE_OID" "someother" "root1"
    check_bootstrap "reject: third-party author on the bootstrap root" 1 \
        "true" "$STRANGER" "$STRANGER" "no" 0 "$EMPTY_TREE_OID" "root1" "root1"

    # --- release range (real git in a throwaway repository, removed on return) ----------------------
    local tmp
    tmp="$(mktemp -d)"
    if (
        set -euo pipefail
        export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_NOSYSTEM=1
        export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
        unset RELEASE_TAG
        cd "$tmp"
        git init -q -b main .
        c() { git commit -q --allow-empty -m "$1"; }
        rfail=0
        expect_range() {  # desc expected(base sha, or "fail") rel
            local got
            got="$(release_range_base "$3" 2>/dev/null)" || got="fail"
            if [ "$got" != "$2" ]; then
                echo "SELF-TEST FAIL: $1 -- expected '$2', got '$got'" >&2; rfail=1
            else
                echo "ok: $1"
            fi
        }
        # Published releases are a fixture: release_published reads PUBLISHED instead of the API.
        PUBLISHED=" "; SIGNED=" "
        release_published() { [[ "$PUBLISHED" == *" $1 "* ]]; }
        tag_signed_ok() { [[ "$SIGNED" == *" $1 "* ]]; }
        # gh is a stub for release_attested: ASSET lists the releases that have their zip, ATTESTED the
        # zips the release workflow attested. The stub only accepts the exact verify arguments for the tag.
        export GITHUB_REPOSITORY="owner/repo" TMPDIR="${tmp}/.tmp"
        mkdir -p "$TMPDIR"
        ASSET=" "; ATTESTED=" "
        gh() {
            local sub="$1 $2" tag="" pat="" dir="" file="" ref="" digest="" wf="" self=0
            shift 2
            case "$sub" in
                "release download")
                    tag="$1"; shift
                    while [ $# -gt 0 ]; do
                        case "$1" in --pattern) pat="$2"; shift 2 ;; --dir) dir="$2"; shift 2 ;; *) shift ;; esac
                    done
                    [[ "$ASSET" == *" $tag "* ]] || return 1
                    [ "$pat" = "credsd-app-${tag}-macos-arm64.zip" ] || return 1
                    printf 'zip\n' >"${dir}/${pat}"
                    ;;
                "attestation verify")
                    file="$1"; shift
                    while [ $# -gt 0 ]; do
                        case "$1" in
                            --source-ref) ref="$2"; shift 2 ;;
                            --source-digest) digest="$2"; shift 2 ;;
                            --signer-workflow) wf="$2"; shift 2 ;;
                            --deny-self-hosted-runners) self=1; shift ;;
                            *) shift ;;
                        esac
                    done
                    tag="${ref#refs/tags/}"
                    [ -f "$file" ] && [ "$self" = 1 ] || return 1
                    [ "$(basename "$file")" = "credsd-app-${tag}-macos-arm64.zip" ] || return 1
                    [ "$wf" = "owner/repo/.github/workflows/release.yml" ] || return 1
                    [ "$digest" = "$(git rev-list -n 1 "$tag")" ] || return 1
                    [[ "$ATTESTED" == *" $tag "* ]]
                    ;;
                *) return 1 ;;
            esac
        }
        c 'chore: root'
        expect_range "range: no tag at all fails closed" "fail" HEAD
        git tag v0.0.0; root="$(git rev-parse HEAD)"
        c 'feat: first'
        expect_range "range: the first release starts at v0.0.0 (no release needed)" "$root" HEAD
        git tag v0.1.0; first="$(git rev-parse HEAD)"
        expect_range "range: a tag without a published release is not a base" "$root" HEAD
        PUBLISHED=" v0.1.0 "
        c 'fix: second'
        git tag v0.1.1; second="$(git rev-parse HEAD)"
        RELEASE_TAG=v0.1.1 expect_range "range: the tag being released is never the previous tag" "$first" HEAD
        c 'fix: third'
        git tag v0.1.2
        RELEASE_TAG=v0.1.2 expect_range "range: a burned tag (no published release) is skipped" "$first" HEAD
        PUBLISHED=" v0.1.0 v0.1.1 "; ASSET=" v0.1.1 v0.1.5 "; ATTESTED=" v0.1.1 v0.1.5 "
        RELEASE_TAG=v0.1.2 expect_range "range: an unsigned published tag never becomes the base" "$first" HEAD
        SIGNED=" v0.1.1 "
        RELEASE_TAG=v0.1.2 expect_range "range: the highest signed, published, attested release is the base" "$second" HEAD
        ATTESTED=" v0.1.5 "
        RELEASE_TAG=v0.1.2 expect_range "range: a hand-published release with an unattested zip is skipped" "$first" HEAD
        ASSET=" v0.1.5 "; ATTESTED=" v0.1.1 v0.1.5 "
        RELEASE_TAG=v0.1.2 expect_range "range: a hand-published release without the zip is skipped" "$first" HEAD
        ASSET=" v0.1.1 v0.1.5 "
        if [ -z "$(ls -A "$TMPDIR")" ]; then echo "ok: range: release download dirs are removed"; else
            echo "SELF-TEST FAIL: range: release download dirs are left in $TMPDIR" >&2; rfail=1; fi
        PUBLISHED=" v0.1.0 "
        RELEASE_TAG=v0.1.2 expect_range "range: a signed tag without a published release is skipped" "$first" HEAD
        PUBLISHED=" v0.1.0 v0.1.1 "
        git tag v9.9; git tag v5.0.0-rc.1
        RELEASE_TAG=v0.1.2 expect_range "range: malformed tags are ignored" "$second" HEAD
        git checkout -q -b side; c 'fix: side'; git tag v0.1.5; git checkout -q main
        git merge -q --no-ff -m 'Merge pull request #9 from owner/side' side
        c 'fix: after the merge'
        PUBLISHED=" v0.1.0 v0.1.1 v0.1.5 "; SIGNED=" v0.1.1 v0.1.5 "
        expect_range "range: a signed, published tag off the first-parent chain fails closed" "fail" HEAD
        PUBLISHED=" v0.1.1 "
        expect_range "range: a legacy tag still needs a published release" "$root" "$first"
        PUBLISHED=" v0.1.0 "
        expect_range "range: a legacy tag with a published release needs no signature" "$first" "$second"
        # run_gate on an empty range: the previous release is the release commit itself.
        PUBLISHED=" v0.1.0 v0.1.1 "; SIGNED=" v0.1.1 v0.1.5 "; ASSET=" v0.1.1 v0.1.5 "; ATTESTED=" v0.1.1 v0.1.5 "
        gate_bootstrap_baseline() { return 0; }
        out="$(RELEASE_TAG="" RELEASE_COMMIT="$second" GITHUB_OUTPUT="${tmp}/gh-output" run_gate 2>&1)" && rc=0 || rc=$?
        if [ "$rc" -eq 0 ] && grep -q '^Nothing to release' <<<"$out" && grep -qx 'base_tag=v0.1.1' "${tmp}/gh-output"; then
            echo "ok: run: an empty range in a dry run passes as nothing to release (base_tag written)"
        else echo "SELF-TEST FAIL: run: empty dry-run range (rc=${rc}): ${out}" >&2; rfail=1; fi
        out="$(RELEASE_TAG=v0.1.2 RELEASE_COMMIT="$second" run_gate 2>&1)" && rc=0 || rc=$?
        if [ "$rc" -ne 0 ] && grep -q 'has nothing to release' <<<"$out"; then
            echo "ok: run: an empty range for a tag release fails"
        else echo "SELF-TEST FAIL: run: empty tag-release range (rc=${rc}): ${out}" >&2; rfail=1; fi
        [ "$rfail" -eq 0 ]
    ); then :; else fails=1; fi
    rm -rf "$tmp"

    if [ "$fails" -ne 0 ]; then
        echo "gate-release-commits self-test: FAILURES above." >&2
        return 1
    fi
    echo "gate-release-commits self-test: all cases passed."
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    case "${1:-}" in
        --self-test) self_test ;;
        --previous-tag)
            # Print the gate's base tag for RELEASE_COMMIT (default HEAD), used by scripts/release-tag.sh
            # to preview the same release notes the workflow will publish.
            rel="$(git rev-parse --verify "${RELEASE_COMMIT:-HEAD}^{commit}")" || exit 1
            prev="$(previous_tag "$rel")"
            range_base_for_tag "$rel" "$prev" >/dev/null || exit 1
            printf '%s\n' "$prev"
            ;;
        *) run_gate ;;
    esac
fi
