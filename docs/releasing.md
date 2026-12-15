# Releasing

The deep reference for how releases are cut and the one-time repository setup that makes the
signed-commit guarantee real. The main [`README.md`](../README.md) links here.

Versioning is automated with [semantic-release](https://semantic-release.org) (config in
`.releaserc.json`); the version is never set by hand. Only three plugins are used —
`@semantic-release/commit-analyzer`, `@semantic-release/release-notes-generator`, and
`@semantic-release/github` — so **CI never commits source back to the repository**: it creates the
git tag and the GitHub Release (with the built app `.zip` and its `.sha256` attached). It does push
one git ref of its own — semantic-release records each published version as a **git note** and pushes
it to `refs/notes/semantic-release-<tag>` (one notes ref per release tag, so `git push` of that notes
ref is expected); it never pushes a branch or edits tracked files. The release tooling is pinned in `package.json` / `package-lock.json` and
installed with `npm ci`; the Node version is pinned in `.nvmrc`.

## Before the first release (one-time repo setup)

The signed-commit CI check only *means* something
once these repository protections are on — they are settings you configure in GitHub, outside this
repo's code, and the workflow cannot turn them on for you. Do them before you cut `v0.1.0`.

This is written for a **fresh repository**. The public repo starts as **two signed commits by the
release owner on `main`**: an **empty root commit** (no parents, no files, no `Co-authored-by`),
tagged `v0.0.0`, followed by the first `feat:` commit carrying the whole source tree. The release
gate verifies the empty root's signature, author, and committer and that `v0.0.0` points at it, then
verifies the `feat:` commit as an ordinary owner-signed commit; semantic-release cuts **`v0.1.0`**
from that `feat:` commit against the `v0.0.0` baseline (see **First release = v0.1.0** below). The
first `feat:` commit may sit **directly on `main`** with no merge commit; from then on, land every
later change the merge-commit way described under **Landing a change**.

1. **Create the empty root and tag the baseline.** Make the empty signed root commit and the signed
   annotated `v0.0.0` tag on it, then the `feat:` commit (the exact commands are under **First release
   = v0.1.0** below). The release workflow refuses to run unless the `v0.0.0` tag exists, points at
   the single root commit of `main`, and that root is an empty, owner-signed commit.
2. **Turn on immutable releases**, so a published release's tag and assets cannot be moved or
   overwritten after the fact ([GitHub Docs: preventing changes to your releases](https://docs.github.com/en/code-security/how-tos/secure-your-supply-chain/establish-provenance-and-integrity/prevent-release-changes)).
3. **Remove the coding agent's write access** to the repository (and any other automation that does
   not need to push), so only you can land commits on `main` ([GitHub Docs: removing a collaborator from a personal repository](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/repository-access-and-collaboration/removing-a-collaborator-from-a-personal-repository)).
4. **Set the merge method and add rulesets** (if your plan offers them) so the repository only lets
   in the commit shapes the gate accepts. You land changes on `main` by clicking GitHub's **"Create a
   merge commit"** button on a pull request, so:
   - in **repository settings → Pull Requests**, enable **only "Allow merge commits"** and **disable
     "Allow squash merging" and "Allow rebase merging"** — a squash- or rebase-merge rewrites the PR
     commits (unsigned, committer replaced), which the release gate rejects, so turning those methods
     off keeps anyone from accidentally landing commits the release can never publish
     ([GitHub Docs: about merge methods on GitHub](https://docs.github.com/en/pull-requests/collaborating-with-pull-requests/incorporating-changes-from-a-pull-request/about-merge-methods-on-github));
   - a **branch ruleset on `main`** that **requires signed commits**, **blocks force pushes**, and
     **restricts deletions** — so an unsigned or force-pushed change can never land and `main` cannot
     be deleted. Do **not** enable **"Require linear history"**: it forbids merge commits, which is
     exactly the shape you now land. (A pull request is not required by the ruleset; the merge button
     already runs the PR through CI.);
   - a **tag ruleset on `v*`** that **restricts updates and deletions** but **not creation** — the
     release workflow must still be able to create each new `v*` tag — so a published release tag
     can never be moved or removed.

   ([GitHub Docs: about rulesets](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/about-rulesets);
   [available rules, incl. require signed commits](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/available-rules-for-rulesets);
   [GitHub Docs: about commit signature verification](https://docs.github.com/en/authentication/managing-commit-signature-verification/about-commit-signature-verification).)

## Conventional Commits

The released version is derived from the commit messages since the last
tag, so commits (and merges) must follow [Conventional Commits](https://www.conventionalcommits.org):
`feat:` → minor, `fix:`/`perf:` → patch, a `!` or `BREAKING CHANGE:` → major, and types like `docs:`,
`chore:`, `refactor:` trigger no release. semantic-release derives the version from the commit
messages the merge brings in, so those commits must follow the convention; a CI check
(`scripts/check-conventional-commit.sh`, self-tested by a table of cases) also fails any PR whose
**title** is not a valid Conventional Commits header (GitHub's merge-commit subject is built from it).

## Landing a change

The per-commit gate only accepts commits that are signed by the release owner
with no `Co-authored-by` trailer, reached through a GitHub merge commit. So land every change the
same way:

1. Start a fresh branch from the latest `main` (`git fetch origin main && git switch -c <branch> origin/main`).
2. Do the work, then **squash it locally into one signed commit** with a Conventional Commits subject
   (`git reset --soft origin/main && git commit -S -m "feat: …"`). One commit per PR keeps the
   released version easy to reason about.
3. Push the branch and open a **new pull request** into `main`; let CI run.
4. Merge it with GitHub's **"Create a merge commit"** button — never squash- or rebase-merge, which
   rewrite the commit (unsigned, committer replaced) and the release gate then rejects it.

## First release = v0.1.0

semantic-release's documented default initial version is `1.0.0`, and it
deliberately does not support choosing `0.0.1` (see the FAQ, "Can I set the initial release version of
my package to `0.0.1`?" — [semantic-release.org/support/faq](https://semantic-release.org/support/faq/),
mirrored on the [legacy docs](https://semantic-release.gitbook.io/semantic-release/support/faq)). To
stay in the `0.x` line without any `.releaserc.json` setting, the fresh repo is bootstrapped as **two
signed commits**: an **empty root commit** tagged `v0.0.0`, then the first `feat:` commit with the
whole tree. With `v0.0.0` present semantic-release treats `0.0.0` as the last release, so that first
`feat:` is a minor bump and the first automated release is **`v0.1.0`** (a `fix:` would instead give
`v0.0.1`).

Run this once on the Mac to create the **fresh** `credsd-app` repository from the reviewed source.
`CREDSBAR` is your local checkout of this repo and `SHA` is the reviewed commit to ship; the tree is
copied in with `git archive` so **no prior history** comes across. Your signing key must be available
(`gpg`/SSH); the commands set git identity and signing **locally** in the new repo.

```bash
# 0. Pick the source checkout and the reviewed commit to ship.
CREDSBAR=~/code/credsbar
SHA=<reviewed-commit-sha>

# 1. Create the fresh repo (main as the initial branch, no commits yet).
mkdir credsd-app && cd credsd-app
git init -b main

# 2. Copy the reviewed tree in — tracked files only, no .git, no history.
git -C "$CREDSBAR" archive "$SHA" | tar -x

# 3. Set identity + signing locally for this repo.
git config user.name  "Jorge Carrasco"
git config user.email "jorge.carrasco@consensys.net"
git config user.signingkey "<your-signing-key>"
git config commit.gpgsign true
git config tag.gpgsign    true

# 4. Empty, signed root commit — no files — and a signed annotated v0.0.0 tag on it.
git commit --allow-empty -S -m "chore: initial empty commit"
git tag -s v0.0.0 -m "v0.0.0 baseline"

# 5. Render the README screenshots into docs/screenshots/ (fit to content; full set goes to an
#    OUT dir OUTSIDE the repo so its renders are never committed), then the signed feat commit.
./scripts/render-local.sh "$TMPDIR/credsd-screens" --docs
git add -A
git commit -S -m "feat: credsd-app v0.1.0"

# 6. Point at the new remote and push main plus the baseline tag; the release workflow then cuts
#    v0.1.0 from the feat commit.
git remote add origin git@github.com:Qbandev/credsd-app.git
git push -u origin main
git push origin v0.0.0
```

(Optional) Confirm the next version only **after** the remote exists — `semantic-release --dry-run`
reads the remote and a `GITHUB_TOKEN`; the release workflow's **version** job runs this same dry-run
in CI, so running it by hand is not required:

```bash
npm ci
GITHUB_TOKEN=<token> npx --no-install semantic-release --dry-run --no-ci   # prints 0.1.0; publishes nothing
```

The empty root is what lets the `feat:` commit land straight on `main` with **no merge commit** and
still release `v0.1.0`: the root is the `v0.0.0` baseline and the `feat:` commit is the one new commit
after it. The release gate verifies the root is parentless, empty, owner-signed, and the one `v0.0.0`
points at, and verifies the `feat:` commit as an ordinary owner-signed commit, so a first release can
never silently jump to `1.0.0` and can never be cut from an unsigned, non-empty, or mis-tagged root.

## Breaking changes before 1.0

On a `0.x` version a breaking change (a `!` or a `BREAKING CHANGE:`
footer) does **not** bump to `0.y+1` — semantic-release jumps straight to **`1.0.0`**, the stable
line. So before you intend to declare 1.0, avoid breaking-change commits, or make the jump to `1.0.0`
a deliberate decision rather than an accident of a stray `!` in a commit or PR title. As a guard, the
workflow **refuses** a jump to a new major version unless it is dispatched manually with the
`allow_major` input set to true (see below), so a stray `!` on `main` cannot silently publish
`1.0.0`.

## How it runs

`.github/workflows/release.yml` runs on every push to `main` (and manual dispatch).
Every job is gated on `github.ref == 'refs/heads/main'`, so a manual dispatch from another branch
does nothing. It is split into three jobs with narrowly scoped tokens: **version** (gates the
commits, then computes the next version), **build** (builds, tests, runs `install-check.sh`, and
packages the signed app on macOS), and **release** (re-verifies the artifact checksum, checks the
tag does not yet exist and the version still matches, then publishes with semantic-release). Only the
jobs that need write access request `contents: write`; the top of the file declares `permissions: {}`
so every job starts with none.

- **Per-commit signed-owner gate.** Before any version is computed, the workflow runs
  `scripts/gate-release-commits.sh` (self-tested on Linux CI), which walks **`main`'s first-parent
  history** over the full fetched history — not a range from the last tag, which would let an unsigned
  commit slip in below it — and, via the GitHub API, requires: each **non-merge** commit to have a
  **verified** signature, an author **and** committer email equal to the release owner's, and **no**
  `Co-authored-by` trailer (checked case-insensitively); and each **merge** commit to be
  **GitHub-verified**, committed by GitHub web-flow (`noreply@github.com`), authored by the release
  owner, with exactly **two parents** and **every commit it brings in** (`first-parent..second-parent`)
  passing the non-merge rule. Verification is the GitHub API `verification.verified` field for both,
  never local gpg, so a **rebase-merge** (unsigned, committer replaced), a merge with a **non-GitHub
  committer**, or a merge bringing in an **unsigned or non-owner** commit all fail. The feat/fix
  commits a merge brings in stay in history, so semantic-release still sees them and computes the
  right version from the `v0.0.0` baseline. It fails closed on an API error or an empty history. It
  also verifies the **bootstrap baseline**: `main` has exactly **one root commit**, the `v0.0.0` tag
  points at it (not merely an ancestor), and that root is **parentless, empty** (the empty git tree),
  and owner-signed — the shape that makes the first `feat:` commit release as `v0.1.0` and not
  `1.0.0`, and that the gate's self-test covers (accept the good bootstrap; reject an unsigned root, a
  non-empty root, a `v0.0.0` on the wrong commit, and a third-party author). The
  owner email is set once, in a single workflow-level `env: RELEASE_OWNER_EMAIL`. **A fork must change
  `RELEASE_OWNER_EMAIL` there** (in `.github/workflows/release.yml`) to its own owner before it can
  cut releases.
- **`allow_major` (manual dispatch).** The workflow exposes a boolean `allow_major` input
  (default `false`). It only has effect on a manual `workflow_dispatch` run: when the computed
  version would cross from `0.x` into a new major (`1.0.0`), the run fails unless `allow_major` was
  set to true. A normal push to `main` can never produce a major bump.
- **Version stamping.** The app version is taken from the computed tag at build time
  (`scripts/build-app.sh` stamps both the CLI `--version` and the bundle's
  `CFBundleShortVersionString` from a strictly validated version string); it is never hard-coded.
