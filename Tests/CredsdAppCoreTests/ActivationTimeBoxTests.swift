import XCTest
@testable import CredsdAppCore

/// Personal activations are time-boxed (default 1 hour; options 15 min / 1 h / 4 h) and expire.
final class ActivationTimeBoxTests: XCTestCase {
    func testDefaultIsOneHour() {
        XCTAssertEqual(ActivationTimeBox.Duration.default, .oneHour)
        XCTAssertEqual(ActivationTimeBox.Duration.oneHour.seconds, 3600)
        XCTAssertEqual(Set(ActivationTimeBox.Duration.allCases),
                       [.fifteenMinutes, .oneHour, .fourHours], "exactly the three offered options")
    }

    func testExpiryAndHasExpired() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let expiry = ActivationTimeBox.expiry(start: start, duration: .fifteenMinutes)
        XCTAssertEqual(expiry.timeIntervalSince(start), 900)
        XCTAssertFalse(ActivationTimeBox.hasExpired(expiry: expiry, now: start))
        XCTAssertFalse(ActivationTimeBox.hasExpired(expiry: expiry, now: start.addingTimeInterval(899)))
        XCTAssertTrue(ActivationTimeBox.hasExpired(expiry: expiry, now: start.addingTimeInterval(900)))
    }

    func testRemainingDescriptionRoundsUpAndReportsExpired() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        XCTAssertEqual(ActivationTimeBox.remainingDescription(expiry: now.addingTimeInterval(3600), now: now), "1h 0m left")
        XCTAssertEqual(ActivationTimeBox.remainingDescription(expiry: now.addingTimeInterval(3599), now: now), "1h 0m left")
        XCTAssertEqual(ActivationTimeBox.remainingDescription(expiry: now.addingTimeInterval(59), now: now), "1m left")
        XCTAssertEqual(ActivationTimeBox.remainingDescription(expiry: now.addingTimeInterval(4 * 3600), now: now), "4h 0m left")
        XCTAssertEqual(ActivationTimeBox.remainingDescription(expiry: now, now: now), "expired")
    }
}
