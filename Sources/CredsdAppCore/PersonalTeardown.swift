import Foundation

/// Pure rules for signing the Personal (operator) credential out of credsd. The app-target runner
/// (`AppModelTeardown`) applies them; keeping them here makes them testable without SwiftUI.
public enum PersonalTeardown {
    /// How long quit and power-off wait for `creds logout` before giving up (the runner then spends up
    /// to its 2 s drain timeout, so the main thread can block about 7 s). The launch-time sign-out is
    /// the backstop for a logout that did not finish in time.
    public static let exitCap: TimeInterval = 5

    /// Power-off and quit fire back to back, so the exit teardown runs once inside this window. A
    /// cancelled power-off leaves the app running; once the window passes, a later quit tears down again.
    public static let exitLatchWindow: TimeInterval = 30

    /// Whether the exit teardown should run now. `lastRun` is when it last ran, or nil when it has not
    /// run or the user has since changed what the app serves (a config write or a sign-in resets it).
    public static func exitTeardownDue(lastRun: Date?, now: Date) -> Bool {
        guard let lastRun else { return true }
        return now.timeIntervalSince(lastRun) >= exitLatchWindow
    }

    /// Only leaving Personal for Agent signs Personal out. Personal to Personal is a re-activation,
    /// and an unowned or Agent `[default]` has nothing to leave.
    public static func shouldSignOutOnSwitch(from previous: CredentialTier?, to next: CredentialTier) -> Bool {
        previous == .operator && next == .readOnly
    }

    /// The credentials one sign-out run covers: everything still pending, plus the current Personal
    /// credential when this is a fresh trigger (not a retry). Pending names stay targeted even after
    /// Settings renames the Personal credential.
    public static func signOutTargets(pending: [String], current: String?, fresh: Bool) -> [String] {
        guard fresh, let current, !pending.contains(current) else { return pending }
        return pending + [current]
    }

    /// What stays pending after a refresh. A reachable daemon with no session for the current Personal
    /// credential needs nothing more for it. Any other credential's session is unknown, so it stays.
    public static func stillPending(_ pending: [String], current: String?, daemonReachable: Bool,
                                    currentStatus: CredentialStatus) -> [String] {
        guard daemonReachable, currentStatus == .noSession, let current else { return pending }
        return pending.filter { $0 != current }
    }

    public enum TimeBoxDecision: Equatable { case clear, start, expire, keep }

    /// What the Personal time limit should do on this refresh. The limit follows the signed-in
    /// session, not `[default]`: a Personal session that was never activated is limited too. An
    /// unreachable daemon reports no sessions, so it changes nothing. The limit is cleared only when
    /// the session is confirmed gone (`noSession`, `signInRequired`): `expired`, `unknown` and the
    /// unreadable states do not confirm that, so an existing deadline stays and a recovery cannot
    /// grant a fresh full limit.
    public static func timeBoxDecision(personalStatus: CredentialStatus, pendingSignOut: Bool, daemonReachable: Bool,
                                       expiry: Date?, now: Date) -> TimeBoxDecision {
        guard daemonReachable else { return .keep }
        guard personalStatus.isSignedIn else {
            return personalStatus == .noSession || personalStatus == .signInRequired ? .clear : .keep
        }
        guard let expiry else { return pendingSignOut ? .keep : .start }
        return expiry <= now ? .expire : .keep
    }
}
