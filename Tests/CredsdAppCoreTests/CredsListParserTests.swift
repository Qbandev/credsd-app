import XCTest
@testable import CredsdAppCore

final class CredsListParserTests: XCTestCase {
    // `creds list --format json` (v0.3.0) is a FLAT array of {name, kind, status, tags}. The
    // real shape uses kinds like "session_credentials" and tags as an object ({}); credsd-app reads
    // only name and status. Only active and expiring are signed in.
    func testParsesFlatArray() throws {
        let json = """
        [
          {"name": "agent", "kind": "session_credentials", "status": "active", "tags": {}},
          {"name": "operator", "kind": "session_credentials", "status": "expiring", "tags": {}},
          {"name": "expired-one", "kind": "session_credentials", "status": "expired", "tags": {}}
        ]
        """
        let sessions = try XCTUnwrap(CredsListParser.parseJSON(json))
        XCTAssertEqual(sessions.count, 3)
        XCTAssertEqual(sessions.first { $0.name == "agent" }?.status, .active)
        XCTAssertTrue(sessions.first { $0.name == "operator" }?.isSignedIn ?? false, "expiring counts as signed in")
        XCTAssertFalse(sessions.first { $0.name == "expired-one" }?.isSignedIn ?? true)
    }

    // only the flat array is accepted — an object-wrapped form and plain text both yield nil.
    func testRejectsNonArrayForms() {
        XCTAssertNil(CredsListParser.parseJSON(#"{"credentials":[{"name":"agent","status":"active"}]}"#))
        XCTAssertNil(CredsListParser.parseJSON("agent agent active"))
    }

    // the nine v0.3.0 statuses in their real space spelling ("no session", "sign in
    // required", "decrypt failed", …) classify exactly; the underscore form maps the same way; only
    // active/expiring are signed in. StatusBuilder uses the same classification (folded in here).
    func testNineWireStatusesClassifyInBothSpellings() {
        let table: [(space: String, underscore: String, status: CredentialStatus)] = [
            ("active", "active", .active),
            ("expiring", "expiring", .expiring),
            ("expired", "expired", .expired),
            ("sign in required", "sign_in_required", .signInRequired),
            ("no session", "no_session", .noSession),
            ("corrupt", "corrupt", .corrupt),
            ("unreadable", "unreadable", .unreadable),
            ("decrypt failed", "decrypt_failed", .decryptFailed),
        ]
        for row in table {
            XCTAssertEqual(CredentialStatus.classify(row.space), row.status, "space form \(row.space)")
            XCTAssertEqual(CredentialStatus.classify(row.underscore), row.status, "underscore form \(row.underscore)")
        }
        XCTAssertEqual(CredentialStatus.classify("anything-else"), .unknown)
        XCTAssertEqual(CredentialStatus.allCases.count, 9)
        XCTAssertEqual(Set(CredentialStatus.allCases.filter { $0.isSignedIn }), [.active, .expiring])

        // StatusBuilder maps a managed credential's session to its tier's signed-in flag.
        let integration = Integration(
            displayName: "Org", startURL: "https://example.awsapps.com/start",
            ssoRegion: "us-east-1", defaultRegion: "us-east-1",
            readOnlyTier: CredentialTierConfig(credentialName: "agent"),
            operatorTier: CredentialTierConfig(credentialName: "operator"))
        let snapshot = StatusBuilder.build(config: AppConfig(integration: integration),
                                           sessions: [CredentialSession(name: "operator", status: .active)])
        XCTAssertTrue(snapshot.operatorSignedIn)
        XCTAssertFalse(snapshot.readOnlySignedIn)

        // tierStatus returns the most-usable session status so the card can show expiring/expired.
        let config = AppConfig(integration: integration)
        XCTAssertEqual(StatusBuilder.tierStatus(config: config,
            sessions: [CredentialSession(name: "operator", status: .expired)], tier: .operator), .expired)
        XCTAssertEqual(StatusBuilder.tierStatus(config: config,
            sessions: [CredentialSession(name: "operator", status: .expiring)], tier: .operator), .expiring)
        // No session for the Agent tier → noSession (signed out).
        XCTAssertEqual(StatusBuilder.tierStatus(config: config, sessions: [], tier: .readOnly), .noSession)
    }
}
