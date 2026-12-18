import Foundation

/// The user-facing tier labels, each in ONE place so a rename is a one-line change. The underlying
/// enum raw values and credsd credential NAMES are unaffected (both stay user-definable) — these
/// are display strings only. Owner labels: agent tier = "Agent", operator tier = "Personal".
public enum TierLabel {
    public static let agent = "Agent"
    public static let `operator` = "Personal"
    public static let agentDescription = "Agent: for AI agents, within its policy"
    public static let operatorDescription = "Personal: your own permissions. Touch ID, plus typing prd on production accounts."
}

/// The two credsd credential tiers credsd-app manages. There are no others: the app signs in and
/// out exactly an Agent credential and a Personal (operator) credential. The `agent` case keeps
/// the raw value "read-only", its stored name before the rename.
public enum CredentialTier: String, Codable, Sendable, Equatable, CaseIterable, Comparable {
    case agent = "read-only"
    case `operator` = "operator"

    /// The user-facing label ("Agent" / "Personal"), from the single `TierLabel` constants.
    public var displayName: String {
        switch self {
        case .agent: return TierLabel.agent
        case .operator: return TierLabel.operator
        }
    }

    /// green = Agent (within its policy); purple = Personal (your own permissions). Both require Touch ID.
    public var colorTag: TierColorTag {
        switch self {
        case .agent: return .green
        case .operator: return .purple
        }
    }

    public static func < (lhs: CredentialTier, rhs: CredentialTier) -> Bool {
        (lhs == .agent ? 0 : 1) < (rhs == .agent ? 0 : 1)
    }
}

/// Tier dot colors. Production is conveyed by a red PRD tag, not a tier color.
public enum TierColorTag: String, Codable, Sendable, Equatable {
    case green
    case purple
}

/// The session state of a credsd credential. Exactly the nine `status` values `creds list --format
/// json` emits in v0.4.0; only `active` and `expiring` count as signed in. `classify` maps the raw
/// wire value with EXACT equality (no substring guessing, so "inactive" never counts as active); an
/// unrecognised value becomes `.unknown`, never signed in.
/// Refs: https://github.com/aws/credential-daemon/blob/v0.4.0/docs/reference/api.md (Wire values: the nine states)
///       crates/credsd-core/src/rpc/methods.rs `CredentialStatus::as_str` (the space spelling `creds list` emits)
public enum CredentialStatus: String, Codable, Sendable, Equatable, CaseIterable {
    case active
    case expiring
    case expired
    case signInRequired
    case noSession
    case corrupt
    case unreadable
    case decryptFailed
    case unknown

    /// Signed in means a usable session exists right now: active, or active-but-expiring-soon.
    public var isSignedIn: Bool { self == .active || self == .expiring }

    public var displayText: String {
        switch self {
        case .active: return "signed in"
        case .expiring: return "expiring"
        case .expired: return "expired"
        case .signInRequired: return "sign in required"
        case .noSession: return "no session"
        case .corrupt: return "corrupt"
        case .unreadable: return "unreadable"
        case .decryptFailed: return "decrypt failed"
        case .unknown: return "unknown"
        }
    }

    /// Maps a raw JSON `status` value to one of the nine wire states. credsd v0.4.0 emits the
    /// spelling with spaces ("sign in required", "no session", "decrypt failed"; main.rs
    /// `status.as_str()`); we normalise `_`→` ` first so an underscore form from an older build maps
    /// the same way. Anything else (including an empty string) is `.unknown`, never signed in.
    public static func classify(_ raw: String) -> CredentialStatus {
        let normalized = raw.lowercased().trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "_", with: " ")
        switch normalized {
        case "active": return .active
        case "expiring": return .expiring
        case "expired": return .expired
        case "sign in required": return .signInRequired
        case "no session": return .noSession
        case "corrupt": return .corrupt
        case "unreadable": return .unreadable
        case "decrypt failed": return .decryptFailed
        default: return .unknown
        }
    }
}

/// A credential's session state parsed from `creds list`. Carries no secrets; status text is masked.
/// credsd-app reads only `name` and `status`; the `kind` and `tags` fields are ignored.
public struct CredentialSession: Codable, Sendable, Equatable, Identifiable {
    public var id: String { name }
    public let name: String
    public let status: CredentialStatus
    public let statusText: String
    public var isSignedIn: Bool { status.isSignedIn }

    public init(name: String, status: CredentialStatus, statusText: String? = nil) {
        self.name = name
        self.status = status
        self.statusText = AccountMasker.maskTwelveDigitIDs(in: statusText ?? status.displayText)
    }
}

/// Whether the creds CLI is installed and the daemon answers.
public struct DaemonHealth: Sendable, Equatable {
    public let credsInstalled: Bool
    public let credsPath: String?
    public let daemonReachable: Bool
    public let details: String

    public init(credsInstalled: Bool, credsPath: String?, daemonReachable: Bool, details: String) {
        self.credsInstalled = credsInstalled
        self.credsPath = credsPath
        self.daemonReachable = daemonReachable
        self.details = AccountMasker.maskTwelveDigitIDs(in: details)
    }
}
