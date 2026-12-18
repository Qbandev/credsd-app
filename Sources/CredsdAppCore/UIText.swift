import Foundation

/// Every user-facing string the app shows, in ONE place. Keeping them here lets a Core test
/// assert that no display string leaks an account id (a 12-digit run), a URL (`://`) or an AWS SSO
/// portal host (`awsapps.com`). The one exception is the sign-in link `creds login` prints, which
/// the signing-in card shows as is (it can carry the org's portal host) so the user can open it by
/// hand; it is a runtime value, never part of a template here.
///
/// URLs the UI links to are NOT display strings; they live in `HelpLinks`, which the scan skips.
/// Dynamic values are passed in by the caller (already masked/validated upstream) through the
/// `format` helpers; the templates themselves never embed sensitive data.
public enum UIText {
    // MARK: Tier cards (panel top)
    public enum Card {
        public static let agentTitle = "Agent"
        public static let agentDescription = "For AI agents, within its policy"
        public static let personalTitle = "Personal"
        public static let personalDescription = "Your own AWS permissions"

        public static let signedIn = "Signed in"
        public static let signedOut = "Signed out"
        public static let expired = "Expired"
        public static let signingIn = "Signing in…"
        /// the daemon has not answered, so the session state cannot be read.
        public static let statusUnknown = "Status unknown"

        public static let signIn = "Sign in"
        public static let signOut = "Sign out"
        public static let cancel = "Cancel"
        public static let signInAgain = "Sign in again"
    }

    // MARK: Main window
    public enum Window {
        public static let mainTitle = "credsd-app"
    }

    // MARK: Accessibility labels for icon-only controls, read by VoiceOver.
    public enum A11y {
        public static let appMenu = "credsd-app menu"
        public static func moreActions(_ profile: String) -> String { "More actions for \(profile)" }
        public static let removeIntegration = "Remove this sign-in"
        public static let usesCreds = "Uses a credsd credential"
        public static func copyProfile(_ profile: String) -> String { "Copy \(profile)" }
        public static let copySignInURL = "Copy sign-in URL"
        public static let dismissStatus = "Dismiss status message"
    }

    // MARK: Device code (inside the signing-in card)
    public enum DeviceCode {
        public static let label = "Code"
        public static let checkBrowser = "Check that your browser shows the same code."
        /// Shown with the sign-in link when `creds login` prints a URL instead of a code. The app
        /// opens the link itself, so this only matters when the browser did not open.
        public static let openLink = "Finish signing in in your browser. If it did not open, copy this link."
        public static let copy = "Copy"
    }

    // MARK: Policy line (Agent card) and status
    public enum Policy {
        public static let changedOutside = "Policy changed outside credsd-app. Review in Settings."
        public static let statusUnavailable = "Policy status unavailable"
    }

    // MARK: Search
    public enum Search {
        public static let placeholder = "Search accounts and roles"
        /// the search summary counts the profile rows actually shown and the accounts they fall
        /// under, so it can never disagree with the visible list (the old "<n> results" counted roles,
        /// not rows, and read "4 results" over 7 visible rows).
        public static func summary(profiles: Int, accounts: Int) -> String {
            let profilesText = profiles == 1 ? "1 profile" : "\(profiles) profiles"
            let accountsText = accounts == 1 ? "1 account" : "\(accounts) accounts"
            return "\(profilesText) in \(accountsText)"
        }
        public static let noMatches = "No matches"
    }

    // MARK: List
    public enum List {
        public static let recentHeader = "RECENT"
        public static func allAccounts(_ count: Int) -> String { "ALL ACCOUNTS · \(count)" }
        public static let copy = "Copy"
        public static let signIn = "Sign in"
        public static let tagAgent = "Agent"
        public static let tagPersonal = "Personal"
        public static let tagProduction = "PRD"
        public static let tagYours = "hand-written"
        /// a .help tooltip for every badge, so a new user can learn what each one means.
        public static let tagAgentHelp = "Agent credential, for AI agents. What it can do is set by its policy."
        public static let tagPersonalHelp = "Your own AWS permissions."
        public static let tagProductionHelp = "Marked production. Personal sign-in here asks you to type prd."
        public static let tagYoursHelp = "A profile you wrote yourself in ~/.aws/config. credsd-app reads it but never changes it."
        /// shown on a role that has a Personal profile but no Agent twin, so the
        /// missing green option is explained instead of silently absent.
        public static let noAgentProfile = "No Agent"
        public static let noAgentProfileHelp = "No Agent profile for this role"
        /// shown when more than one profile of a tier points at the same account and role, so the
        /// row says which one it shows and that the others are still in ~/.aws/config.
        public static let duplicateProfiles = "Duplicate"
        public static func duplicateProfilesHelp(tierLabel: String, names: [String], shown: String) -> String {
            // profile names can embed an account id, so the tooltip is masked like every other display.
            AccountMasker.maskTwelveDigitIDs(in: "\(names.count) \(tierLabel) profiles use this role: \(names.joined(separator: ", ")). "
                + "Showing \(shown). Remove the extra ones from ~/.aws/config if you no longer need them.")
        }
        // the main window's table header for the Active column (the others reuse Review.column*).
        public static let columnActive = "Active"
        // the table header for the narrow flags column (production / hand-written / no-Agent-twin).
        public static let columnFlags = "Flags"
        // the main window's table hint — double-click a row to make it the active profile.
        public static let doubleClickToActivate = "Double-click a row to activate it for new terminals."
    }

    // MARK: Row context menu
    public enum RowMenu {
        public static let copyExportLine = "Copy export line"
        public static let copyProfileFlag = "Copy --profile flag"
        public static let activate = "Activate"
        public static let renameAndRegion = "Rename and region…"
        public static let markProduction = "Mark account as production"
        public static let unmarkProduction = "Unmark as production"
    }

    // MARK: Toasts
    public enum Toast {
        public static func copiedExport(_ name: String) -> String { "Copied export AWS_PROFILE=\(name)" }
        public static let signedOutBoth = "Signed out of Agent and Personal."
    }

    // MARK: Footer
    public enum Footer {
        // name what was updated, so the footer is self-explanatory.
        public static func updated(_ relative: String) -> String { "Account list updated \(relative)" }
        public static let neverUpdated = "Account list never updated"
        /// shown instead of a stale "updated …" when there are no accounts yet.
        public static let notUpdatedYet = "Account list not updated yet"
        public static let update = "Update account list"
        /// the link next to "Account list updated …" in the panel footer.
        public static let updateNow = "Update now"
        /// panel footer item that opens the resizable main window.
        public static let openWindow = "Open window"
        public static let settings = "Settings…"
        public static let signOutAll = "Sign out all"
        public static let quit = "Quit credsd-app"
    }

    // MARK: Empty state
    public enum Empty {
        public static let title = "No accounts yet"
        public static let body = "Sign in above and credsd-app finds the AWS accounts and roles you can use. Already signed in? Press Find my accounts."
        public static let findMyAccounts = "Find my accounts"
    }

    // MARK: Errors (banner)
    public enum Errors {
        public static let daemonNotRunning = "credsd is not running"
        public static let daemonNotRunningFix = "Start credsd, then try again."
        public static let tryAgain = "Try again"
        public static let credsNotInstalled = "creds is not installed"
        public static let credsNotInstalledFix = "Install credsd to sign in."
        public static let howToInstall = "How to install"
        public static let credsVersionUnsupported = "This creds version is not supported"
        public static let credsVersionUnsupportedFix = "credsd-app needs credsd 0.4.x. Install that version, then try again."
        public static let couldNotLoadSettings = "Could not load settings"
        /// Shown when a profile rename collides with any section already in ~/.aws/config.
        public static let nameAlreadyUsedInConfig = "That name is already used in ~/.aws/config."
        public static func identityMismatch(name: String) -> String {
            "Agent credential \"\(name)\" is not an agent credential. Fix it in credsd, then try again."
        }
    }

    // MARK: Profile settings (per-role editor)
    public enum ProfileEditor {
        public static func title(_ roleName: String) -> String { "Profile settings — \(roleName)" }
        public static let agentName = "Agent profile name"
        public static let personalName = "Personal profile name"
        public static let region = "Region"
        public static let appliedNext = "Applied on the next Update account list."
    }

    // MARK: Remove integration
    public enum RemoveIntegration {
        public static func title(_ name: String) -> String { "Remove \(name)" }
        public static let bodyWithBlocks = "These managed profiles will be deleted from ~/.aws/config (account IDs masked). A timestamped backup is made before writing. Sections outside credsd-app's markers are not touched."
        public static let bodyWithoutBlocks = "This removes the integration from credsd-app. There are no credsd-app blocks in ~/.aws/config to delete."
        public static let removeBlocks = "Remove blocks"
        public static let remove = "Remove"
    }

    /// One line when a tier credential's declared type is not aws-idc-sso. `names` lists each as
    /// "name (type)".
    public static func nonSsoNotice(_ names: String) -> String {
        "Update account list and the sign-in hint assume aws-idc-sso. These credentials are a different type: \(names)."
    }

    // MARK: Gate
    public enum Gate {
        /// the typed field starts EMPTY with this hint, so it never looks pre-filled.
        public static let typeItHere = "type it here"
        /// "Type <word> to continue:" around the bold word.
        public static let typePrefix = "Type"
        public static let typeSuffix = "to continue:"
        public static let waitingForTouchID = "Waiting for Touch ID…"
        public static let cancel = "Cancel"
        public static let confirm = "Confirm"
        public static let cancelledNothingChanged = "Cancelled. Nothing changed."
    }

    // MARK: Review window (Update account list)
    public enum Review {
        public static let title = "Update account list"
        public static let starting = "Reading your accounts from credsd. Nothing changes until you confirm."
        public static let findingAccounts = "Finding accounts…"
        public static func readingRoles(done: Int, total: Int) -> String { "Reading roles… \(done) of \(total) accounts" }
        public static let cancelling = "Cancelling…"
        public static let noNewProfiles = "No new profiles"
        public static let selectAll = "Select all"
        public static let selectNone = "Select none"
        public static let columnAccount = "Account"
        public static let columnRole = "Role"
        public static let columnTier = "Tier"
        public static let columnProfile = "Profile"
        public static let columnRegion = "Region"
        public static let groupAlreadySetUp = "Already set up"
        public static let groupNotAllowed = "Not allowed by creds"
        public static let whyNotAllowed = "Your sign-in can see these roles, but each creds credential serves only the role it was bootstrapped with and the roles added to it with --allow-role. creds would refuse the others, so no profile is written for them. To use one, allow that role on the credential in creds, then update the account list again."
        /// "Not allowed by creds · 107 (55 Agent, 52 Personal)". The breakdown is left out when empty.
        public static func notAllowedTitle(count: Int, byTier: [(String, Int)]) -> String {
            let breakdown = byTier.map { "\($0.1) \($0.0)" }.joined(separator: ", ")
            return "\(groupNotAllowed) · \(count)" + (breakdown.isEmpty ? "" : " (\(breakdown))")
        }
        public static let showChanges = "Show changes to ~/.aws/config"
        public static let backupNote = "A backup is saved first. Only the credsd-app block changes."
        /// "Sign in Agent or Personal first, then update the account list." Update account list never signs in.
        public static func signInFirst(tierNames: [String]) -> String {
            "Sign in \(tierNames.isEmpty ? "first" : tierNames.joined(separator: " or ") + " first"), then update the account list."
        }
        /// shown for a tier that was not signed in, so its profiles were not updated.
        public static func signInToUpdate(tierName: String) -> String { "Sign in \(tierName) to update its profiles." }
        public static let cancel = "Cancel"
        public static func addProfiles(_ count: Int) -> String { "Add \(count) \(count == 1 ? "profile" : "profiles")" }
        // managed profiles the latest discovery no longer returns are KEPT by default; this
        // opt-in section lets the user remove them explicitly.
        public static func removeProfiles(_ count: Int) -> String { "Remove \(count) \(count == 1 ? "profile" : "profiles")" }
        public static let removeProfilesExplain = "These managed profiles were not returned by the latest discovery. They are kept by default. Tick to remove them."
        public static let done = "Done"
        public static let writing = "Updating ~/.aws/config…"
        public static func added(_ count: Int) -> String { "Added \(count) profiles. Backup saved." }
        public static let close = "Close"
    }

    // MARK: Settings
    public enum Settings {
        public static let paneProfiles = "Profiles"
        public static let paneProduction = "Production"
        public static let paneGeneral = "General"
        public static let save = "Save"
        public static let cancel = "Cancel"
        public static let addIntegration = "Add integration"
        public static let editIntegration = "Edit integration"

        public enum Profiles {
            public static let signInGroup = "Sign-in"
            public static let identityCenter = "IAM Identity Center"
            public static func defaultRegionDetail(region: String) -> String { "Default region · \(region)" }
            public static let change = "Change…"
            /// the sign-in card's remove control is a labeled button, not a bare icon.
            public static let removeIntegration = "Remove…"
            public static let noIntegration = "No integration yet. Add one to describe your AWS IAM Identity Center sign-in."
            public static let add = "Add"

            public static let agentGroup = "Agent · For AI agents, within its policy"
            public static let personalGroup = "Personal · Your own AWS permissions"
            /// the credsd credential name shown only as small secondary text in Settings; the
            /// user-facing tier label ("Agent" / "Personal") is always the main label.
            public static func credsCredential(_ name: String) -> String { "credsd credential: \(name)" }
            public static let agentTypeOk = "agent type ✓"
            public static let personalNote = "Touch ID on every sign-in. Type prd on production accounts."

            public static let policy = "Policy"
            public static let noPolicyLong = "No policy yet. Agent can do everything its role allows."
            public static let loadPolicy = "Load policy JSON…"
            public static let replacePolicy = "Replace…"
            public static let removePolicy = "Remove…"
            public static let saveTemplate = "Save template…"
            public static let updateTooltip = "Writes only the credsd-app section of ~/.aws/config. Your other profiles are not touched."

            public static func handWritten(_ count: Int) -> String { "Hand-written profiles (\(count))" }
            /// where the hand-written profiles come from, so the card is self-explanatory.
            public static let handWrittenSource = "Found in ~/.aws/config, outside the credsd-app section. credsd-app reads them but never changes them."
            public static let openConfig = "Open ~/.aws/config"
            public static let usesCredsBadge = "uses credsd"
        }

        public enum Production {
            public static let noManagedAccounts = "No managed accounts yet — use Update account list to add them."
            public static let intro = "Personal sign-in on these asks you to type prd."
            public static let search = "Search accounts"
            public static func markedCount(_ marked: Int, of total: Int) -> String { "\(marked) of \(total) marked" }
            /// state the default for a newly discovered account, so the safer-on choice
            /// for prod-looking names is explained rather than surprising.
            public static let defaultNote = "New accounts whose name contains \"prod\" or \"prd\" start marked. You can change any of them here."
        }

        public enum General {
            public static let openAtLogin = "Open at login"
            public static let saveDiagnosticLog = "Save a diagnostic log"
            public static let logNote = "Account IDs and secrets are never written."
            public static let openLogFolder = "Open log folder"
            public static func version(_ value: String) -> String { "credsd-app \(value)" }
            // the update check. It queries only the latest GitHub release and never downloads or
            // installs anything — the button just opens the release page in the browser.
            public static let checkForUpdates = "Check for updates"
            public static let checkForUpdatesAtLaunch = "Check for updates at launch"
            public static let checkingForUpdates = "Checking…"
            public static let upToDate = "credsd-app is up to date."
            public static func updateAvailable(_ version: String) -> String { "credsd-app \(version) is available" }
            public static let openReleasePage = "Open release page"
            public static let updateCheckFailed = "Could not check for updates. Try again later."
            // the Personal time-box setting.
            public static let personalTimeBoxTitle = "Personal session"
            public static let personalTimeBoxLabel = "Time limit"
            public static let personalTimeBoxNote = "A signed-in Personal session ends after this: credsd-app deactivates Personal and signs it out of credsd, so you sign in again to use it. Agent has no time limit. Switching between Personal profiles doesn't restart the countdown."
        }
    }

    // MARK: First-run wizard
    public enum Wizard {
        public static let welcome = "Welcome to credsd-app"

        public static let checkBody = "Agent is for AI agents, within its policy. Personal is you, with your own permissions. Both sign in with Touch ID."


        /// copy for the current four-step setup wizard (tools → integration → credentials →
        /// review), kept here so the no-leak scan covers it and the view stays a thin renderer.
        public enum Setup {
            public static let title = "Set up credsd-app"
            public static let credsName = "creds"
            public static let credsHint = "the credsd client"
            public static let installMissing = "Install the missing tool, then re-check. Run `credsd-app doctor` in Terminal to see exactly where credsd-app looked and why a candidate was rejected."
            public static let recheck = "Re-check"
            public static let found = "found"
            public static let notFound = "not found"
            public static let updateUnsupported = "Update the tool to a supported version, then re-check."
            /// "reports 0.2.1, needs credsd 0.4.x (pre-release)".
            public static func unsupportedVersion(reported: String, needed: String) -> String {
                "reports \(reported), needs \(needed)"
            }

            public static let integrationPrompt = "Name this integration and pick the region your profiles use."
            public static let displayName = "Display name"
            public static let displayNamePrompt = "Org"
            public static let defaultRegion = "Default region"
            public static let defaultRegionPrompt = "us-east-1"

            public static let credentialsPrompt = "Pick the credsd credential for each tier. At least one is required; suggestions come from `creds list`."
            public static func credentialField(_ tier: String) -> String { "\(tier) credential" }
            public static let agentPrompt = "agent"
            public static let operatorPrompt = "operator"
            public static func discovered(_ list: String) -> String { "Found: \(list)" }

            public static let reviewReady = "Ready to finish."
            public static let integrationRow = "Integration"
            // plain language that matches the panel's "Find my accounts".
            public static let saveSummary = "Save keeps these settings on this Mac. If you are already signed in to Agent or Personal, it then reads your accounts from credsd. If not, sign in from the menu bar panel and credsd-app finds them."

            public static let back = "Back"
            public static let next = "Next"
            public static let saveAndUpdate = "Save and find my accounts"

            public static let stepTools = "Tools"
            public static let stepIntegration = "Integration"
            public static let stepCredentials = "Credentials"
            public static let stepReview = "Review"
        }
    }

    // MARK: Policy JSON flow
    public enum PolicyFlow {
        public static let signInFirst = "Sign in to Agent first. AWS checks the policy using that session."
        public static let cancel = "Cancel"
        public static let saved = "Policy saved. Agent sessions are now limited by it."
        public static let awsRejected = "AWS rejected this policy. Nothing changed."
        public static let waitingForApproval = "Waiting for approval"
        public static let removeConfirm = "Remove the Agent policy? Agent can then do everything its role allows."
        public static let remove = "Remove"
        public static func tooBig(bytes: Int) -> String { "This policy is \(bytes) bytes. creds accepts 2,048 at most." }
        public static let invalidJSON = "This file is not valid JSON."
        public static let missingStatement = "A policy needs a Version and a non-empty Statement."
        public static let templateDefaultName = "agent-policy-template.json"
    }

    // MARK: Active profile (click-to-activate)
    public enum ActiveProfile {
        /// The panel/window header line when a profile is active: role on account, kept short so it
        /// fits one line (the full profile name is in the tooltip). `tier` is the display label
        /// (TierLabel.agent / .operator), `account` the account name — never an id.
        public static func header(role: String, account: String, tier: String) -> String {
            "Active: \(role) on \(account) (\(tier))"
        }
        /// Fallback header when the active profile is not yet among the listed accounts (e.g. before
        /// the first refresh): the profile name alone, still never an id.
        public static func headerUnknown(_ profile: String) -> String { "Active: \(profile)" }
        /// The header when credsd-app's managed [default] has nothing active. It states only what
        /// credsd-app controls — its own default — and does NOT claim a new terminal has no AWS
        /// access, because other sources (credentials file, AWS_PROFILE, env keys) may remain.
        public static let nothingActive = "Nothing active in credsd-app's default."
        /// Shown when an Agent row is clicked while the Agent boundary differs from the pinned one.
        /// A row click must not accept a changed boundary; the user reviews it in Settings first.
        public static let agentBoundaryChangedBlocksActivation =
            "The Agent boundary changed since you last confirmed it. Review it in Settings before activating. Nothing was changed."
        public static let activeBadge = "Active"
        public static let deactivate = "Deactivate"
        public static func activated(_ profile: String) -> String { "Activated \(profile). New terminals use it." }
        /// appended to the per-tier SIGN-IN gate when a row was clicked to ACTIVATE while signed
        /// out, so the consent says the sign-in will also make the profile the default — the sign-in
        /// gate's own text only speaks of signing in.
        public static func signInThenActivateNote(_ account: String, _ role: String) -> String {
            "After signing in, \(account) / \(role) becomes the default for new terminals."
        }
        /// prefixed to the note when the Personal time-box elapsed, so the user knows why the session
        /// ended on its own.
        public static let personalTimeBoxExpired = "Personal session timed out."
        public static let personalTimeBoxSigningOut = "Signing Personal out of credsd. Sign in again to use it."
        /// shown when the Personal time-box elapsed but credsd-app could NOT write the
        /// deactivation to ~/.aws/config, so the session may still be live. A persistent error.
        public static let personalTimeBoxExpiryWriteFailed =
            "Personal session timed out, but credsd-app couldn't update ~/.aws/config to deactivate it. The session may still be active — deactivate it manually or check the file's permissions."
        /// A Personal sign-out from credsd did not complete, so the session may still be live. Shown
        /// once per failure episode as a banner and a system notification; credsd-app keeps retrying.
        public static let personalSignOutFailedTitle = "Personal sign-out failed"
        public static let personalSignOutFailed =
            "credsd-app couldn't sign Personal out of credsd, so the session may still be live. It will retry automatically, or use Sign out on the Personal card."
        public static let personalSignOutRunning =
            "Personal is still being signed out. Try signing in again in a moment."
        public static let signInAlreadyRunning =
            "A sign-in is already running. Finish or cancel it first."
        public static let pendingSignOutNotSaved =
            "credsd-app couldn't save that Personal still needs signing out. It will keep retrying while it runs, but a restart would forget it."
        public static func menuBarTooltip(_ profile: String) -> String { "credsd-app — active: \(profile)" }
        public static let menuBarTooltipNothing = "credsd-app — nothing active"
        /// Label for the link next to the shell-override warning. The link target is the sanctioned
        /// AWS env-var precedence doc in `HelpLinks` (forbids linking the private repo); the
        /// README section on finding and removing the variable is for people reading the repo.
        public static let shellOverrideHelpLabel = "Learn more"
        /// One-line notice after launch self-repair rewrote an unparseable managed [default] block.
        public static let repairedManagedDefault =
            "Repaired a broken [default] in ~/.aws/config (left over from an earlier version) and set nothing active."
        /// One-line notice after launch removed the sso-session block an earlier version wrote.
        public static let removedSsoSessionBlock =
            "Removed the sso-session block credsd-app added to ~/.aws/config. Updating your account list now asks credsd directly."
        /// Shown when activation is refused because the clicked profile has no credential_process to
        /// copy into [default] (missing section, or a section without the line). Nothing is changed.
        public static func noCredentialProcess(_ profile: String) -> String {
            "Can't activate \(profile): it has no credential_process line in ~/.aws/config. Nothing was changed."
        }
        /// Shown when the activation write was refused (e.g. the merged config failed validation).
        /// Nothing is changed. `reason` is a short, secret-free description from Core.
        public static func activationFailed(_ profile: String, reason: String) -> String {
            "Can't activate \(profile): \(reason). Nothing was changed."
        }
        /// Shown when activation is refused because ~/.aws/credentials has a static-key [default].
        public static let credentialsDefaultBlocks =
            "Can't activate: ~/.aws/credentials has a [default] with static keys, and the AWS CLI uses it before ~/.aws/config. Remove that [default] so credsd-app can manage the active profile."

        /// warns, on the takeover sheet, that profiles sourcing `[default]` will follow whatever
        /// credsd-app activates. Names are profile names the user wrote — never account ids.
        public static func sourcingDefaultWarning(_ profiles: [String]) -> String {
            let list = profiles.joined(separator: ", ")
            let noun = profiles.count == 1 ? "profile" : "profiles"
            return "After takeover, the \(noun) \(list) (which set source_profile = default) will follow whatever credsd-app activates."
        }

        // The one-time takeover confirm sheet.
        public static let takeoverTitle = "Let credsd-app manage your default profile?"
        public static let takeoverBody =
            "To switch profiles with one click, credsd-app moves your [default] (its region and output) into a managed block in ~/.aws/config and leaves it empty of credentials until you activate a profile. Your original [default] is saved; restore it any time with \u{201C}Give [default] back\u{201D} in Settings."
        public static let takeoverDiffTitle = "Changes to ~/.aws/config"
        public static let takeoverConfirm = "Move [default]"
        public static let takeoverCancel = "Cancel"

        // Settings action to hand [default] back to the user.
        public static let giveBack = "Give [default] back"
        public static let giveBackExplain = "Restore your own [default] in ~/.aws/config. credsd-app stops managing it; nothing is active afterwards."
        public static let gaveBack = "Restored your own [default]. credsd-app no longer manages it."
    }

    /// Every fixed display string, plus each `format` helper rendered with safe sample values, so a
    /// Core test can assert none leaks an account id, a URL, or an SSO portal host. Sample inputs use
    /// non-sensitive values on purpose (short names, small counts, a plain region).
    public static var allStrings: [String] {
        let sampleName = "demo-profile"
        let sampleRegion = "eu-west-1"
        return [
            Card.agentTitle,
            Card.agentDescription,
            Card.personalTitle,
            Card.personalDescription,
            Card.signedIn,
            Card.signedOut,
            Card.expired,
            Card.signingIn,
            Card.signIn,
            Card.signOut,
            Card.cancel,
            Card.signInAgain,
            Card.statusUnknown,
            Window.mainTitle,
            A11y.appMenu,
            A11y.moreActions("sample"),
            A11y.removeIntegration,
            A11y.usesCreds,
            A11y.copyProfile("sample"),
            A11y.copySignInURL,
            A11y.dismissStatus,
            DeviceCode.label,
            DeviceCode.checkBrowser,
            DeviceCode.openLink,
            DeviceCode.copy,
            Policy.changedOutside,
            Policy.statusUnavailable,
            Search.placeholder,
            Search.summary(profiles: 7, accounts: 2),
            Search.noMatches,
            List.recentHeader,
            List.allAccounts(12),
            List.copy,
            List.signIn,
            List.tagAgent,
            List.tagPersonal,
            List.tagProduction,
            List.tagYours,
            List.tagAgentHelp,
            List.tagPersonalHelp,
            List.tagProductionHelp,
            List.tagYoursHelp,
            List.noAgentProfile,
            List.noAgentProfileHelp,
            List.duplicateProfiles,
            List.duplicateProfilesHelp(tierLabel: "Agent", names: ["agent", "agent-\(sampleName)"], shown: "agent-\(sampleName)"),
            List.columnActive,
            List.columnFlags,
            List.doubleClickToActivate,
            RowMenu.copyExportLine,
            RowMenu.copyProfileFlag,
            RowMenu.activate,
            RowMenu.renameAndRegion,
            RowMenu.markProduction,
            RowMenu.unmarkProduction,
            Toast.copiedExport(sampleName),
            Toast.signedOutBoth,
            Footer.updated("2 h ago"),
            Footer.neverUpdated,
            Footer.notUpdatedYet,
            Footer.update,
            Footer.updateNow,
            Footer.openWindow,
            Footer.settings,
            Footer.signOutAll,
            Footer.quit,
            Empty.title,
            Empty.body,
            Empty.findMyAccounts,
            Errors.daemonNotRunning,
            Errors.daemonNotRunningFix,
            Errors.tryAgain,
            Errors.credsNotInstalled,
            Errors.credsNotInstalledFix,
            Errors.howToInstall,
            Errors.couldNotLoadSettings,
            Errors.nameAlreadyUsedInConfig,
            Errors.identityMismatch(name: "agent-ro"),
            Gate.typeItHere,
            Gate.cancel,
            Gate.typePrefix,
            Gate.typeSuffix,
            Gate.waitingForTouchID,
            Gate.confirm,
            Settings.save,
            Settings.cancel,
            Settings.addIntegration,
            Settings.editIntegration,
            Settings.Profiles.noIntegration,
            Settings.Profiles.add,
            Settings.Production.noManagedAccounts,
            ProfileEditor.title(sampleName),
            ProfileEditor.agentName,
            ProfileEditor.personalName,
            ProfileEditor.region,
            ProfileEditor.appliedNext,
            RemoveIntegration.title(sampleName),
            RemoveIntegration.bodyWithBlocks,
            RemoveIntegration.bodyWithoutBlocks,
            RemoveIntegration.removeBlocks,
            RemoveIntegration.remove,
            nonSsoNotice("\(sampleName) (aws-login)"),
            Gate.cancelledNothingChanged,
            Review.title,
            Review.starting,
            Review.signInFirst(tierNames: ["Agent", "Personal"]),
            Review.signInToUpdate(tierName: "Agent"),
            Review.findingAccounts,
            Review.readingRoles(done: 3, total: 9),
            Review.cancelling,
            Review.noNewProfiles,
            Review.selectAll,
            Review.selectNone,
            Review.columnAccount,
            Review.columnRole,
            Review.columnTier,
            Review.columnProfile,
            Review.columnRegion,
            Review.groupAlreadySetUp,
            Review.groupNotAllowed,
            Errors.credsVersionUnsupported,
            Errors.credsVersionUnsupportedFix,
            Wizard.Setup.updateUnsupported,
            Wizard.Setup.unsupportedVersion(reported: "0.3.0", needed: "credsd 0.4.x (pre-release)"),
            Review.whyNotAllowed,
            Review.notAllowedTitle(count: 3, byTier: [(TierLabel.agent, 2), (TierLabel.operator, 1)]),
            Review.showChanges,
            Review.backupNote,
            Review.cancel,
            Review.addProfiles(4),
            Review.removeProfiles(2),
            Review.removeProfilesExplain,
            Review.done,
            Review.writing,
            Review.added(4),
            Review.close,
            Settings.paneProfiles,
            Settings.paneProduction,
            Settings.paneGeneral,
            Settings.Profiles.signInGroup,
            Settings.Profiles.identityCenter,
            Settings.Profiles.defaultRegionDetail(region: sampleRegion),
            Settings.Profiles.change,
            Settings.Profiles.agentGroup,
            Settings.Profiles.personalGroup,
            Settings.Profiles.credsCredential("operator"),
            Settings.Profiles.agentTypeOk,
            Settings.Profiles.personalNote,
            Settings.Profiles.policy,
            Settings.Profiles.noPolicyLong,
            Settings.Profiles.loadPolicy,
            Settings.Profiles.replacePolicy,
            Settings.Profiles.removePolicy,
            Settings.Profiles.saveTemplate,
            Settings.Profiles.updateTooltip,
            Settings.Profiles.handWritten(3),
            Settings.Profiles.handWrittenSource,
            Settings.Profiles.openConfig,
            Settings.Profiles.usesCredsBadge,
            Settings.Production.intro,
            Settings.Production.search,
            Settings.Production.markedCount(2, of: 5),
            Settings.Production.defaultNote,
            Settings.Profiles.removeIntegration,
            Settings.General.openAtLogin,
            Settings.General.saveDiagnosticLog,
            Settings.General.logNote,
            Settings.General.openLogFolder,
            Settings.General.version("1.2.3"),
            Settings.General.checkForUpdates,
            Settings.General.checkForUpdatesAtLaunch,
            Settings.General.personalTimeBoxTitle,
            Settings.General.personalTimeBoxLabel,
            Settings.General.personalTimeBoxNote,
            Settings.General.checkingForUpdates,
            Settings.General.upToDate,
            Settings.General.updateAvailable("1.2.3"),
            Settings.General.openReleasePage,
            Settings.General.updateCheckFailed,
            Wizard.welcome,
            Wizard.checkBody,
            Wizard.Setup.title,
            Wizard.Setup.credsName,
            Wizard.Setup.credsHint,
            Wizard.Setup.installMissing,
            Wizard.Setup.recheck,
            Wizard.Setup.found,
            Wizard.Setup.notFound,
            Wizard.Setup.integrationPrompt,
            Wizard.Setup.displayName,
            Wizard.Setup.displayNamePrompt,
            Wizard.Setup.defaultRegion,
            Wizard.Setup.defaultRegionPrompt,
            Wizard.Setup.credentialsPrompt,
            Wizard.Setup.credentialField(TierLabel.agent),
            Wizard.Setup.agentPrompt,
            Wizard.Setup.operatorPrompt,
            Wizard.Setup.discovered("agent, operator"),
            Wizard.Setup.reviewReady,
            Wizard.Setup.integrationRow,
            Wizard.Setup.saveSummary,
            Wizard.Setup.back,
            Wizard.Setup.next,
            Wizard.Setup.saveAndUpdate,
            Wizard.Setup.stepTools,
            Wizard.Setup.stepIntegration,
            Wizard.Setup.stepCredentials,
            Wizard.Setup.stepReview,
            PolicyFlow.signInFirst,
            PolicyFlow.cancel,
            PolicyFlow.saved,
            PolicyFlow.awsRejected,
            PolicyFlow.waitingForApproval,
            PolicyFlow.removeConfirm,
            PolicyFlow.remove,
            PolicyFlow.tooBig(bytes: 2311),
            PolicyFlow.invalidJSON,
            PolicyFlow.missingStatement,
            PolicyFlow.templateDefaultName,
            ActiveProfile.header(role: "Developer", account: "demo-account", tier: TierLabel.agent),
            ActiveProfile.headerUnknown(sampleName),
            ActiveProfile.nothingActive,
            ActiveProfile.activeBadge,
            ActiveProfile.deactivate,
            ActiveProfile.activated(sampleName),
            ActiveProfile.menuBarTooltip(sampleName),
            ActiveProfile.menuBarTooltipNothing,
            ActiveProfile.sourcingDefaultWarning(["dev", "staging"]),
            ActiveProfile.credentialsDefaultBlocks,
            ActiveProfile.takeoverTitle,
            ActiveProfile.takeoverBody,
            ActiveProfile.takeoverDiffTitle,
            ActiveProfile.takeoverConfirm,
            ActiveProfile.takeoverCancel,
            ActiveProfile.giveBack,
            ActiveProfile.giveBackExplain,
            ActiveProfile.gaveBack,
            ActiveProfile.noCredentialProcess(sampleName),
            ActiveProfile.activationFailed(sampleName, reason: "sample"),
            ActiveProfile.repairedManagedDefault,
            ActiveProfile.removedSsoSessionBlock,
            ActiveProfile.shellOverrideHelpLabel,
            ActiveProfile.personalTimeBoxExpired,
            ActiveProfile.personalTimeBoxSigningOut,
            ActiveProfile.personalTimeBoxExpiryWriteFailed,
            ActiveProfile.personalSignOutFailedTitle,
            ActiveProfile.personalSignOutFailed,
            ActiveProfile.personalSignOutRunning,
            ActiveProfile.signInAlreadyRunning,
            ActiveProfile.pendingSignOutNotSaved,
            ActiveProfile.signInThenActivateNote("demo-account", "Developer"),
            ActiveProfile.agentBoundaryChangedBlocksActivation,
            OtherDefaultCredentials.deactivationMessageShellUnknown(),
            OtherDefaultCredentials.deactivationMessage(sources: OtherDefaultCredentials.Source.allCases),
        
        ]
    }
}

/// URLs the UI links to (the "How to install" and docs links). These legitimately contain `://`, so
/// they are kept OUT of `UIText` and the string scan. The app never links to a start URL or an
/// internal/private repo (removed the old `github.com/Qbandev/credsd-app` link).
public enum HelpLinks {
    /// How to install credsd (the "How to install" banner action).
    public static let credsdInstall = URL(string: "https://github.com/aws/credential-daemon/blob/main/docs/install.md")!
    /// AWS CLI environment-variable precedence (new-terminal precedence).
    public static let awsEnvVars = URL(string: "https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-envvars.html")!
}
