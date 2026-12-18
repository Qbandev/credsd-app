# Security model

The deep reference for how credsd-app protects credentials and your config. The main
[`README.md`](https://github.com/Qbandev/credsd-app#readme) gives the short version; this file is the full account.

- **No lasting secrets.** credsd-app never reads, logs, stores or displays access keys or session
  tokens; credentials reach tools exclusively through credsd's `credential_process`. It never sees an
  SSO token either: Update account list and sign-out ask the credsd daemon, which holds the session.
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
- **No duplicate sections.** credsd-app refuses to add a managed `[profile …]`
  whose name already exists *outside* its markers, because AWS tooling (botocore's strict config
  parser) rejects a config with a duplicate section and then fails every `aws`/SDK call. Update account list skips
  and reports the conflicting profiles.
- **Processes, not shells.** `creds` runs via `Process` with an absolute path and argument
  arrays — never through a shell. Profile names are validated against `[A-Za-z0-9._-]+` before use,
  so they can never inject shell text. credsd-app launches no terminal and sends no Apple Events.
- **One network path, opt-in, no telemetry.** credsd-app sends no telemetry and makes no background
  network calls. Its only network call is the optional update check (below). It never calls AWS
  itself: **Update account list** asks the local credsd daemon over its Unix socket for
  `credential/accounts` and `credential/roles`, and the daemon uses the sign-in it already holds. The
  socket is line-delimited JSON-RPC; the client reads at most 1 MiB per reply, times out every call,
  and sends only a credential name and, for roles, an account id. No token crosses it. Update account
  list never signs you in and reads only tiers that are already signed in; a tier that is signed out
  is left untouched.
- **The old `sso-session` block is removed on launch.** Earlier versions wrote a marked
  `sso-session-*` block to `~/.aws/config` for the AWS CLI sign-in that discovery used. On launch the
  app removes that block through the same backed-up, validated writer and says so once, unless a
  profile you wrote still has `sso_session = <name>` pointing at it (then it stays). A
  `[sso-session …]` section you wrote yourself has no credsd-app markers and is never touched.
- **Touch ID protects every sign-in started from credsd-app.** Both tiers require Touch ID
  (LocalAuthentication, **biometrics only** — `deviceOwnerAuthenticationWithBiometrics`, no
  device-passcode fallback; it fails closed if biometrics are unavailable). The **Personal** tier
  additionally asks you to type `prd` for a production-marked account; the **Agent** tier never
  asks for a typed word. A newly found account whose name contains `prod` or `prd` starts marked. You
  can mark or unmark any account, and unmarking it also needs the typed `prd`. Be clear about the scope: Touch ID guards the sign-in **you start in this
  app**; it is **not** a system-wide gate on credsd. Any process running as you can still run `creds
  login` on its own, and a `creds get` can itself start a login when a session is needed — credsd-app
  cannot prevent that (see [Same-user limit](agent-boundary.md#same-user-limit)).
- **Personal is signed out of credsd when the app is done with it.** On the time limit, when you
  deactivate Personal, when you switch to Agent, when you give `[default]` back while Personal is active,
  on quit, log out and power-off, and at launch, credsd-app
  asks credsd to sign the Personal credential out (`credential/logout` over the socket), even when
  rewriting `[default]` fails. Only credsd's own answer counts: an error, a timeout or an unknown reply
  is a failure, kept pending for that credential (removing the integration in Settings signs it out
  too, and so do the Personal card's **Sign out** and **Sign out all**), and retried
  (on refresh, wake and launch), with one banner and notification per failure. If AWS could not end its
  own session, the credential is still signed out locally and the app says the AWS session may stay
  live. Quit and power-off wait 5 seconds at most; launch is the backstop. Between a sign-in and the time limit, any process running as
  you can still `creds get` Personal (see [Same-user limit](agent-boundary.md#same-user-limit)).
- **No auto-update; the only other network path is the update check.** The app never updates itself.
  The only network path is the optional **update check**: it reads only GitHub's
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
  `gh attestation verify credsd-app-vX.Y.Z-macos-arm64.zip -R Qbandev/credsd-app --source-ref
  refs/tags/vX.Y.Z --signer-workflow Qbandev/credsd-app/.github/workflows/release.yml`.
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
