# credsd-app

AWS sign-in and profile switching from your Mac's menu bar, with a policy-limited tier for AI agents.

credsd-app is a native macOS menu-bar app for [credsd](https://github.com/aws/credential-daemon), the
open source AWS Credential Daemon. It finds your IAM Identity Center accounts and roles, signs you in
with Touch ID, and gives you the exact profile name to use in any terminal.

<p align="center">
  <img src="screenshots/panel-agent-active-light.png" width="380" alt="The credsd-app menu-bar panel with an Agent profile active">
</p>

## Start here

1. [Install](install.md) the app and [credsd](https://github.com/aws/credential-daemon).
2. Read [Using credsd-app](usage.md) for the panel, the two tiers and the default profile.
3. Set up the [Agent boundary](agent-boundary.md). The repo ships an example read-only policy that
   you review and apply yourself.

## Reference

- [Security model](security.md): what the app touches, and what it never does.
- [Configuration](configuration.md): requirements, where it finds `creds` and `aws`, and `config.json`.
- [Troubleshooting](troubleshooting.md): logs and common problems.
- [Releasing](releasing.md): how releases are cut, for maintainers.

Source, releases and issues: [github.com/Qbandev/credsd-app](https://github.com/Qbandev/credsd-app).
Released under the MIT License. credsd-app is a community project. It is not an AWS project and is
not affiliated with AWS.
