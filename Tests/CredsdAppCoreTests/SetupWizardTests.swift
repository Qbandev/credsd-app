import XCTest
@testable import CredsdAppCore

final class SetupWizardTests: XCTestCase {
    // identity_type "agent" → Agent tier; anything else (including none) → Personal.
    func testSuggestedTierFromIdentityType() {
        XCTAssertEqual(SetupWizard.suggestedTier(forIdentityType: "agent"), .agent)
        XCTAssertEqual(SetupWizard.suggestedTier(forIdentityType: "user"), .personal)
        XCTAssertEqual(SetupWizard.suggestedTier(forIdentityType: nil), .personal)
    }

    func testSuggestedCredentialNamesPicksFirstOfEachKind() {
        let types = ["bot-ro": "agent", "me": "user", "agent2": "agent"]
        let suggestion = SetupWizard.suggestedCredentialNames(
            discovered: ["me", "bot-ro", "agent2"],
            identityType: { types[$0] })
        XCTAssertEqual(suggestion.agent, "bot-ro")      // first agent-typed, in discovery order
        XCTAssertEqual(suggestion.personal, "me")       // first non-agent
    }

    // Each step gates Next until its own requirements are met, and the flow reuses the real validators.
    func testStepReadinessAndNavigation() {
        var state = SetupWizardState()
        XCTAssertFalse(state.canAdvance, "tools not found yet")
        XCTAssertFalse(state.canGoBack, "first step")

        state.credsFound = true
        state.awsFound = true
        XCTAssertTrue(state.canAdvance)
        state.advance()
        XCTAssertEqual(state.step, .integration)
        XCTAssertFalse(state.canAdvance, "integration incomplete")

        state.displayName = "Org"
        state.startURL = "https://example.awsapps.com/start"
        state.ssoRegion = "us-east-1"
        XCTAssertTrue(state.integrationReady)
        state.advance()
        XCTAssertEqual(state.step, .credentials)
        XCTAssertFalse(state.canAdvance, "no credential name yet")

        state.agentCredentialName = "agent"
        XCTAssertTrue(state.credentialsReady)
        state.advance()
        XCTAssertEqual(state.step, .review)
        XCTAssertFalse(state.canAdvance, "last step has no next")
        XCTAssertTrue(state.isReady(.review))

        state.goBack()
        XCTAssertEqual(state.step, .credentials)
    }

    func testInvalidEntriesBlockAdvance() {
        var state = SetupWizardState(step: .integration, credsFound: true, awsFound: true,
                                     displayName: "Org", startURL: "not-a-url", ssoRegion: "nope")
        XCTAssertFalse(state.integrationReady)
        state.advance()
        XCTAssertEqual(state.step, .integration, "invalid integration does not advance")

        var creds = SetupWizardState(step: .credentials, credsFound: true, awsFound: true,
                                     agentCredentialName: "bad name!")
        XCTAssertFalse(creds.credentialsReady, "invalid credential name is rejected")
        creds.advance()
        XCTAssertEqual(creds.step, .credentials)
    }
}
