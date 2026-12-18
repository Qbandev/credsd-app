# Requirements and configuration

The deep reference for what credsd-app needs installed, where it looks for the `creds`
binary, and the `config.json` file. The main [`README.md`](https://github.com/Qbandev/credsd-app#readme) links here.

## Requirements

- macOS 14 or later.
- credsd **0.4.x (pre-release)** — credsd-app targets the v0.4.0 output shapes (`creds list --format
  json`, boundary output, `credentials.toml` layout) and its local socket API, and `doctor` fails
  clearly on any other version. credsd-app no longer needs the AWS CLI.

## How credsd-app reaches the daemon

**Update account list** and sign-out talk to the credsd daemon over its Unix socket (line-delimited
JSON-RPC: `credential/accounts`, `credential/roles`, `credential/logout`), not through `creds`. The
socket is the same one the `creds` client reaches: `~/Library/Application Support/credsd/credsd.sock`
when that path is a socket, otherwise `/var/run/credsd/credsd.sock`. credsd-app does not pass
`CREDSD_SOCKET` or the data-dir overrides to `creds`, and its own client ignores them too, so both
always reach the same daemon.

## Where credsd-app looks for `creds`

credsd-app finds the `creds` client in the locations the upstream v0.4.0 install documents, in this
order, and uses the first one that is a regular, executable file (symlinks are followed) owned by
you or root and not world-writable, under directories that are likewise not world-writable and
group-writable only when root-owned with the `admin` group (gid 80) — the same ancestor rule credsd's
own installer applies:

1. the **`credsBinaryPath` you set** in `config.json` (there is no Settings field for it — edit the
   file). It must be an **absolute path**; a relative value is ignored;
2. a directory on the **PATH a login shell exposes** (so a Homebrew or custom install on your PATH is
   found — credsd ships no Homebrew formula at v0.4.0, so this is the only way such an install is
   picked up);
3. **`~/.local/bin/creds`** — the per-user ("Me only") pkg symlink;
4. **`/usr/local/bin/creds`** — the all-users pkg symlink, and the macOS build-from-source install;
5. **`~/Applications/Credsd.app/Contents/Resources/creds`** — the per-user app bundle;
6. **`/Applications/Credsd.app/Contents/Resources/creds`** — the all-users app bundle.

`credsd-app doctor` prints every location it checked and the one it picked, plus the reported `creds`
version. If yours is elsewhere, set `credsBinaryPath` to its full (absolute) path in `config.json`
(see [config.json](#configjson) below); there is no Settings field for it. (Locations are from the upstream
install guide and pkg scripts at tag v0.4.0:
[`docs/install.md`](https://github.com/aws/credential-daemon/blob/v0.4.0/docs/install.md),
[`docs/getting-started.md`](https://github.com/aws/credential-daemon/blob/v0.4.0/docs/getting-started.md),
and [`packaging/dist-scripts/postinstall`](https://github.com/aws/credential-daemon/blob/v0.4.0/packaging/dist-scripts/postinstall).)

## config.json

Non-secret JSON at `~/Library/Application Support/credsd-app/config.json` (mode 600). It holds only the
integration and preferences (including your manual production marks, stored by account ID and never
shown) — never secrets or tokens. Override the path with `CREDSDAPP_CONFIG`. The app bakes in no
org-specific values; the first-run wizard writes the values you enter there (see
[First-run setup](usage.md#first-run-setup)) when you save. You can also create this file directly
with the same schema — this is how a non-interactive or CI setup configures credsd-app without the
UI.

To point credsd-app at a `creds` client outside the searched locations, add a top-level
`"credsBinaryPath"` key whose value is the **absolute** path to the binary (there is no Settings field
for it — a relative value is ignored). The path still has to pass the safety checks above (regular
executable owned by you or root, no world- or unsafe group-writable component) before it is used.

An older `config.json` keeps working: its `startURL`, `ssoSessionName` and `awsBinaryPath` keys are
ignored, a stored `ssoRegion` fills an empty `defaultRegion`, and the old keys are gone the next time
the app saves. **Downgrading** to a build from before this change after that loses the integration,
because those builds reject an integration with no start URL and SSO region; set it up again.
