# AGENTS.md

Guidance for coding agents working in this repository. Keep changes small, tested, and faithful to
the invariants below.

## What this is

`credsd-app` is a native macOS menu-bar app (SwiftUI) plus a tiny CLI that drive
[credsd](https://github.com/aws/credential-daemon) to switch AWS profiles via IAM Identity Center.
It is organisation-agnostic: no org, account ID, SSO start URL, role, or profile name is hard-coded.

## Project layout

- `Sources/CredsdAppCore/` — all logic: INI parsing/validation, the managed `[default]` block,
  role-refresh, account discovery over the credsd socket, config read/write, gates, UI strings. Pure
  and platform-neutral; **builds and tests on Linux and macOS**.
- `Sources/CredsdAppCLI/` — the `credsd-app` CLI (`doctor`). Thin; builds on Linux and macOS.
- `Sources/CredsdAppApp/` — the SwiftUI menu-bar app (`CredsdAppApp`). **macOS only — does not build
  on Linux** (SwiftUI/AppKit). Holds `AppModel*`, the panel/settings views, and `ScreenSnapshots`.
- `Tests/CredsdAppCoreTests/` — XCTest for Core and the CLI. No mock frameworks; use in-memory fakes.
- `scripts/` — build/install/render/release helpers (see below).
- `docs/` — human docs and the GitHub Pages site (see **Docs map** below).
- `docs/screenshots/` — images for the README and docs, rendered on a Mac (see `docs/screenshots/README.md`).
- `Package.swift` — swift-tools 5.10, `.macOS(.v14)`. Three targets plus the test target.

## Docs map

- `README.md` is for people and should read in about a minute: tagline, hero image, requirements,
  install, quick start, why and highlights, the Agent boundary, screenshots and a docs table. Put
  detail in `docs/`, not in the README.
- The README install block between the `README-INSTALL-COMMANDS` markers must list exactly the
  commands in `scripts/install-check.sh`. `InstallDocsParityTests` compares only the lines inside
  fenced blocks there, so prose around them is free.
- Where things live: daily use in `docs/usage.md`, install and uninstall in `docs/install.md`, the
  boundary and its example policy in `docs/agent-boundary.md` (`ReadmeCredsExamplesTests` reads its
  `creds bootstrap` example), the security model in `docs/security.md`, binaries and `config.json`
  in `docs/configuration.md`, logs in `docs/troubleshooting.md`, releases in `docs/releasing.md`.
- `docs/` is also the GitHub Pages site (`docs/_config.yml` and `docs/index.md`), built by GitHub
  Pages from the `/docs` folder of `main` with no workflow. Links from `docs/` to files outside it
  use absolute `https://github.com/Qbandev/credsd-app/blob/main/...` URLs, so they work on GitHub
  and on the site.
- `examples/agent-boundary-readonly.example.json` must stay byte-for-byte equal to
  `AgentPolicy.readOnlyTemplateJSON` (`PolicyTemplateTests`, `ExamplePolicyTests` and CI check it).
  The README calls it an example that users review and apply themselves. Keep that wording true.

## Build and test

- **Core + CLI (Linux or macOS):**
  ```bash
  swift build        # CredsdAppCore + credsd-app CLI
  swift test         # the whole Core/CLI suite; must stay green and under ~5s
  ```
  On Linux the SwiftUI app target is skipped automatically. Most work and all unit tests happen here.
- **The app (macOS only):** `./scripts/install-local.sh` builds, tests, signs, verifies, installs to
  `~/Applications` (or `/Applications` with `--system`) and opens it. `--skip-tests` builds without
  running tests (needed when XCTest is unavailable). On a Command-Line-Tools-only Mac the SDK is
  chosen by `scripts/sdk-select.sh`.
- **Render the UI without launching (macOS only):** `./scripts/render-local.sh "$TMPDIR/credsd-screens"`
  renders every screen (light + dark) via SwiftUI `ImageRenderer` into a folder outside the repo; add
  `--docs` to also refresh the curated light screenshots under `docs/screenshots/`.
- **Headless renders:** native `Table`/`Toggle`/`Picker`/`Button` draw as opaque placeholders under
  `ImageRenderer`. New settings/controls that must appear in renders use the snapshot-safe styles
  (`PanelActionStyle`, `SettingsChoiceRow`, plain shapes) and branch on `PanelRenderMode.isSnapshot`.

## Invariants that must never break

- **Never write a secret anywhere.** No access keys, session tokens, or SSO tokens in code, logs,
  fixtures, diffs, or renders. Account IDs (12 digits) and SSO start URLs are masked/redacted; the
  shell probe reports a secret variable only as `set`, never its value.
- **Mostly the managed block in `~/.aws/config`.** After setup, writes touch only lines inside
  credsd-app's marked managed block; the one-time takeover also moves the user's existing `[default]`
  into that block. Never write `~/.aws/credentials` (the writer refuses any `/credentials` path).
- **One parser, one validating writer, one atomic primitive.** All INI header scans go through
  `INIHeader.sectionName`. Every `~/.aws/config` write goes through `AWSConfigFile.safeWrite` with
  `validateAsAWSConfig: true` (strict `AWSConfigValidator` first, timestamped backup, TOCTOU hash
  guard, symlink refusal). The atomic replace is `FileSafety.writeAtomicPrivate`.
- **Gates.** Both tiers require Touch ID to sign in. Personal additionally requires typing `prd` on a
  production-marked account. Activating Agent as `[default]` is one click; activating Personal needs
  Touch ID (plus `prd` on production). The Agent boundary is a status indicator only and is **never
  auto-accepted**: a changed boundary is only accepted through an explicit Agent sign-in, never as a
  side effect of activating a row.
- **Deactivate leaves nothing dangling.** Deactivation empties the managed `[default]`; it also runs
  on session loss, Personal time-box expiry, and app quit / logout / shutdown. Personal is also signed
  out of credsd (`credential/logout` over the socket) on time-box expiry, deactivate, switch to Agent, quit / power-off and
  launch, fail closed with a pending flag that is retried. Messages must be
  honest — never claim "no AWS access" when another default-credential source still applies.
- **Network only on explicit user action or opt-in, no telemetry.** The only network path is the
  optional update check (reads the GitHub release only; builds the release-page URL from a fixed
  template, never from the API response). Update account list and sign-out talk only to the local
  credsd socket; the app never calls AWS itself.

## Commit and release rules

- Commits are **GPG/SSH-signed by the repository owner**; author and committer are the owner. **No
  `Co-authored-by` or AI-attribution trailers.** One logical change per commit, Conventional Commits
  subject (`feat:`, `fix:`, `docs:`, `refactor:`, `chore:` …).
- **Never force-push.** Don't rewrite published history.
- Merging to `main` never publishes. A release starts only when the owner pushes an SSH-signed
  `vX.Y.Z` tag (`scripts/release-tag.sh`), checked by `scripts/verify-release-tag.sh` against the
  `RELEASE_SIGNING_KEYS` Actions variable. `scripts/gate-release-commits.sh` then checks the commits
  since the previous tag: merged pull requests with green required checks that bring in only
  GitHub-verified commits. Agents never create, push or move tags. See `docs/releasing.md`.

## What not to do

- Don't build or run the SwiftUI app on Linux, and don't assume app-layer changes are verified there
  — only a Mac can compile/run `CredsdAppApp`. Verify Core on Linux; call out app-only changes.
- Don't hard-code org/account/role/URL values or bake real data into fixtures — keep fixtures
  obviously fake.
- Don't add third-party dependencies; the package uses only Apple frameworks and ships no
  `Package.resolved`.
- Don't bypass `safeWrite`, invent a second INI parser, or write outside the managed block.
- Don't weaken a gate, auto-accept a changed boundary, or log anything dynamic without redaction.
- Don't delete code you haven't traced, and don't commit screenshots generated on Linux.
