import XCTest
@testable import CredsdAppCore

final class CredsVersionTests: XCTestCase {
    func testCredsVersionParse() {
        XCTAssertEqual(CredsVersion.parse("creds 0.4.1")?.minor, 4)
        XCTAssertEqual(CredsVersion.parse("0.4")?.patch, 0)
        XCTAssertNil(CredsVersion.parse("no digits here"))
        XCTAssertTrue(CredsVersion.isSupported("creds 0.4.9"))
        XCTAssertFalse(CredsVersion.isSupported("creds 0.3.9"))
        XCTAssertFalse(CredsVersion.isSupported("creds 0.5.0"))
    }

    func testIssueIsNilForSupportedOrUnknownVersions() {
        XCTAssertNil(CredsVersion.issue("creds 0.4.0"))
        XCTAssertNil(CredsVersion.issue(nil))
    }

    func testIssueSaysWhatIsReportedAndNeeded() {
        XCTAssertEqual(CredsVersion.issue("creds 0.3.0"), "reports creds 0.3.0, needs credsd 0.4.x (pre-release)")
    }

    func testWizardToolsStepBlocksOnAnUnsupportedVersion() {
        var state = SetupWizardState(credsFound: true)
        XCTAssertTrue(state.toolsReady, "unknown versions do not block")
        state.credsVersionOutput = "creds 0.4.0"
        XCTAssertTrue(state.toolsReady)
        state.credsVersionOutput = "creds 0.2.9"
        XCTAssertFalse(state.toolsReady)
        XCTAssertNotNil(state.credsVersionIssue)
        XCTAssertFalse(state.canAdvance)
    }

    func testWizardDoesNotReportAVersionForAMissingTool() {
        let state = SetupWizardState(credsFound: false, credsVersionOutput: "creds 0.2.9")
        XCTAssertNil(state.credsVersionIssue)
        XCTAssertFalse(state.toolsReady)
    }

    func testVersionBanner() {
        let creds = ErrorBanner.make(for: .credsVersionUnsupported)
        XCTAssertTrue(creds.detail?.contains("0.4.x") ?? false)
    }
}
