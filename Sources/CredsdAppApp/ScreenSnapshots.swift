// compiled into DEBUG builds only (render-local.sh and CI render from a debug build); the release
// app never includes the headless renderer or its fixtures.
#if canImport(AppKit) && DEBUG
import AppKit
import SwiftUI
import CredsdAppCore

/// Headless screen renderer. Run the app binary with `CREDSDAPP_RENDER_DIR=<dir>` set and it
/// renders each UI screen to a PNG — in light and dark — instead of launching the menu bar, then
/// exits. CI uploads the PNGs as the `credsd-app-screens-<sha>` artifact so the redesign's layout
/// can be reviewed without a Mac. Fixtures use fake account names and never contain a real account
/// id (a 12-digit run), a start URL, or a secret.
@MainActor
enum ScreenSnapshots {
    /// One screen to render, at a fixed size, as a type-erased view. `inDocs` marks the curated
    /// screens the README embeds under docs/screenshots/ — the single source of truth for that set,
    /// rendered light and fit to content height (no fixed-canvas slack) when a docs dir is requested.
    struct Shot {
        let name: String
        let size: CGSize
        let view: AnyView
        var inDocs: Bool = false
    }

    static func run() {
        let dir = ProcessInfo.processInfo.environment["CREDSDAPP_RENDER_DIR"] ?? "screens"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // ImageRenderer needs AppKit initialised to lay out AppKit-backed controls; no run loop is
        // started (we render synchronously and exit).
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        var failures = 0
        var rendered = 0
        let all = shots()
        for shot in all {
            for scheme in [ColorScheme.light, .dark] {
                if render(shot, scheme: scheme, dir: dir, fitHeight: false) { rendered += 1 } else { failures += 1 }
            }
        }
        // The README embeds the curated light screens; when a docs dir is requested, render those
        // there fit to content height so the docs images have no empty canvas below the content.
        if let docsDir = ProcessInfo.processInfo.environment["CREDSDAPP_DOCS_DIR"], !docsDir.isEmpty {
            try? FileManager.default.createDirectory(atPath: docsDir, withIntermediateDirectories: true)
            var docsRendered = 0
            for shot in all where shot.inDocs {
                if render(shot, scheme: .light, dir: docsDir, fitHeight: true) { docsRendered += 1 } else { failures += 1 }
            }
            FileHandle.standardOutput.write(Data("rendered \(docsRendered) curated docs screen(s) to \(docsDir)\n".utf8))
        }
        let widthOK = assertPanelContentWidthWithinPanel()
        FileHandle.standardOutput.write(Data("rendered \(rendered) screen image(s) to \(dir), \(failures) failure(s)\n".utf8))
        exit(failures == 0 && widthOK ? 0 : 1)
    }

    /// Render assertion for the clipping bug: the panel's inner content, laid out at the panel's inner
    /// width, must never come out wider than that width. ImageRenderer reports the content's chosen
    /// size, so a row that refuses to wrap or truncate (e.g. a long badge combination) measures wider
    /// than `MainPanelView.contentWidth` here and fails the render run — before it can ship and clip.
    private static func assertPanelContentWidthWithinPanel() -> Bool {
        let width = MainPanelView.contentWidth
        let cases: [(String, AppModel)] = [
            ("clip-repro", Fixtures.clipRepro()),
            ("realistic", Fixtures.realistic()),
            ("no-agent-twin", Fixtures.noAgentTwin()),
            ("signed-up", Fixtures.signedUp()),
            ("shell-override", Fixtures.shellOverride()),
        ]
        var ok = true
        for (name, model) in cases {
            let content = PanelContent(layout: .panel,
                                       activeGate: .constant(nil),
                                       editingRow: .constant(nil),
                                       openSettings: {}, onUpdate: { _ in }, openSetup: {},
                                       openMainWindow: nil)
                .environmentObject(model)
            let renderer = ImageRenderer(content: content)
            renderer.proposedSize = ProposedViewSize(width: width, height: nil)
            var measured: CGFloat = 0
            renderer.render { size, _ in measured = size.width }
            if measured > width + 0.5 {
                FileHandle.standardError.write(Data(
                    "WIDTH ASSERTION FAILED: panel content '\(name)' laid out \(measured)pt wide, panel inner width is \(width)pt\n".utf8))
                ok = false
            }
        }
        if ok {
            FileHandle.standardOutput.write(Data("panel content width assertion passed (\u{2264} \(width)pt)\n".utf8))
        }
        return ok
    }

    /// Every screen to render. Grows as redesigned screens land; each binds to a fixture so the view
    /// instantiates exactly as it would in the app.
    static func shots() -> [Shot] {
        [
            Shot(name: "panel-first-run", size: CGSize(width: 380, height: 420),
                 view: AnyView(MainPanelView().environmentObject(Fixtures.firstRun()))),
            Shot(name: "panel-signed-up", size: CGSize(width: 380, height: 680),
                 view: AnyView(MainPanelView().environmentObject(Fixtures.signedUp()))),
            // an Agent profile active and a Personal profile active — the "Active:" header line,
            // the row checkmark/badge/highlight, and the filled menu-bar icon must all show.
            Shot(name: "panel-agent-active", size: CGSize(width: 380, height: 680),
                 view: AnyView(MainPanelView().environmentObject(Fixtures.agentActive())), inDocs: true),
            Shot(name: "panel-personal-active", size: CGSize(width: 380, height: 680),
                 view: AnyView(MainPanelView().environmentObject(Fixtures.personalActive()))),
            // a Personal profile active WITH the time-box running — the Personal card shows the
            // remaining time ("Signed in · 59m left"); on expiry the app deactivates and signs out.
            Shot(name: "panel-personal-timebox", size: CGSize(width: 380, height: 680),
                 view: AnyView(MainPanelView().environmentObject(Fixtures.personalTimeBoxActive())), inDocs: true),
            // a Personal row whose role has no Agent (read-only) twin shows the explaining label.
            Shot(name: "panel-no-agent-twin", size: CGSize(width: 380, height: 480),
                 view: AnyView(MainPanelView().environmentObject(Fixtures.noAgentTwin()))),
            // Clipping repro: long account names + a read-only-no-twin Personal row carrying the
            // production and hand-written badges, both tiers expired. Every row must stay in-panel.
            Shot(name: "panel-clip-repro", size: CGSize(width: 380, height: 820),
                 view: AnyView(MainPanelView().environmentObject(Fixtures.clipRepro()))),
            // the one-time [default] takeover confirm sheet, with the exact masked diff.
            Shot(name: "takeover-confirm", size: CGSize(width: 460, height: 420),
                 view: AnyView(TakeoverConfirmSheet(pending: Fixtures.pendingTakeover())
                    .environmentObject(Fixtures.signedUp())), inDocs: true),
            // an active profile plus a shell variable (AWS_PROFILE) that overrides it — the
            // Active header shows the one-line, secret-free warning with the "Learn more" link.
            Shot(name: "panel-shell-override", size: CGSize(width: 380, height: 680),
                 view: AnyView(MainPanelView().environmentObject(Fixtures.shellOverride())), inDocs: true),
            // the takeover sheet carrying the same shell-override warning above its buttons.
            Shot(name: "takeover-shell-override", size: CGSize(width: 460, height: 460),
                 view: AnyView(TakeoverConfirmSheet(pending: Fixtures.pendingTakeover())
                    .environmentObject(Fixtures.shellOverride()))),
            Shot(name: "panel-realistic", size: CGSize(width: 380, height: 1000),
                 view: AnyView(MainPanelView().environmentObject(Fixtures.realistic()))),
            Shot(name: "main-window", size: CGSize(width: 900, height: 1000),
                 view: AnyView(MainWindowView().environmentObject(Fixtures.realistic()))),
            Shot(name: "panel-empty", size: CGSize(width: 380, height: 480),
                 view: AnyView(MainPanelView().environmentObject(Fixtures.emptyAccounts()))),
            Shot(name: "panel-error", size: CGSize(width: 380, height: 720),
                 view: AnyView(MainPanelView().environmentObject(Fixtures.daemonDown()))),
            Shot(name: "panel-cli-missing", size: CGSize(width: 380, height: 1040),
                 view: AnyView(MainPanelView().environmentObject(Fixtures.cliMissing()))),
            Shot(name: "panel-signing-in", size: CGSize(width: 380, height: 780),
                 view: AnyView(MainPanelView().environmentObject(Fixtures.signingIn()))),
            Shot(name: "review-results", size: CGSize(width: 620, height: 700),
                 view: AnyView(ReviewWindowView().environmentObject(Fixtures.reviewResults())), inDocs: true),
            Shot(name: "review-progress", size: CGSize(width: 620, height: 240),
                 view: AnyView(ReviewWindowView().environmentObject(Fixtures.reviewProgress()))),
            Shot(name: "review-cancelling", size: CGSize(width: 620, height: 240),
                 view: AnyView(ReviewWindowView().environmentObject(Fixtures.reviewCancelling()))),
            Shot(name: "settings-profiles", size: CGSize(width: 560, height: 820),
                 view: AnyView(SettingsProfilesPane().environmentObject(Fixtures.settingsModel()))),
            Shot(name: "settings-production", size: CGSize(width: 560, height: 420),
                 view: AnyView(SettingsProductionPane().environmentObject(Fixtures.settingsModel()))),
            Shot(name: "settings-general", size: CGSize(width: 560, height: 320),
                 view: AnyView(SettingsGeneralPane().environmentObject(Fixtures.settingsModel())), inDocs: true),
            // the General pane with an available update surfaced (the "… is available" line + button).
            Shot(name: "settings-update-available", size: CGSize(width: 560, height: 360),
                 view: AnyView(SettingsGeneralPane().environmentObject(Fixtures.updateAvailable()))),
            Shot(name: "gate-production", size: CGSize(width: 380, height: 300),
                 view: AnyView(GateSheet(request: Fixtures.productionGate())), inDocs: true),
            Shot(name: "wizard-tools", size: CGSize(width: 460, height: 400),
                 view: AnyView(SetupWindowView().environmentObject(Fixtures.wizardStep(.tools))), inDocs: true),
            Shot(name: "wizard-integration", size: CGSize(width: 460, height: 440),
                 view: AnyView(SetupWindowView().environmentObject(Fixtures.wizardStep(.integration)))),
            Shot(name: "wizard-credentials", size: CGSize(width: 460, height: 440),
                 view: AnyView(SetupWindowView().environmentObject(Fixtures.wizardStep(.credentials)))),
            Shot(name: "wizard-review", size: CGSize(width: 460, height: 400),
                 view: AnyView(SetupWindowView().environmentObject(Fixtures.wizardStep(.review)))),
        ]
    }

    /// Render one screen. With `fitHeight` the canvas is pinned to the screen's width only and the
    /// height fits the content (no fixed-canvas slack) — used for the docs screenshots; otherwise the
    /// fixed size is used, as the full artifact set reviewed in CI expects.
    private static func render(_ shot: Shot, scheme: ColorScheme, dir: String, fitHeight: Bool) -> Bool {
        let suffix = scheme == .dark ? "dark" : "light"
        let background = scheme == .dark ? Color(white: 0.12) : Color(white: 0.98)
        let sized: AnyView = fitHeight
            ? AnyView(shot.view.frame(width: shot.size.width, alignment: .top))
            : AnyView(shot.view.frame(width: shot.size.width, height: shot.size.height, alignment: .top))
        let canvas = sized
            .background(background)
            .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: canvas)
        if fitHeight {
            renderer.proposedSize = ProposedViewSize(width: shot.size.width, height: nil)
        }
        renderer.scale = 2
        guard let cgImage = renderer.cgImage else {
            FileHandle.standardError.write(Data("FAILED to render \(shot.name)-\(suffix)\n".utf8))
            return false
        }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        let url = URL(fileURLWithPath: dir).appendingPathComponent("\(shot.name)-\(suffix).png")
        do { try data.write(to: url); return true } catch { return false }
    }
}

/// Fixture app state for the screen renders: fake account names, no real ids, no URLs, no secrets.
@MainActor
enum Fixtures {
    static func signedUp() -> AppModel {
        let model = AppModel()
        let integration = Integration(
            displayName: "Acme SSO",
            startURL: "https://example.awsapps.com/start",
            ssoRegion: "eu-west-1",
            defaultRegion: "eu-west-1",
            ssoSessionName: "acme",
            readOnlyTier: CredentialTierConfig(credentialName: "agent-ro"),
            operatorTier: CredentialTierConfig(credentialName: "me-op"),
            productionAccountIDs: ["acctProd"],
            accountNames: ["acctProd": "payments-prod", "acctDev": "data-staging"])
        var config = AppConfig()
        config.integration = integration
        config.lastRoleRefreshAt = Date(timeIntervalSinceNow: -7200)
        model.config = config
        model.readOnlySignedIn = true
        model.readOnlyStatus = .active
        model.operatorSignedIn = false
        // the app writes the read-only twin with a `-ro` suffix (ManagedProfileGenerator
        // uses suffix "ro"), and the review screen already shows `-ro`, so every main-list fixture uses
        // `-ro` too — the two screens must never disagree on the suffix the app really writes.
        model.config.recentProfiles = ["payments-prod-adminrole-ro"]
        model.accountGroups = [
            AccountGroup(accountID: "acctProd", accountDisplayName: "payments-prod", isProduction: true, roles: [
                RoleEntry(roleName: "AdminRole",
                          readOnlyProfileName: "payments-prod-adminrole-ro",
                          operatorProfileName: "payments-prod-adminrole", region: "eu-west-1"),
                RoleEntry(roleName: "ReadOnly",
                          readOnlyProfileName: "payments-prod-readonly-ro",
                          operatorProfileName: nil, region: "eu-west-1"),
            ]),
            AccountGroup(accountID: "acctDev", accountDisplayName: "data-staging", isProduction: false, roles: [
                RoleEntry(roleName: "Developer",
                          readOnlyProfileName: "data-staging-developer-ro",
                          operatorProfileName: "data-staging-developer",
                          readOnlyIsHandWritten: true, operatorIsHandWritten: true, region: "us-east-1"),
            ]),
        ]
        return model
    }

    /// An integration configured but no accounts discovered yet (panel empty state).
    static func emptyAccounts() -> AppModel {
        let model = signedUp()
        model.accountGroups = []
        model.config.recentProfiles = []
        return model
    }

    /// A sign-in in progress: both tier cards show "Signing in…" with Cancel, and the device-code
    /// banner shows a fake code and a fake (non-start-URL) activation link.
    static func signingIn() -> AppModel {
        let model = signedUp()
        model.readOnlySignedIn = false
        model.operatorSignedIn = false
        model.isSigningIn = true
        // only the Agent tier is signing in, so only its card shows the single Cancel; Personal
        // keeps its normal Sign in.
        model.signingInTier = .readOnly
        // Publish-safe: an obviously-fake device code and an example portal URL, so the render
        // can ship in docs/screenshots without exposing a real code or start URL.
        model.deviceCode = DeviceCodeDisplay(code: "ABCD-EFGH", verificationHost: "example.awsapps.com")
        model.loginURL = "https://example.awsapps.com/start/#/device"
        return model
    }

    /// An integration configured but the credsd daemon is not answering (error banner over the list).
    static func daemonDown() -> AppModel {
        let model = signedUp()
        let health = DaemonHealth(credsInstalled: true, credsPath: "/opt/homebrew/bin/creds",
                                  daemonReachable: false, details: "Daemon is not answering.")
        model.preflight = Preflight.run(config: model.config, health: health)
        return model
    }

    /// The review window's results phase: three NEW profiles (ticked), one already configured and
    /// one not allowed by creds, with a masked diff. Fake names, no real ids or URLs.
    static func reviewResults() -> AppModel {
        let model = signedUp()
        let planned: [ManagedConfigBlock.PlannedProfile] = [
            .init(name: "payments-prod-adminrole", tier: .operator, accountID: "acctProd",
                  accountName: "payments-prod", role: "AdminRole", region: "eu-west-1", disposition: .new),
            .init(name: "payments-prod-adminrole-ro", tier: .readOnly, accountID: "acctProd",
                  accountName: "payments-prod", role: "AdminRole", region: "eu-west-1", disposition: .new),
            .init(name: "data-staging-developer", tier: .operator, accountID: "acctDev",
                  accountName: "data-staging", role: "Developer", region: "us-east-1", disposition: .new),
            .init(name: "data-staging-readonly-ro", tier: .readOnly, accountID: "acctDev",
                  accountName: "data-staging", role: "ReadOnly", region: "us-east-1", disposition: .alreadyConfigured),
            .init(name: "payments-prod-billing", tier: .operator, accountID: "acctProd",
                  accountName: "payments-prod", role: "Billing", region: "eu-west-1", disposition: .notAllowed),
        ]
        let diff = """
        --- a/config
        +++ b/config
        +[profile payments-prod-adminrole]
        +credential_process = creds get me-op --account <acct> --role AdminRole
        +[profile payments-prod-adminrole-ro]
        +credential_process = creds get agent-ro --account <acct> --role AdminRole
        """
        model.roleRefreshPreview = RoleRefreshPreview(
            accounts: [DiscoveredAccount(accountID: "acctProd", accountName: "payments-prod", roles: ["AdminRole", "Billing"]),
                       DiscoveredAccount(accountID: "acctDev", accountName: "data-staging", roles: ["Developer", "ReadOnly"])],
            mergedConfig: "",
            maskedDiff: diff,
            skippedPairs: [],
            configURL: URL(fileURLWithPath: "/tmp/config"),
            configHash: "deadbeef",
            warnings: [],
            notAllowedCount: 1,
            allowListAvailable: true,
            plannedProfiles: planned)
        return model
    }

    /// The Settings panes fixture: the signed-up model plus a confirmed Agent policy and two
    /// read-only hand-written profiles. Fake names, no real ids or URLs.
    static func settingsModel() -> AppModel {
        let model = signedUp()
        model.agentBoundaryStatus = .confirmed
        // credsd-app owns [default] (a takeover has happened), so the Settings "Give [default]
        // back" card is shown.
        model.config.defaultTakeover = DefaultTakeover(originalDefaultSection: "[default]\nregion = eu-west-1\n",
                                                       preservedRegion: "eu-west-1")
        model.unmanagedProfiles = [
            UnmanagedProfile(name: "legacy-admin", credentialName: "me-op",
                             accountDisplayName: "sandbox", roleName: "Admin", region: "eu-west-1"),
            UnmanagedProfile(name: "default"),
        ]
        return model
    }

    /// an Agent (read-only) profile is active — the row carries the checkmark/Active badge and
    /// the header reads "Active: … (Agent), …". Uses a non-production profile so it stays one-click.
    static func agentActive() -> AppModel {
        let model = signedUp()
        model.readOnlySignedIn = true
        model.readOnlyStatus = .active
        model.activeProfileName = "data-staging-developer-ro"
        return model
    }

    /// a Personal (operator) profile is active — the header reads "Active: … (Personal), …".
    static func personalActive() -> AppModel {
        let model = signedUp()
        model.operatorSignedIn = true
        model.operatorStatus = .active
        model.activeProfileName = "data-staging-developer"
        return model
    }

    /// a Personal profile active with the time-box running, so the Personal card shows "Signed in · 59m left".
    static func personalTimeBoxActive() -> AppModel {
        let model = personalActive()
        model.personalActivationExpiry = Date().addingTimeInterval(59 * 60)
        return model
    }

    /// an Agent profile is active, but the user's shell exports AWS_PROFILE, so the Active
    /// header shows the one-line shell-override warning (caution icon, generic message, "Learn more").
    static func shellOverride() -> AppModel {
        let model = agentActive()
        model.shellProfileOverride = ShellProfileOverride.Finding(variable: .awsProfile,
                                                                  displayValue: "some-other-profile")
        return model
    }

    /// a single account whose one role has a Personal profile but no Agent (read-only) twin, so the
    /// "No Agent profile: read-only role" label renders on that row.
    static func noAgentTwin() -> AppModel {
        let model = signedUp()
        model.operatorSignedIn = true
        model.operatorStatus = .active
        model.config.recentProfiles = []
        model.accountGroups = [
            AccountGroup(accountID: "acctOps", accountDisplayName: "ops-tooling", isProduction: false, roles: [
                RoleEntry(roleName: "BreakGlass", readOnlyProfileName: nil,
                          operatorProfileName: "ops-tooling-breakglass", region: "eu-west-1"),
            ]),
        ]
        return model
    }

    /// Dark-mode clipping repro (bug on c160baa): long account names, a read-only-no-twin Personal row
    /// in the first screenful, both tiers expired, and the production + hand-written badges together —
    /// the combination that used to force the panel content wider than the panel and clip it on both
    /// sides. With FlowLayout badge wrapping and the pinned content width, every row stays in-panel.
    static func clipRepro() -> AppModel {
        let model = signedUp()
        model.readOnlySignedIn = true
        model.readOnlyStatus = .expired
        model.operatorSignedIn = true
        model.operatorStatus = .expired
        model.config.recentProfiles = []
        model.accountGroups = [
            AccountGroup(accountID: "acctOrg",
                         accountDisplayName: "acme-organizations-production-eu-west-1",
                         isProduction: true, roles: [
                // Personal-only role (no Agent twin) that is also hand-written: Personal + PRD +
                // hand-written + "No Agent" badges on one row — the worst case for row width.
                RoleEntry(roleName: "WidgetOrganizationsAccessManager", readOnlyProfileName: nil,
                          operatorProfileName: "acme-organizations-production-widgetorganizationsaccessmanager",
                          operatorIsHandWritten: true, region: "eu-west-1"),
                RoleEntry(roleName: "DatabaseMigrationOperator",
                          readOnlyProfileName: "acme-organizations-production-databasemigrationoperator-ro",
                          operatorProfileName: "acme-organizations-production-databasemigrationoperator",
                          region: "eu-west-1"),
            ]),
            AccountGroup(accountID: "acctData",
                         accountDisplayName: "data-platform-staging-eu-central-1",
                         isProduction: false, roles: [
                RoleEntry(roleName: "Developer",
                          readOnlyProfileName: "data-platform-staging-developer-ro",
                          operatorProfileName: "data-platform-staging-developer", region: "eu-central-1"),
                RoleEntry(roleName: "ReadOnly",
                          readOnlyProfileName: "data-platform-staging-readonly-ro",
                          operatorProfileName: nil, region: "eu-central-1"),
            ]),
        ]
        return model
    }

    /// a pending one-time `[default]` takeover for the confirm sheet, with a fake masked diff
    /// (no real account id, URL or secret).
    static func pendingTakeover() -> PendingActivation {
        let diff = """
        --- a/.aws/config
        +++ b/.aws/config
        -[default]
        -region = eu-west-1
        -output = json
        +# >>> credsd-app managed block (default) >>> DO NOT EDIT INSIDE
        +[default]
        +region = eu-west-1
        +output = json
        +# <<< credsd-app managed block (default) <<<
        """
        return PendingActivation(profileName: "data-staging-developer-ro", tier: .readOnly,
                                 accountID: "acctStaging", roleName: "Developer", region: "eu-west-1",
                                 takeoverDiff: diff, profilesSourcingDefault: ["build-agent"])
    }

    /// the Settings General pane with an available update surfaced through the model (the launch
    /// check path), so the "… is available" line and the Open release page button render.
    static func updateAvailable() -> AppModel {
        let model = settingsModel()
        model.availableUpdate = AppModel.AvailableUpdate(
            version: "1.4.0", url: URL(string: "https://example.test/releases/1.4.0")!)
        return model
    }

    /// The production Personal-sign-in gate: Touch ID plus the typed "prd" word. Fake account name.
    static func productionGate() -> GateRequest {
        let gate = Gate.requirements(for: .operatorSignIn(account: "payments-prod", role: "AdminRole", isProduction: true))
        return GateRequest(gate: gate, perform: {})
    }

    /// The review window's progress phase: reading roles, 12 of 47, with Cancel.
    static func reviewProgress() -> AppModel {
        let model = signedUp()
        model.roleRefreshPreview = nil
        model.rolesDiscoveryProgress = DiscoveryProgress(done: 12, total: 47)
        return model
    }

    /// The review window after the user pressed Cancel mid-discovery (the cancelled flow).
    static func reviewCancelling() -> AppModel {
        let model = reviewProgress()
        model.isCancellingDiscovery = true
        return model
    }

    /// First launch with nothing configured: the panel shows the welcome prompt that opens setup.
    static func firstRun() -> AppModel {
        let model = AppModel()
        model.config = AppConfig()
        return model
    }

    /// a realistic, high-volume estate — 47 accounts, ~80 profiles, long account and role names,
    /// five Recent, mixed Personal/Agent/production/hand-written tags, an Agent session that is active
    /// and a Personal session that has expired. Fake account names, no real ids or URLs.
    static func realistic() -> AppModel {
        let model = signedUp()
        model.setupFacts = AppModel.SetupFacts(credsFound: true, awsFound: true)
        model.readOnlyStatus = .active
        model.readOnlySignedIn = true
        model.operatorStatus = .expired
        model.operatorSignedIn = false
        model.agentBoundaryStatus = .confirmed

        let longAccountNames = [
            "Acme Example-Networks Production (EU)",
            "Payments Platform Shared-Services Staging",
            "Data Analytics and Machine-Learning Sandbox",
            "Core Banking Ledger Production (US-East)",
            "Identity and Access-Management Tooling",
        ]
        let shortAccountNames = ["sandbox", "dev", "qa", "staging", "prod-eu",
                                 "prod-us", "tooling", "audit", "backups", "networking"]
        let longRoles = ["DatabaseMigrationOperator", "IncidentResponderBreakGlass", "PlatformEngineeringAdmin"]
        let shortRoles = ["AdministratorAccess", "ReadOnlyAccess", "BillingViewer", "SecurityAudit", "Developer"]

        func slug(_ text: String) -> String {
            var out = ""
            var lastDash = false
            for character in text.lowercased() {
                if character.isLetter || character.isNumber { out.append(character); lastDash = false }
                else if !lastDash { out.append("-"); lastDash = true }
            }
            return out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        }

        var groups: [AccountGroup] = []
        var recent: [String] = []
        var globalRole = 0
        for index in 0..<47 {
            let isLong = index % 5 == 0
            let displayName = isLong
                ? longAccountNames[(index / 5) % longAccountNames.count]
                : "\(shortAccountNames[index % shortAccountNames.count])-\(index)"
            let accountID = "acct\(index)"
            let isProduction = index % 6 == 0
            let roleCount = index % 3 == 0 ? 2 : 1
            var roles: [RoleEntry] = []
            for roleOffset in 0..<roleCount {
                let roleName = (globalRole % 4 == 0)
                    ? longRoles[globalRole % longRoles.count]
                    : shortRoles[globalRole % shortRoles.count]
                let base = "\(slug(displayName))-\(slug(roleName))"
                // match the `-ro` suffix the app really writes (and the review screen).
                let readOnlyName = "\(base)-ro"
                let hasOperator = globalRole % 10 < 3
                let handWritten = globalRole % 7 == 0
                roles.append(RoleEntry(
                    roleName: roleName,
                    readOnlyProfileName: readOnlyName,
                    operatorProfileName: hasOperator ? base : nil,
                    readOnlyIsHandWritten: handWritten,
                    operatorIsHandWritten: handWritten && hasOperator,
                    region: index % 2 == 0 ? "eu-west-1" : "us-east-1"))
                if recent.count < 5, roleOffset == 0 { recent.append(readOnlyName) }
                globalRole += 1
            }
            groups.append(AccountGroup(accountID: accountID, accountDisplayName: displayName,
                                       isProduction: isProduction, roles: roles))
        }
        model.accountGroups = groups
        model.config.recentProfiles = recent
        return model
    }

    /// the realistic estate with the AWS CLI missing — a non-fatal banner over the list ("AWS CLI
    /// not found", blocks only Update account list). The daemon is reachable, so Copy/Sign in work.
    static func cliMissing() -> AppModel {
        let model = realistic()
        model.setupFacts.awsFound = false
        let health = DaemonHealth(credsInstalled: true, credsPath: "/opt/homebrew/bin/creds",
                                  daemonReachable: true, details: "Daemon is answering.")
        model.preflight = Preflight.run(config: model.config, health: health)
        return model
    }

    /// the first-run wizard parked on a chosen step, fully prefilled, so each step renders as a
    /// new user would walk it. Snapshot mode reads `setupWizard` directly (onAppear does not run).
    static func wizardStep(_ step: SetupWizard.Step) -> AppModel {
        let model = AppModel()
        model.config = AppConfig()
        model.setupFacts = AppModel.SetupFacts(credsFound: true, awsFound: true,
                                               discoveredCredentialNames: ["agent", "operator"])
        model.setupWizard = SetupWizardState(
            step: step, credsFound: true, awsFound: true,
            displayName: "Acme SSO",
            startURL: "https://example.awsapps.com/start",
            ssoRegion: "eu-west-1",
            agentCredentialName: "agent-ro",
            personalCredentialName: "me-op")
        return model
    }
}
#endif
