# Install

The short version is in the [README](https://github.com/Qbandev/credsd-app#install). This page has
every option.

## Homebrew

```bash
brew install --cask Qbandev/tap/credsd-app
```

The app is ad-hoc signed, not notarized, so on first launch right-click it and choose **Open**.
Remove it with `brew uninstall --cask credsd-app`.

The options below run from a clone of the repository:

```bash
git clone https://github.com/Qbandev/credsd-app.git && cd credsd-app
```

## Option 1: install a release (recommended)

Each release is an ad-hoc signed app in a `.zip` with a matching SHA-256 checksum. It is not
notarized and not Developer ID signed.

```bash
./scripts/install-from-release.sh latest
```

`latest` installs the newest release. Pass a tag (for example `v0.1.0`) to pin one, or
`--run <run-id>` to install a PR or branch build from its CI run. The script ties the `.sha256` to
the exact `.zip` it extracts and checks it before extracting. It clears the quarantine attribute
only after the check passes, never uses `sudo` and leaves no temp files.

A checksum proves integrity, not authenticity. Because the app is only ad-hoc signed, right-click it
on first launch and choose **Open** (or run
`xattr -dr com.apple.quarantine ~/Applications/credsd-app.app`).

### Trust a release

To trust a release, check two things. First, the tag is signed with one of the SSH signing keys on
the owner's GitHub account (`curl -s https://api.github.com/users/Qbandev/ssh_signing_keys`), not
just with the key in
[.github/release-signers](https://github.com/Qbandev/credsd-app/blob/main/.github/release-signers),
which is a convenience copy and not a trust anchor. Second, the zip was built from that tag by the
release workflow:

```bash
gh attestation verify credsd-app-vX.Y.Z-macos-arm64.zip -R Qbandev/credsd-app \
  --source-ref refs/tags/vX.Y.Z \
  --signer-workflow Qbandev/credsd-app/.github/workflows/release.yml
```

The exact commands for both checks are in [releasing.md](releasing.md#verify-a-release-users).

### Just you, or everyone

By default the app goes to `~/Applications/credsd-app.app` (just you, no password). Add `--system`
to install to `/Applications/credsd-app.app` for everyone:

```bash
./scripts/install-from-release.sh --system latest
```

`--system` still downloads, verifies, unpacks and checks the signature without privileges. Only the
final move into `/Applications` uses `sudo`, once, and leaves the app owned by `root:admin`.

## Option 2: build from source

This needs only the Command Line Tools, not a full Xcode:

```bash
swift build -c release --product credsd-app
./scripts/build-app.sh release
```

The first command builds `CredsdAppCore` and the `credsd-app` CLI. Copy `.build/release/credsd-app`
onto your `PATH` to use `credsd-app doctor`. The second command assembles, ad-hoc signs (hardened
runtime) and zips the app. Copy `dist/credsd-app.app` to `~/Applications/`.

`CredsdAppCore` and the CLI build and test on macOS and Linux (`swift test`). On macOS the tests need
a full Xcode for XCTest. On Linux they use the bundled swift-corelibs XCTest.

## Option 3: build, install and render a local build

To try a change before it ships, one command runs the tests, builds, signs and verifies the app as CI
does, quits any running copy, installs it and opens it:

```bash
./scripts/install-local.sh            # install to ~/Applications
./scripts/install-local.sh --system   # install to /Applications (one sudo prompt)
```

To review the UI without opening the app, render every screen (light and dark) into a folder:

```bash
./scripts/render-local.sh "$TMPDIR/credsd-screens"          # render all screens
./scripts/render-local.sh "$TMPDIR/credsd-screens" --docs   # also refresh docs/screenshots/
```

Both scripts are macOS-only and write only inside the repository and the folder you give them. Point
that folder outside the repository, so the renders are never committed.
`scripts/install-check.sh` (macOS CI) tests the Option 1 flow end to end, including that a tampered
zip is rejected. It cannot test Touch ID, a real sign-in or the menu-bar UI, which need a person at a
signed-in Mac.

## Check the tools

`credsd-app doctor` (from a source build) checks that `creds` is installed and is a supported
version (0.4.x), that the credsd daemon answers, and that an integration and its credential names
are configured. It also prints every place it looked for `creds`, where the app is installed and how
to read the logs. The rules it uses are in [configuration.md](configuration.md).

## Uninstall

- Quit credsd-app and delete `~/Applications/credsd-app.app` (or `/Applications/credsd-app.app`).
- Remove `~/Library/Application Support/credsd-app/`, `~/.config/credsd-app/` and
  `~/Library/Logs/credsd-app/`.
- The app never changed your dotfiles or `~/.aws/credentials`. To undo an Update account list, restore
  the timestamped `~/.aws/config.bak-…` backup it made.
