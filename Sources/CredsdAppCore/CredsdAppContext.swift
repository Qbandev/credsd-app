import Foundation

/// Assembles the configured backend and profiles from an `AppConfig`.
/// Shared by the CLI and the macOS app so both behave identically.
public struct CredsdAppContext: Sendable {
    public let config: AppConfig
    /// Name dropped on load because the integration failed validation (for a visible warning).
    public let droppedIntegrations: [String]
    public let backend: CredsdBackend
    public let configURL: URL
    /// The vetted `creds` path to run, or nil (fail closed) when no safe binary was found anywhere —
    /// there is no unchecked fallback, so callers surface a clear "creds not found" error.
    public let credsPath: String?
    /// Every `creds` location that was checked and which one was picked, so `doctor` can list
    /// them. `credsPath` is exactly `credsLookup.path`.
    public let credsLookup: ExecutableLocator.CredsLookup
    /// Every `aws` location that was checked and which one was picked, so `doctor`/the panel can
    /// list them with per-candidate reasons. `awsPath` is exactly `awsLookup.path`.
    public let awsLookup: ExecutableLocator.AwsLookup
    public let awsPath: String?

    public init(
        config: AppConfig,
        droppedIntegrations: [String] = [],
        backend: CredsdBackend,
        configURL: URL,
        credsPath: String?,
        credsLookup: ExecutableLocator.CredsLookup,
        awsLookup: ExecutableLocator.AwsLookup
    ) {
        self.config = config
        self.droppedIntegrations = droppedIntegrations
        self.backend = backend
        self.configURL = configURL
        self.credsPath = credsPath
        self.credsLookup = credsLookup
        self.awsLookup = awsLookup
        self.awsPath = awsLookup.path
    }

    /// Builds a context from disk using the real system command runner and credsd backend.
    public static func live(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> CredsdAppContext {
        let configURL = AppConfigStore.defaultConfigURL(environment: environment)
        let loaded = try AppConfigStore.load(from: configURL)
        let config = loaded.config
        let runner = SystemCommandRunner()
        let credsLookup = ExecutableLocator.lookupCreds(
            configuredPath: config.credsBinaryPath,
            loginShellPATH: LoginShellPATH.cachedOrDefault(),
            home: FileManager.default.homeDirectoryForCurrentUser.path
        )
        // No unchecked fallback: an empty path makes the backend report "creds not found"
        // cleanly rather than silently running an unvetted system path.
        let credsPath = credsLookup.path
        let backend = CredsdBackend(runner: runner, credsPath: credsPath ?? "")
        // resolve `aws` through the same safe locator as `creds` (vetted ownership,
        // permissions and ancestor chain, plus the Homebrew exception and script-interpreter check),
        // keeping the full candidate list so `doctor`/the panel can show every location and reason.
        let awsLookup = ExecutableLocator.lookupAws(
            configuredPath: config.awsBinaryPath,
            loginShellPATH: LoginShellPATH.cachedOrDefault())
        return CredsdAppContext(
            config: config,
            droppedIntegrations: loaded.dropped,
            backend: backend,
            configURL: configURL,
            credsPath: credsPath,
            credsLookup: credsLookup,
            awsLookup: awsLookup
        )
    }

    /// The complete account listing (managed accounts + unmanaged hand-written profiles) from one
    /// read of ~/.aws/config, so the panel and Settings render the same source.
    public func accountListing(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> (managed: [AccountGroup], unmanaged: [UnmanagedProfile]) {
        // read the raw text once so "managed" can be decided from the credsd-app markers, not
        // from the credential name. The same text yields the parsed profiles and the managed names.
        let text = (try? String(contentsOf: AWSConfigFile.configURL(environment: environment), encoding: .utf8)) ?? ""
        let profiles = AWSConfigParser.parse(text)
        let managedProfileNames = ManagedConfigBlock.managedProfileNames(in: text)
        return ProfileGrouping.listing(profiles, config: config, managedProfileNames: managedProfileNames)
    }

    public var readOnlyCredential: String? { config.integration?.readOnlyTier.resolvedName }

    /// Resolves the discovery method: the AWS CLI IAM Identity Center path, the only implementation
    /// of `AccountDiscovery` today. Returns nil when the AWS CLI is not available.
    public func discovery(runner: CommandRunner = SystemCommandRunner()) -> AccountDiscovery? {
        guard let awsPath else { return nil }
        let aws = AwsCliSsoDiscovery(awsPath: awsPath, runner: runner)
        return aws.isAvailable(config: config) ? aws : nil
    }
}
