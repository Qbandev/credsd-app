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

public enum DiscoveryError: Error, Equatable, CustomStringConvertible {
    /// No tier is signed in, so there is nothing to list. Discovery never signs in. `tiers` are the
    /// configured tiers that answered "no sign-in".
    case signInRequired(tiers: [CredentialTier])
    /// The user cancelled Update account list. Nothing is written to ~/.aws/config.
    case cancelled

    public var description: String {
        switch self {
        case .signInRequired(let tiers): return UIText.Review.signInFirst(tierNames: tiers.map(\.displayName))
        case .cancelled: return "Update account list was cancelled."
        }
    }
}

/// Knobs and callbacks for a discovery run: how many role reads may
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

    public init(maxConcurrentRoleRequests: Int = 2,
                onProgress: @escaping @Sendable (_ completed: Int, _ total: Int) -> Void = { _, _ in },
                isCancelled: @escaping @Sendable () -> Bool = { false }) {
        self.maxConcurrentRoleRequests = max(1, maxConcurrentRoleRequests)
        self.onProgress = onProgress
        self.isCancelled = isCancelled
    }
}

/// Lists the accounts and roles one signed-in credential holds. The app triggers this only on an
/// explicit user action, and it never signs in. The seam lets tests stand in for the credsd socket.
public protocol AccountDiscovery: Sendable {
    func discoverAccounts(credential: String, control: DiscoveryControl) throws -> [DiscoveredAccount]
}
