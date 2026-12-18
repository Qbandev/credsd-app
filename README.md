<p align="center">
  <img src="docs/screenshots/app-icon.png" width="96" height="96" alt="credsd-app icon">
</p>

<h1 align="center">credsd-app</h1>

<p align="center">
  <strong>AWS sign-in and profile switching from your Mac's menu bar,<br>with a policy-limited tier for AI agents.</strong>
</p>

<p align="center">
  <a href="https://github.com/Qbandev/credsd-app/releases/latest"><img src="https://img.shields.io/github/v/release/Qbandev/credsd-app?sort=semver&label=release" alt="Latest release"></a>
  <a href="https://github.com/Qbandev/credsd-app/actions/workflows/ci.yml"><img src="https://github.com/Qbandev/credsd-app/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B%20·%20Apple%20silicon-000000?logo=apple" alt="macOS 14+ on Apple silicon">
  <img src="https://img.shields.io/badge/credsd-0.4.x-FF9900" alt="Needs credsd 0.4.x">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT License"></a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/panel-agent-active-dark.png">
    <img src="docs/screenshots/panel-agent-active-light.png" width="420" alt="The credsd-app menu-bar panel with an Agent profile active">
  </picture>
</p>

credsd-app is a native macOS menu-bar app for [credsd](https://github.com/aws/credential-daemon), the
open source AWS Credential Daemon. It finds your IAM Identity Center accounts and roles, signs you in
with Touch ID, and gives you the exact profile name to use in any terminal.

## Why

AI agents and scripts need AWS access, but they should not get your full permissions. credsd-app
gives every role two profiles. **Agent** is for agents and scripts, within its policy. **Personal** is your
own access. You choose which one a terminal or an agent uses, in one click.

## Highlights

- 🔐 **Two tiers per role.** Agent (within its policy) and Personal (your permissions), side by side.
- 👆 **Touch ID on every sign-in.** Personal sign-ins to accounts you mark as production also ask you to type `prd`.
- ⏱️ **Personal expires.** A Personal sign-in ends after 1 hour by default. The app deactivates it and signs it out of credsd.
- 🐚 **Works in any shell.** Copy `export AWS_PROFILE=<profile>` or `--profile <profile>`. Your dotfiles
  are never touched.
- 🙈 **Never handles your keys.** Credentials reach your tools only through credsd. Account IDs are
  masked everywhere.
- 🪶 **Small and native.** SwiftUI and Apple frameworks only. No telemetry. Handles 50+ accounts.

## How it works

```mermaid
flowchart LR
    you([You]) -- "Touch ID sign-in" --> app["credsd-app<br/>(menu bar)"]
    app -- "accounts, roles,<br/>sign-in and sign-out" --> credsd["credsd daemon"]
    credsd -- "IAM Identity Center" --> aws[("AWS")]
    app -- "writes Agent and<br/>Personal profiles" --> config["~/.aws/config"]
    tools["Terminals, scripts,<br/>AI agents"] -- "AWS_PROFILE" --> config
    config -- "credential_process =<br/>creds get" --> credsd
```

credsd holds the sessions. credsd-app only writes profiles whose `credential_process` asks credsd,
so your tools never see a stored key.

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

<details>
<summary><strong>Other ways to install</strong> (release script, build from source)</summary>

From a clone of the repository:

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

For a source build, copy `dist/credsd-app.app` to `~/Applications`.

</details>

System-wide installs, local builds and uninstall are in [docs/install.md](docs/install.md). To check
that a release is genuine, see [Trust a release](docs/install.md#trust-a-release).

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

## Screenshots

<table>
  <tr>
    <td align="center" width="50%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/review-results-dark.png">
        <img src="docs/screenshots/review-results-light.png" alt="The Update account list review window">
      </picture>
      <br><sub><b>Update account list</b>: review every profile before it is written</sub>
    </td>
    <td align="center" width="50%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/gate-production-dark.png">
        <img src="docs/screenshots/gate-production-light.png" alt="Production sign-in with Touch ID and typed prd">
      </picture>
      <br><sub><b>Production sign-in</b>: Touch ID and a typed <code>prd</code></sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/panel-personal-timebox-dark.png">
        <img src="docs/screenshots/panel-personal-timebox-light.png" alt="The Personal card counting down its time limit">
      </picture>
      <br><sub><b>Personal time limit</b>: signed out when it runs out</sub>
    </td>
    <td align="center" width="50%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/takeover-confirm-dark.png">
        <img src="docs/screenshots/takeover-confirm-light.png" alt="The one-time default takeover confirm sheet">
      </picture>
      <br><sub><b>Taking over <code>[default]</code></b>: once, with the exact diff</sub>
    </td>
  </tr>
</table>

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
