import XCTest
@testable import CredsdAppCore

final class ToolVersionsTests: XCTestCase {
    func testIssueIsNilForSupportedOrUnknownVersions() {
        XCTAssertNil(ToolVersionIssue.creds("creds 0.4.0"))
        XCTAssertNil(ToolVersionIssue.creds(nil))
    }

    func testIssueSaysWhatIsReportedAndNeeded() {
        XCTAssertEqual(ToolVersionIssue.creds("creds 0.3.0"), "reports creds 0.3.0, needs credsd 0.4.x (pre-release)")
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

    private let healthy = DaemonHealth(credsInstalled: true, credsPath: "/usr/local/bin/creds",
                                       daemonReachable: true, details: "ok")

    func testPreflightChecksTheCredsVersionOnlyWhenRead() {
        let none = Preflight.run(config: AppConfig(), health: healthy)
        XCTAssertFalse(none.items.contains { $0.title == "creds version supported" })

        let good = Preflight.run(config: AppConfig(), health: healthy, credsVersionOutput: "creds 0.4.0")
        XCTAssertEqual(good.items.first { $0.title == "creds version supported" }?.passed, true)

        let old = Preflight.run(config: AppConfig(), health: healthy, credsVersionOutput: "creds 0.3.0")
        let item = old.items.first { $0.title == "creds version supported" }
        XCTAssertEqual(item?.passed, false)
        XCTAssertTrue(item?.detail.contains("credsd 0.4.x") ?? false)
        XCTAssertFalse(old.allPassed)
    }

    func testVersionBanner() {
        let creds = ErrorBanner.make(for: .credsVersionUnsupported)
        XCTAssertTrue(creds.detail?.contains("0.4.x") ?? false)
    }
}
