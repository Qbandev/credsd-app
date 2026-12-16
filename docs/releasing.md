# Releasing

How releases are cut, what the release workflow checks, and the one-time repository setup. The main
[README](https://github.com/Qbandev/credsd-app#readme) links here.

## In short

- Merging a pull request into main never publishes anything. It only runs CI and CodeQL.
- A release starts only when the owner pushes an **SSH-signed tag** vX.Y.Z. Only the owner's signing
  keys can make that tag, so a coding agent, a GitHub App or a stolen token can land reviewed code on
  main but cannot publish a release.
- The version is never chosen by hand. [scripts/next-release.sh](https://github.com/Qbandev/credsd-app/blob/main/scripts/next-release.sh)
  computes it from the Conventional Commits since the last tag, and the tag must match it.
- The release zip gets a build provenance attestation, so anyone can check where it came from.

## Cut a release

1. **Optional dry run.** In GitHub, open Actions, then Release, then **Run workflow**. Leave ref as
   main, or name a branch, commit or existing tag. A manual run is always a dry run: it runs every
   check and the macOS build, and never publishes. It has no write permission. From a terminal:

   ~~~sh
   gh workflow run release.yml -R Qbandev/credsd-app -f ref=main
   ~~~

2. **Create and push the signed tag** on your Mac, from a clean main:

   ~~~sh
   git switch main && git pull --ff-only
   ./scripts/release-tag.sh --dry-run   # shows the version and the notes, creates nothing
   ./scripts/release-tag.sh             # asks, creates the signed tag, verifies it, asks again, pushes
   ~~~

   The script computes the version, shows the notes, checks that your signing key is listed in
   RELEASE_SIGNING_KEYS, asks before it runs git tag -s (Touch ID if your key lives in an SSH agent
   such as 1Password), shows git verify-tag, and asks again before git push origin vX.Y.Z. It never
   forces, moves or deletes a tag.

3. **The workflow does the rest** when the tag arrives. See below.

To leave 0.x with a breaking change, run ./scripts/release-tag.sh --allow-major. It writes an
Allow-Major: yes line into the signed tag message, which is the only way a tag can opt in to 1.0.0.

## What the workflow checks

[.github/workflows/release.yml](https://github.com/Qbandev/credsd-app/blob/main/.github/workflows/release.yml)
runs three jobs. Each holds only the permission it needs.

**version** (read-only)

- [scripts/verify-release-tag.sh](https://github.com/Qbandev/credsd-app/blob/main/scripts/verify-release-tag.sh):
  the tag is annotated, its tag object carries the same name, it has an SSH signature, and
  git verify-tag accepts it against an allowed signers file built from the RELEASE_SIGNING_KEYS
  variable. The trusted keys never come from the commit being released. The tagged commit must be on
  main's first-parent history, and the tag name must equal the computed version. It fails closed if
  the variable is missing or has no valid key.
- [scripts/gate-release-commits.sh](https://github.com/Qbandev/credsd-app/blob/main/scripts/gate-release-commits.sh):
  checks every commit since the previous v* tag.
  - Each merge on main must be a GitHub-verified "Create a merge commit" merge by GitHub web-flow,
    linked to a merged pull request into main, with every required status check of main green on
    the pull request head, and with a tree equal to a clean merge of its parents.
  - Every commit a pull request brings in must be GitHub-verified. Any signer is fine: you, a
    contributor or a coding agent. Review of the pull request and your signed tag authorize the
    change, not who wrote each commit.
  - A commit pushed straight to main must be verified and authored and committed by the owner, with
    no Co-authored-by trailer.
  - It also checks the v0.0.0 baseline: one root commit, empty and owner-signed, with v0.0.0 on it.

**build** (macOS, read-only) builds, tests and packages the app at that version.

**release** (tag push only, contents write plus attestation)

- re-checks the zip checksum, that the tag on GitHub still points at the verified commit, and that
  no release exists yet
- attests the zip with [actions/attest-build-provenance](https://github.com/actions/attest-build-provenance)
- creates the release for the existing tag as a draft (gh release create --verify-tag, so it can
  never create a tag), uploads the zip and its checksum, checks them, then publishes

## A failed release burns the version

The tag ruleset blocks deleting or moving a v* tag, and immutable releases lock a published release.
If a release fails after you pushed the tag, that version is gone. Fix the cause in a pull request,
then cut the next patch (for example v0.2.1). The dry run in step 1 and the checks in release-tag.sh
are there to catch problems before you burn a number.

If a draft was left behind, delete the draft (not the tag) and re-run the failed jobs.

## Verify a release (users)

~~~sh
shasum -a 256 -c credsd-app-vX.Y.Z-macos-arm64.zip.sha256
gh attestation verify credsd-app-vX.Y.Z-macos-arm64.zip -R Qbandev/credsd-app
~~~

The attestation proves the zip was built by this repository's release workflow from the tagged
commit. The app itself is only ad-hoc signed, as [install.md](install.md) explains.

## One-time setup

1. **Trusted signing keys.** Add the Actions variable RELEASE_SIGNING_KEYS (Settings, Secrets and
   variables, Actions, Variables) with your SSH signing public key. Use the same key git signs with:

   ~~~sh
   git config --get user.signingkey      # a key, or the path of a key file
   gh variable set RELEASE_SIGNING_KEYS -R Qbandev/credsd-app --body "ssh-ed25519 AAAA... work-mac"
   ~~~

   It is a variable, not a secret, because a public key is not sensitive. Only repository admins
   can change it.

2. **A second key** (another device). Put one public key per line. Blank lines and lines starting
   with # are ignored, and any other line that is not a plain SSH public key fails the release, so a
   typo is never silently dropped.
   - From the other device's 1Password SSH agent: open the key in 1Password and copy its public key,
     or run ssh-add -L on that device and pick the right line.
   - Or create a separate signing key on that device (ssh-keygen -t ed25519) and use its .pub file.

   Then set the variable with both keys, for example from a local file outside the repository:

   ~~~sh
   gh variable set RELEASE_SIGNING_KEYS -R Qbandev/credsd-app < release-signing-keys.txt
   ~~~

   Also add the key as a signing key on your GitHub account, so your commits from that device show
   as verified. To retire a device, remove its line.

3. **Rulesets and settings** (already in place for this repository):
   - main: signed commits, no force push, no deletion, pull request required with Merge as the only
     method, and the required status checks. Do not enable "Require linear history". In repository
     settings, allow only merge commits.
   - tag ruleset on v*: blocks updates and deletions.
   - Optional: restrict creation of v* tags to admins, so only an owner-level push can even create a
     tag. The signed tag check already stops anyone else from releasing.
   - immutable releases on
     ([GitHub Docs](https://docs.github.com/en/code-security/how-tos/secure-your-supply-chain/establish-provenance-and-integrity/prevent-release-changes)).

4. **Coding agents.** The owner keeps the Cursor GitHub App installed. It can open and merge pull
   requests, and those merges look like the owner's on GitHub. That is fine, because it cannot sign a
   release tag with the owner's key. Review agent pull requests before you merge them, since a merged
   change ships in the next release you tag.

## Versioning rules

scripts/next-release.sh uses the default rules of the semantic-release commit analyzer:

- a type(scope)!: header or a BREAKING CHANGE: footer is major
- feat is minor
- fix, perf and revert are patch
- docs, chore, ci, build, refactor, style and test cut no release

The highest bump since the last tag wins. While on 0.x, a major bump to 1.0.0 needs the explicit
opt-in described above. The app version is stamped from the tag at build time and never hard-coded.

## History

The repository starts with an empty, owner-signed root commit tagged v0.0.0, then the first feat
commit, released as v0.1.0. Until then a release ran on every push to main and every commit had to
be owner-authored. Since signed tags authorize releases, the gate only checks the commits since the
previous release, and pull requests from contributors or agents can ship once reviewed.

## References

- [git verify-tag](https://git-scm.com/docs/git-verify-tag) and [gpg.ssh.allowedSignersFile](https://git-scm.com/docs/git-config#Documentation/git-config.txt-gpgsshallowedSignersFile)
- [GitHub Docs: using artifact attestations](https://docs.github.com/en/actions/how-tos/secure-your-work/use-artifact-attestations/use-artifact-attestations)
- [GitHub Docs: about rulesets](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/about-rulesets)
- [SLSA v1.2 source requirements](https://slsa.dev/spec/v1.2/source-requirements)
