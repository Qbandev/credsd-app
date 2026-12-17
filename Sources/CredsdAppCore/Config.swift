import Foundation

/// Top-level, non-secret app configuration. It stores the user's single integration and a few app
/// preferences only. It ships no org-specific defaults and holds no secrets or tokens.
public struct AppConfig: Codable, Sendable, Equatable {
    /// The user's single AWS IAM Identity Center integration, or nil before first setup.
    public var integration: Integration?
    public var credsBinaryPath: String?
    public var awsBinaryPath: String?
    /// Also write diagnostic events to ~/Library/Logs/credsd-app/credsd-app.log (default off).
    public var saveDiagnosticLog: Bool
    /// When the roles were last refreshed (a successful discovery read). Shown as a relative time in
    /// the panel so the user knows how fresh the listed accounts and roles are. Refresh roles is a
    /// manual, on-demand action — nothing refreshes this automatically.
    public var lastRoleRefreshAt: Date?
    /// The profile names the user most recently copied, most-recent first, capped at
    /// `RecentProfiles.limit`. Stored on this Mac only (names, nothing else) so the panel can show a
    /// Recent section. Never account ids, never regions — just the profile names already in config.
    public var recentProfiles: [String]
    /// query GitHub for a newer release at launch. Off by default — the app never phones home
    /// unless the user opts in, and even then it only reads the latest release and never downloads.
    public var checkForUpdatesAtLaunch: Bool
    /// how long a Personal sign-in lasts before credsd-app deactivates and signs it out. Default
    /// one hour; the Agent tier is never time-boxed.
    public var personalActivationTimeBox: ActivationTimeBox.Duration
    /// set once credsd-app has taken over `[default]` in ~/.aws/config (click-to-activate).
    /// Holds the user's original `[default]` for "Give [default] back" and the region/output to keep
    /// while nothing is active. nil means the app does not own `[default]`.
    public var defaultTakeover: DefaultTakeover?
    /// the credentials that must be signed out of credsd but have not been confirmed yet (a logout in
    /// flight or one that failed). Each name is the credential the sign-out was started for, so
    /// renaming the Personal credential in Settings cannot strand the old session. Removed on a
    /// confirmed sign-out; retried on refresh, wake and launch so a failed sign-out is never dropped.
    public var pendingPersonalSignOut: [String]

    public init(
        integration: Integration? = nil,
        credsBinaryPath: String? = nil,
        awsBinaryPath: String? = nil,
        saveDiagnosticLog: Bool = false,
        lastRoleRefreshAt: Date? = nil,
        recentProfiles: [String] = [],
        checkForUpdatesAtLaunch: Bool = false,
        personalActivationTimeBox: ActivationTimeBox.Duration = .default,
        defaultTakeover: DefaultTakeover? = nil,
        pendingPersonalSignOut: [String] = []
    ) {
        self.integration = integration
        self.credsBinaryPath = credsBinaryPath
        self.awsBinaryPath = awsBinaryPath
        self.saveDiagnosticLog = saveDiagnosticLog
        self.lastRoleRefreshAt = lastRoleRefreshAt
        self.recentProfiles = recentProfiles
        self.checkForUpdatesAtLaunch = checkForUpdatesAtLaunch
        self.personalActivationTimeBox = personalActivationTimeBox
        self.defaultTakeover = defaultTakeover
        self.pendingPersonalSignOut = pendingPersonalSignOut
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        integration = try c.decodeIfPresent(Integration.self, forKey: .integration)
        credsBinaryPath = try c.decodeIfPresent(String.self, forKey: .credsBinaryPath)
        awsBinaryPath = try c.decodeIfPresent(String.self, forKey: .awsBinaryPath)
        saveDiagnosticLog = try c.decodeIfPresent(Bool.self, forKey: .saveDiagnosticLog) ?? false
        lastRoleRefreshAt = try c.decodeIfPresent(Date.self, forKey: .lastRoleRefreshAt)
        recentProfiles = try c.decodeIfPresent([String].self, forKey: .recentProfiles) ?? []
        checkForUpdatesAtLaunch = try c.decodeIfPresent(Bool.self, forKey: .checkForUpdatesAtLaunch) ?? false
        personalActivationTimeBox = try c.decodeIfPresent(ActivationTimeBox.Duration.self, forKey: .personalActivationTimeBox) ?? .default
        defaultTakeover = try c.decodeIfPresent(DefaultTakeover.self, forKey: .defaultTakeover)
        // an unreadable value (this key was a Bool in unreleased builds) means nothing is pending
        pendingPersonalSignOut = (try? c.decodeIfPresent([String].self, forKey: .pendingPersonalSignOut)) ?? []
    }

    /// The names of the top-level fields that differ from `old`. Used to log which settings
    /// changed by field NAME only — never the values, which may be sensitive. The order is stable so
    /// a log line is deterministic.
    public func changedFieldNames(from old: AppConfig) -> [String] {
        var changed: [String] = []
        if integration != old.integration { changed.append("integration") }
        if credsBinaryPath != old.credsBinaryPath { changed.append("credsBinaryPath") }
        if awsBinaryPath != old.awsBinaryPath { changed.append("awsBinaryPath") }
        if saveDiagnosticLog != old.saveDiagnosticLog { changed.append("saveDiagnosticLog") }
        if lastRoleRefreshAt != old.lastRoleRefreshAt { changed.append("lastRoleRefreshAt") }
        if recentProfiles != old.recentProfiles { changed.append("recentProfiles") }
        if checkForUpdatesAtLaunch != old.checkForUpdatesAtLaunch { changed.append("checkForUpdatesAtLaunch") }
        if personalActivationTimeBox != old.personalActivationTimeBox { changed.append("personalActivationTimeBox") }
        if defaultTakeover != old.defaultTakeover { changed.append("defaultTakeover") }
        if pendingPersonalSignOut != old.pendingPersonalSignOut { changed.append("pendingPersonalSignOut") }
        return changed
    }

    /// Finds the tier a credsd credential name maps to in the integration.
    public func lookupCredential(_ name: String) -> (integration: Integration, tier: CredentialTier)? {
        guard let integration, let tier = integration.tier(forCredentialName: name) else { return nil }
        return (integration, tier)
    }

    /// Ordered, de-duplicated managed credential names with their tiers, for status display and the
    /// activate/sign-out controls.
    public func managedCredentials() -> [(name: String, tier: CredentialTier)] {
        guard let integration else { return [] }
        var seen = Set<String>()
        var result: [(String, CredentialTier)] = []
        for tier in [CredentialTier.readOnly, .operator] {
            if let name = integration.credentialName(for: tier), seen.insert(name).inserted {
                result.append((name, tier))
            }
        }
        return result
    }

    /// A copy with a structurally invalid integration dropped, so a hand-edited config never reaches
    /// the app or CLI unvalidated. The caller may surface what was dropped.
    public func validated() -> (config: AppConfig, dropped: [String]) {
        guard let integration else { return (self, []) }
        if IntegrationValidation.isValid(integration) { return (self, []) }
        var copy = self
        copy.integration = nil
        return (copy, [integration.displayName.isEmpty ? integration.id : integration.displayName])
    }
}

/// Loads and saves `AppConfig` as non-secret JSON. On macOS the default location is
/// ~/Library/Application Support/credsd-app/config.json, written atomically with mode 600.
public enum AppConfigStore {
    public static func defaultConfigURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> URL {
        if let override = environment["CREDSDAPP_CONFIG"], !override.isEmpty {
            return URL(fileURLWithPath: expandTilde(override))
        }
        let home = fileManager.homeDirectoryForCurrentUser
        #if os(macOS)
        return home.appendingPathComponent("Library/Application Support/credsd-app/config.json")
        #else
        return home.appendingPathComponent(".config/credsd-app/config.json")
        #endif
    }

    /// Loads config and drops the integration if it fails validation. Returns the clean config and
    /// the dropped name(s).
    public static func load(from url: URL? = nil) throws -> (config: AppConfig, dropped: [String]) {
        let target = url ?? defaultConfigURL()
        guard FileManager.default.fileExists(atPath: target.path) else {
            return (AppConfig(), [])
        }
        // refuse an unsafe config.json (wrong type, foreign owner, writable by others, or in a
        // writable directory) rather than trusting attacker-controlled settings.
        try FileSafety.assertSafeToLoad(target)
        let data = try Data(contentsOf: target)
        let decoded = try JSONDecoder().decode(AppConfig.self, from: data)
        let result = decoded.validated()
        // before any invalid integration is dropped, keep the raw config by backing it up, so a
        // later save (which would persist the reduced config) never loses the original.
        if !result.dropped.isEmpty {
            _ = try? AWSConfigFile.backUpOncePerDay(target)
        }
        return result
    }

    public static func save(_ config: AppConfig, to url: URL? = nil) throws {
        let target = resolvingSymlink(url ?? defaultConfigURL())
        let directory = target.deletingLastPathComponent()
        try FileSafety.ensurePrivateDirectory(directory)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        try FileSafety.writeAtomicPrivate(data, to: target)
    }

    public static func expandTilde(_ path: String) -> String {
        guard path.hasPrefix("~") else { return path }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + String(path.dropFirst(1)) }
        return path
    }

    /// Resolves a symlinked target so an atomic write never replaces the link with a plain file.
    static func resolvingSymlink(_ url: URL) -> URL {
        let resolved = url.resolvingSymlinksInPath()
        return resolved.path.isEmpty ? url : resolved
    }
}
