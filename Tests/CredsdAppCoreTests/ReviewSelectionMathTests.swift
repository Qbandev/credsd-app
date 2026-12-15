import XCTest
@testable import CredsdAppCore

/// the review window's "keep set" math. Unticking a NEW profile must never delete an existing
/// (stale) profile; a stale profile is removed ONLY when the user explicitly ticks it under
/// "Remove N profiles". These cases pin that so the apply path cannot regress into silent deletion.
final class ReviewSelectionMathTests: XCTestCase {
    private let allNew: Set<String> = ["acct-admin", "acct-admin-ro", "acct-readonly-ro"]
    private let stale: Set<String> = ["old-admin", "old-admin-ro"]

    func testNothingChangedKeepsTheWholeBlock() {
        // All new ticked, nothing marked for removal: nil means "write the rebuilt block unchanged".
        XCTAssertNil(ReviewSelection.profilesToKeep(
            allNew: allNew, selectedNew: allNew, removableStale: stale, removing: []))
    }

    func testUntickingANewProfileKeepsEveryStaleProfile() {
        // The user unticked one new profile but ticked nothing for removal: the kept set is the
        // ticked new profiles PLUS every stale profile — unticking a new one deletes no stale one.
        let selected: Set<String> = ["acct-admin", "acct-admin-ro"]
        let keep = ReviewSelection.profilesToKeep(
            allNew: allNew, selectedNew: selected, removableStale: stale, removing: [])
        XCTAssertEqual(keep, selected.union(stale))
        for name in stale { XCTAssertTrue(keep?.contains(name) == true, "\(name) must survive an untick") }
        XCTAssertFalse(keep?.contains("acct-readonly-ro") == true, "the unticked new profile is not added")
    }

    func testRemovingAStaleProfileDropsOnlyThatOne() {
        // All new ticked, one stale ticked for removal: keep every new profile plus the stale profile
        // NOT marked for removal; only the ticked stale name is dropped.
        let keep = ReviewSelection.profilesToKeep(
            allNew: allNew, selectedNew: allNew, removableStale: stale, removing: ["old-admin"])
        XCTAssertEqual(keep, allNew.union(["old-admin-ro"]))
        XCTAssertFalse(keep?.contains("old-admin") == true, "the explicitly-removed stale profile is dropped")
    }

    func testUntickNewAndRemoveStaleCombine() {
        let selected: Set<String> = ["acct-admin"]
        let keep = ReviewSelection.profilesToKeep(
            allNew: allNew, selectedNew: selected, removableStale: stale, removing: stale)
        XCTAssertEqual(keep, selected, "every stale removed, only the one ticked new profile kept")
    }

    // an already-managed profile (still discovered, already in the block) is ALWAYS kept, even
    // when the user unticks every new profile — unticking a new row must not delete it.
    func testAlreadyManagedProfilesAreAlwaysKept() {
        let alreadyManaged: Set<String> = ["managed-admin", "managed-admin-ro"]
        let keep = ReviewSelection.profilesToKeep(
            allNew: allNew, selectedNew: [], alreadyManaged: alreadyManaged,
            removableStale: stale, removing: [])
        for name in alreadyManaged { XCTAssertTrue(keep?.contains(name) == true, "\(name) must always be kept") }
        for name in stale { XCTAssertTrue(keep?.contains(name) == true, "an untick must not delete a stale profile") }
        XCTAssertFalse(keep?.contains("acct-admin") == true, "an unticked new profile is not added")
    }
}
