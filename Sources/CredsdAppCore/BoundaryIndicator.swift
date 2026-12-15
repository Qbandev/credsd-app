import Foundation

/// The Agent credential's boundary state, shown ONLY as a status indicator — it never gates a
/// sign-in (both tiers always use Touch ID). The digest is pinned after a Touch-ID-gated Agent
/// sign-in; the row turns amber when creds reports no boundary or a digest that no longer matches.
public enum AgentBoundaryStatus: Sendable, Equatable {
    /// No Agent credential, or the daemon is unreachable / creds is missing — show nothing.
    case notApplicable
    /// The daemon answered and reports no boundary for the Agent credential (amber).
    case noBoundary
    /// `creds boundary show` errored, so the boundary cannot be read right now (grey). Distinct from
    /// `noBoundary`, which is a confirmed absence.
    case unknown
    /// A boundary is present and matches the pin (or none is pinned yet).
    case confirmed
    /// A boundary is present but its digest differs from the pinned one (amber).
    case changed
}

/// Pure mapping from the live/pinned Agent boundary digests to the status indicator and the
/// re-pin decision. Keeping it here (not in the view) makes the self-clearing bug testable:
/// a changed boundary is pinned again ONLY after the user accepts it through the Agent gate.
public enum BoundaryIndicator {
    /// `daemonReachable` is false when creds is missing or the daemon did not answer — then there is
    /// nothing trustworthy to show, so the row is `.notApplicable` rather than a misleading amber.
    public static func status(liveDigest: String?, pinned: String?, daemonReachable: Bool) -> AgentBoundaryStatus {
        guard daemonReachable else { return .notApplicable }
        guard let liveDigest else { return .noBoundary }
        guard let pinned else { return .confirmed }
        return liveDigest == pinned ? .confirmed : .changed
    }

    /// maps a `creds boundary show` readout to the status. A read error is `.unknown` (grey), a
    /// confirmed absence is `.noBoundary` (amber), and a present boundary is confirmed or changed
    /// against the pin. An unreachable daemon is always `.notApplicable`.
    public static func status(readout: CredsdBackend.BoundaryReadout, pinned: String?, daemonReachable: Bool) -> AgentBoundaryStatus {
        guard daemonReachable else { return .notApplicable }
        switch readout {
        case .unknown: return .unknown
        case .absent: return .noBoundary
        case .present(let digest):
            guard let pinned else { return .confirmed }
            return digest == pinned ? .confirmed : .changed
        }
    }

    /// Whether to pin `liveDigest`. The first boundary is pinned automatically; a later CHANGE is
    /// pinned only once `acceptedChange` is true (i.e. the user passed the Agent gate knowing the
    /// boundary changed), so "Boundary changed" never silently clears itself.
    public static func shouldPin(liveDigest: String?, pinned: String?, acceptedChange: Bool) -> Bool {
        guard let liveDigest else { return false }
        guard let pinned else { return true }
        if liveDigest == pinned { return false }
        return acceptedChange
    }
}
