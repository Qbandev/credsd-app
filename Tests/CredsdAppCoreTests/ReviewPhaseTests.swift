import XCTest
@testable import CredsdAppCore

/// A finished write's Done can outlive its window (closing the window during the write clears the
/// state before the write finishes and sets Done). Done must not block the next Update account list.
final class ReviewPhaseTests: XCTestCase {
    func testOnlyAnUnfinishedReviewBlocksANewOne() {
        let busy: [ReviewPhase] = [.findingAccounts, .readingRoles(done: 1, total: 2), .cancelling,
                                   .results(hasNewProfiles: true), .writing]
        for phase in busy { XCTAssertTrue(phase.isInProgress, "\(phase)") }
        XCTAssertFalse(ReviewPhase.done(added: 3).isInProgress)
    }
}
