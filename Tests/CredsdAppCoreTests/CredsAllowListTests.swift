import XCTest
@testable import CredsdAppCore

/// credsd-app reads each credential's served (account, role) pairs from credentials.toml, best
/// effort, so Refresh roles never writes a profile creds would refuse with ROLE_NOT_ALLOWED. The read is
/// version-gated (only credsd 0.4.x) and conservative: an unreadable file, an unsupported version,
/// a quoted/dotted section name or an unrecognised key makes a credential's allow-list unknown.
/// Account ids in the fixtures are synthetic; the test NAMES carry none.
final class CredsAllowListTests: XCTestCase {
    private static let supportedVersion = "creds 0.4.1"

    /// A unique temp home with `<user data dir>/callers/<uid>/credentials.toml` (the platform's
    /// per-user credsd data dir) holding `body`, or no file when `body` is nil. Removed at teardown.
    private func home(withCredentialsBody body: String?, uid: String = "1000") throws -> URL {
        let root = makeTempDir()
        if let body {
            let callerDir = URL(fileURLWithPath: CredsdSocketPath.userDataDir(home: root.path))
                .appendingPathComponent("callers/\(uid)")
            try FileManager.default.createDirectory(at: callerDir, withIntermediateDirectories: true)
            try body.write(to: callerDir.appendingPathComponent("credentials.toml"), atomically: true, encoding: .utf8)
        }
        return root
    }

    private func load(
        _ body: String?, credentials: [String], version: String? = supportedVersion, uid: String = "1000"
    ) throws -> CredsAllowList {
        CredsAllowList.load(
            credentialNames: credentials, credsVersionOutput: version,
            home: try home(withCredentialsBody: body, uid: uid), uid: uid)
    }

    // Inline allowed_roles: the stored pair AND the inline --allow-role pairs are served.
    func testReadsStoredPairAndInlineAllowedRoles() throws {
        let body = """
        [agent]
        type = "aws-idc-sso"
        account_id = "111111111111"
        role_name = "ReadOnly"
        allowed_roles = [{ account_id = "222222222222", role_name = "Audit" }]

        [operator]
        type = "aws-idc-sso"
        account_id = "111111111111"
        role_name = "Admin"
        """
        let list = try load(body, credentials: ["agent", "operator"])
        XCTAssertTrue(list.decision(credential: "agent", accountID: "111111111111", role: "ReadOnly") == .allowed)
        XCTAssertTrue(list.decision(credential: "agent", accountID: "222222222222", role: "Audit") == .allowed)
        XCTAssertFalse(list.decision(credential: "agent", accountID: "111111111111", role: "Admin") == .allowed)
        XCTAssertTrue(list.decision(credential: "operator", accountID: "111111111111", role: "Admin") == .allowed)
    }

    // Array-of-tables allowed_roles ([[agent.allowed_roles]]) must read the same as the inline form.
    func testReadsArrayOfTablesAllowedRoles() throws {
        let body = """
        [agent]
        account_id = "111111111111"
        role_name = "ReadOnly"

        [[agent.allowed_roles]]
        account_id = "222222222222"
        role_name = "Audit"
        """
        let list = try load(body, credentials: ["agent"])
        XCTAssertTrue(list.decision(credential: "agent", accountID: "111111111111", role: "ReadOnly") == .allowed)
        XCTAssertTrue(list.decision(credential: "agent", accountID: "222222222222", role: "Audit") == .allowed)
        XCTAssertFalse(list.decision(credential: "agent", accountID: "444444444444", role: "Audit") == .allowed)
    }

    // A multi-line boundary_policy holding JSON must not break the scan: all pairs are still read.
    func testMultiLineBoundaryPolicyDoesNotBreakPairs() throws {
        let body = """
        [agent]
        type = "aws-idc-sso"
        account_id = "111111111111"
        role_name = "ReadOnly"
        boundary_policy = '''
        { "Version": "2012-10-17", "Statement": [{ "Effect": "Allow", "Action": ["s3:List*"], "Resource": "*" }] }
        '''

        [[agent.allowed_roles]]
        account_id = "222222222222"
        role_name = "Audit"
        """
        let list = try load(body, credentials: ["agent"])
        XCTAssertTrue(list.decision(credential: "agent", accountID: "111111111111", role: "ReadOnly") == .allowed)
        XCTAssertTrue(list.decision(credential: "agent", accountID: "222222222222", role: "Audit") == .allowed)
    }

    // decision table: known-allowed, known-not-allowed, absent-but-readable (unknown), and the
    // three unknown shapes (unsupported version, unreadable file, quoted header, unrecognised key).
    func testDecisionTable() throws {
        let cleanBody = """
        [agent]
        account_id = "111111111111"
        role_name = "ReadOnly"
        """
        let quotedBody = """
        ["agent"]
        account_id = "111111111111"
        role_name = "ReadOnly"
        """
        let unknownKeyBody = """
        [agent]
        account_id = "111111111111"
        role_name = "ReadOnly"
        surprise_field = "what is this"
        """

        // Known allowed / not-allowed from a clean 0.4.x file.
        let known = try load(cleanBody, credentials: ["agent"])
        XCTAssertEqual(known.decision(credential: "agent", accountID: "111111111111", role: "ReadOnly"), .allowed)
        XCTAssertEqual(known.decision(credential: "agent", accountID: "111111111111", role: "Admin"), .notAllowed)

        // A credential with no table in a readable file is unknown (treated like an
        // unreadable file), so Refresh roles writes nothing for it and marks it in the preview.
        XCTAssertEqual(try load(cleanBody, credentials: ["agent", "ghost"])
            .decision(credential: "ghost", accountID: "999999999999", role: "X"), .unknown)

        // Unsupported creds version → the file is not parsed; every credential is unknown.
        XCTAssertEqual(try load(cleanBody, credentials: ["agent"], version: "creds 0.2.9")
            .decision(credential: "agent", accountID: "111111111111", role: "ReadOnly"), .unknown)

        // Unreadable (no file at all) → unknown, so Refresh roles writes nothing for it.
        XCTAssertEqual(try load(nil, credentials: ["agent"])
            .decision(credential: "agent", accountID: "111111111111", role: "ReadOnly"), .unknown)

        // A quoted section name is ambiguous → unknown, not guessed.
        XCTAssertEqual(try load(quotedBody, credentials: ["agent"])
            .decision(credential: "agent", accountID: "111111111111", role: "ReadOnly"), .unknown)

        // An unrecognised top-level key → unknown.
        XCTAssertEqual(try load(unknownKeyBody, credentials: ["agent"])
            .decision(credential: "agent", accountID: "111111111111", role: "ReadOnly"), .unknown)
    }

    // a `--remote` credential (device-code flow) and one with a fixed loopback port carry the 0.4.0
    // keys `remote` and `callback_port`; they must stay known, or their profiles would be dropped.
    func testRemoteAndCallbackPortKeysAreRecognised() throws {
        for extra in ["remote = true", "callback_port = 8765"] {
            let body = """
            [agent]
            type = "aws-idc-sso"
            account_id = "111111111111"
            role_name = "ReadOnly"
            \(extra)
            """
            XCTAssertEqual(try load(body, credentials: ["agent"])
                .decision(credential: "agent", accountID: "111111111111", role: "ReadOnly"), .allowed, extra)
        }
    }

    // the keys credsd 0.4.0 actually writes — including an inline `tags = { … }` table and
    // `identity_type` — are recognised, so a real credential parses as known; a key upstream does
    // NOT write (e.g. `enabled`) is unrecognised and makes the table unknown rather than guessed.
    func testRecognisesEveryUpstreamKeyIncludingTags() throws {
        let fullBody = """
        [agent]
        type = "aws-idc-sso"
        start_url = "https://example.awsapps.com/start"
        sso_region = "us-east-1"
        account_id = "111111111111"
        role_name = "ReadOnly"
        identity_type = "agent"
        allowed_roles = [{ account_id = "222222222222", role_name = "Audit" }]
        tags = { team = "payments", env = "prod" }
        """
        let known = try load(fullBody, credentials: ["agent"])
        XCTAssertTrue(known.decision(credential: "agent", accountID: "111111111111", role: "ReadOnly") == .allowed)
        XCTAssertTrue(known.decision(credential: "agent", accountID: "222222222222", role: "Audit") == .allowed)
        XCTAssertEqual(known.decision(credential: "agent", accountID: "111111111111", role: "Admin"), .notAllowed,
                       "a fully-populated upstream table must parse as known, not unknown")

        let unsupportedKeyBody = """
        [agent]
        account_id = "111111111111"
        role_name = "ReadOnly"
        enabled = true
        """
        XCTAssertEqual(try load(unsupportedKeyBody, credentials: ["agent"])
            .decision(credential: "agent", accountID: "111111111111", role: "ReadOnly"), .unknown,
            "a key upstream does not write must make the table unknown")
    }

    // the credential's declared `type` is read from the table (NOT `creds list` kind).
    // aws-idc-sso is the assumed provider (nonSsoType nil); any other known type is surfaced for a
    // warning; an absent/typeless/unreadable table yields no type and no assumption.
    func testCredentialTypeTable() throws {
        let body = """
        [agent]
        type = "aws-idc-sso"
        account_id = "111111111111"
        role_name = "ReadOnly"

        [legacy]
        type = "aws-login"
        account_id = "222222222222"
        role_name = "Admin"

        [typeless]
        account_id = "333333333333"
        role_name = "Admin"
        """
        let list = try load(body, credentials: ["agent", "legacy", "typeless", "ghost"])
        XCTAssertEqual(list.typesByCredential["agent"], "aws-idc-sso")
        XCTAssertEqual(list.typesByCredential["legacy"], "aws-login")
        XCTAssertNil(list.typesByCredential["typeless"], "a table with no type key yields no type")
        XCTAssertNil(list.typesByCredential["ghost"], "an absent table yields no type")
        XCTAssertNil(list.nonSsoType("agent"), "aws-idc-sso is the assumed provider — no warning")
        XCTAssertEqual(list.nonSsoType("legacy"), "aws-login", "a known non-sso type is surfaced for a warning")
        XCTAssertNil(list.nonSsoType("typeless"), "an unknown type makes no assumption")

        // An unreadable file (no file at all) yields no type for anyone.
        XCTAssertNil(try load(nil, credentials: ["agent"]).typesByCredential["agent"])
    }

    // + identity_type is parsed per credential, and a tier/identity_type
    // contradiction is reported (the sign-in path fails closed on a non-nil result). credsd omits
    // identity_type for human credentials, so a cleanly readable table with NO identity_type is a
    // human: the Agent tier on it is a mismatch, the Personal tier is fine. Only an unreadable table
    // (no file) stays "unknown" and is never a mismatch, so it cannot block a legitimate sign-in.
    func testIdentityTypeMismatchTable() throws {
        let body = """
        [agent]
        identity_type = "agent"
        account_id = "111111111111"
        role_name = "ReadOnly"

        [personal]
        identity_type = "user"
        account_id = "111111111111"
        role_name = "Admin"

        [mislabeled-agent]
        identity_type = "user"
        account_id = "111111111111"
        role_name = "Admin"

        [mislabeled-personal]
        identity_type = "agent"
        account_id = "111111111111"
        role_name = "ReadOnly"

        [idless]
        account_id = "111111111111"
        role_name = "ReadOnly"
        """
        let names = ["agent", "personal", "mislabeled-agent", "mislabeled-personal", "idless", "ghost"]
        let list = try load(body, credentials: names)

        XCTAssertEqual(list.identityType("agent"), "agent")
        XCTAssertEqual(list.identityType("personal"), "user")
        XCTAssertNil(list.identityType("idless"), "a table with no identity_type yields none")
        XCTAssertNil(list.identityType("ghost"), "an absent table yields none")

        // name, isAgentTier, expectMismatch
        let cases: [(String, Bool, Bool)] = [
            ("agent", true, false),               // Agent tier, identity_type agent → OK
            ("personal", false, false),           // Personal tier, identity_type user → OK
            ("mislabeled-agent", true, true),     // Agent tier, identity_type user → mismatch
            ("mislabeled-personal", false, true), // Personal tier, identity_type agent → mismatch
            ("idless", true, true),               // Agent tier on an id-less (human) table → mismatch
            ("idless", false, false),             // Personal tier on an id-less (human) table → OK
            ("ghost", true, false),               // absent table → unknown → never a mismatch
            ("ghost", false, false),              // absent table → unknown → never a mismatch
        ]
        for (name, isAgentTier, expectMismatch) in cases {
            let mismatch = list.identityTypeMismatch(credential: name, isAgentTier: isAgentTier)
            XCTAssertEqual(mismatch != nil, expectMismatch,
                           "\(name) isAgentTier=\(isAgentTier): expected mismatch=\(expectMismatch), got \(mismatch ?? "nil")")
        }

        // An unreadable table (no file at all) stays unknown for BOTH tiers — never a mismatch — so a
        // legitimate sign-in is never blocked just because the non-secret table could not be read.
        let unreadable = try load(nil, credentials: ["agent"])
        XCTAssertNil(unreadable.identityTypeMismatch(credential: "agent", isAgentTier: true))
        XCTAssertNil(unreadable.identityTypeMismatch(credential: "agent", isAgentTier: false))
    }

    // The per-credential home locate still finds the file under the user data dir; CREDSD_DATA_DIR
    // is intentionally ignored, matching CommandRunner which never forwards it.
    func testLocatesUnderUserDataDir() throws {
        let list = try load("[agent]\naccount_id = \"111111111111\"\nrole_name = \"Home\"\n", credentials: ["agent"])
        XCTAssertTrue(list.decision(credential: "agent", accountID: "111111111111", role: "Home") == .allowed)
    }
}
