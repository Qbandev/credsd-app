# Troubleshooting

How to read credsd-app's logs and deal with common issues. The main [`README.md`](https://github.com/Qbandev/credsd-app#readme) links
here.

credsd-app uses Apple's [Unified Logging](https://developer.apple.com/documentation/os/logger)
(`os.Logger`). Every log line passes through a single redaction function that masks 12-digit account
IDs to `<acct>` and drops anything that looks like a token, key or secret — credsd-app never logs SSO
tokens, credential JSON, the stdout of `creds get`, or the contents of `~/.aws/config` or
`config.json`.

Events are logged at the `notice` level, which Apple **persists** to the on-disk store, so they
survive to be read after the fact with `log show` — `debug`/`info` may be memory-only without a
configuration profile, which is why earlier builds showed nothing in `log show`
([`OSLogType`](https://developer.apple.com/documentation/os/oslogtype)). Each line records the public
facts (event name, enum values, counts, exit codes, durations, binary paths, 8-char shas) publicly;
everything dynamic is logged privately and redacted. `credsd-app doctor` prints these same commands
and whether the file log is on.

- **Read recent logs** (subsystem is the app's bundle id):

```bash
log show --last 1h --info --predicate 'subsystem == "io.github.qbandev.credsd-app"'
```

- **Live logs in Terminal**:

```bash
log stream --level info --predicate 'subsystem == "io.github.qbandev.credsd-app"'
```

- **Console.app** — open it, select your Mac, and filter the subsystem to `io.github.qbandev.credsd-app`.
- **Log to a file** — turn on **Settings → General → Save diagnostic log to a file**. credsd-app then
  also writes the same redacted events, one line each (ISO-8601 timestamp, level, category,
  message), to `~/Library/Logs/credsd-app/credsd-app.log` (directory `0700`, file `0600`, created with
  `O_CREAT|O_EXCL|O_NOFOLLOW` and never following symlinks), rotating at 1 MB and keeping 3 files.
  The **Open log folder** button reveals it in Finder.
- **Sharing a log safely** — because every line is already redacted, the file is safe to attach to a
  bug report as-is. If in doubt, open it first and confirm no account IDs or secrets appear.

The categories are `gate`, `roleRefresh`, `sso`, `creds`, `config` and `app`, so you can narrow the
predicate, e.g. `subsystem == "io.github.qbandev.credsd-app" && category == "roleRefresh"`.

- **Opening the window** — credsd-app is a menu-bar app (no Dock icon by default). Clicking the
  menu-bar icon opens the panel; **Settings** opens only from the panel's **Settings** button, and
  comes to the front of other apps (the app briefly shows in the Dock while Settings is open).
  Launching the app again from Finder, Spotlight or the Dock shows the **same panel** as the
  menu-bar icon — or, if a Refresh-roles review window is open, brings that window to the front so
  reopening never hides work in progress. It never opens the Settings window on purpose.
- **`~/.aws/config` is a symlink** — credsd-app refuses to write through a symlinked `~/.aws/config`
  (it will not follow the link). If you keep `~/.aws/config` under a dotfile manager that symlinks
  it, point the manager at a real file in that location, or edit the file outside credsd-app.

> The bundle id is `io.github.qbandev.credsd-app` by default. If you change `CFBundleIdentifier` in
> `packaging/Info.plist`, use that value in the predicate instead.
