import XCTest
@testable import CredsdAppCore

final class AppInstallLocationsTests: XCTestCase {
    private func exists(_ set: Set<String>) -> (String) -> Bool { { set.contains($0) } }

    func testNeitherLocationInstalled() {
        let r = AppInstallLocations.report(userApplications: "/u/Applications",
                                           systemApplications: "/Applications",
                                           fileExists: exists([]))
        XCTAssertFalse(r.bothPresent)
        XCTAssertTrue(r.lines.contains("  /u/Applications/credsd-app.app: not installed"))
        XCTAssertFalse(r.lines.contains { $0.hasPrefix("[warn]") })
    }

    func testOnlyUserInstalledDoesNotWarn() {
        let r = AppInstallLocations.report(userApplications: "/u/Applications",
                                           systemApplications: "/Applications",
                                           fileExists: exists(["/u/Applications/credsd-app.app"]))
        XCTAssertFalse(r.bothPresent)
        XCTAssertTrue(r.lines.contains("  /u/Applications/credsd-app.app: present"))
        XCTAssertFalse(r.lines.contains { $0.hasPrefix("[warn]") })
    }

    func testBothLocationsWarn() {
        let r = AppInstallLocations.report(
            userApplications: "/u/Applications",
            systemApplications: "/Applications",
            fileExists: exists(["/u/Applications/credsd-app.app", "/Applications/credsd-app.app"]))
        XCTAssertTrue(r.bothPresent)
        XCTAssertTrue(r.lines.contains { $0.hasPrefix("[warn]") })
    }
}
