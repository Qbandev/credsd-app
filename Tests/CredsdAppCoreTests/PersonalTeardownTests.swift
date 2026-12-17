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

    // power-off then quit run the exit teardown once; a cancelled power-off, an activation or a new
    // sign-in (each resets the latch to nil) lets the next quit run it again.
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

    func testPendingFlagDefaultsFalseAndRoundTrips() throws {
        let old = Data("{}".utf8)
        XCTAssertFalse(try JSONDecoder().decode(AppConfig.self, from: old).pendingPersonalSignOut)
        var config = AppConfig()
        config.pendingPersonalSignOut = true
        let data = try JSONEncoder().encode(config)
        XCTAssertTrue(try JSONDecoder().decode(AppConfig.self, from: data).pendingPersonalSignOut)
    }

    func testChangedFieldNamesIncludesPendingFlag() {
        var changed = AppConfig()
        changed.pendingPersonalSignOut = true
        XCTAssertEqual(changed.changedFieldNames(from: AppConfig()), ["pendingPersonalSignOut"])
    }

    func testExitCapIsFiveSeconds() {
        XCTAssertEqual(PersonalTeardown.exitCap, 5)
    }
}
