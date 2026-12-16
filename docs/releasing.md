# Releasing

The deep reference for how releases are cut and the one-time repository setup that makes the
signed-commit guarantee real. The main [`README.md`](https://github.com/Qbandev/credsd-app#readme) links here.

Versioning is automated by [`scripts/next-release.sh`](https://github.com/Qbandev/credsd-app/blob/main/scripts/next-release.sh), a small bash
script with no dependencies beyond git and coreutils. The version is never set by hand. The script reads
the Conventional Commits since the latest `v*` tag, computes the next version with the same rules
semantic-release's commit analyzer used, and writes the release notes in the conventionalcommits
layout. **CI never commits source back to the repository.** The release job only creates the GitHub
Release (with the built app `.zip` and its `.sha256` attached) through the GitHub CLI and
`GITHUB_TOKEN`, and publishing the release creates the git tag. There is no package manager and no
third-party release tooling in the release path.

## Before the first release (one-time repo setup)

The signed-commit CI check only *means* something
once these repository protections are on — they are settings you configure in GitHub, outside this
repo's code, and the workflow cannot turn them on for you. Do them before you cut `v0.1.0`.

This is written for a **fresh repository**. The public repo starts as **two signed commits by the
release owner on `main`**: an **empty root commit** (no parents, no files, no `Co-authored-by`),
tagged `v0.0.0`, followed by the first `feat:` commit carrying the whole source tree. The release
gate verifies the empty root's signature, author, and committer and that `v0.0.0` points at it, then
verifies the `feat:` commit as an ordinary owner-signed commit; the release workflow cuts **`v0.1.0`**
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
   - a **branch ruleset on `main`** that **requires signed commits**, **blocks force pushes**,
     **restricts deletions**, and **requires a pull request** with **0 approvals** and **Merge** as the
     only allowed merge method, with no bypass list. So an unsigned or force-pushed change can never
     land, `main` cannot be deleted, and every change reaches `main` as a merge commit from a pull
     request. Do **not** enable **"Require linear history"**: it forbids merge commits, which is
     exactly the shape you land. Leave "Restrict updates" off, because with an empty bypass list it
     would block the merge button too;
   - a **tag ruleset on `v*`** that **restricts updates and deletions** but **not creation** — the
     release workflow must still be able to create each new `v*` tag — so a published release tag
     can never be moved or removed.

   ([GitHub Docs: about rulesets](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/about-rulesets);
   [available rules, incl. require signed commits](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/available-rules-for-rulesets);
   [GitHub Docs: about commit signature verification](https://docs.github.com/en/authentication/managing-commit-signature-verification/about-commit-signature-verification).)

## After the repository goes public

Some protections are free only on public repositories, or only make sense once outside people can
open pull requests. Turn these on right after the visibility change:

1. **Private vulnerability reporting**, so reports reach you privately through the Security tab, as
   [`SECURITY.md`](https://github.com/Qbandev/credsd-app/blob/main/SECURITY.md) asks
   ([GitHub Docs: configuring private vulnerability reporting](https://docs.github.com/en/code-security/security-advisories/working-with-repository-security-advisories/configuring-private-vulnerability-reporting-for-a-repository)).
2. **Secret scanning** and **push protection**
   ([GitHub Docs: enabling push protection](https://docs.github.com/en/code-security/secret-scanning/enabling-secret-scanning-features/enabling-push-protection-for-your-repository)).
3. **CodeQL default setup** for code scanning. Swift analysis runs on a macOS runner
   ([GitHub Docs: configuring default setup](https://docs.github.com/en/code-security/code-scanning/enabling-code-scanning/configuring-default-setup-for-code-scanning)).
4. **Artifact attestations** for the release zip, which become available on a public repository
   ([GitHub Docs: using artifact attestations](https://docs.github.com/en/actions/security-for-github-actions/using-artifact-attestations/using-artifact-attestations-to-establish-provenance-for-builds)).
   This needs a workflow change that adds `id-token: write` and `attestations: write` to the build or
   release job.
5. **Approval for fork pull request workflows** set to **Require approval for all external
   contributors**, under Settings → Actions → General.
6. **Actions policy**: allow only actions created by GitHub, and turn on **Require actions to be
   pinned to a full-length commit SHA**. Every action in this repository is already pinned by SHA
   ([GitHub Docs: managing GitHub Actions settings for a repository](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/enabling-features-for-your-repository/managing-github-actions-settings-for-a-repository)).

## Conventional Commits

The released version is derived from the commit messages since the last
tag, so commits (and merges) must follow [Conventional Commits](https://www.conventionalcommits.org):
`feat:` → minor, `fix:`/`perf:` → patch, a `!` or `BREAKING CHANGE:` → major, and types like `docs:`,
`chore:`, `refactor:` trigger no release. `scripts/next-release.sh` derives the version from the commit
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

`scripts/next-release.sh` always computes the next version from the latest `v*` tag and refuses to
run without one. (The repository was first released with semantic-release, whose default initial
version is `1.0.0`, which is why the baseline tag exists.) To stay in the `0.x` line, the fresh repo
is bootstrapped as **two signed commits**: an **empty root commit** tagged `v0.0.0`, then the first
`feat:` commit with the whole tree. With `v0.0.0` present, `0.0.0` is the last release, so that first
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
git config user.name  "<your-name>"
git config user.email "<an-email-verified-on-your-github-account>"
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

(Optional) Confirm the next version locally at any time. It reads only local git and needs no token.
The release workflow's **version** job runs the same command in CI, so running it by hand is not
required:

```bash
./scripts/next-release.sh version                        # prints the next version, or exits 10: no release due
GITHUB_REPOSITORY=Qbandev/credsd-app ./scripts/next-release.sh notes 0.1.1   # previews the notes
```

The empty root is what lets the `feat:` commit land straight on `main` with **no merge commit** and
still release `v0.1.0`: the root is the `v0.0.0` baseline and the `feat:` commit is the one new commit
after it. The release gate verifies the root is parentless, empty, owner-signed, and the one `v0.0.0`
points at, and verifies the `feat:` commit as an ordinary owner-signed commit, so a first release can
never silently jump to `1.0.0` and can never be cut from an unsigned, non-empty, or mis-tagged root.

## Breaking changes before 1.0

On a `0.x` version a breaking change (a `!` or a `BREAKING CHANGE:`
footer) does **not** bump to `0.y+1` — the version jumps straight to **`1.0.0`**, the stable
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
packages the signed app on macOS), and **release** (re-verifies the artifact checksum, checks that
neither the tag nor a release with that name exists and that the version still matches, writes the
notes, creates the release as a draft with both assets, checks the assets, then publishes it, which
creates the tag). Only the **release** job requests `contents: write`; **version** and **build** are
read-only, and the top of the file declares `permissions: {}` so every job starts with none.

- **Per-commit signed-owner gate.** Before any version is computed, the workflow runs
  `scripts/gate-release-commits.sh` (self-tested on Linux CI), which walks **`main`'s first-parent
  history** over the full fetched history — not a range from the last tag, which would let an unsigned
  commit slip in below it — and, via the GitHub API, requires: each **non-merge** commit to have a
  **verified** signature, an author **and** committer that GitHub links to the release owner's account
  (the API's `author.login` and `committer.login`), and **no** `Co-authored-by` trailer (checked
  case-insensitively); and each **merge** commit to be **GitHub-verified**, committed by GitHub
  web-flow (login `web-flow`, email `noreply@github.com`), authored by the release owner, with exactly **two parents** and **every commit it brings in** (`first-parent..second-parent`)
  passing the non-merge rule. Verification is the GitHub API `verification.verified` field for both,
  never local gpg, so a **rebase-merge** (unsigned, committer replaced), a merge with a **non-GitHub
  committer**, or a merge bringing in an **unsigned or non-owner** commit all fail. The feat/fix
  commits a merge brings in stay in history, so `scripts/next-release.sh` still sees them and computes the
  right version from the `v0.0.0` baseline. It fails closed on an API error or an empty history. It
  also verifies the **bootstrap baseline**: `main` has exactly **one root commit**, the `v0.0.0` tag
  points at it (not merely an ancestor), and that root is **parentless, empty** (the empty git tree),
  and owner-signed — the shape that makes the first `feat:` commit release as `v0.1.0` and not
  `1.0.0`, and that the gate's self-test covers (accept the good bootstrap; reject an unsigned root, a
  non-empty root, a `v0.0.0` on the wrong commit, and a third-party author). The
  owner is matched by GitHub login, never by email address. GitHub links a commit to an account only
  through an email address verified on that account, so no address lives in this repository. The
  workflow passes `github.repository_owner` as `RELEASE_OWNER_LOGIN`, so a fork gates on its own
  owner with no change.
- **`allow_major` (manual dispatch).** The workflow exposes a boolean `allow_major` input
  (default `false`). It only has effect on a manual `workflow_dispatch` run: when the computed
  version would cross from `0.x` into a new major (`1.0.0`), the run fails unless `allow_major` was
  set to true. A normal push to `main` can never produce a major bump.
- **Version stamping.** The app version is taken from the computed tag at build time
  (`scripts/build-app.sh` stamps both the CLI `--version` and the bundle's
  `CFBundleShortVersionString` from a strictly validated version string); it is never hard-coded.
