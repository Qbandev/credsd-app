import XCTest
@testable import CredsdAppCore

final class CredentialProcessLineTests: XCTestCase {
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
}
