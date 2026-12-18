import XCTest
@testable import CredsdAppCore

/// pure view-model tests: tier card state, row primary action, Recent, the new-terminal menu
/// decision, the review window state machine, and the panel presentation. All AppKit-free.
final class RedesignViewModelTests: XCTestCase {

    // MARK: Tier card

    func testTierStateCollapsesWireStatus() {
        XCTAssertEqual(TierSessionState.from(status: .active, isSigningIn: false), .signedIn)
        XCTAssertEqual(TierSessionState.from(status: .expiring, isSigningIn: false), .expiring)
        XCTAssertEqual(TierSessionState.from(status: .expired, isSigningIn: false), .expired)
        XCTAssertEqual(TierSessionState.from(status: .noSession, isSigningIn: false), .signedOut)
        XCTAssertEqual(TierSessionState.from(status: .corrupt, isSigningIn: false), .signedOut)
        // The live signing-in flag wins over any wire status.
        XCTAssertEqual(TierSessionState.from(status: .active, isSigningIn: true), .signingIn)
    }

    func testTierCardButtonsAndDots() {
        let signedOut = TierCardModel(tier: .readOnly, state: .signedOut)
        XCTAssertEqual(signedOut.button, .signIn)
        XCTAssertEqual(signedOut.dot, .grey)
        XCTAssertEqual(signedOut.stateText, UIText.Card.signedOut)

        let signedIn = TierCardModel(tier: .readOnly, state: .signedIn)
        XCTAssertEqual(signedIn.button, .signOut)
        XCTAssertEqual(signedIn.dot, .green)

        let expired = TierCardModel(tier: .operator, state: .expired)
        XCTAssertEqual(expired.button, .signInAgain)
        XCTAssertEqual(expired.dot, .orange)

        let signingIn = TierCardModel(tier: .operator, state: .signingIn)
        XCTAssertEqual(signingIn.button, .cancel)
        XCTAssertEqual(signingIn.dot, .accent)

        XCTAssertTrue(signedIn.isActionable)
        XCTAssertTrue(signedOut.isActionable)
    }

    // with the daemon not answering the card shows a grey "Status unknown" and its primary
    // action is not actionable, so the view disables Copy / Sign in until credsd replies.
    func testUnknownTierStateIsGreyAndNotActionable() {
        let unknown = TierCardModel(tier: .readOnly, state: .unknown)
        XCTAssertEqual(unknown.dot, .grey)
        XCTAssertEqual(unknown.stateText, UIText.Card.statusUnknown)
        XCTAssertFalse(unknown.isActionable)
        XCTAssertFalse(TierSessionState.unknown.isSignedIn)
    }

    // MARK: Row primary action

    func testRowCopiesWhenSignedInAndNeverRelogsAgent() {
        let action = RowPrimaryAction.decide(tier: .readOnly, state: .signedIn, accountIsProduction: true)
        XCTAssertEqual(action.title, UIText.List.copy)
        XCTAssertFalse(action.runsLogin, "Agent already signed in must not re-run creds login")
        XCTAssertFalse(action.requiresGate, "Agent copy does not gate")
    }

    func testPersonalProductionCopyStillGates() {
        let action = RowPrimaryAction.decide(tier: .operator, state: .signedIn, accountIsProduction: true)
        XCTAssertEqual(action.title, UIText.List.copy)
        XCTAssertTrue(action.requiresGate, "a production Personal copy re-runs the typed-prd gate")
        XCTAssertFalse(action.runsLogin)
    }

    func testSignedOutRowSignsIn() {
        let action = RowPrimaryAction.decide(tier: .operator, state: .signedOut, accountIsProduction: false)
        XCTAssertEqual(action.title, UIText.List.signIn)
        XCTAssertTrue(action.requiresGate)
        XCTAssertTrue(action.runsLogin)
    }

    // MARK: Recent

    func testRecentCapsDedupesAndOrders() {
        var list: [String] = []
        for name in ["a", "b", "c", "d", "e", "f"] { list = RecentProfiles.record(name, into: list) }
        XCTAssertEqual(list, ["f", "e", "d", "c", "b"], "cap 5, most-recent first")
        list = RecentProfiles.record("c", into: list)
        XCTAssertEqual(list, ["c", "f", "e", "d", "b"], "re-copy moves to front without duplicating")
        XCTAssertEqual(RecentProfiles.record("   ", into: list), list, "blank names are ignored")
    }

    func testRecentPresentDropsMissingProfiles() {
        let present = RecentProfiles.present(["a", "gone", "b"], existingProfileNames: ["a", "b"])
        XCTAssertEqual(present, ["a", "b"])
    }

    // the old "Use in new terminals" menu decision was removed with the new-terminal flow;
    // click-to-activate (ActiveDefault) replaces it and is covered by ActiveDefaultTests.

    // MARK: Panel state

    func testPanelFirstRunOnlyWhenNoIntegration() {
        XCTAssertTrue(PanelState(hasIntegration: false, totalProfiles: 0).isFirstRun)
        // Daemon down but an integration exists: NOT first run — a banner shows over the list.
        let down = PanelState(hasIntegration: true, totalProfiles: 5, errorKind: .daemonNotRunning)
        XCTAssertFalse(down.isFirstRun)
        XCTAssertEqual(down.banner?.title, UIText.Errors.daemonNotRunning)
        XCTAssertTrue(down.showsSearchField)
    }

    func testPanelEmptyAndSearch() {
        XCTAssertTrue(PanelState(hasIntegration: true, totalProfiles: 0).isEmpty)

        let noMatch = PanelState(hasIntegration: true, totalProfiles: 5, query: "zzz", matchCount: 0)
        XCTAssertTrue(noMatch.isSearching)
        XCTAssertEqual(noMatch.searchSummary, UIText.Search.noMatches)

        // the summary counts rows (profiles) and the accounts they fall under, so "7 profiles in
        // 2 accounts" can never disagree with the visible list the way "<n> results" did.
        let some = PanelState(hasIntegration: true, totalProfiles: 7, query: "block",
                              matchCount: 7, matchAccountCount: 2)
        XCTAssertEqual(some.searchSummary, "7 profiles in 2 accounts")
        XCTAssertNil(PanelState(hasIntegration: true, totalProfiles: 5).searchSummary)
    }

    func testSearchSummaryUsesSingularForOne() {
        let one = PanelState(hasIntegration: true, totalProfiles: 3, query: "x",
                             matchCount: 1, matchAccountCount: 1)
        XCTAssertEqual(one.searchSummary, "1 profile in 1 account")
    }

    func testProfileRowCountMatchesVisibleRows() {
        // One account, two roles: one with both tiers (2 rows) and one read-only only (1 row) = 3.
        let group = AccountGroup(accountID: "a", accountDisplayName: "Acme", isProduction: false, roles: [
            RoleEntry(roleName: "admin", readOnlyProfileName: "acme-admin-ro", operatorProfileName: "acme-admin"),
            RoleEntry(roleName: "ro", readOnlyProfileName: "acme-ro", operatorProfileName: nil),
        ])
        XCTAssertEqual(group.profileRowCount, 3)
        XCTAssertEqual([group, group].profileRowCount, 6)
    }

    // "How to install" opens the install guide (every other banner action retries), and a settings
    // file that cannot be loaded says why.
    func testBannerActionsAndLoadErrorReason() {
        XCTAssertEqual(ErrorBanner.make(for: .credsNotInstalled).actionURL, HelpLinks.credsdInstall)
        XCTAssertNil(ErrorBanner.make(for: .daemonNotRunning).actionURL)
        let load = ErrorBanner.make(for: .couldNotLoadSettings(reason: "config.json is not valid JSON"))
        XCTAssertEqual(load.detail, "config.json is not valid JSON")
    }
}
