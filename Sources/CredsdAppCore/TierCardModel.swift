import Foundation

/// The session state of a tier as the redesigned panel shows it. The raw `creds list`
/// status has nine values; the card collapses them to the five the user sees, plus `signingIn`
/// which is a live UI state, not a wire value.
public enum TierSessionState: String, Sendable, Equatable {
    case signedOut
    case signingIn
    case signedIn
    case expiring
    case expired
    /// The credsd daemon has not answered, so the tier's real session state cannot be read.
    /// The card shows a grey "Status unknown" and its actions are disabled until credsd answers.
    case unknown

    /// Collapses a wire `CredentialStatus` (and the live "signing in" flag) to a card state.
    /// Unusable states (corrupt/unreadable/decrypt failed/unknown) read as `signedOut`: the user
    /// cannot act on them and the honest next step is to sign in. (Default chosen; noted in report.)
    public static func from(status: CredentialStatus, isSigningIn: Bool) -> TierSessionState {
        if isSigningIn { return .signingIn }
        switch status {
        case .active: return .signedIn
        case .expiring: return .expiring
        case .expired: return .expired
        case .signInRequired, .noSession, .corrupt, .unreadable, .decryptFailed, .unknown: return .signedOut
        }
    }

    public var isSignedIn: Bool { self == .signedIn || self == .expiring }
}

/// The dot color beside the tier name. Semantic, not literal: green = usable session, orange =
/// expired, grey = signed out, accent = signing in.
public enum TierDotColor: String, Sendable, Equatable {
    case green, orange, grey, accent
}

/// The one button a tier card shows, by meaning. The view maps it to a title and an action.
public enum TierCardButton: String, Sendable, Equatable {
    case signIn
    case signOut
    case cancel
    case signInAgain
}

/// The complete, view-free description of a tier card: its state text, dot color and single button.
/// Pure so every state is unit-tested without AppKit.
public struct TierCardModel: Sendable, Equatable {
    public let tier: CredentialTier
    public let state: TierSessionState
    public let stateText: String
    public let dot: TierDotColor
    public let button: TierCardButton
    public let buttonTitle: String

    public init(tier: CredentialTier, state: TierSessionState) {
        self.tier = tier
        self.state = state
        switch state {
        case .signedIn, .expiring:
            // v0.3.0 `creds list --json` exposes no expiry, so the card says only "Signed in" and
            // never a duration (the `Expires in` copy exists in UIText but has no data to fill it;
            // noted in the report).
            stateText = UIText.Card.signedIn
            dot = .green
            button = .signOut
            buttonTitle = UIText.Card.signOut
        case .signingIn:
            stateText = UIText.Card.signingIn
            dot = .accent
            button = .cancel
            buttonTitle = UIText.Card.cancel
        case .expired:
            stateText = UIText.Card.expired
            dot = .orange
            button = .signInAgain
            buttonTitle = UIText.Card.signInAgain
        case .signedOut:
            stateText = UIText.Card.signedOut
            dot = .grey
            button = .signIn
            buttonTitle = UIText.Card.signIn
        case .unknown:
            // the daemon is not answering. Say so plainly; the view disables the button.
            stateText = UIText.Card.statusUnknown
            dot = .grey
            button = .signIn
            buttonTitle = UIText.Card.signIn
        }
    }

    /// Whether the card's primary action can run now. False while the daemon's answer is unknown,
    /// so Copy / Sign in are disabled rather than acting on a stale state.
    public var isActionable: Bool { state != .unknown }
}

/// A profile row's single primary action. When the tier is signed in the button copies
/// the export line and never re-runs `creds login`; a Personal row on a production account still
/// runs the gate (typed prd + Touch ID) before copying. When the tier is signed out or expired the
/// button signs in (gate, then `creds login`, then copy).
public struct RowPrimaryAction: Sendable, Equatable {
    public let title: String
    public let requiresGate: Bool
    public let runsLogin: Bool

    public static func decide(tier: CredentialTier, state: TierSessionState, accountIsProduction: Bool) -> RowPrimaryAction {
        if state.isSignedIn {
            let needsGate = tier == .operator && accountIsProduction
            return RowPrimaryAction(title: UIText.List.copy, requiresGate: needsGate, runsLogin: false)
        }
        return RowPrimaryAction(title: UIText.List.signIn, requiresGate: true, runsLogin: true)
    }
}
