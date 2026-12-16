# Requirements and configuration

The deep reference for what credsd-app needs installed, where it looks for the `creds` and `aws`
binaries, and the `config.json` file. The main [`README.md`](https://github.com/Qbandev/credsd-app#readme) links here.

## Requirements

- macOS 14 or later.
- credsd **0.3.x (pre-release)** — credsd-app targets the v0.3.0 output shapes (`creds list --format
  json`, boundary output, `credentials.toml` layout), and `doctor` fails clearly on any other
  version.
- For **Update account list** only: the official AWS CLI v2.9.0 or later (the first release with `sso-session` support) and an `sso-session` block in `~/.aws/config`.

## Where credsd-app looks for `creds`

credsd-app finds the `creds` client in the locations the upstream v0.3.0 install documents, in this
order, and uses the first one that is a regular, executable file (symlinks are followed) owned by
you or root and not world-writable, under directories that are likewise not world-writable and
group-writable only when root-owned with the `admin` group (gid 80) — the same ancestor rule credsd's
own installer applies:

1. the **`credsBinaryPath` you set** in `config.json` (there is no Settings field for it — edit the
   file). It must be an **absolute path**; a relative value is ignored;
2. a directory on the **PATH a login shell exposes** (so a Homebrew or custom install on your PATH is
   found — credsd ships no Homebrew formula at v0.3.0, so this is the only way such an install is
   picked up);
3. **`~/.local/bin/creds`** — the per-user ("Me only") pkg symlink;
4. **`/usr/local/bin/creds`** — the all-users pkg symlink, and the macOS build-from-source install;
5. **`~/Applications/Credsd.app/Contents/Resources/creds`** — the per-user app bundle;
6. **`/Applications/Credsd.app/Contents/Resources/creds`** — the all-users app bundle.

`credsd-app doctor` prints every location it checked and the one it picked, plus the reported `creds`
version. If yours is elsewhere, set `credsBinaryPath` to its full (absolute) path in `config.json`
(see [config.json](#configjson) below); there is no Settings field for it. (Locations are from the upstream
install guide and pkg scripts at tag v0.3.0:
[`docs/install.md`](https://github.com/aws/credential-daemon/blob/v0.3.0/docs/install.md),
[`docs/getting-started.md`](https://github.com/aws/credential-daemon/blob/v0.3.0/docs/getting-started.md),
and [`packaging/dist-scripts/postinstall`](https://github.com/aws/credential-daemon/blob/v0.3.0/packaging/dist-scripts/postinstall).
There is no documented AWS-CLI-installs-credsd path in v0.3.0 — only a pre-announced, not-yet-shipped
move of `aws sso login` into credsd — so credsd-app does not guess one.)

## config.json

Non-secret JSON at `~/Library/Application Support/credsd-app/config.json` (mode 600). It holds only the
integration and preferences (including your manual production marks, stored by account ID and never
shown) — never secrets or tokens. Override the path with `CREDSDAPP_CONFIG`. The app bakes in no
org-specific values; the Add form only fills the editable defaults described in First-run setup
(on save). You can also create this file directly with the same schema — this is how a
non-interactive or CI setup configures credsd-app without the UI.

To point credsd-app at a `creds` client outside the searched locations, add a top-level
`"credsBinaryPath"` key whose value is the **absolute** path to the binary (there is no Settings field
for it — a relative value is ignored). The path still has to pass the safety checks above (regular
executable owned by you or root, no world- or unsafe group-writable component) before it is used.

## Where credsd-app looks for the AWS CLI

The **AWS CLI** (used only by **Update account list**) is resolved with the **same rule as `creds` plus two
narrow additions**, because the AWS CLI is commonly installed with Homebrew, which `creds`'s rule
deliberately does not accept (credsd ships no Homebrew formula). It is searched in this order — the
configured `awsBinaryPath`, then `/usr/local/bin`, `/opt/homebrew/bin`, `/usr/bin`, then the
login-shell PATH — and works out of the box with the official AWS CLI pkg (`/usr/local/aws-cli`,
root-owned, symlinked from `/usr/local/bin/aws`), Homebrew on Apple Silicon (`/opt/homebrew`), and
Homebrew on Intel (`/usr/local`). The two additions over the `creds` rule are:

- **Homebrew prefixes.** A group-writable ancestor directory is accepted — beyond the root-owned
  `admin`-group case — only when it is owned by **you**, has group **admin**, is **not**
  world-writable, sits inside a known Homebrew prefix (`/opt/homebrew`, or on Intel a Homebrew-managed
  subdirectory of `/usr/local` such as `bin`, `Cellar`, `opt`, `lib`, …; `/usr/local` itself and its
  parents must still pass the plain root rule), and that prefix is **really Homebrew** —
  `<prefix>/bin/brew` exists and passes the same rule. A world-writable directory, a group-writable
  directory with a non-`admin` group, and a group-writable directory owned by another user are **never**
  accepted. These defaults match Homebrew's own ([default prefix](https://docs.brew.sh/Installation);
  [default ownership/permissions and the `admin` group](https://docs.brew.sh/FAQ#what-are-the-default-ownership-and-permissions-used-by-homebrew)).
- **Script interpreters.** Homebrew's `awscli` installs `aws` as a Python **script**. If the resolved
  target is a script, its `#!` interpreter must be an **absolute** path (never an `/usr/bin/env`-style
  shebang, which defers to an unvetted PATH) and must itself pass the AWS CLI rule. Homebrew's `aws`
  uses an absolute Homebrew `python` path, so it passes.

The `creds` rule is unchanged — it mirrors upstream credsd's installer exactly
([`docs/install.md`](https://github.com/aws/credential-daemon/blob/v0.3.0/docs/install.md),
`crates/credsd-daemon/src/install.rs` `ancestor_trusted`) — and still rejects a Homebrew chain. The
AWS CLI can be pinned with a top-level `"awsBinaryPath"` key — an **absolute** path (a relative value
is ignored) that passes the AWS CLI rule. `credsd-app doctor` prints an **AWS CLI** section listing
every candidate it checked (source, path, resolved target, and picked or the exact rejection reason),
runs `aws --version` for the picked one, and warns when the `admin` group has members other than you
(Homebrew makes no security promise when others can write its prefix). If no safe `aws` is found,
Update account list stops with a message naming which candidates were rejected and why, pointing to
`credsd-app doctor` and this `config.json` path; the AWS CLI is not needed for day-to-day sign-in.
(AWS CLI macOS install: [AWS Docs](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html#install-macos).)
