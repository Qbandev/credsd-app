import XCTest
@testable import CredsdAppCore

final class ReviewSummaryNotAllowedTests: XCTestCase {
    private func planned(_ name: String, _ tier: CredentialTier, role: String,
                         _ disposition: ManagedConfigBlock.PlannedProfile.Disposition) -> ManagedConfigBlock.PlannedProfile {
        ManagedConfigBlock.PlannedProfile(name: name, tier: tier, accountID: "000000000000", accountName: "sandbox",
                                          role: role, region: "us-east-1", disposition: disposition)
    }

    func testBreakdownCountsEachTierAgentFirst() {
        let summary = ReviewSummary([
            planned("op-a", .operator, role: "Admin", .notAllowed),
            planned("agent-a", .readOnly, role: "Admin", .notAllowed),
            planned("agent-b", .readOnly, role: "Billing", .notAllowed),
            planned("agent-c", .readOnly, role: "ReadOnly", .new),
        ])
        XCTAssertEqual(summary.notAllowedByTier, [
            ReviewSummary.TierCount(tier: .readOnly, count: 2),
            ReviewSummary.TierCount(tier: .operator, count: 1),
        ])
        XCTAssertEqual(summary.notAllowedTitle, "Not allowed by creds · 3 (2 Agent, 1 Personal)")
    }

    func testBreakdownLeavesOutATierWithNone() {
        let summary = ReviewSummary([planned("op-a", .operator, role: "Admin", .notAllowed)])
        XCTAssertEqual(summary.notAllowedByTier, [ReviewSummary.TierCount(tier: .operator, count: 1)])
        XCTAssertEqual(summary.notAllowedTitle, "Not allowed by creds · 1 (1 Personal)")
    }

    func testHeadlineCountsProfilesNotRoles() {
        let summary = ReviewSummary([
            planned("agent-a", .readOnly, role: "Admin", .notAllowed),
            planned("op-a", .operator, role: "Admin", .notAllowed),
            planned("agent-b", .readOnly, role: "ReadOnly", .new),
        ])
        XCTAssertEqual(summary.headline, "1 new profile to add, 0 already configured, 2 not allowed by creds")
        XCTAssertFalse(summary.headline.contains("role"))
    }

    func testExplanationNamesTheCredsMechanism() {
        XCTAssertTrue(UIText.Review.whyNotAllowed.contains("--allow-role"))
        XCTAssertTrue(UIText.Review.whyNotAllowed.contains("no profile is written"))
    }
}
