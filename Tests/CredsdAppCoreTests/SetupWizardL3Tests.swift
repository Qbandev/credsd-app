import XCTest
@testable import CredsdAppCore

/// The wizard blocks Continue on the credentials step when the two tiers share a credential or the
/// Agent tier's credential is not an agent identity.
final class SetupWizardL3Tests: XCTestCase {

    private func identity(_ map: [String: String]) -> (String) -> String? { { map[$0] } }

    func testSameCredentialForBothTiersIsBlocked() {
        let issue = SetupWizard.credentialStepIssue(
            agentCredentialName: "shared",
            personalCredentialName: "shared",
            identityType: identity(["shared": "agent"]))
        XCTAssertEqual(issue, .sameCredentialBothTiers)

        var state = SetupWizardState(step: .credentials,
                                     agentCredentialName: "shared", personalCredentialName: "shared")
        XCTAssertFalse(state.credentialsReady, "the state must also reject a shared credential")
        state.step = .credentials
        XCTAssertFalse(state.canAdvance)
    }

    func testAgentCredentialMustBeAnAgentIdentity() {
        let issue = SetupWizard.credentialStepIssue(
            agentCredentialName: "human-cred",
            personalCredentialName: "me",
            identityType: identity(["human-cred": "user", "me": "user"]))
        XCTAssertEqual(issue, .agentCredentialIsNotAgentIdentity)
    }

    func testDistinctValidCredentialsWithAgentIdentityPass() {
        let issue = SetupWizard.credentialStepIssue(
            agentCredentialName: "agent",
            personalCredentialName: "me",
            identityType: identity(["agent": "agent", "me": "user"]))
        XCTAssertEqual(issue, .none)
    }

    func testNoCredentialChosenIsReported() {
        let issue = SetupWizard.credentialStepIssue(
            agentCredentialName: "", personalCredentialName: "", identityType: identity([:]))
        XCTAssertEqual(issue, .noCredentialChosen)
    }
}
