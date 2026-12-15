import Foundation

/// What the Personal (operator) button should do when clicked. The hard rule lives here, not
/// in the view: Personal gates unless it is already signed in AND the account is not production — a
/// production account always re-gates with the typed "prd", even when Personal is already signed in,
/// so a production sign-in is never revealed by a stray click. Agent has no such choice (it always
/// gates), so there is no read-only branch here; the Agent gate is built directly from
/// `PrivilegedAction.agentSignIn`.
public enum SignInDecision: Sendable, Equatable {
    /// Run the gate for this action, then sign in.
    case gate(PrivilegedAction)
    /// Already signed in for a non-production account: just reveal the profile (no gate, no login).
    case reveal

    public static func decide(
        account: String,
        role: String,
        accountIsProduction: Bool,
        tierSignedIn: Bool
    ) -> SignInDecision {
        if tierSignedIn && !accountIsProduction {
            return .reveal
        }
        return .gate(.operatorSignIn(account: account, role: role, isProduction: accountIsProduction))
    }
}
