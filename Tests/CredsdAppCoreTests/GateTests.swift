import XCTest
@testable import CredsdAppCore

/// The single gate's policy, the GateRunner (typed word then authenticator), and the SignInDecision
/// rule — all as small tables. These replace the per-case gate tests (GateTests' four, plus
/// GroupingAndShellTests' testOperatorGateRequiresTouchIDAndPrdOnlyForProduction and
/// testOperatorSignInAllGate).
final class GateTests: XCTestCase {
    // Every privileged action's (requiresTouchID, typed word). Asserts: every SIGN-IN requires Touch
    // ID; "prd" appears only for Personal on production (single and all); unmark needs "prd" (no
    // Touch ID). Agent never asks for a typed word.
    func testGatePolicyTable() {
        let cases: [(PrivilegedAction, Bool, String)] = [
            (.agentSignIn(target: "Alpha / ReadOnly"), true, ""),
            (.operatorSignIn(account: "Alpha", role: "Admin", isProduction: false), true, ""),
            (.operatorSignIn(account: "Beta", role: "Admin", isProduction: true), true, "prd"),
            (.operatorSignInAll(anyProduction: false), true, ""),
            (.operatorSignInAll(anyProduction: true), true, "prd"),
            (.unmarkProduction(account: "Beta"), false, "prd"),
            (.operatorCopyProduction(account: "Beta", role: "Admin"), true, "prd"),
            // Agent activation is one click (no Touch ID, no typed word); Personal activation
            // needs Touch ID, and "prd" too only on production.
            (.activateDefault(tier: .readOnly, account: "Alpha", role: "Admin", isProduction: false), false, ""),
            (.activateDefault(tier: .readOnly, account: "Beta", role: "Admin", isProduction: true), false, ""),
            (.activateDefault(tier: .operator, account: "Alpha", role: "Admin", isProduction: false), true, ""),
            (.activateDefault(tier: .operator, account: "Beta", role: "Admin", isProduction: true), true, "prd"),
        ]
        for (action, touchID, word) in cases {
            let gate = Gate.requirements(for: action)
            XCTAssertEqual(gate.requiresTouchID, touchID, "requiresTouchID for \(action)")
            XCTAssertEqual(gate.typedConfirmationWord, word, "typed word for \(action)")
            XCTAssertEqual(gate.requiresTypedWord, !word.isEmpty, "requiresTypedWord for \(action)")
        }
        // Labels come from the single TierLabel constant (override 2).
        XCTAssertTrue(Gate.requirements(for: .agentSignIn(target: "x")).title.contains(TierLabel.agent))
        XCTAssertTrue(Gate.requirements(for: .operatorSignInAll(anyProduction: false)).warning.contains(TierLabel.operator))

        // a one-click Personal sign-in covers all accounts, so the title says so while the
        // body still names the profile that was clicked.
        let personalClick = Gate.requirements(for: .operatorSignIn(account: "Gamma", role: "Admin", isProduction: false))
        XCTAssertTrue(personalClick.title.contains("all accounts"))
        XCTAssertTrue(personalClick.warning.contains("Gamma / Admin"))

        // copying a production Personal profile has its own title — it must never say "Sign in".
        let copyProd = Gate.requirements(for: .operatorCopyProduction(account: "Gamma", role: "Admin"))
        XCTAssertEqual(copyProd.title, "Copy a production \(TierLabel.operator) profile")
        XCTAssertFalse(copyProd.title.lowercased().contains("sign in"), "a copy gate must not say sign in")

        // the "boundary changed" sentence appears in the Agent gate ONLY when the flag is set.
        let changedNote = "The Agent boundary changed since you pinned it; signing in accepts the new one."
        XCTAssertFalse(Gate.requirements(for: .agentSignIn(target: "x", boundaryChanged: false)).warning.contains(changedNote))
        XCTAssertTrue(Gate.requirements(for: .agentSignIn(target: "x", boundaryChanged: true)).warning.contains(changedNote))
    }

    // GateRunner: the typed word is checked FIRST (authenticator not called on a wrong word), then
    // the authenticator. Unavailable fails closed on macOS, allowed on Linux (this job's build).
    func testGateRunnerTable() {
        let gate = Gate.requirements(for: .operatorSignIn(account: "Beta", role: "Admin", isProduction: true))

        let wrongWord = FakeAuthenticator(.success)
        XCTAssertEqual(GateRunner.run(gate: gate, typed: "nope", authenticator: wrongWord), .refused("Type prd exactly."))
        XCTAssertEqual(wrongWord.authenticateCalls, 0, "a wrong typed word must never reach the authenticator")

        XCTAssertEqual(GateRunner.run(gate: gate, typed: "prd", authenticator: FakeAuthenticator(.success)), .allowed)
        if case .refused = GateRunner.run(gate: gate, typed: "prd", authenticator: FakeAuthenticator(.failed)) {} else {
            XCTFail("a failed authenticator must refuse")
        }

        let unavailable = GateRunner.run(gate: gate, typed: "prd", authenticator: FakeAuthenticator(.unavailable))
        #if os(macOS)
        if case .refused = unavailable {} else { XCTFail("unavailable must fail closed on macOS") }
        #else
        XCTAssertEqual(unavailable, .allowed, "on Linux the typed word is the only check")
        #endif

        // A Touch-ID-only gate (Agent) with no typed word: success → allowed.
        let agent = Gate.requirements(for: .agentSignIn(target: "Alpha / ReadOnly"))
        XCTAssertEqual(GateRunner.run(gate: agent, typed: "", authenticator: FakeAuthenticator(.success)), .allowed)

        // a cancelled Touch ID is a plain "Cancelled. Nothing changed.", not a system error.
        XCTAssertEqual(GateRunner.run(gate: agent, typed: "", authenticator: FakeAuthenticator(.cancelled)),
                       .refused(UIText.Gate.cancelledNothingChanged))
    }

    // every copy of a production Personal profile must gate; an Agent profile, a Personal
    // profile on a non-production account, and an unknown name all copy directly (nil).
    func testProductionCopyGateOnlyForProductionOperatorProfiles() {
        let groups = [
            AccountGroup(accountID: "p", accountDisplayName: "payments-prod", isProduction: true, roles: [
                RoleEntry(roleName: "Admin", readOnlyProfileName: "pay-agent", operatorProfileName: "pay-personal"),
            ]),
            AccountGroup(accountID: "d", accountDisplayName: "data-dev", isProduction: false, roles: [
                RoleEntry(roleName: "Admin", readOnlyProfileName: "dev-agent", operatorProfileName: "dev-personal"),
            ]),
        ]
        XCTAssertEqual(ProfileCopyGate.productionGate(forProfileName: "pay-personal", in: groups),
                       .operatorCopyProduction(account: "payments-prod", role: "Admin"))
        XCTAssertNil(ProfileCopyGate.productionGate(forProfileName: "pay-agent", in: groups),
                     "an Agent profile on a production account needs no copy gate")
        XCTAssertNil(ProfileCopyGate.productionGate(forProfileName: "dev-personal", in: groups),
                     "a Personal profile on a non-production account copies directly")
        XCTAssertNil(ProfileCopyGate.productionGate(forProfileName: "unknown", in: groups))
    }

    // the gate sheet runs its action only when the authenticator allowed AND the sheet
    // was not cancelled. A Cancel while Touch ID was in flight must suppress the action even if the
    // authenticator later reports success.
    func testShouldPerformActionOnlyWhenAllowedAndNotCancelled() {
        XCTAssertTrue(Gate.shouldPerformAction(outcome: .allowed, wasCancelled: false))
        XCTAssertFalse(Gate.shouldPerformAction(outcome: .allowed, wasCancelled: true),
                       "a cancel during authentication must never run the action")
        XCTAssertFalse(Gate.shouldPerformAction(outcome: .refused("no"), wasCancelled: false))
        XCTAssertFalse(Gate.shouldPerformAction(outcome: .refused("no"), wasCancelled: true))
    }

    // SignInDecision: Personal-only rule (no read-only branch). Personal gates unless
    // already signed in on a non-production account; a production account always re-gates with "prd".
    func testSignInDecisionTable() {
        XCTAssertEqual(
            SignInDecision.decide(account: "Alpha", role: "Admin", accountIsProduction: false, tierSignedIn: false),
            .gate(.operatorSignIn(account: "Alpha", role: "Admin", isProduction: false)))
        XCTAssertEqual(
            SignInDecision.decide(account: "Alpha", role: "Admin", accountIsProduction: false, tierSignedIn: true),
            .reveal)
        XCTAssertEqual(
            SignInDecision.decide(account: "Prod", role: "Admin", accountIsProduction: true, tierSignedIn: true),
            .gate(.operatorSignIn(account: "Prod", role: "Admin", isProduction: true)))
    }
}
