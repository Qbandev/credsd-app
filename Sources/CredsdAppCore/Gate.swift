import Foundation

/// The interactive requirements a privileged action must pass. The policy is declared here and
/// enforced by the panel.
public struct PrivilegedActionGate: Sendable, Equatable {
    public let title: String
    public let warning: String
    /// A word the user must type exactly (e.g. "prd"). Empty means no typed step is required.
    public let typedConfirmationWord: String
    public let requiresTouchID: Bool

    public init(title: String, warning: String, typedConfirmationWord: String, requiresTouchID: Bool) {
        self.title = title
        self.warning = warning
        self.typedConfirmationWord = typedConfirmationWord
        self.requiresTouchID = requiresTouchID
    }

    public var requiresTypedWord: Bool { !typedConfirmationWord.isEmpty }

    public func typedConfirmationIsValid(_ input: String) -> Bool {
        guard requiresTypedWord else { return true }
        return input.trimmingCharacters(in: .whitespacesAndNewlines) == typedConfirmationWord
    }
}

/// Every privileged path credsd-app can take. The panel builds one of these and runs it through the
/// single `Gate`, so there is exactly one gate policy. BOTH tiers always need Touch ID (there is no
/// ungated path); the typed word "prd" is additional, and only for the Personal (operator) tier on
/// an account marked production.
public enum PrivilegedAction: Sendable, Equatable {
    /// Signing in the Personal (operator) credential for one account/role. Touch ID always; typed
    /// "prd" only when the account is marked production.
    case operatorSignIn(account: String, role: String, isProduction: Bool)
    /// Signing in the Personal credential for every account at once ("Activate all Personal").
    /// Touch ID once; typed "prd" if ANY marked-production account exists.
    case operatorSignInAll(anyProduction: Bool)
    /// Signing in the Agent (read-only) credential, for one account/role or for all. Touch ID only,
    /// never a typed word — "prd" is a Personal-tier guard. Neutral Agent wording. When
    /// `boundaryChanged` is true the gate also says the pinned boundary changed, so the
    /// change is accepted deliberately rather than silently.
    case agentSignIn(target: String, boundaryChanged: Bool = false)
    /// unmarking an account as production. Requires typing "prd" (the same guard as marking it
    /// production protects on sign-in), so a production account is never un-marked by a stray click.
    case unmarkProduction(account: String)
    /// copying a Personal profile for a production account while already signed in. There is no
    /// new sign-in (the session already exists), but production still needs the typed "prd" and Touch
    /// ID before the credential line reaches the clipboard. Distinct wording so the gate never says
    /// "Sign in" for what is a copy.
    case operatorCopyProduction(account: String, role: String)
    /// making a profile the active `[default]` (what new terminals use). The Agent (read-only)
    /// tier is ONE CLICK — activating read-only access needs no confirmation, so the gate requires
    /// nothing. The Personal (operator) tier always needs Touch ID, and typed "prd" too when the
    /// account is production, because new terminals would then start with operator credentials.
    case activateDefault(tier: CredentialTier, account: String, role: String, isProduction: Bool)
}

/// The single gate. `requirements(for:)` is the only source of truth for what each action needs;
/// `outcome(for:)` maps a Touch ID result, FAILING CLOSED on macOS when the authenticator is
/// unavailable. `GateRunner` ties the typed word and the authenticator together.
public enum Gate {
    public enum Outcome: Sendable, Equatable {
        case allowed
        case refused(String)
    }

    /// M-A: one Personal sign-in serves every account and role (production included) until sign-out,
    /// and `creds get` needs no approval — so the warning says exactly that. The label comes from
    /// the single `TierLabel` constant.
    private static let personalWarning =
        "This signs in \(TierLabel.operator) for ALL accounts and roles, production included, until you sign out. Touch ID confirms this one sign-in. It does not unlock anything else."

    public static func requirements(for action: PrivilegedAction) -> PrivilegedActionGate {
        switch action {
        case .operatorSignIn(let account, let role, let isProduction):
            // Personal sign-in covers every account, so the title says "(all accounts)"; the
            // body names the profile the user clicked so the one-click scope is still clear.
            return PrivilegedActionGate(
                title: "Sign in \(TierLabel.operator) (all accounts)",
                warning: personalWarning + " You clicked \(account) / \(role).",
                typedConfirmationWord: isProduction ? "prd" : "",
                requiresTouchID: true)
        case .operatorSignInAll(let anyProduction):
            return PrivilegedActionGate(
                title: "Sign in \(TierLabel.operator) (all accounts)",
                warning: personalWarning,
                typedConfirmationWord: anyProduction ? "prd" : "",
                requiresTouchID: true)
        case .agentSignIn(let target, let boundaryChanged):
            let changedNote = boundaryChanged
                ? " The Agent boundary changed since you pinned it; signing in accepts the new one."
                : ""
            return PrivilegedActionGate(
                title: "Sign in \(TierLabel.agent) for \(target)",
                warning: """
                This signs in the \(TierLabel.agent) credential for \(target). \(TierLabel.agentDescription). \
                Touch ID confirms this one sign-in. It does not unlock anything else.
                """ + changedNote,
                typedConfirmationWord: "",
                requiresTouchID: true)
        case .unmarkProduction(let account):
            return PrivilegedActionGate(
                title: "Unmark \(account) as production",
                warning: "This removes the production guard from \(account). Sign-in will no longer ask you to type \"prd\" for it.",
                typedConfirmationWord: "prd",
                requiresTouchID: false)
        case .operatorCopyProduction(let account, let role):
            return PrivilegedActionGate(
                title: "Copy a production \(TierLabel.operator) profile",
                warning: "\(account) / \(role) is marked production. Type prd, then confirm with Touch ID, to copy its \(TierLabel.operator) profile.",
                typedConfirmationWord: "prd",
                requiresTouchID: true)
        case .activateDefault(let tier, let account, let role, let isProduction):
            // Agent is one click: activating read-only access as the default needs no confirmation.
            if tier == .readOnly {
                return PrivilegedActionGate(
                    title: "Activate \(account) / \(role)",
                    warning: "New terminals will use the \(TierLabel.agent) profile for \(account) / \(role).",
                    typedConfirmationWord: "",
                    requiresTouchID: false)
            }
            // Personal always needs Touch ID; production also needs the typed "prd", because new
            // terminals would then start with operator credentials for a production account.
            let productionNote = isProduction ? " \(account) is marked production, so type prd as well." : ""
            return PrivilegedActionGate(
                title: "Activate \(account) / \(role) (\(TierLabel.operator))",
                warning: "New terminals will start with \(TierLabel.operator) credentials for \(account) / \(role) until you deactivate.\(productionNote) Touch ID confirms this one activation.",
                typedConfirmationWord: isProduction ? "prd" : "",
                requiresTouchID: true)
        }
    }

    /// whether a gate sheet should run its action after the authenticator returned,
    /// given whether the user cancelled the sheet while Touch ID was in flight. The action runs ONLY
    /// on an allowed outcome that was NOT cancelled — a Cancel during authentication must never let
    /// the action run when the authenticator later reports success.
    public static func shouldPerformAction(outcome: Outcome, wasCancelled: Bool) -> Bool {
        if wasCancelled { return false }
        if case .allowed = outcome { return true }
        return false
    }

    /// Maps a Touch ID result to the gate outcome. On macOS an unavailable authenticator is a
    /// refusal (fail closed). On other platforms (Linux tests) the typed confirmation is the only
    /// check, so an unavailable authenticator is allowed.
    public static func outcome(for result: TouchIDResult) -> Outcome {
        switch result {
        case .success:
            Diagnostics.shared.event(.gate, "gate.touchid.allowed")
            return .allowed
        case .cancelled:
            // a user cancel is not an error — it is an explicit "no". Say so plainly and log it
            // at notice level, not error.
            Diagnostics.shared.event(.gate, "gate.touchid.cancelled", level: .notice)
            return .refused(UIText.Gate.cancelledNothingChanged)
        case .failed(let note):
            Diagnostics.shared.event(.gate, "gate.touchid.failed", level: .error)
            return .refused("Touch ID failed: \(note)")
        case .unavailable(let note):
            #if os(macOS)
            Diagnostics.shared.event(.gate, "gate.touchid.unavailable", level: .error)
            return .refused("Touch ID is required but unavailable: \(note)")
            #else
            return .allowed
            #endif
        }
    }
}

/// Runs the single gate: the typed word is checked FIRST (so a wrong word never reaches the
/// authenticator), then Touch ID. The authenticator is injected so the policy is testable with a
/// fake; the one real implementation is `TouchIDAuthenticator`. Fails closed on macOS via
/// `Gate.outcome(for:)`.
public enum GateRunner {
    public static func run(gate: PrivilegedActionGate, typed: String, authenticator: Authenticator) -> Gate.Outcome {
        guard gate.typedConfirmationIsValid(typed) else {
            return .refused("Type \(gate.typedConfirmationWord) exactly.")
        }
        guard gate.requiresTouchID else { return .allowed }
        return Gate.outcome(for: authenticator.authenticate(reason: gate.title))
    }
}

/// The outcome of a Touch ID (local authentication) prompt.
public enum TouchIDResult: Sendable, Equatable {
    case success
    case unavailable(String)
    case failed(String)
    /// The user dismissed the Touch ID prompt (Cancel / Esc). Distinct from `.failed`, which is a
    /// real error, so the gate can say "Cancelled. Nothing changed." instead of a system message.
    case cancelled
}

/// A biometric authenticator. The one real implementation is `TouchIDAuthenticator` (macOS
/// LocalAuthentication); tests supply a fake so the gate policy runs without a device.
public protocol Authenticator: Sendable {
    func authenticate(reason: String) -> TouchIDResult
}
