import Foundation

/// The "Update account list" review window's phase. The window scene renders the current phase; the
/// app model drives the transitions as discovery and the config write progress.
public enum ReviewPhase: Sendable, Equatable {
    /// Before the browser sign-in returns; nothing has changed.
    case starting
    /// Accounts listed, role totals not yet known.
    case findingAccounts
    /// Reading each account's roles. `done` of `total`.
    case readingRoles(done: Int, total: Int)
    /// Cancel pressed; the discovery is winding down (still signs the SSO session out).
    case cancelling
    /// Results are loaded and shown. `hasNewProfiles` drives whether the primary button writes or
    /// just closes.
    case results(hasNewProfiles: Bool)
    /// Writing the managed block to ~/.aws/config.
    case writing
    /// Finished writing `added` profiles.
    case done(added: Int)
    /// Cancelled or failed with nothing written; the window may close.
    case finished
}
