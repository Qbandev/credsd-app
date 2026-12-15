import XCTest
@testable import CredsdAppCore

/// the version compare and the GitHub `/releases/latest` parse. No networking — just the pure
/// logic that decides whether, and what, the app shows.
final class UpdateCheckTests: XCTestCase {
    func testParseTolerance() {
        XCTAssertEqual(SemanticVersion.parse("1.2.3"), SemanticVersion(major: 1, minor: 2, patch: 3))
        XCTAssertEqual(SemanticVersion.parse("v1.2.3"), SemanticVersion(major: 1, minor: 2, patch: 3))
        XCTAssertEqual(SemanticVersion.parse("1.2.3+build.9"), SemanticVersion(major: 1, minor: 2, patch: 3))
        XCTAssertEqual(SemanticVersion.parse("1.2.3-rc.1"),
                       SemanticVersion(major: 1, minor: 2, patch: 3, prereleaseIdentifiers: ["rc", "1"]))
        XCTAssertNil(SemanticVersion.parse("1.2"))
        XCTAssertNil(SemanticVersion.parse("unknown"))
        XCTAssertNil(SemanticVersion.parse(""))
    }

    func testOrdering() {
        XCTAssertLessThan(SemanticVersion.parse("1.2.3")!, SemanticVersion.parse("1.2.4")!)
        XCTAssertLessThan(SemanticVersion.parse("1.2.3")!, SemanticVersion.parse("1.3.0")!)
        XCTAssertLessThan(SemanticVersion.parse("1.9.9")!, SemanticVersion.parse("2.0.0")!)
        // A prerelease ranks below the same release without one (SemVer §11.3).
        XCTAssertLessThan(SemanticVersion.parse("1.2.0-rc.1")!, SemanticVersion.parse("1.2.0")!)
        XCTAssertLessThan(SemanticVersion.parse("1.2.0-rc.1")!, SemanticVersion.parse("1.2.0-rc.2")!)
        XCTAssertLessThan(SemanticVersion.parse("0.0.0-dev")!, SemanticVersion.parse("0.1.0")!)
    }

    private func releaseJSON(tag: String, url: String, draft: Bool = false, prerelease: Bool = false) -> Data {
        Data("""
        {"tag_name":"\(tag)","html_url":"\(url)","draft":\(draft),"prerelease":\(prerelease)}
        """.utf8)
    }

    func testParseLatestRelease() {
        // a hostile html_url in the response is ignored entirely — only the tag is read.
        let release = UpdateCheck.parseLatestRelease(
            releaseJSON(tag: "v1.4.0", url: "https://evil.example/pwn"))
        XCTAssertEqual(release?.version, SemanticVersion(major: 1, minor: 4, patch: 0))
        XCTAssertEqual(release?.tagName, "v1.4.0")
    }

    func testParseRejectsDraftPrereleaseAndGarbage() {
        XCTAssertNil(UpdateCheck.parseLatestRelease(releaseJSON(tag: "v1.4.0", url: "https://x", draft: true)))
        XCTAssertNil(UpdateCheck.parseLatestRelease(releaseJSON(tag: "v1.4.0", url: "https://x", prerelease: true)))
        XCTAssertNil(UpdateCheck.parseLatestRelease(releaseJSON(tag: "not-a-version", url: "https://x")))
        XCTAssertNil(UpdateCheck.parseLatestRelease(Data("not json".utf8)))
    }

    func testEvaluateBuildsReleaseURLFromFixedTemplate() {
        let latest = LatestRelease(version: SemanticVersion(major: 1, minor: 4, patch: 0), tagName: "v1.4.0")
        if case .updateAvailable(let version, let url) = UpdateCheck.evaluate(currentVersion: "1.3.9", latest: latest, repo: "Qbandev/credsd-app") {
            XCTAssertEqual(version, "1.4.0")
            XCTAssertEqual(url.absoluteString, "https://github.com/Qbandev/credsd-app/releases/tag/v1.4.0")
        } else {
            XCTFail("expected update available")
        }
        XCTAssertEqual(UpdateCheck.evaluate(currentVersion: "1.4.0", latest: latest, repo: "Qbandev/credsd-app"), .upToDate)
        XCTAssertEqual(UpdateCheck.evaluate(currentVersion: "2.0.0", latest: latest, repo: "Qbandev/credsd-app"), .upToDate)
        // An unstamped dev build whose version cannot be parsed stays quiet.
        XCTAssertEqual(UpdateCheck.evaluate(currentVersion: "unknown", latest: latest, repo: "Qbandev/credsd-app"), .unknown)
    }

    func testReleasePageURLRejectsUnsafeRepoOrTag() {
        XCTAssertEqual(UpdateCheck.releasePageURL(repo: "Qbandev/credsd-app", tag: "v1.4.0")?.absoluteString,
                       "https://github.com/Qbandev/credsd-app/releases/tag/v1.4.0")
        XCTAssertNil(UpdateCheck.releasePageURL(repo: "Qbandev/credsd-app", tag: "v1.4.0/../../evil"))
        XCTAssertNil(UpdateCheck.releasePageURL(repo: "Qbandev/credsd-app", tag: "latest"))
        XCTAssertNil(UpdateCheck.releasePageURL(repo: "evil.com/a/b", tag: "v1.0.0"))
        // An update is suppressed (quiet) when the tag cannot build a safe URL.
        let weird = LatestRelease(version: SemanticVersion(major: 9, minor: 0, patch: 0), tagName: "release-nine")
        XCTAssertEqual(UpdateCheck.evaluate(currentVersion: "1.0.0", latest: weird, repo: "Qbandev/credsd-app"), .unknown)
    }

    func testLatestReleaseAPIURL() {
        XCTAssertEqual(UpdateCheck.latestReleaseAPIURL(repo: "Qbandev/credsd-app")?.absoluteString,
                       "https://api.github.com/repos/Qbandev/credsd-app/releases/latest")
        XCTAssertNil(UpdateCheck.latestReleaseAPIURL(repo: "not a repo"))
    }
}
