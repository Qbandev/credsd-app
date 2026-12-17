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
