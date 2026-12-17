import XCTest
@testable import CredsdAppCore

/// The first-run preflight and the per-tier status snapshot. These assert the pass/fail logic the
/// panel depends on, not the wording of each item.
final class PreflightTests: XCTestCase {
    private func integration() -> Integration {
        Integration(displayName: "Org", startURL: "https://example.awsapps.com/start",
                    ssoRegion: "us-east-1", defaultRegion: "us-east-1",
                    readOnlyTier: CredentialTierConfig(credentialName: "agent"),
                    operatorTier: CredentialTierConfig(credentialName: "operator"))
    }

    // Preflight, one table: (daemon healthy, has integration) → (allPassed, daemonReady, the
    // "Integration configured" item). The daemon checks drive daemonReady independently of the
    // integration; the integration item is independent of daemon health.
    func testPreflightTable() {
        let healthy = DaemonHealth(credsInstalled: true, credsPath: "/usr/local/bin/creds", daemonReachable: true, details: "ok")
        let down = DaemonHealth(credsInstalled: false, credsPath: nil, daemonReachable: false, details: "not found")
        let cases: [(label: String, health: DaemonHealth, integration: Integration?, allPassed: Bool, daemonReady: Bool, integrationItem: Bool)] = [
            ("healthy + configured", healthy, integration(), true, true, true),
            ("daemon down + configured", down, integration(), false, false, true),
            ("healthy + no integration", healthy, nil, false, true, false),
        ]
        for c in cases {
            let report = Preflight.run(config: AppConfig(integration: c.integration), health: c.health)
            XCTAssertEqual(report.allPassed, c.allPassed, "allPassed: \(c.label)")
            XCTAssertEqual(report.daemonReady, c.daemonReady, "daemonReady: \(c.label)")
            XCTAssertEqual(report.items.first { $0.title == "Integration configured" }?.passed, c.integrationItem,
                           "Integration item: \(c.label)")
            XCTAssertNil(report.items.first { $0.title == "creds version supported" },
                         "no version item when no version string is passed: \(c.label)")
        }
    }

    // the version check is added only when a version string is read, and passes only for 0.4.x.
    func testPreflightVersionCheck() {
        let healthy = DaemonHealth(credsInstalled: true, credsPath: "/usr/local/bin/creds", daemonReachable: true, details: "ok")
        let cases: [(output: String, passed: Bool)] = [
            ("creds 0.4.0", true),
            ("creds 0.4.7", true),
            ("creds 0.3.0", false),
            ("creds 0.5.0", false),
            ("creds 0.2.9", false),
            ("creds 1.0.0", false),
            ("garbage", false),
        ]
        for c in cases {
            let report = Preflight.run(config: AppConfig(integration: integration()), health: healthy, credsVersionOutput: c.output)
            let item = report.items.first { $0.title == "creds version supported" }
            XCTAssertEqual(item?.passed, c.passed, "version \(c.output)")
            if !c.passed { XCTAssertFalse(report.allPassed, "a bad version fails doctor: \(c.output)") }
        }
    }

    func testCredsVersionParse() {
        XCTAssertEqual(CredsVersion.parse("creds 0.4.1")?.minor, 4)
        XCTAssertEqual(CredsVersion.parse("0.4")?.patch, 0)
        XCTAssertNil(CredsVersion.parse("no digits here"))
        XCTAssertTrue(CredsVersion.isSupported("creds 0.4.9"))
        XCTAssertFalse(CredsVersion.isSupported("creds 0.3.9"))
        XCTAssertFalse(CredsVersion.isSupported("creds 0.5.0"))
    }
}
