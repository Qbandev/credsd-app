import Foundation

/// the "keep set" math for applying a reviewed role refresh, kept pure so the rule that
/// unticking a NEW profile never deletes an existing one — and that a stale profile is removed ONLY
/// when explicitly ticked under "Remove N profiles" — is unit-tested without any UI.
public enum ReviewSelection {
    /// Which managed profile names to keep when writing a reviewed role refresh.
    ///
    /// - allNew: every NEW profile the review offered to add.
    /// - selectedNew: the subset still ticked (the ones to add).
    /// - alreadyManaged: profiles already in credsd-app's block and still discovered — always kept.
    /// - removableStale: profiles the latest discovery no longer returns (kept by default).
    /// - removing: the subset of `removableStale` the user explicitly ticked to delete.
    ///
    /// Returns nil when nothing was unticked and nothing was marked for removal, so the caller writes
    /// the whole rebuilt block unchanged. Otherwise returns the ticked new profiles PLUS every already
    /// managed profile PLUS every stale profile NOT marked for removal — so unticking a new profile
    /// deletes neither an already-managed profile nor a stale one, and a stale profile disappears only
    /// when the user ticked it for removal.
    public static func profilesToKeep(
        allNew: Set<String>,
        selectedNew: Set<String>,
        alreadyManaged: Set<String> = [],
        removableStale: Set<String>,
        removing: Set<String>
    ) -> Set<String>? {
        let untickedAnyNew = selectedNew != allNew
        guard untickedAnyNew || !removing.isEmpty else { return nil }
        return selectedNew.union(alreadyManaged).union(removableStale.subtracting(removing))
    }
}
