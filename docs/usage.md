# Using credsd-app

How the app works day to day. For a one-minute overview, see the [README](https://github.com/Qbandev/credsd-app#readme).

## The panel

- **Menu-bar item** with small dots that show which tiers are signed in, and one compact panel: a
  card per tier with a plain-words description and **Sign in** or **Sign out**, and a scrollable
  account list. It fits 50+ accounts, and a search field appears once there is at least one profile.
- **Flat account list.** Accounts are listed as the portal returns them, grouped by name. Click an
  account to expand its roles. Each role offers **Agent** (within its policy) and/or **Personal** (your own
  permissions), each showing the exact profile name after sign-in.
- **Copy and use.** Clicking a tier signs that credential in if needed, then shows the profile name
  with copy buttons for `export AWS_PROFILE=<profile>` and `--profile <profile>` (shell-quoted and
  validated). Nothing is written to any shell file.
- **Sign-in link or device code.** The default credsd sign-in prints a link: the app opens it in
  your browser when it is an AWS `https` link, and shows it as selectable text with a **Copy**
  button in case it did not open. It never passes the link to another program. A
  credential set up with `--remote` uses a device code instead: `creds` opens the verification page
  and the app shows the code and host so you can check that the browser shows the same code. Neither
  the link nor the code is logged.
- **Status** comes from `creds list --format json`. It refreshes at launch, when the panel or Settings
  opens, after an action, and on a light timer of at most once every 5 minutes.
- **Production marks.** A production-marked account shows a red **PRD** tag and asks you to type
  `prd` on a Personal sign-in. A newly found account whose name contains `prod` or `prd` starts
  marked. You can mark or unmark any account (unmarking also needs `prd`), and a later update never
  re-marks an account you unmarked.
- **Update account list** asks credsd for the accounts and roles of each tier that is signed in and,
  after you review them, writes the Agent and Personal profiles into `~/.aws/config`. It never signs
  you in: sign in to Agent or Personal first. A tier that is signed out keeps its profiles untouched,
  and the review says which tier to sign in. It runs on its own the first time you sign in to a tier
  that has no profiles yet (once per app launch), and opens the review. After that it runs only when
  you ask: **Update now** in the panel footer, **Update account list** in the footer's ⋯ menu, or the
  button in **Settings → Profiles**. It creates no AWS credentials and is not needed for daily use.
  The panel shows when it last ran.

![The Update account list review window](screenshots/review-results-light.png)

![Personal profile active with its time limit](screenshots/panel-personal-timebox-light.png)

## The two tiers

| Tier (label) | Purpose | Prompt |
|---|---|---|
| **Agent** (`agent`) | Access for AI agents and scripts, limited by the [boundary](agent-boundary.md) | Touch ID |
| **Personal** (`operator`) | Your own permissions | Touch ID, plus typed `prd` for a production-marked account |

Both tiers need Touch ID to sign in. The labels are *Agent* and *Personal*. The credsd credential
names behind them are `agent` and `operator` by default. You pick them in the first-run wizard, and
Settings shows them but does not change them. For each account and role, Update account list writes
both profiles. Each profile uses:

```
credential_process = creds get --credential <tier> --account <id> --role <role> --format credential-process
```

The `--format credential-process` flag makes `creds get` print the JSON that AWS SDKs expect. The app
builds this line in one place (`CredentialProcessLine`), which validates every value.

> **AWS SDK for Go v1 only:** these profiles live in `~/.aws/config`, which Go SDK v1 ignores unless
> you set `AWS_SDK_LOAD_CONFIG=1`. The AWS CLI, Go SDK v2 and the other SDKs read it by default.

## First-run setup

Until an integration is set up, the panel shows a stepped wizard with **Back** and **Next**:

1. **Tools.** Confirms that `creds` was found. If it is missing, install it and click **Re-check**.
2. **Integration.** A display name and your **default region** (for example `us-east-1`), which new
   profiles use.
3. **Credentials.** Pick the credsd credential for each tier. The suggestion comes from each
   credential's `identity_type`. At least one tier is required.
4. **Review.** **Save and find my accounts** saves the settings and, if you are signed in, runs the
   first Update account list. If not, use **Sign in** on the panel's Agent or Personal card and the
   first Update account list runs when it completes (or click **Find my accounts** if you were
   already signed in). Later, **Settings → Profiles → Change…** edits the display name and default
   region. The credential names stay as you picked them here.

Profiles you wrote by hand in `~/.aws/config` show up below the portal accounts, read-only and
labeled. The app never signs in or writes to them.

![First-run wizard, Tools step](screenshots/wizard-tools-light.png)

## The default profile for new terminals

Each role row shows the role name, the AWS region it declares in `~/.aws/config` (never guessed), and
its Agent and/or Personal action. The sliders icon opens an editor to rename a role's profiles and set
their region.

- **Activate.** Double-click a role row (or use its toggle, or **Activate** in its menu) to point the
  `[default]` profile in `~/.aws/config` at that profile. The **Active** line shows what is active and
  its tier.
  - **Agent** is one click.
  - **Personal** always asks for Touch ID, plus `prd` for a production-marked account.
- **Personal time limit and sign-out.** A Personal sign-in lasts at most the limit in
  **Settings → General → Personal session** (15 minutes, 1 hour or 4 hours, default 1 hour). It is
  counted from when the app sees Personal signed in, whether or not Personal is the active default.
  When it runs out the app deactivates Personal and signs it out of credsd, so another program running
  as you can no longer `creds get` your Personal credentials without a new sign-in. The app also signs
  Personal out when you deactivate it, switch to Agent, quit, log out or shut down, and when it
  launches. Each time you sign in again with Touch ID. Agent has no time limit and the app never signs
  it out on its own.
- **Taking over `[default]` (one time).** The first time you activate, the app asks to manage your
  default. It moves your existing `[default]` region and output into a clearly marked managed block,
  which holds no credentials until a profile is active. Your original `[default]` is saved, and the
  confirm sheet shows the exact masked diff first. It warns if another profile uses
  `source_profile = default`. A static `[default]` in `~/.aws/credentials` blocks activation until you
  remove it. **Give [default] back** in **Settings → Profiles** restores your own default, and signs
  Personal out if it was the active profile.
- **Deactivating.** Use the **Active** line or a row's menu. The app also deactivates on its own when
  the tier's session ends, when the Personal time limit runs out, and when you quit the app, log out or
  shut down. If another source would still give new terminals credentials (a `[default]` in
  `~/.aws/credentials`, static `AWS_*` keys, or a container default), the message says so.

![One-time default takeover](screenshots/takeover-confirm-light.png)

## Shell variables that override the default

Some environment variables win over `[default]`: `AWS_PROFILE`, static `AWS_*` keys and
`AWS_CONFIG_FILE`. If your login shell exports one, the **Active** line shows a warning that names
the variable (never its value), because a new terminal would use it instead.

To check this, the app runs your own login and interactive shell once per launch and after an Update
account list. It scrubs every inherited `AWS_*` variable, reads stdin from `/dev/null` and stops
after 5 seconds. It never runs on the idle timer, because it re-runs your shell startup files. See
[how to find and remove one](security.md#shell-variables-that-override-the-active-profile).

![Shell variable warning](screenshots/panel-shell-override-light.png)

## Using a profile

The app does not change your shell. After a sign-in, copy either string it offers:

```bash
export AWS_PROFILE=<profile>     # for the rest of this shell
aws s3 ls --profile <profile>    # for a single command
```

The profiles are ordinary `~/.aws/config` profiles, so they work in any shell and with any AWS SDK or
tool that reads `AWS_PROFILE` or `--profile`. The app never edits your dotfiles or
`~/.aws/credentials`, and it needs no other profile switcher.

![Settings, General](screenshots/settings-general-light.png)

## Lightweight by design

No Electron, no web views and no third-party dependencies, only Apple frameworks. The CLI is a tiny
`doctor` command. Status refreshes at most every 5 minutes, idle CPU is close to zero, and memory
usually stays well under 60 MB.

## Not in this version

- An importer for an existing setup.
- Launching a terminal, a break-glass write tier for agents, and more than one integration were
  explored and left out to keep the app focused.
