import Foundation
import SwiftUI
import CredsdAppCore

/// Observable state for the menu bar app. It refreshes once at launch, whenever the panel opens,
/// after explicit actions, and on a light 5-minute timer so the menu-bar dots never go stale
/// while idle; it never polls faster than that, to keep idle CPU near zero. Sign-in and any config
/// write happen only from an explicit user action, never automatically.
@MainActor
final class AppModel: ObservableObject {
    /// a weak handle to the live model, so the AppDelegate can trigger the launch refresh (after
    /// priming the login-shell PATH) and the periodic refresh without threading the @StateObject
    /// through AppKit. Weak, so it never keeps a replaced model alive.
    static weak var current: AppModel?

    /// a bridge set by the panel (which has the `openWindow` environment) so AppKit reopen
    /// handling can open a SwiftUI `Window` scene by id — e.g. the resizable main window.
    var openWindowByID: ((String) -> Void)?

    init() { AppModel.current = self }

    /// the opt-in launch update check. Off unless the user ticked it in Settings. It reads only
    /// the latest GitHub release and, when one is newer, records it (and shows a quiet note); it
    /// never downloads, and any failure (offline, rate limit) is silent.
    func checkForUpdatesAtLaunchIfEnabled() {
        guard config.checkForUpdatesAtLaunch else { return }
        Task { [weak self] in
            let outcome = await UpdateChecker.checkOnce(currentVersion: UpdateChecker.bundleVersion())
            guard case .updateAvailable(let version, let url)? = outcome else { return }
            self?.availableUpdate = AvailableUpdate(version: version, url: url)
            self?.note(UIText.Settings.General.updateAvailable(version))
        }
    }
    @Published var searchText: String = ""
    @Published var preflight: PreflightReport?
    /// The single busy indicator: non-nil while any background action runs. `isBusy` disables Refresh roles
    /// and every sign-in control so two actions never overlap.
    @Published var busyMessage: String?
    var isBusy: Bool { busyMessage != nil || isDiscoveringRoles }
    @Published var lastMessage: String?
    @Published var lastMessageIsError: Bool = false
    /// The severity of `lastMessage`, so the panel can show info (grey), a warning (amber) or an
    /// error (red). A warning is a partial success — e.g. a sign-out whose only remote step failed.
    @Published var lastMessageSeverity: MessageSeverity = .info

    enum MessageSeverity: Sendable, Equatable { case info, warning, error }
    @Published var readOnlySignedIn: Bool = false
    @Published var operatorSignedIn: Bool = false
    /// the most-usable per-tier session status, so the tier card can show "expiring"/"expired"
    /// rather than only signed-in/out. Updated on every refresh from the same `creds list` snapshot.
    @Published var readOnlyStatus: CredentialStatus = .noSession
    @Published var operatorStatus: CredentialStatus = .noSession
    /// the profile credsd-app currently has active as `~/.aws/config` `[default]` (what new
    /// terminals use), or nil when nothing is active. Read back from the managed active-default block
    /// on every refresh, so it reflects the file even after an external edit.
    @Published var activeProfileName: String?
    /// set when activating needs the one-time `[default]` takeover confirmed first; it carries
    /// the exact ~/.aws/config diff for the confirm sheet. nil when no takeover confirmation is pending.
    @Published var pendingActivation: PendingActivation?
    /// set when a row was clicked to activate but its tier is not signed in — the sign-in runs
    /// first and this carries what to activate once it succeeds. Cleared on sign-in success (after
    /// activating), on cancel, and on failure, so a canceled or failed sign-in leaves nothing active.
    @Published var pendingActivateAfterSignIn: ActivationIntent?
    @Published var droppedIntegrations: [String] = []
    /// set by the opt-in launch update check when a newer release is available, so Settings can
    /// offer the "Open release page" button even before a manual check. nil otherwise.
    @Published var availableUpdate: AvailableUpdate?
    struct AvailableUpdate: Equatable { let version: String; let url: URL }
    /// Set when config.json could not be safely loaded, so the panel can say why.
    @Published var configLoadError: String?
    @Published var roleRefreshPreview: RoleRefreshPreview?
    /// review window: true while the confirmed update is being written to ~/.aws/config, and the
    /// number of profiles the last write added (for the Done phase). Both feed `reviewPhase`.
    @Published var isWritingConfig = false
    @Published var lastWriteAddedCount: Int?
    /// live progress of the concurrent role reads (done, total), shown with a
    /// Cancel button while discovery runs. nil when no discovery is in flight.
    @Published var rolesDiscoveryProgress: DiscoveryProgress?
    /// True between the user pressing Cancel and the discovery task actually stopping, so the panel
    /// can show "Cancelling…" and disable the Cancel button instead of letting it be pressed twice.
    @Published var isCancellingDiscovery = false
    /// Trips when the user cancels discovery; the in-flight `DiscoveryControl` reads it to stop. A
    /// Sendable flag so the detached discovery task can read it off the main actor.
    let discoveryCancel = DiscoveryCancelFlag()
    var isDiscoveringRoles: Bool { rolesDiscoveryProgress != nil }

    /// The accounts, exactly as the portal returned them, grouped by account name (alphabetical).
    @Published var accountGroups: [AccountGroup] = []
    /// The hand-written ~/.aws/config profiles credsd-app does not manage, shown read-only and
    /// clearly labeled. Both the panel and Settings render this same list.
    @Published var unmanagedProfiles: [UnmanagedProfile] = []
    /// Facts the first-run wizard seeds itself from: whether the two CLIs were found, a
    /// prefill from an existing sso-session, and the credsd credentials `creds list` reported with
    /// their declared identity types (for the Agent/Personal suggestion).
    @Published var setupFacts = SetupFacts()
    /// the first-run wizard's state lives on the model, not in the view, so it survives the
    /// setup window closing and reopening (the old @State was lost whenever the panel closed).
    @Published var setupWizard = SetupWizardState()

    /// an environment variable in the user's login shell that overrides the active
    /// `[default]` for new terminals (e.g. AWS_PROFILE), or nil when none does. Probed once per launch.
    @Published var shellProfileOverride: ShellProfileOverride.Finding?
    /// the login-shell AWS environment the one probe read (non-secret values; secret variables as
    /// `set`). Used to judge honestly whether deactivation really leaves a new terminal with no AWS
    /// access. nil until the probe resolves; never shown to the user.
    var shellAwsEnvironment: [String: String]?
    /// Guards the once-per-launch shell-override probe (it spawns the user's login+interactive shell).
    private var hasProbedShellOverrideThisLaunch = false
    /// The Agent credential's boundary status (amber indicator only, never a gate).
    @Published var agentBoundaryStatus: AgentBoundaryStatus = .notApplicable
    /// when the signed-in Personal session ends (deactivate and sign out). nil when Personal is not
    /// signed in (the Agent tier is never time-boxed). Drives the Personal card's remaining-time text.
    @Published var personalActivationExpiry: Date?
    /// The one-shot timer that fires at `personalActivationExpiry` to end the Personal session.
    var timeBoxTimer: Timer?
    /// True while a Personal `creds logout` runs off the main actor, so a second trigger does not start another.
    var personalSignOutInFlight = false
    /// True once this failure episode has shown its banner and notification, so retries stay quiet.
    var personalSignOutFailureNotified = false
    /// The pending sign-out list when saving it to disk failed. `loadConfig` puts it back, so a refresh
    /// cannot reload the old list and drop the intent. nil while the saved list is current.
    var unsavedPendingSignOut: [String]?
    /// credential name -> session status from the last refresh; a name missing from it has no session.
    var sessionStatuses: [String: CredentialStatus] = [:]
    /// When the exit teardown last ran, so quit and power-off together run it once.
    var lastExitTeardownAt: Date?
    /// Whether the daemon answered the last refresh. An unreachable daemon says nothing about sessions.
    var daemonReachable = false
    /// the device code and verification host streamed from `creds login`, shown with a Cancel
    /// button while a sign-in runs. Never logged.
    @Published var deviceCode: DeviceCodeDisplay?
    /// consumes `creds login` stderr lines so a host printed before the code is kept. Reset
    /// at the start of each sign-in; only touched on the main actor.
    var deviceCodeTracker = DeviceCodeTracker()
    /// True while a `creds login` is running, so the panel offers Cancel even before the code prints.
    @Published var isSigningIn = false
    /// which tier's sign-in is in flight, so ONLY that tier's card shows the signing-in state
    /// (and the single Cancel). nil when no sign-in is running.
    @Published var signingInTier: CredentialTier?
    /// tier credential name → declared type, for tiers whose type is known and not
    /// aws-idc-sso. The panel shows one line noting Refresh roles and the sign-in hint assume aws-idc-sso.
    @Published var nonSsoTiers: [String: String] = [:]
    /// tier credential name → notice, for credentials whose declared identity_type
    /// contradicts their configured tier. The sign-in path refuses these (fail closed).
    @Published var identityTypeMismatches: [String: String] = [:]
    /// the aws-login sign-in URL (for an aws-login credential), shown as selectable text
    /// with a Copy button. Never opened, never passed to another process, never logged.
    @Published var loginURL: String?
    /// Accumulates streamed sign-in stderr so the two-line aws-login URL prompt can be detected.
    var loginOutputBuffer = ""

    /// The running `creds login`, kept so Cancel can terminate the child. Not published.
    var activeLogin: CredsLogin?
    /// Set by Cancel so the login completion reports a cancellation, not a failure.
    var loginWasCanceled = false

    var config = AppConfig()
    /// Bumped on every refresh so a slower overlapping refresh's result is discarded.
    private var refreshGeneration = 0

    /// The account groups after applying the search filter.
    var filteredGroups: [AccountGroup] {
        ProfileGrouping.filterGroups(accountGroups, query: searchText)
    }

    /// A relative description of the last successful role refresh (e.g. "2 hours ago"), or nil when
    /// the roles have never been refreshed on this Mac. Lets the panel hint when to refresh again.
    var lastRoleRefreshRelative: String? {
        guard let last = config.lastRoleRefreshAt else { return nil }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: last, relativeTo: Date())
    }

    func loadConfig() {
        let loaded: (config: AppConfig, dropped: [String])
        do {
            loaded = try AppConfigStore.load()
            configLoadError = nil
        } catch {
            loaded = (config: AppConfig(), dropped: [])
            configLoadError = "\(error)"
        }
        config = loaded.config
        if let unsavedPendingSignOut { config.pendingPersonalSignOut = unsavedPendingSignOut }
        droppedIntegrations = loaded.dropped
        Diagnostics.shared.configure(
            subsystem: Bundle.main.bundleIdentifier,
            fileLoggingEnabled: config.saveDiagnosticLog
        )
    }

    /// Reloads config and recomputes status, groups and preflight off the main thread.
    func refresh() {
        loadConfig()
        let snapshotConfig = config
        refreshGeneration += 1
        let generation = refreshGeneration
        Task.detached(priority: .userInitiated) { [weak self] in
            let result = AppModel.collect(config: snapshotConfig)
            await MainActor.run { [weak self] in
                guard let self, generation == self.refreshGeneration else { return }
                self.accountGroups = result.groups
                self.unmanagedProfiles = result.unmanaged
                self.setupFacts = result.setupFacts
                self.preflight = result.preflight
                self.readOnlySignedIn = result.readOnlySignedIn
                self.operatorSignedIn = result.operatorSignedIn
                self.readOnlyStatus = result.readOnlyStatus
                self.operatorStatus = result.operatorStatus
                self.sessionStatuses = result.sessionStatuses
                self.activeProfileName = result.activeProfileName
                self.daemonReachable = result.daemonReachable
                // deactivate automatically when the active profile's session has expired, so
                // new terminals never run a credential_process whose session is gone. The write is the
                // one sanctioned config path (backup + atomic); a no-op when nothing is active.
                self.deactivateActiveProfileIfSessionExpired()
                // start/keep/expire the Personal time-box from the status just loaded.
                self.updatePersonalTimeBox()
                self.retryPendingPersonalSignOut()
                // when the daemon is unreachable or no Agent credential is configured the
                // boundary is not applicable (never amber). Otherwise BoundaryIndicator maps the
                // live digest against the pinned one.
                self.agentBoundaryStatus = BoundaryIndicator.status(
                    readout: result.agentBoundaryReadout,
                    pinned: self.config.integration?.agentBoundaryDigest,
                    daemonReachable: result.daemonReachable && result.agentCredentialConfigured)
                self.nonSsoTiers = result.nonSsoTiers
                self.identityTypeMismatches = result.identityTypeMismatches
            }
        }
    }

    /// probe the user's login shell ONCE per launch for a variable (AWS_PROFILE, etc.) that
    /// overrides the active `[default]`, so the Active header and takeover sheet can warn. It spawns
    /// the user's own `$SHELL` (re-running their rc files), so it is run only this once per launch.
    func probeShellProfileOverrideIfNeeded(force: Bool = false) {
        guard force || !hasProbedShellOverrideThisLaunch else { return }
        hasProbedShellOverrideThisLaunch = true
        let defaultConfigPath = AWSConfigFile.configURL().path
        Task.detached(priority: .utility) { [weak self] in
            // one probe reads the whole login-shell AWS environment; the override warning
            // and honest deactivation both derive from it, so the shell runs once.
            let environment = ShellProfileOverrideProbe.readEnvironment()
            let finding = environment.flatMap { ShellProfileOverride.detect(in: $0, defaultConfigPath: defaultConfigPath) }
            await MainActor.run { [weak self] in
                self?.shellAwsEnvironment = environment
                self?.shellProfileOverride = finding
            }
        }
    }

    /// The warning line for a detected shell override, or nil when none is set. Secret-free (the Core
    /// detector never carries a key/token value).
    var shellProfileOverrideWarning: String? {
        shellProfileOverride.map { ShellProfileOverride.warning(for: $0) }
    }

    /// the gate a copy of `profileName` must pass before the credential line reaches the
    /// clipboard, or nil when the copy needs no production gate. Delegates to the one Core decision so
    /// every copy site (the row menu, Recent, the row's primary action) agrees that a production
    /// Personal profile is always gated with typed prd + Touch ID.
    func productionCopyGate(forProfileName profileName: String) -> PrivilegedAction? {
        ProfileCopyGate.productionGate(forProfileName: profileName, in: accountGroups)
    }

    func note(_ message: String?, isError: Bool = false) {
        note(message, severity: isError ? .error : .info)
    }

    func note(_ message: String?, severity: MessageSeverity) {
        guard let message else { return }
        lastMessage = AccountMasker.maskTwelveDigitIDs(in: message)
        lastMessageSeverity = severity
        lastMessageIsError = severity == .error
    }

    /// The read-only inputs the first-run wizard seeds from. Plain value type so it crosses
    /// the detached refresh boundary.
    struct SetupFacts: Sendable, Equatable {
        var credsFound = false
        var awsFound = false
        /// raw creds --version and aws --version output, when read (nil when missing or silent).
        var credsVersion: String?
        var awsVersion: String?
        var detectedStartURL: String?
        var detectedSsoRegion: String?
        var discoveredCredentialNames: [String] = []
        var identityTypes: [String: String] = [:]
    }

    struct Collected: Sendable {
        let groups: [AccountGroup]
        let unmanaged: [UnmanagedProfile]
        let setupFacts: SetupFacts
        let readOnlySignedIn: Bool
        let operatorSignedIn: Bool
        /// the most-usable per-tier session status, so the card can show expiring/expired.
        let readOnlyStatus: CredentialStatus
        let operatorStatus: CredentialStatus
        /// every listed credential's status, to confirm a pending sign-out for a credential that is no
        /// longer one of the tiers.
        let sessionStatuses: [String: CredentialStatus]
        /// the profile active as `[default]` in ~/.aws/config, or nil when nothing is active.
        let activeProfileName: String?
        let preflight: PreflightReport?
        let agentCredentialConfigured: Bool
        /// The live boundary readout of the Agent credential (present/absent/unknown).
        let agentBoundaryReadout: CredsdBackend.BoundaryReadout
        /// Whether the daemon answered this refresh (unreachable → boundary not applicable).
        let daemonReachable: Bool
        /// tier credential name → its declared type, for any tier credential whose type is
        /// KNOWN and is NOT aws-idc-sso. Refresh roles and the sign-in device-code hint assume
        /// aws-idc-sso, so the panel shows one line for these.
        let nonSsoTiers: [String: String]
        /// tier credential name → a notice, for any credential whose declared identity_type
        /// DEFINITELY contradicts its configured tier (Agent must be identity_type "agent"; Personal
        /// must not be). The sign-in path refuses to sign such a credential in (fail closed).
        let identityTypeMismatches: [String: String]
    }

    // `nonisolated` so the detached refresh task can run this blocking disk/CLI work off the main
    // actor; it touches no main-actor state and returns a Sendable value.
    nonisolated private static func collect(config: AppConfig) -> Collected {
        guard let context = try? CredsdAppContext.live() else {
            return Collected(groups: [], unmanaged: [], setupFacts: SetupFacts(),
                             readOnlySignedIn: false, operatorSignedIn: false,
                             readOnlyStatus: .noSession, operatorStatus: .noSession,
                             sessionStatuses: [:], activeProfileName: nil,
                             preflight: nil, agentCredentialConfigured: false,
                             agentBoundaryReadout: .unknown, daemonReachable: false, nonSsoTiers: [:],
                             identityTypeMismatches: [:])
        }
        let listing = context.accountListing()
        let groups = listing.managed
        // one `creds list --format json` per refresh — sessions and health from the same call.
        let snapshot = try? context.backend.snapshot()
        let sessions = snapshot?.sessions ?? []
        let status = StatusBuilder.build(config: context.config, sessions: sessions)
        // Boundary is a STATUS indicator only: read the Agent credential's current digest so the row
        // can turn amber on "no boundary" or a digest change. It never affects whether a sign-in is
        // gated — both tiers always require Touch ID.
        let agentCredential = context.readOnlyCredential
        let agentReadout = agentCredential.map { context.backend.boundaryReadout(credential: $0) } ?? .unknown
        let credsVersion = context.backend.version()
        // cached per binary (path, size, modification date), so a refresh does not start Python each time.
        let awsVersion = context.awsPath.flatMap { AwsCliVersion.cachedRead(awsPath: $0) }
        let preflight = Preflight.run(config: context.config, health: snapshot?.health ?? context.backend.health(),
                                      credsVersionOutput: credsVersion, awsVersionOutput: awsVersion)
        // read each managed tier credential's declared type from credentials.toml (never from
        // `creds list` kind) and flag any that is known and not aws-idc-sso.
        let tierNames = context.config.managedCredentials().map(\.name)
        let allowList = CredsAllowList.load(credentialNames: tierNames, credsVersionOutput: credsVersion)
        var nonSsoTiers: [String: String] = [:]
        for name in tierNames { if let type = allowList.nonSsoType(name) { nonSsoTiers[name] = type } }
        // flag any credential whose declared identity_type contradicts its configured tier.
        var identityTypeMismatches: [String: String] = [:]
        for managed in context.config.managedCredentials() {
            if let notice = allowList.identityTypeMismatch(credential: managed.name,
                                                           isAgentTier: managed.tier == .readOnly) {
                identityTypeMismatches[managed.name] = notice
            }
        }
        // facts the first-run wizard seeds from. Identity types come from the SAME
        // credentials.toml read rule the tier checks use, but for every credential `creds list`
        // reported, so the wizard can suggest which name is the Agent tier. The sso-session prefill
        // reads any session already in ~/.aws/config.
        let discoveredNames = sessions.map(\.name)
        let discoveryAllowList = CredsAllowList.load(credentialNames: discoveredNames, credsVersionOutput: credsVersion)
        var identityTypes: [String: String] = [:]
        for name in discoveredNames { if let type = discoveryAllowList.identityType(name) { identityTypes[name] = type } }
        let configData = (try? Data(contentsOf: AWSConfigFile.configURL())) ?? Data()
        let configText = (try? AWSConfigFile.decodeText(configData)) ?? ""
        // the active profile is read back from credsd-app's managed active-default block, so it
        // reflects the file on disk (nil when credsd-app does not own `[default]` or nothing is active).
        let activeProfileName = ActiveDefault.activeProfileName(in: configText)
        let detectedSession = SsoSessionReader.firstUsable(in: configText)
        let setupFacts = SetupFacts(
            credsFound: context.credsPath != nil,
            awsFound: context.awsPath != nil,
            credsVersion: credsVersion,
            awsVersion: awsVersion,
            detectedStartURL: detectedSession?.startURL,
            detectedSsoRegion: detectedSession?.ssoRegion,
            discoveredCredentialNames: discoveredNames,
            identityTypes: identityTypes)

        return Collected(groups: groups,
                         unmanaged: listing.unmanaged,
                         setupFacts: setupFacts,
                         readOnlySignedIn: status.readOnlySignedIn,
                         operatorSignedIn: status.operatorSignedIn,
                         readOnlyStatus: StatusBuilder.tierStatus(config: context.config, sessions: sessions, tier: .readOnly),
                         operatorStatus: StatusBuilder.tierStatus(config: context.config, sessions: sessions, tier: .operator),
                         sessionStatuses: Dictionary(sessions.map { ($0.name, $0.status) }, uniquingKeysWith: { first, _ in first }),
                         activeProfileName: activeProfileName,
                         preflight: preflight,
                         agentCredentialConfigured: agentCredential != nil,
                         agentBoundaryReadout: agentReadout,
                         daemonReachable: snapshot?.health.daemonReachable ?? false,
                         nonSsoTiers: nonSsoTiers,
                         identityTypeMismatches: identityTypeMismatches)
    }
}

/// Progress of the concurrent role reads during Refresh roles discovery.
struct DiscoveryProgress: Equatable {
    var done: Int
    var total: Int
}

/// A thread-safe one-way cancel flag shared between the main actor (which trips it from the Cancel
/// button) and the detached discovery task (whose `@Sendable` `isCancelled` closure reads it).
/// Reset before each discovery so a previous cancel never short-circuits the next run.
final class DiscoveryCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    func reset() { lock.lock(); cancelled = false; lock.unlock() }
}
