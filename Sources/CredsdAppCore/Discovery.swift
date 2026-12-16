import Foundation

/// An account discovered from an identity provider. The account id is real at runtime and is used
/// only to build credential_process lines; it is masked in any diff, log or UI surface. Names only
/// are shown to the user.
public struct DiscoveredAccount: Sendable, Equatable, Identifiable {
    public var id: String { accountID }
    public let accountID: String
    public let accountName: String
    public let roles: [String]

    public init(accountID: String, accountName: String, roles: [String]) {
        self.accountID = accountID
        self.accountName = accountName
        self.roles = roles
    }
}

/// The result of a discovery: the accounts found plus any non-fatal warnings to show the user.
/// A warning (e.g. the portal Logout API failed) does not fail the Refresh roles; it is surfaced in the
/// Refresh roles sheet and CLI so a token that could not be invalidated server-side is never hidden.
public struct DiscoveryResult: Sendable, Equatable {
    public let accounts: [DiscoveredAccount]
    public let warnings: [String]
    public init(accounts: [DiscoveredAccount], warnings: [String] = []) {
        self.accounts = accounts
        self.warnings = warnings
    }
}

public enum DiscoveryError: Error, Equatable, CustomStringConvertible {
    case notSupported(String)
    case toolNotFound(String)
    case commandFailed(String)
    case invalidOutput(String)
    case noAccessToken(String)
    /// The user cancelled Refresh roles. Nothing is written to ~/.aws/config. `signedOutSession` is
    /// true only when credsd-app itself logged in this run (and so its token cleanup ended the SSO
    /// session on cancel); false when it reused an existing session, which is left as it was.
    case cancelled(signedOutSession: Bool)

    public var description: String {
        switch self {
        case .notSupported(let m): return m
        case .toolNotFound(let m): return m
        case .commandFailed(let m): return AccountMasker.maskTwelveDigitIDs(in: m)
        case .invalidOutput(let m): return AccountMasker.maskTwelveDigitIDs(in: m)
        case .noAccessToken(let m): return m
        case .cancelled: return "Update account list was cancelled."
        }
    }
}

/// Knobs and callbacks for a discovery run: how many account-role reads may
/// be in flight at once, a progress callback (`completed` of `total` accounts), and a cancellation
/// check polled between and within reads. All default to a sensible no-op so callers that do not
/// need progress or cancellation stay simple.
///
/// `onProgress` and `isCancelled` may be called from several threads at once (reads run
/// concurrently); a UI implementation must hop to the main actor itself.
public struct DiscoveryControl: Sendable {
    public let maxConcurrentRoleRequests: Int
    public let onProgress: @Sendable (_ completed: Int, _ total: Int) -> Void
    public let isCancelled: @Sendable () -> Bool

    public init(maxConcurrentRoleRequests: Int = 8,
                onProgress: @escaping @Sendable (_ completed: Int, _ total: Int) -> Void = { _, _ in },
                isCancelled: @escaping @Sendable () -> Bool = { false }) {
        self.maxConcurrentRoleRequests = max(1, maxConcurrentRoleRequests)
        self.onProgress = onProgress
        self.isCancelled = isCancelled
    }
}

/// Discovers accounts and their roles for an integration. The app triggers this only on an explicit
/// user action. This protocol is one of two deliberate seams kept for alternative implementations:
/// creds 0.3.0 exposes no account/role discovery (`creds list` returns only name, kind and status),
/// so the AWS IAM Identity Center path is the only implementation today, but a native creds
/// implementation can be slotted in behind this protocol when creds adds discovery.
/// Ref: https://github.com/aws/credential-daemon/blob/v0.3.0/docs/reference/commands.md
public protocol AccountDiscovery: Sendable {
    var sourceName: String { get }
    func isAvailable(config: AppConfig) -> Bool
    func discoverAccounts(integration: Integration, control: DiscoveryControl) throws -> DiscoveryResult
}

public extension AccountDiscovery {
    /// Convenience for callers that need neither progress nor cancellation.
    func discoverAccounts(integration: Integration) throws -> DiscoveryResult {
        try discoverAccounts(integration: integration, control: DiscoveryControl())
    }
}
