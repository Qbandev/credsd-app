import Foundation

/// The "Update account list" review window's phase. The window scene renders the current phase; the
/// app model drives the transitions as discovery and the config write progress.
public enum ReviewPhase: Sendable, Equatable {
    /// Accounts listed, role totals not yet known.
    case findingAccounts
    /// Reading each account's roles. `done` of `total`.
    case readingRoles(done: Int, total: Int)
    /// Cancel pressed; the discovery is winding down.
    case cancelling
    /// Results are loaded and shown. `hasNewProfiles` drives whether the primary button writes or
    /// just closes.
    case results(hasNewProfiles: Bool)
    /// Writing the managed block to ~/.aws/config.
    case writing
    /// Finished writing `added` profiles.
    case done(added: Int)

    /// True until the review has finished. Done is not in progress: it can outlive its window (closed
    /// during the write), so it must never block the next Update account list.
    public var isInProgress: Bool {
        if case .done = self { return false }
        return true
    }
}
