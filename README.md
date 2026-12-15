# credsd-app

> Unofficial community app. Not an AWS project and not affiliated with AWS. It uses the open source
> AWS Credential Daemon (https://github.com/aws/credential-daemon).

A native macOS menu-bar app (SwiftUI) with a tiny companion CLI that make it easy to use
[credsd](https://github.com/aws/credential-daemon) — the `creds` daemon that serves AWS credentials
through `credential_process` — to sign in to AWS IAM Identity Center and switch between AWS
profiles. It discovers your accounts and roles, lists them, signs the right credential in and out,
and hands you the exact profile name to use in any shell.

credsd-app is organisation-agnostic: it hard-codes no org, SSO start URL, account, account ID, role
or profile name. Everything comes from `~/.aws/config`, `creds` output and a small app config file.

## Contents

- [Screenshots](#screenshots)
- [Quick start](#quick-start)
- [What it does](#what-it-does)
- [The two tiers](#the-two-tiers)
- [First-run setup](#first-run-setup)
- [The active profile for new terminals](#the-active-profile-for-new-terminals)
- [Using a profile](#using-a-profile)
- [Install](#install)
- [Security at a glance](#security-at-a-glance)
- [Requirements](#requirements)
- [Troubleshooting](#troubleshooting)
- [Releasing](#releasing)
- [Uninstall](#uninstall)

Deeper reference lives under [`docs/`](docs/): the [Agent boundary](docs/agent-boundary.md), the full
[security model](docs/security.md), [requirements and configuration](docs/configuration.md),
[releasing](docs/releasing.md), and [troubleshooting](docs/troubleshooting.md).

## Screenshots

Rendered on a Mac from fake fixture data (no real account, URL, or secret). See
[`docs/screenshots/`](docs/screenshots/) for how they are generated.

| | |
|---|---|
| ![Menu-bar panel, Agent active](docs/screenshots/panel-agent-active-light.png) | ![Personal active with time-box](docs/screenshots/panel-personal-timebox-light.png) |
| Menu-bar panel with an Agent profile active | A Personal profile active, with its auto-expiry countdown |
| ![Production sign-in gate](docs/screenshots/gate-production-light.png) | ![Take over the default](docs/screenshots/takeover-confirm-light.png) |
| Production Personal sign-in (Touch ID + typed `prd`) | One-time `[default]` takeover confirm |
| ![First-run wizard](docs/screenshots/wizard-tools-light.png) | ![Settings → General](docs/screenshots/settings-general-light.png) |
| First-run wizard | Settings → General (includes the Personal time limit) |

## Quick start

1. **Install** the app ([Install](#install)) and the `creds` daemon (and, for discovery only, the AWS
   CLI v2).
2. **Open credsd-app.** The first time, a short [stepped wizard](#first-run-setup) confirms the tools,
   your IAM Identity Center integration, and which `creds` credential is Agent vs Personal, then runs
   the first **Update account list**.
3. **Sign in and use a profile.** Expand an account, click **Agent** or **Personal** on a role
   (Touch ID), and copy the exact `export AWS_PROFILE=<profile>` it shows.

`credsd-app doctor` checks the tools and prints exactly where it looked for each binary.

## What it does

- **Menu-bar item** with small dots showing which tiers are signed in, and **one compact panel**
  (SwiftUI `MenuBarExtra`): a plain-words legend, global **Activate all** / **Sign out** per tier,
  and a scrollable account list (fits 50+ accounts; a search field appears past 10).
- **Flat account list.** Accounts are listed exactly as the portal returns them, grouped by name.
  Click an account to expand its roles; each role offers **Agent** (read-only) and/or **Personal**
  (your own permissions), each showing the exact profile name after sign-in.
- **How to use.** Clicking a tier signs that credential in if needed, then shows the exact profile
  name with copy buttons for `export AWS_PROFILE=<profile>` and `--profile <profile>` (shell-quoted,
  validated). **Nothing is written to any shell file** — the profiles work in any shell.
- **Device-code sign-in.** When credsd needs an IAM Identity Center re-auth, credsd-app surfaces the
  device code (and verification host) so you can confirm the browser shows the same one. The code is
  never logged.
- **Per-tier status** from `creds list --format json`, refreshed at launch, when the panel or
  Settings opens, after an action, and on a light timer (at most every 5 minutes) — never faster.
- **Production marks.** A production-marked account shows a red **PRD** tag and requires typing `prd`
  on a Personal sign-in. A newly discovered account whose name contains `prod`/`prd` starts marked (a
  safe first-seen default); you can mark/unmark any account (unmarking also needs typed `prd`), and
  re-discovery never re-marks one you unmarked.
- **Update account list** (optional, on-demand): signs in to the portal **only to read** your
  accounts and roles, writes the Agent/Personal profiles into `~/.aws/config`, then signs the portal
  session back out. It **creates no AWS credentials**, is **not needed for daily use**, and nothing
  refreshes it automatically — the panel shows "Last refreshed …".
- **CLI**: a deliberately tiny `credsd-app doctor` for first-run checks; everything else is in the app.

## The two tiers

| Tier (label) | Purpose | Prompt |
|---|---|---|
| **Agent** (`agent`) | read-only (for AWS APIs, within the boundary) access for AI agents and scripts | Touch ID |
| **Personal** (`operator`) | your own permissions | Touch ID, plus typed `prd` for a marked-production account |

Both tiers require Touch ID to **sign in** — there is no un-gated sign-in. (Activating an
already-signed-in **Agent** profile as the default is one click; a **Personal** activation always
re-confirms with Touch ID — see [The active profile for new terminals](#the-active-profile-for-new-terminals).)
The **display labels** are *Agent*
and *Personal*; the underlying credsd **credential names** are `agent` and `operator` by default and
are fully configurable. For each account and role, Update account list generates **both** profiles.
Each profile uses

```
credential_process = creds get --credential <tier> --account <id> --role <role> --format credential-process
```

The `--format credential-process` flag is required: it makes `creds get` emit the JSON shape AWS SDKs
expect. credsd-app builds this line in exactly one place (`CredentialProcessLine`), which validates
every value.

The **Agent** tier should be given a read-only **boundary** (a credsd scope-down policy) — see
[docs/agent-boundary.md](docs/agent-boundary.md) for what it does, what it does **not** stop (the
same-user limit), the `ROLE_NOT_ALLOWED` rule, and a ready-to-adapt example policy.

> **AWS SDK for Go v1 only:** these profiles (and the managed `[default]`) live in `~/.aws/config`,
> which the Go SDK v1 ignores unless you set `AWS_SDK_LOAD_CONFIG=1`. The AWS CLI, the Go SDK v2, and
> the other SDKs read `~/.aws/config` by default.

## First-run setup

Open credsd-app; until an integration is configured the panel shows a **stepped wizard** with
**Back**/**Next**, each step gating **Next** until it is satisfied:

1. **Tools** — confirms `creds` and `aws` were both found. If one is missing, install it and click
   **Re-check**; `credsd-app doctor` shows where credsd-app looked and why a candidate was rejected.
2. **Integration** — a display name, IAM Identity Center **start URL** and **SSO region** (prefilled
   from an existing `sso-session` if present).
3. **Credentials** — pick the credsd credential for each tier; the Agent/Personal suggestion comes
   from each credential's declared `identity_type`. At least one tier is required.
4. **Review** — **Save and Update account list** fills the editable defaults, creates the matching
   `sso-session` block if missing, and runs the first **Update account list**. You can change
   everything later in **Settings → Integration**.

Then expand an account, click **Agent** or **Personal** on a role, and copy the profile name it
shows. The panel and **Settings → Production** show the same accounts by their portal name, plus any
**hand-written** `~/.aws/config` profiles below them, read-only and clearly labeled — credsd-app never
signs in or writes to those.

## The active profile for new terminals

Each role row shows the role name, the **AWS region** it declares in `~/.aws/config` (a small tag,
never guessed), and an Agent and/or Personal action with the exact profile name. The sliders icon
opens an editor to rename a role's profiles and set their region (validated; saved to `config.json`
and rewritten on the next Update account list).

- **Shell overrides.** If your login shell exports a variable that overrides the active default (for
  example `AWS_PROFILE`), the **Active** line shows a warning, because a brand-new terminal would use
  that instead. credsd-app detects this by running your own login + interactive shell with every
  inherited `AWS_*` scrubbed, off the main thread, stdin from `/dev/null`, with a 5-second timeout —
  so it reflects what *your* shell exports. Because that re-runs your shell startup files, it probes
  only **once per launch** and after an Update account list — never on the idle timer.
- **Activate a profile for new terminals.** Double-click a role row (or its toggle, or **Activate** in
  its menu) to point `~/.aws/config` `[default]` at that profile. The **Active** line shows what is
  active and its tier. **Both tiers can be activated:**
  - **Agent** is one click — making read-only access the default needs no confirmation.
  - **Personal** always asks for **Touch ID**, plus typing **`prd`** when the account is marked
    production. A Personal activation is **time-boxed**: it auto-deactivates after the limit set in
    **Settings → General → Personal activation** (15 minutes, 1 hour, or 4 hours; default 1 hour),
    and the Active line shows the time remaining. **Agent** activations have no time limit.
- **Taking over `[default]` (one time).** The first time you activate, credsd-app asks to **manage your
  default**: it moves your existing `[default]`'s region and output into a clearly marked managed
  block and leaves it empty of credentials until a profile is active. Your original `[default]` is
  saved, and the confirm sheet shows the exact masked diff first. If another profile uses
  `source_profile = default`, the sheet warns and lists it. A static `[default]` in
  `~/.aws/credentials` **blocks** activation until you remove it. Restore your own default any time
  with **Give [default] back** in **Settings → Profiles**.
- **Deactivating.** Deactivate from the **Active** line or a row's menu. credsd-app also deactivates
  **automatically** when the tier's session expires or is signed out, when a Personal activation's
  time-box elapses, and when you **quit the app, log out, or shut the Mac down** — so a new terminal
  is never left pointing at a profile whose session is gone. If another source (a `[default]` in
  `~/.aws/credentials`, static `AWS_*` keys, or a container/web-identity default) would still hand new
  terminals credentials, the message says so instead of claiming there is no AWS access.

Some **environment variables take precedence over `[default]`** (`AWS_PROFILE`, static `AWS_*` keys,
`AWS_CONFIG_FILE`). credsd-app detects these and warns in the Active header, naming the variable (never
its value). See [docs/security.md → Shell variables](docs/security.md#shell-variables-that-override-the-active-profile)
for how to find and remove one.

## Using a profile

credsd-app does not change your shell. After signing a credential in, copy either string it offers:

```bash
export AWS_PROFILE=<profile>     # for the rest of this shell
aws s3 ls --profile <profile>    # for a single command
```

The profiles are ordinary `~/.aws/config` profiles, so they work in any shell and with any AWS SDK or
tool that reads `AWS_PROFILE` / `--profile`. credsd-app never edits your dotfiles, `~/.zshrc` or
`~/.aws/credentials`, and depends on no external profile switcher.

## Install

Install a published release (recommended) or build from source. The macOS CI job runs
`scripts/install-check.sh`, which performs these exact steps end to end, so the instructions below
cannot drift from what actually works.

<!-- README-INSTALL-COMMANDS:BEGIN -->
### Option 1 — install a release (recommended)

Each release is an **ad-hoc signed app in a `.zip` with a matching SHA-256 checksum** (not notarised
and not Developer-ID signed). Download the `.zip`, verify its SHA-256 checksum, and install to
`~/Applications/credsd-app.app`:

```bash
./scripts/install-from-release.sh latest
```

`latest` installs the newest release; pass a tag (for example `v0.1.0`) to pin one, or `--run
<run-id>` to install a PR/branch build from its CI run. The script binds the `.sha256` to the exact
`.zip` it extracts and verifies the checksum **before** extracting the app, clearing the quarantine
attribute only after it passes. It never uses `sudo` and leaves no temp files behind.

A checksum proves **integrity**, not **authenticity**: the app is only ad-hoc signed, so on first
launch right-click the app and choose **Open** (or run `xattr -dr com.apple.quarantine
~/Applications/credsd-app.app`). The release workflow also enforces a per-commit signed-owner gate;
that guarantee is real only when the repository protections in
[docs/releasing.md](docs/releasing.md) are turned on — verify a release against those settings, not
against this document.

### Option 2 — build from source

SwiftPM-first — builds with the Command Line Tools alone (no full Xcode):

```bash
swift build -c release --product credsd-app
./scripts/build-app.sh release
```

<!-- README-INSTALL-COMMANDS:END -->

`swift build -c release --product credsd-app` builds `CredsdAppCore` and the `credsd-app` CLI; copy
`.build/release/credsd-app` onto your `PATH`. `./scripts/build-app.sh release` assembles, ad-hoc
codesigns (hardened runtime), and zips the menu-bar app; copy `dist/credsd-app.app` to
`~/Applications/`. `CredsdAppCore` and the CLI build and test on both macOS and Linux (`swift test`);
on macOS the tests need a full Xcode (XCTest), on Linux the bundled swift-corelibs XCTest.

### Install for just you, or for everyone

By default the app installs to **`~/Applications/credsd-app.app`** (just you, no password). Add
**`--system`** to install to **`/Applications/credsd-app.app`** for everyone:

```bash
./scripts/install-from-release.sh --system latest
```

`--system` still downloads, verifies, unpacks and checks the signature **unprivileged**; only the
final move into `/Applications` uses `sudo` once, leaving the app owned `root:admin`.

### Option 3 — build, install and render a local build

To try a change before it ships, one command runs the tests, builds, ad-hoc signs and verifies the
app exactly as CI does, quits any running copy, installs it and opens it:

```bash
./scripts/install-local.sh            # install to ~/Applications
./scripts/install-local.sh --system   # install to /Applications (one sudo prompt)
```

To review the UI without opening the app, render every screen (light and dark) into a folder:

```bash
./scripts/render-local.sh ./screens          # render all screens
./scripts/render-local.sh ./screens --docs   # also refresh docs/screenshots/
```

Both scripts are macOS-only and write only inside the repository and the destination you give them.
`scripts/install-check.sh` (macOS CI) proves the Option 1 flow end to end, including that a tampered
zip is rejected; it **cannot** test Touch ID, a real sign-in, or the menu-bar UI, which need a
signed-in Mac with a person present.

## Security at a glance

credsd-app is built so it **never handles your secrets**. The full model is in
[docs/security.md](docs/security.md); the essentials:

- **No lasting secrets** — it never reads, logs, stores or displays your access keys or session
  tokens; credentials reach tools only through credsd's `credential_process`. The one secret it
  touches is the short-lived SSO access token, which Update account list holds in memory to read your
  account list and never logs, stores or displays (see [docs/security.md](docs/security.md)).
- **Account IDs are masked** to `<acct>` everywhere (UI, logs, diffs, errors).
- **Safe config writes** — every `~/.aws/config` change is atomic and backed up first, and never
  touches `~/.aws/credentials` or your dotfiles. After setup, writes only change lines inside a
  clearly marked managed block; the one-time takeover that creates that block also moves your existing
  `[default]` and shows a masked diff you confirm first.
- **Processes, not shells** — `creds`/`aws` run with absolute paths and argument arrays; profile
  names are validated so they can never inject shell text.
- **Touch ID on every sign-in** (biometrics only, fails closed), plus typed `prd` for a
  production-marked account on the Personal tier.
- **Two user-triggered network paths, no telemetry** — Update account list (AWS portal, read-only)
  and the optional update check (reads the GitHub release only). The app never updates itself.

The Agent tier is low-privilege but **not a sandbox between same-user processes** — see
[docs/agent-boundary.md](docs/agent-boundary.md).

## Requirements

- macOS 14 or later.
- credsd **0.3.x (pre-release)** — credsd-app targets the v0.3.0 output shapes; `doctor` fails clearly
  on any other version.
- For **Update account list** only: the official AWS CLI v2 and an `sso-session` block in
  `~/.aws/config`.

`credsd-app doctor` prints every location it checked for `creds` and `aws` and the one it picked. For
the full binary-resolution rules and the `config.json` schema (including `credsBinaryPath` /
`awsBinaryPath`), see [docs/configuration.md](docs/configuration.md).

## Troubleshooting

credsd-app logs through Apple's Unified Logging (`os.Logger`); every line is redacted (account IDs
masked, anything token/key/secret-shaped dropped). Read recent logs with:

```bash
log show --last 1h --info --predicate 'subsystem == "io.github.qbandev.credsd-app"'
```

You can also turn on **Settings → General → Save diagnostic log to a file** (redacted, rotated). For
log categories, Console.app, the symlinked-config refusal, and opening the window, see
[docs/troubleshooting.md](docs/troubleshooting.md).

## Releasing

Versioning is automated by [`scripts/next-release.sh`](scripts/next-release.sh) from Conventional
Commits; the version is never set by hand, and **CI never commits source back**. Releases are gated by a per-commit check that
requires each commit on `main` to be a verified, owner-authored, non-co-authored commit (or a GitHub
web-flow merge of such commits). That guarantee is only real once the repository protections are
turned on. The full process and one-time setup are in [docs/releasing.md](docs/releasing.md).

**First release (`v0.1.0`).** The fresh `credsd-app` repo is bootstrapped as two signed commits — an
empty root tagged `v0.0.0`, then the first `feat:` with the whole tree — so the release workflow cuts
`v0.1.0` and not `1.0.0`. Run once on the Mac, copying the reviewed tree in with `git archive` (no
prior history) and with your signing key available:

```bash
CREDSBAR=~/code/credsbar; SHA=<reviewed-commit-sha>
mkdir credsd-app && cd credsd-app
git init -b main
git -C "$CREDSBAR" archive "$SHA" | tar -x          # tracked files only, no .git

git config user.name "<your-name>"
git config user.email "<an-email-verified-on-your-github-account>"
git config user.signingkey "<your-signing-key>"
git config commit.gpgsign true
git config tag.gpgsign true

git commit --allow-empty -S -m "chore: initial empty commit"
git tag -s v0.0.0 -m "v0.0.0 baseline"

./scripts/render-local.sh "$TMPDIR/credsd-screens" --docs   # renders docs/screenshots/, full set OUTSIDE the repo
git add -A
git commit -S -m "feat: credsd-app v0.1.0"

git remote add origin git@github.com:Qbandev/credsd-app.git
git push -u origin main
git push origin v0.0.0
```

See [docs/releasing.md](docs/releasing.md) for the optional local version check
(`./scripts/next-release.sh version`) and the repository protections to enable first.

## Not in the MVP (maybe later)

- **Native creds discovery** behind the existing `AccountDiscovery` protocol, once `creds` offers it.
- An **importer** for an existing setup.
- Launching a terminal, an agent-write break-glass tier, and multiple integrations were explored and
  left out to keep the MVP focused on: discover, list, sign in/out, and hand you the profile to use.

## Lightweight by design

No Electron, no web views, zero third-party dependencies — only Apple frameworks. The CLI is a tiny
subcommand switch; the whole package resolves with no external packages and ships no
`Package.resolved`. There is no tight polling loop (status refreshes at most every 5 minutes),
idle CPU is effectively zero, and resident memory typically stays well under ~60 MB.

## Uninstall

- Quit credsd-app and delete `~/Applications/credsd-app.app`.
- Remove `~/Library/Application Support/credsd-app/`, `~/.config/credsd-app/` and
  `~/Library/Logs/credsd-app/`.
- credsd-app never modified your dotfiles or `~/.aws/credentials`. To undo an Update account list,
  restore the timestamped `~/.aws/config.bak-…` backup it made.

See [CHANGELOG.md](CHANGELOG.md) for release notes.

## Security

To report a vulnerability, see [SECURITY.md](SECURITY.md). Please do not open a public issue.

## License

credsd-app is released under the [MIT License](LICENSE).
