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
        func decide(signedIn: Bool, pending: Bool = false, reachable: Bool = true,
                    expiry: Date?) -> PersonalTeardown.TimeBoxDecision {
            PersonalTeardown.timeBoxDecision(personalSignedIn: signedIn, pendingSignOut: pending,
                                             daemonReachable: reachable, expiry: expiry, now: now)
        }
        // not signed in: the box is cleared whatever else is true
        XCTAssertEqual(decide(signedIn: false, expiry: nil), .clear)
        XCTAssertEqual(decide(signedIn: false, expiry: future), .clear)
        XCTAssertEqual(decide(signedIn: false, pending: true, expiry: past), .clear)
        // signed in with no expiry starts a box, even when [default] is not Personal
        XCTAssertEqual(decide(signedIn: true, expiry: nil), .start)
        // a pending sign-out with no expiry keeps: a retry is already running, do not start a new box
        XCTAssertEqual(decide(signedIn: true, pending: true, expiry: nil), .keep)
        XCTAssertEqual(decide(signedIn: true, expiry: future), .keep)
        XCTAssertEqual(decide(signedIn: true, expiry: past), .expire)
        // an unreachable daemon reports no sessions, which says nothing about Personal: the box is
        // neither cleared (a blip must not restart the countdown) nor started.
        XCTAssertEqual(decide(signedIn: false, reachable: false, expiry: future), .keep)
        XCTAssertEqual(decide(signedIn: false, reachable: false, expiry: nil), .keep)
        XCTAssertEqual(decide(signedIn: true, expiry: now), .expire)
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
