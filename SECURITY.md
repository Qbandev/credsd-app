# Security policy

## Supported versions

Security fixes go into the latest `0.x` release only. Older releases are not patched, so update to
the newest release from the [Releases page](https://github.com/Qbandev/credsd-app/releases).

| Version         | Supported |
| --------------- | --------- |
| latest `0.x`    | yes       |
| older releases  | no        |

## Reporting a vulnerability

Please report security problems privately through GitHub private vulnerability reporting. Open the
repository's **Security** tab and click **Report a vulnerability**
(<https://github.com/Qbandev/credsd-app/security/advisories/new>). Do not open a public issue, pull
request or discussion for a security problem.

GitHub documents how this works in
[Privately reporting a security vulnerability](https://docs.github.com/en/code-security/security-advisories/guidance-on-reporting-and-writing-information-about-vulnerabilities/privately-reporting-a-security-vulnerability).

## What to include

- The credsd-app version (`credsd-app --version`) and your macOS version.
- What you did, what you expected, and what happened, with steps to reproduce.
- The impact as you see it, for example which file, profile or credential is exposed or changed.
- Logs or screenshots with account IDs, SSO start URLs, keys and tokens removed.

## Response

This is a one-person project, so responses are best effort. I aim to acknowledge a report within
7 days and to share a plan or a fix within 30 days. I will credit you in the advisory unless you ask
me not to.

## Scope

In scope:

- the menu bar app (`CredsdAppApp`)
- the `credsd-app` CLI
- the release workflow and its scripts (`.github/workflows/release.yml`, `scripts/`), including the
  published release zip and its checksum

Out of scope:

- [credsd](https://github.com/aws/credential-daemon), the AWS CLI and AWS IAM Identity Center
  themselves. Report those to their maintainers.
- Problems that need an attacker who already controls your macOS user account.
- The missing Developer ID signature and notarization of the release zip, which the README
  documents.
