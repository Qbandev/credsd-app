import XCTest
@testable import CredsdAppCore

/// review-window checkboxes: `keepingManagedProfiles` must drop only the unticked named
/// profiles inside the integration's own managed block, leaving the markers, the sso-session, a
/// managed [default] and every section outside the block exactly as they were.
final class ReviewSelectionTests: XCTestCase {
    private let integrationID = "int-1"

    private func config() -> String {
        [
            "[profile mine]",
            "region = eu-west-1",
            "",
            ManagedConfigBlock.beginMarker(integrationID: integrationID),
            "[sso-session acme]",
            "sso_region = eu-west-1",
            "[profile payments-prod-adminrole]",
            "region = eu-west-1",
            "[profile payments-prod-adminrole-ro]",
            "region = eu-west-1",
            "[default]",
            "region = eu-west-1",
            ManagedConfigBlock.endMarker(integrationID: integrationID),
        ].joined(separator: "\n")
    }

    func testKeepsOnlyTickedProfilesAndNeverTouchesSessionDefaultOrOutside() {
        let result = ManagedConfigBlock.keepingManagedProfiles(
            in: config(), integrationID: integrationID,
            keepProfileNames: ["payments-prod-adminrole"])

        XCTAssertTrue(result.contains("[profile payments-prod-adminrole]"), "the ticked profile stays")
        XCTAssertFalse(result.contains("[profile payments-prod-adminrole-ro]"), "the unticked profile is dropped")
        XCTAssertTrue(result.contains("[sso-session acme]"), "the sso-session is always kept")
        XCTAssertTrue(result.contains("[default]"), "a managed [default] is always kept")
        XCTAssertTrue(result.contains("[profile mine]"), "sections outside the block are untouched")
        XCTAssertTrue(result.contains(ManagedConfigBlock.beginMarker(integrationID: integrationID)))
        XCTAssertTrue(result.contains(ManagedConfigBlock.endMarker(integrationID: integrationID)))
    }

    func testKeepingAllNamesIsIdentity() {
        let original = config()
        let result = ManagedConfigBlock.keepingManagedProfiles(
            in: original, integrationID: integrationID,
            keepProfileNames: ["payments-prod-adminrole", "payments-prod-adminrole-ro"])
        XCTAssertEqual(result, original, "keeping every profile changes nothing")
    }

    func testKeepingNoneLeavesSessionAndDefaultOnly() {
        let result = ManagedConfigBlock.keepingManagedProfiles(
            in: config(), integrationID: integrationID, keepProfileNames: [])
        XCTAssertFalse(result.contains("[profile payments-prod-adminrole]"))
        XCTAssertFalse(result.contains("[profile payments-prod-adminrole-ro]"))
        XCTAssertTrue(result.contains("[sso-session acme]"))
        XCTAssertTrue(result.contains("[default]"))
    }

    func testUnknownIntegrationIsLeftUnchanged() {
        let original = config()
        let result = ManagedConfigBlock.keepingManagedProfiles(
            in: original, integrationID: "other", keepProfileNames: [])
        XCTAssertEqual(result, original)
    }
}
