# Security model

The deep reference for how credsd-app protects credentials and your config. The main
[`README.md`](https://github.com/Qbandev/credsd-app#readme) gives the short version; this file is the full account.

- **No lasting secrets.** credsd-app never reads, logs, stores or displays access keys or session
  tokens; credentials reach tools exclusively through credsd's `credential_process`. The one
  exception is the short-lived SSO access token, which Update account list reads into memory to call
  the AWS portal (see **Minimal SSO-token window** below) — never logged, stored or displayed.
- **Account IDs are masked.** Every 12-digit number is masked to `<acct>` in all UI, logs, diffs and
  error messages (`AccountMasker`).
- **No `~/.aws/credentials` writes.** `safeWrite` refuses any path ending in `/credentials`.
- **Nothing written to your shell.** credsd-app never edits a dotfile, `~/.zshrc` or any shell state
  file. It only hands you a validated, shell-quoted string to copy and paste.
- **Config changes are backed up and atomic.** Every `~/.aws/config` change makes a timestamped
  backup first, is written atomically (preserving the file's mode), and re-reads the file at apply
  time, aborting if it changed since it was read. After setup, changes only touch lines inside a
  clearly marked managed block. The one-time takeover that first creates the block also moves your
  existing `[default]`'s region and output into it and shows a masked diff you confirm before it is
  written; routine activate and deactivate rewrite only the managed block and apply without a
  separate diff.
- **No duplicate sections.** credsd-app refuses to add a managed `[sso-session …]` or `[profile …]`
  whose name already exists *outside* its markers, because AWS tooling (botocore's strict config
  parser) rejects a config with a duplicate section and then fails every `aws`/SDK call. Update account list skips
  and reports the conflicting profiles.
- **Processes, not shells.** `creds` and `aws` run via `Process` with absolute paths and argument
  arrays — never through a shell. Profile names are validated against `[A-Za-z0-9._-]+` before use,
  so they can never inject shell text. credsd-app launches no terminal and sends no Apple Events.
- **Two network paths, both user-triggered, no telemetry.** credsd-app sends no telemetry and makes no
  background network calls. It uses the network in exactly two places. The first is **Update account
  list**, which talks only to AWS: it calls the IAM Identity Center portal API (`ListAccounts` /
  `ListAccountRoles`) over HTTPS, sending the SSO
  access token only in the `x-amz-sso_bearer_token` header — never on a command line. The request
  goes through a dedicated **ephemeral** `URLSession` (`urlCache = nil`, no cookie or credential
  storage, `reloadIgnoringLocalAndRemoteCacheData`) that is invalidated right after use, so neither
  the bearer token nor the account list is ever written to the on-disk URL cache.
- **Minimal SSO-token window.** Update account list reads the short-lived SSO access token from `~/.aws/sso/cache`
  (located by the AWS CLI's documented `sha1(sso-session name).json` convention) into a single
  `Data` buffer credsd-app owns. It is never logged, stored or displayed. A token whose expiry is
  missing or unparseable is treated as expired (fail closed). credsd-app cleans up **only a session it
  created from nothing** — one with no cache file for the `sso-session` before this run: a `defer`
  registered *before* sign-in always zeroes that exact buffer with `resetBytes`, and — **only when
  credsd-app ran `aws sso login` itself for a session that had no prior cache** — it also calls the
  IAM Identity Center portal **Logout** API to invalidate the token server-side and deletes just this
  session's cache file (a scoped cleanup; credsd-app avoids `aws sso logout`, which is global and
  would sign the user out of unrelated SSO sessions).
  - **A session you already had is left signed in.** If `~/.aws/sso/cache` already holds a cache file
    for the `sso-session` — one *your own* `aws sso login` created — credsd-app does **not** end it.
    An **unexpired** token is read read-only and left untouched; an **expired** one
    is refreshed by a single `aws sso login` and the **fresh token is kept** — credsd-app never
    reverts or deletes it, so your next `aws` command does not have to sign in again. Either way your
    AWS CLI session and any hand-written profiles that share this `sso-session` stay signed in.
  - **Two consequences to know.** (1) When credsd-app signs in for an update **because no cache file
    existed at all**, ending that session afterward means the very next `aws` command for that
    `sso-session` runs `aws sso login` again. The Update account list sheet says so, and says it
    leaves a session you already had alone. (2) credsd-app zeroes the one buffer it owns, but
    Foundation makes copies it cannot reach — the JSON string the token was decoded from, and the
    header string `URLRequest` builds — so a residual plaintext copy may live briefly on the heap
    until it is freed and reused. This is an accepted limitation of doing this in Swift/Foundation
    without a custom secure allocator.
  - **No cached token?** If `~/.aws/sso/cache` has no unexpired token for the `sso-session`, Update account list
    runs `aws sso login --sso-session <name>` to obtain one. Only when **no cache file existed at all**
    does credsd-app own that session and clean it up as above; when a cache file was merely expired,
    the refreshed session is the user's own and the fresh token is kept. If the login still leaves no
    readable token, Update account list stops with a clear message naming the `sso-session` and asking
    you to sign in with the AWS CLI, instead of failing silently.
  - **Coming change.** This flow reads the token the **AWS CLI's** `aws sso login` leaves in the
    cache. AWS has said it will move `aws sso login` into credsd (["coming soon"](https://aws.amazon.com/blogs/security/),
    AWS Security Blog, 4 Dec 2026); when that lands, the cache this reads may move or disappear and
    this Update account list path will need updating.
- **Touch ID protects every sign-in started from credsd-app.** Both tiers require Touch ID
  (LocalAuthentication, **biometrics only** — `deviceOwnerAuthenticationWithBiometrics`, no
  device-passcode fallback; it fails closed if biometrics are unavailable). The **Personal** tier
  additionally asks you to type `prd` for an account you marked production; the **Agent** tier never
  asks for a typed word. Marking an account production is manual and optional, and unmarking it also
  needs the typed `prd`. Be clear about the scope: Touch ID guards the sign-in **you start in this
  app**; it is **not** a system-wide gate on credsd. Any process running as you can still run `creds
  login` on its own, and a `creds get` can itself start a login when a session is needed — credsd-app
  cannot prevent that (see [Same-user limit](agent-boundary.md#same-user-limit)).
- **Personal is signed out of credsd when the app is done with it.** On the time limit, when you
  deactivate Personal, when you switch to Agent, on quit, log out and power-off, and at launch, credsd-app
  runs `creds logout` for the Personal credential, even when rewriting `[default]` fails. If that fails it is kept pending, for that credential even if you rename it in Settings (changing or removing the Personal credential in Settings signs the old one out), and retried (on
  refresh, wake and launch), with one banner and notification per failure. Quit and power-off wait
  about 7 seconds at most; launch is the backstop. Between a sign-in and the time limit, any process running as
  you can still `creds get` Personal (see [Same-user limit](agent-boundary.md#same-user-limit)).
- **No auto-update; the only other network path is the update check.** The app never updates itself.
  The second (and last) network path is the optional **update check**: it reads only GitHub's
  `/releases/latest` for `Qbandev/credsd-app` over HTTPS and never downloads or installs anything. It
  does **not** open any URL returned in that response — when a newer version exists, credsd-app builds
  the release-page URL itself from the fixed template
  `https://github.com/Qbandev/credsd-app/releases/tag/<tag>` with a strictly validated version tag, so
  a tampered API response can never point the "View release" link anywhere else. The app runs under
  the hardened runtime with no extra entitlements and is not sandboxed (it must run local tools and
  edit `~/.aws/config`).

## Repository and release protections

The source and the release path are protected on GitHub as well as in code. The one-time setup and the
exact settings are in [releasing.md](releasing.md).

- **Rulesets on `main`.** Signed commits are required, force pushes and deletion are blocked, and every
  change lands through a pull request merged with **Create a merge commit** (no squash, no rebase,
  no bypass). A tag ruleset on `v*` blocks moving or deleting a published release tag.
- **Immutable releases.** Once published, a release's tag and assets cannot be changed or replaced.
- **Owner-signed release tags.** Merging to `main` publishes nothing. A release runs only for a
  `vX.Y.Z` tag signed with one of the owner's SSH keys listed in the `RELEASE_SIGNING_KEYS` Actions
  variable, on `main`, and named after the computed version (`scripts/verify-release-tag.sh`).
  Each key in that variable is checked with `ssh-keygen`, and any bad line fails the release.
- **Trust anchor outside the repository.** No GitHub setting stops an account with write access from
  publishing a release some other way, and anyone who can merge to `main` could change
  `.github/release-signers`. So that file is not a trust anchor on its own. Users verify the tag
  against the SSH signing keys on the owner's GitHub account
  ([GitHub REST API](https://docs.github.com/en/rest/users/ssh-signing-keys)) and check the build
  attestation, as [releasing.md](releasing.md#verify-a-release-users) describes. What is left: a
  token or GitHub App allowed to add signing keys to the owner's account could add its own.
- **Release commit gate.** `scripts/gate-release-commits.sh` checks every commit since the last
  release whose tag is signed by a trusted key, has a published release and has a release zip with a
  build provenance attestation from the release workflow (or one of the listed releases from before
  signed tags), so a release published by hand never becomes the starting point: each merge comes from a merged pull request with green required
  checks, and every commit it brings in is GitHub-verified.
- **Build provenance.** Each release zip has a GitHub artifact attestation. Check it with
  `gh attestation verify <zip> -R Qbandev/credsd-app --source-ref refs/tags/vX.Y.Z --signer-workflow
  Qbandev/credsd-app/.github/workflows/release.yml`.
- **SHA-pinned actions and least-privilege tokens.** Every action is pinned to a full commit SHA, and
  the CI container image to a digest. Workflows start from `permissions: {}`, and only the job that
  publishes a release gets `contents: write`, plus the `id-token` and `attestations` write it needs
  to attest the zip. The release path uses only the GitHub CLI and
  `GITHUB_TOKEN`, with no package manager or third-party release tooling.
- **Secret scanning with push protection**, so a pushed credential is blocked or flagged.
- **Private vulnerability reporting.** Reports go through the Security tab, as
  [SECURITY.md](https://github.com/Qbandev/credsd-app/blob/main/SECURITY.md) describes.

## Shell variables that override the active profile

credsd-app chooses the active profile by pointing `[default]` in `~/.aws/config` at it. The AWS CLI
and SDKs, however, let a handful of **environment variables take precedence over `[default]`**, so if
one of them is exported by your shell startup files, a brand-new terminal ignores the profile you
clicked and the active choice silently has no effect. credsd-app detects this (by reading your own
login shell, with inherited `AWS_*` scrubbed) and shows a one-line warning in the Active header and
the takeover sheet, naming the variable. It **never prints the value of a key or token** — for
`AWS_ACCESS_KEY_ID` or `AWS_SESSION_TOKEN` it says only that the variable is set.

The variables that override the active profile are:

- **`AWS_PROFILE`** / **`AWS_DEFAULT_PROFILE`** — pick a named profile instead of `[default]`.
- **`AWS_ACCESS_KEY_ID`** (with its secret key, and optionally **`AWS_SESSION_TOKEN`**) — static
  credentials that bypass the config file entirely.
- **`AWS_CONFIG_FILE`** — points the AWS CLI at a different config file, so the `[default]` credsd-app
  manages in `~/.aws/config` is not the one that is read.

### How to find and remove it

credsd-app does **not** guess which file sets the variable, and it never edits your shell
configuration. To find and remove it yourself:

1. In a new terminal, print the variable the warning named, for example `echo "$AWS_PROFILE"`, to
   confirm it is set.
2. Search your shell startup files for where it is exported. For **zsh** these are typically
   `~/.zshenv`, `~/.zprofile`, `~/.zshrc`, and `~/.zlogin`; for **bash**, `~/.bash_profile`,
   `~/.profile`, and `~/.bashrc`; for **fish**, `~/.config/fish/config.fish` and
   `~/.config/fish/conf.d/*.fish`. For example: `grep -rn 'AWS_PROFILE' ~/.zshenv ~/.zprofile ~/.zshrc`.
3. Remove or comment out the `export` (zsh/bash) or `set -gx` (fish) line, then open a new terminal.
   credsd-app re-checks on its next launch; the warning clears once the variable is no longer set.

If you intentionally keep one of these variables set, that is fine — just know the active profile
credsd-app shows will not apply to new terminals until you unset it.
