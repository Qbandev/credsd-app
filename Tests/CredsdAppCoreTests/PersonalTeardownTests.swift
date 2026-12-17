import XCTest
@testable import CredsdAppCore

final class PersonalTeardownTests: XCTestCase {
    func testSwitchTable() {
        XCTAssertTrue(PersonalTeardown.shouldSignOutOnSwitch(from: .operator, to: .readOnly))
        XCTAssertFalse(PersonalTeardown.shouldSignOutOnSwitch(from: .operator, to: .operator))
        XCTAssertFalse(PersonalTeardown.shouldSignOutOnSwitch(from: .readOnly, to: .readOnly))
        XCTAssertFalse(PersonalTeardown.shouldSignOutOnSwitch(from: .readOnly, to: .operator))
        XCTAssertFalse(PersonalTeardown.shouldSignOutOnSwitch(from: nil, to: .readOnly))
        XCTAssertFalse(PersonalTeardown.shouldSignOutOnSwitch(from: nil, to: .operator))
    }

    func testTimeBoxDecisionTable() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let future = now.addingTimeInterval(60)
        let past = now.addingTimeInterval(-60)
        func decide(_ status: CredentialStatus, pending: Bool = false, reachable: Bool = true,
                    expiry: Date?) -> PersonalTeardown.TimeBoxDecision {
            PersonalTeardown.timeBoxDecision(personalStatus: status, pendingSignOut: pending,
                                             daemonReachable: reachable, expiry: expiry, now: now)
        }
        // a session confirmed gone: the box is cleared whatever else is true
        for gone in [CredentialStatus.noSession, .signInRequired] {
            XCTAssertEqual(decide(gone, expiry: nil), .clear)
            XCTAssertEqual(decide(gone, expiry: future), .clear)
            XCTAssertEqual(decide(gone, pending: true, expiry: past), .clear)
        }
        // a status that does not confirm the session is gone (a refreshable expired token, an
        // unreadable or unknown read) keeps the deadline and never starts a box, so recovery cannot
        // grant a fresh full limit.
        for unsure in [CredentialStatus.expired, .unknown, .corrupt, .unreadable, .decryptFailed] {
            XCTAssertEqual(decide(unsure, expiry: future), .keep)
            XCTAssertEqual(decide(unsure, expiry: past), .keep)
            XCTAssertEqual(decide(unsure, expiry: nil), .keep)
        }
        // signed in with no expiry starts a box, even when [default] is not Personal
        for live in [CredentialStatus.active, .expiring] {
            XCTAssertEqual(decide(live, expiry: nil), .start)
            // a pending sign-out with no expiry keeps: a retry is already running, do not start a new box
            XCTAssertEqual(decide(live, pending: true, expiry: nil), .keep)
            XCTAssertEqual(decide(live, expiry: future), .keep)
            XCTAssertEqual(decide(live, expiry: past), .expire)
            XCTAssertEqual(decide(live, expiry: now), .expire)
        }
        // an unreachable daemon reports no sessions, which says nothing about Personal: the box is
        // neither cleared (a blip must not restart the countdown) nor started.
        XCTAssertEqual(decide(.noSession, reachable: false, expiry: future), .keep)
        XCTAssertEqual(decide(.noSession, reachable: false, expiry: nil), .keep)
    }

    // power-off then quit run the exit teardown once. nil means it has not run or the app reset it (a
    // config write or a sign-in does, in app code); a cancelled power-off lets the next quit run it again
    // once the window passes.
    func testExitTeardownLatch() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertTrue(PersonalTeardown.exitTeardownDue(lastRun: nil, now: now), "never run, or reset: due")
        XCTAssertFalse(PersonalTeardown.exitTeardownDue(lastRun: now, now: now), "back to back: once")
        XCTAssertFalse(PersonalTeardown.exitTeardownDue(
            lastRun: now.addingTimeInterval(-(PersonalTeardown.exitLatchWindow - 1)), now: now))
        XCTAssertTrue(PersonalTeardown.exitTeardownDue(
            lastRun: now.addingTimeInterval(-PersonalTeardown.exitLatchWindow), now: now), "window over: due again")
        XCTAssertEqual(PersonalTeardown.exitLatchWindow, 30)
    }

    // a pending sign-out is for the credential it was started for: a rename in Settings neither drops it
    // nor is it confirmed by the new name's status.
    func testSignOutTargetsKeepPendingNamesAndAddTheCurrentOneOnlyWhenFresh() {
        XCTAssertEqual(PersonalTeardown.signOutTargets(pending: [], current: "p", fresh: true), ["p"])
        XCTAssertEqual(PersonalTeardown.signOutTargets(pending: ["old"], current: "p", fresh: true), ["p", "old"],
                       "the current credential goes first, so a tight exit budget is spent on it")
        XCTAssertEqual(PersonalTeardown.signOutTargets(pending: ["p"], current: "p", fresh: true), ["p"])
        XCTAssertEqual(PersonalTeardown.signOutTargets(pending: ["old"], current: "p", fresh: false), ["old"])
        XCTAssertEqual(PersonalTeardown.signOutTargets(pending: [], current: "p", fresh: false), [])
        XCTAssertEqual(PersonalTeardown.signOutTargets(pending: [], current: nil, fresh: true), [])
    }

    // changing the Personal credential in Settings must not strand the old session, and must not sign out a
    // credential the configuration still uses.
    func testOutgoingCredential() {
        func out(_ old: String?, _ new: String?, _ managed: [String]) -> String? {
            PersonalTeardown.outgoingCredential(old: old, new: new, newManaged: managed)
        }
        XCTAssertEqual(out("op", "op2", ["agent", "op2"]), "op", "renamed")
        XCTAssertEqual(out("op", nil, []), "op", "integration removed")
        XCTAssertNil(out("op", "op", ["agent", "op"]), "unchanged")
        XCTAssertNil(out(nil, "op", ["agent", "op"]), "first setup")
        XCTAssertNil(out("op", "op2", ["op", "op2"]), "the old name is now the Agent's: its session is not Personal's to end")
    }

    func testStillPendingIsConfirmedByTheDaemonListingNoSessionForEachCredential() {
        func left(_ pending: [String], reachable: Bool = true, _ statuses: [String: CredentialStatus]) -> [String] {
            PersonalTeardown.stillPending(pending, daemonReachable: reachable, statuses: statuses)
        }
        XCTAssertEqual(left(["p"], ["p": .noSession]), [])
        XCTAssertEqual(left(["p"], [:]), [], "a credential the daemon no longer lists has no session")
        XCTAssertEqual(left(["old", "p"], ["old": .active, "p": .noSession]), ["old"],
                       "a renamed-away credential that is still signed in stays pending")
        XCTAssertEqual(left(["p"], reachable: false, ["p": .noSession]), ["p"], "an unreachable daemon says nothing")
        XCTAssertEqual(left(["p"], ["p": .active]), ["p"])
        XCTAssertEqual(left(["p"], ["p": .expired]), ["p"])
        XCTAssertEqual(left(["p"], ["p": .unknown]), ["p"])
    }

    func testPendingListDefaultsEmptyAndRoundTrips() throws {
        let old = Data("{}".utf8)
        XCTAssertEqual(try JSONDecoder().decode(AppConfig.self, from: old).pendingPersonalSignOut, [])
        var config = AppConfig()
        config.pendingPersonalSignOut = ["operator", "old-personal"]
        let data = try JSONEncoder().encode(config)
        XCTAssertEqual(try JSONDecoder().decode(AppConfig.self, from: data).pendingPersonalSignOut, ["operator", "old-personal"])
        // an unreleased build stored a Bool: it reads as nothing pending, it must not fail the whole config
        let legacy = Data(#"{"pendingPersonalSignOut":true}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(AppConfig.self, from: legacy).pendingPersonalSignOut, [])
    }

    func testChangedFieldNamesIncludesPendingFlag() {
        var changed = AppConfig()
        changed.pendingPersonalSignOut = ["operator"]
        XCTAssertEqual(changed.changedFieldNames(from: AppConfig()), ["pendingPersonalSignOut"])
    }

    func testExitCapIsFiveSeconds() {
        XCTAssertEqual(PersonalTeardown.exitCap, 5)
    }
}
