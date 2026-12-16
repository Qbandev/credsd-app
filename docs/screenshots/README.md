# Screenshots

The images the README and the docs embed live here. They are rendered on a Mac and committed by the
owner — never generated on Linux (the SwiftUI app does not build there), and never committed as
placeholders.

To (re)generate them, on a Mac with the repo checked out:

```bash
./scripts/render-local.sh ./screens --docs
```

That renders every screen (light and dark) into `./screens/` and copies the curated **light**
variants this folder needs into `docs/screenshots/`. Review them, then commit.

The renders use **fake fixture data only** (fictional account names, example portal URLs, a fake
device code) — never a real account ID, SSO start URL, or secret.

Files the README and docs reference:

| File | Screen |
|---|---|
| `panel-agent-active-light.png` | Menu-bar panel with an Agent profile active |
| `panel-personal-timebox-light.png` | Personal profile active with the time-box countdown |
| `panel-shell-override-light.png` | Active header warning that a shell variable overrides the profile |
| `gate-production-light.png` | Production Personal sign-in gate (Touch ID + typed `prd`) |
| `wizard-tools-light.png` | First-run wizard, Tools step |
| `takeover-confirm-light.png` | One-time `[default]` takeover confirm sheet |
| `settings-general-light.png` | Settings → General (includes the Personal activation time limit) |
| `review-results-light.png` | Policy / role review results |
