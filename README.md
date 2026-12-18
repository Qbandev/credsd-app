# credsd-app

**AWS sign-in and profile switching from your Mac's menu bar, with a policy-limited tier for AI agents.**

macOS 14+ on Apple silicon · needs credsd 0.4.x

[![CI](https://github.com/Qbandev/credsd-app/actions/workflows/ci.yml/badge.svg)](https://github.com/Qbandev/credsd-app/actions/workflows/ci.yml)
[Latest release](https://github.com/Qbandev/credsd-app/releases/latest)

<p align="center">
  <img src="docs/screenshots/panel-agent-active-light.png" width="380" alt="The credsd-app menu-bar panel with an Agent profile active">
</p>

credsd-app is a native macOS menu-bar app for [credsd](https://github.com/aws/credential-daemon), the
open source AWS Credential Daemon. It finds your IAM Identity Center accounts and roles, signs you in
with Touch ID, and gives you the exact profile name to use in any terminal.

## Requirements

- macOS 14 or later on Apple silicon.
- [credsd](https://github.com/aws/credential-daemon) 0.4.x (pre-release). 0.3.x no longer works.
- A credsd credential for Agent, Personal, or both.
- No AWS CLI. credsd-app finds your accounts through the credsd daemon.

## Install

With Homebrew:

```bash
brew install --cask Qbandev/tap/credsd-app
```

The app is ad-hoc signed, not notarized. On first launch, right-click it and choose **Open**.

Or from a clone of the repository:

```bash
git clone https://github.com/Qbandev/credsd-app.git && cd credsd-app
```

<!-- README-INSTALL-COMMANDS:BEGIN -->
Install the latest release (checksum verified, into `~/Applications`):

```bash
./scripts/install-from-release.sh latest
```

Or build from source with the Command Line Tools:

```bash
swift build -c release --product credsd-app
./scripts/build-app.sh release
```
<!-- README-INSTALL-COMMANDS:END -->

For a source build, copy `dist/credsd-app.app` to `~/Applications`. System-wide installs, local
builds and uninstall are in [docs/install.md](docs/install.md). To check that a release is genuine,
see [Trust a release](docs/install.md#trust-a-release).

## Quick start

1. **Open credsd-app.** A short wizard checks that `creds` is installed, asks for a display name and
   your default region, and picks your Agent and Personal credsd credentials.
2. **Sign in.** Click **Sign in** on the Agent or Personal card and confirm with Touch ID. Your
   browser opens the AWS sign-in page (a credential set up with `--remote` shows a device code in the
   panel instead).
3. **Get your accounts.** The first sign-in finds your accounts and roles by itself and opens the
   **Update account list** review (if you were already signed in, the wizard opens it when it
   ends). Confirm it to write the profiles into `~/.aws/config`. **Update now** in the panel footer
   runs it again.
4. **Use it.** Copy the profile it shows:

   ```bash
   export AWS_PROFILE=<profile>
   ```

Double-click a role to make it the default for new terminals. A Personal sign-in ends after
1 hour (you can change that in Settings): the app deactivates it and signs Personal out of credsd.

## Why

AI agents and scripts need AWS access, but they should not get your full permissions. credsd-app
gives every role two profiles. **Agent** is for agents and scripts, within its policy. **Personal** is your
own access. You choose which one a terminal or an agent uses, in one click.

## Highlights

- **Two tiers per role.** Agent (within its policy) and Personal (your permissions), side by side.
- **Touch ID on every sign-in.** Personal sign-ins to accounts you mark as production also ask you to type `prd`.
- **Works in any shell.** Copy `export AWS_PROFILE=<profile>` or `--profile <profile>`. Your dotfiles
  are never touched.
- **Never handles your keys.** Credentials reach your tools only through credsd. Account IDs are
  masked everywhere.
- **Small and native.** SwiftUI and Apple frameworks only. No telemetry. Handles 50+ accounts.

## The Agent boundary

Agent can do only what its role and its **boundary** allow. The boundary is a scope-down policy that
credsd attaches to every Agent credential it issues.

The boundary in this repo is an **example**:
[`examples/agent-boundary-readonly.example.json`](examples/agent-boundary-readonly.example.json). It
is the read-only policy the app's **Save template…** button writes. Nothing applies it for you.
Review it against your own accounts, then apply it in **Settings → Profiles → Policy** or with
`creds boundary set`. The app calls the boundary **Policy**. Until one is set, Settings shows "No policy
yet. Agent can do everything its role allows."

No organization, account or role is built into the app. Everything comes from your own
`~/.aws/config` and credsd setup. A boundary limits the Agent credential, not other programs that run
as you. See [docs/agent-boundary.md](docs/agent-boundary.md).

## Screenshots

<table>
  <tr>
    <td><img src="docs/screenshots/gate-production-light.png" alt="Production sign-in with Touch ID and typed prd"></td>
    <td><img src="docs/screenshots/wizard-tools-light.png" alt="First-run wizard"></td>
    <td><img src="docs/screenshots/review-results-light.png" alt="The Update account list review window"></td>
  </tr>
  <tr>
    <td align="center">Production sign-in</td>
    <td align="center">First-run wizard</td>
    <td align="center">Update account list review</td>
  </tr>
</table>

## Documentation

| Guide | What it covers |
|---|---|
| [Using credsd-app](docs/usage.md) | Tiers, the default profile, production marks, shell overrides |
| [Install](docs/install.md) | Homebrew, release, source, system-wide, local builds, uninstall, trusting a release |
| [Agent boundary](docs/agent-boundary.md) | The example policy, how to apply it, what it does not stop |
| [Security model](docs/security.md) | What the app touches, and what it never does |
| [Configuration](docs/configuration.md) | Requirements, where it finds `creds`, `config.json` |
| [Troubleshooting](docs/troubleshooting.md) | Logs and common problems |
| [Releasing](docs/releasing.md) | For maintainers |

Coding agents start at [AGENTS.md](AGENTS.md).

## Security and license

Report vulnerabilities privately, as described in [SECURITY.md](SECURITY.md). Released under the
[MIT License](LICENSE).

credsd-app is a community project. It is not an AWS project and is not affiliated with AWS.
