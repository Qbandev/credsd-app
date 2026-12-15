import XCTest
@testable import CredsdAppCore

final class SsoSessionTests: XCTestCase {
    private func tempConfig(_ contents: String) -> URL {
        let url = makeTempDir().appendingPathComponent("config")
        try? contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func testCredentialProcessLineBuilder() throws {
        let line = try CredentialProcessLine.build(
            credsPath: "/usr/local/bin/creds", credential: "operator", account: "123456789012", role: "Admin"
        )
        XCTAssertEqual(line, "/usr/local/bin/creds get --credential operator --account 123456789012 --role Admin --format credential-process")
        // No account/role is allowed (credential-only line) and still ends with --format.
        let bare = try CredentialProcessLine.build(credsPath: "/usr/local/bin/creds", credential: "agent", account: nil, role: nil)
        XCTAssertEqual(bare, "/usr/local/bin/creds get --credential agent --format credential-process")
    }

    func testCredentialProcessLineRejectsBadPathAndUnpairedAccount() {
        XCTAssertThrowsError(try CredentialProcessLine.build(credsPath: "creds with space", credential: "operator", account: nil, role: nil))
        XCTAssertThrowsError(try CredentialProcessLine.build(credsPath: "relative/creds", credential: "operator", account: nil, role: nil))
        XCTAssertThrowsError(try CredentialProcessLine.build(credsPath: "/usr/local/bin/creds", credential: "operator", account: "123456789012", role: nil)) {
            XCTAssertEqual($0 as? CredentialProcessLine.BuildError, .accountAndRoleMustBePaired)
        }
    }

    func testEnsureSessionWritesSsoSessionBlock() throws {
        let url = tempConfig("[profile keep]\n")
        try SsoSessionCoordinator.ensureSession(
            sessionName: "my-sso", startURL: "https://example.awsapps.com/start",
            ssoRegion: "us-east-1", configURL: url
        )
        let written = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(written.contains("[profile keep]"))
        XCTAssertTrue(written.contains("[sso-session my-sso]"))
        XCTAssertTrue(written.contains("sso_start_url = https://example.awsapps.com/start"))
        XCTAssertTrue(written.contains("sso_region = us-east-1"))
    }

    func testEnsureSessionRejectsInvalidValues() {
        let url = tempConfig("")
        XCTAssertThrowsError(try SsoSessionCoordinator.ensureSession(
            sessionName: "my-sso", startURL: "http://not-https.example.com", ssoRegion: "us-east-1", configURL: url
        ))
    }

    // first run prefills the integration from an existing sso-session with valid values.
    func testReaderFindsFirstUsableSsoSession() {
        let text = """
        [sso-session broken]
        sso_region = us-east-1

        [sso-session good]
        sso_start_url = https://example.awsapps.com/start
        sso_region = eu-west-1
        sso_registration_scopes = sso:account:access
        """
        let all = SsoSessionReader.sessions(in: text)
        XCTAssertEqual(all.map(\.name), ["broken", "good"])
        let usable = SsoSessionReader.firstUsable(in: text)
        XCTAssertEqual(usable?.name, "good")
        XCTAssertEqual(usable?.startURL, "https://example.awsapps.com/start")
        XCTAssertEqual(usable?.ssoRegion, "eu-west-1")
    }

    func testReaderIgnoresNonSessionSections() {
        let text = """
        [profile foo]
        sso_start_url = https://sneaky.example.com/start
        sso_region = us-east-1
        """
        XCTAssertTrue(SsoSessionReader.sessions(in: text).isEmpty)
        XCTAssertNil(SsoSessionReader.firstUsable(in: text))
    }
}
