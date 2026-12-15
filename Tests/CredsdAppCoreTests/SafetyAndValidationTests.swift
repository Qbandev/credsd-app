import XCTest
@testable import CredsdAppCore

final class SafetyAndValidationTests: XCTestCase {
    // per-row override validation. Blank keeps the default; bad charset, the reserved name,
    // a collision and a malformed region are each reported.
    func testProfileOverrideValidation() {
        XCTAssertTrue(ProfileOverrideValidation.validate(profileName: "", region: "", otherProfileNames: []).isEmpty)
        XCTAssertTrue(ProfileOverrideValidation.validate(profileName: "my-admin", region: "eu-west-1", otherProfileNames: ["other"]).isEmpty)
        XCTAssertEqual(ProfileOverrideValidation.validate(profileName: "bad name", region: "", otherProfileNames: []), [.invalidName])
        XCTAssertEqual(ProfileOverrideValidation.validate(profileName: "default", region: "", otherProfileNames: []), [.reservedName])
        XCTAssertEqual(ProfileOverrideValidation.validate(profileName: "taken", region: "", otherProfileNames: ["taken"]), [.duplicateName])
        XCTAssertEqual(ProfileOverrideValidation.validate(profileName: "", region: "nope", otherProfileNames: []), [.invalidRegion])
    }

    // One table for profile-name validation (merges the four profile-name tests): safe names pass;
    // injection, spaces, quotes and a trailing newline are rejected across the validators.
    func testProfileNameValidationTable() {
        let valid = ["agent-team_dev.01", "ok-name", "alpha-admin-ro"]
        for name in valid {
            XCTAssertTrue(ProfileNameValidator.isValid(name), "should accept \(name)")
            XCTAssertNoThrow(try ProfileNameValidator.validated(name))
            XCTAssertTrue(ConfigValueValidator.isValidProfileName(name))
        }
        let invalid = ["a; rm -rf /", "a b", "a\"b", "ok\nname", "agent-dev\n", ""]
        for name in invalid {
            XCTAssertFalse(ProfileNameValidator.isValid(name), "should reject \(name.debugDescription)")
        }
        XCTAssertThrowsError(try ProfileNameValidator.validated(""))
        // a trailing newline must be rejected by every value validator (ICU `$` would let it pass).
        XCTAssertFalse(ConfigValueValidator.isValidAccountID("123456789012\n"))
        XCTAssertFalse(ConfigValueValidator.isValidRoleName("AdministratorAccess\n"))
        XCTAssertFalse(ConfigValueValidator.isValidCredentialName("agent-write\n"))
        XCTAssertFalse(ConfigValueValidator.isValidProfileName("agent-dev\n"))
    }

    func testConfigValueValidatorAccountID() {
        XCTAssertTrue(ConfigValueValidator.isValidAccountID("123456789012"))
        XCTAssertFalse(ConfigValueValidator.isValidAccountID("12345678901"))   // 11 digits
        XCTAssertFalse(ConfigValueValidator.isValidAccountID("1234567890123")) // 13 digits
        XCTAssertFalse(ConfigValueValidator.isValidAccountID("12345678901a"))
        XCTAssertFalse(ConfigValueValidator.isValidAccountID("123456789012\nfoo"))
    }

    func testConfigValueValidatorRoleAndCredentialNames() {
        XCTAssertTrue(ConfigValueValidator.isValidRoleName("AdministratorAccess"))
        XCTAssertTrue(ConfigValueValidator.isValidRoleName("Read+Only_role=1,x@y.-"))
        XCTAssertFalse(ConfigValueValidator.isValidRoleName("has space"))
        XCTAssertFalse(ConfigValueValidator.isValidRoleName("has\nnewline"))
        // Upstream credsd caps role names at 64 characters.
        XCTAssertTrue(ConfigValueValidator.isValidRoleName(String(repeating: "a", count: 64)))
        XCTAssertFalse(ConfigValueValidator.isValidRoleName(String(repeating: "a", count: 65)))
        XCTAssertTrue(ConfigValueValidator.isValidCredentialName("agent-write"))
        XCTAssertFalse(ConfigValueValidator.isValidCredentialName("default"))
        XCTAssertFalse(ConfigValueValidator.isValidCredentialName(".hidden"))
    }

    // The single credential_process builder: each bad input (creds path, account id, role, credential
    // name) yields NO line (throws), and a fully valid input yields exactly one line ending in
    // `--format credential-process`. This is the one critical builder, previously at ~70% coverage.
    func testCredentialProcessLineBuildTable() {
        let validPath = "/usr/local/bin/creds"
        XCTAssertThrowsError(try CredentialProcessLine.build(credsPath: "relative/creds", credential: "agent", account: "123456789012", role: "Admin"), "bad creds path")
        XCTAssertThrowsError(try CredentialProcessLine.build(credsPath: validPath, credential: "agent", account: "12345", role: "Admin"), "bad account id")
        XCTAssertThrowsError(try CredentialProcessLine.build(credsPath: validPath, credential: "agent", account: "123456789012", role: "bad role"), "bad role")
        XCTAssertThrowsError(try CredentialProcessLine.build(credsPath: validPath, credential: "bad name", account: "123456789012", role: "Admin"), "bad credential name")

        let line = try! CredentialProcessLine.build(credsPath: validPath, credential: "agent", account: "123456789012", role: "Admin")
        XCTAssertEqual(line.components(separatedBy: "\n").count, 1, "exactly one line, no embedded newline")
        XCTAssertTrue(line.hasSuffix("--format credential-process"), "every line requests the SDK process format")
    }

    // parseCanonical accepts exactly what build produces and the tier credential it carries, and
    // rejects anything else — control chars, repeated flags, extra tokens, double spaces, odd paths.
    func testParseCanonicalAcceptsBuildOutputAndRejectsTampering() throws {
        let canonical = try CredentialProcessLine.build(credsPath: "/usr/local/bin/creds",
                                                        credential: "operator", account: "123456789012", role: "Admin")
        let parsed = try CredentialProcessLine.parseCanonical(canonical)
        XCTAssertEqual(parsed.credential, "operator")
        XCTAssertEqual(parsed.account, "123456789012")
        XCTAssertEqual(parsed.role, "Admin")

        // A bare credential-only line (the sso-session "how to" form) also round-trips.
        let bare = try CredentialProcessLine.build(credsPath: "/usr/local/bin/creds", credential: "agent", account: nil, role: nil)
        XCTAssertEqual(try CredentialProcessLine.parseCanonical(bare).credential, "agent")

        XCTAssertThrowsError(try CredentialProcessLine.parseCanonical(canonical + "\r"))
        XCTAssertThrowsError(try CredentialProcessLine.parseCanonical(canonical + " --extra x"))
        XCTAssertThrowsError(try CredentialProcessLine.parseCanonical(canonical.replacingOccurrences(of: " ", with: "  ")))
        XCTAssertThrowsError(try CredentialProcessLine.parseCanonical("notcreds --credential agent"))
        XCTAssertThrowsError(try CredentialProcessLine.parseCanonical(
            "/usr/local/bin/creds get --credential a --credential b --format credential-process"))
    }

    func testSHA1MatchesKnownVectors() {
        // Standard SHA-1 test vectors; used only to locate the AWS SSO cache file.
        XCTAssertEqual(SHA1.hexDigest(""), "da39a3ee5e6b4b0d3255bfef95601890afd80709")
        XCTAssertEqual(SHA1.hexDigest("abc"), "a9993e364706816aba3e25717850c26c9cd0d89d")
    }

    // One table for start-URL validation (merges the two start-URL tests): the two accepted shapes
    // pass; a non-https scheme, a non-AWS host, an uppercase host, and shell/newline injection fail.
    func testStartURLValidationTable() {
        let valid = [
            "https://example.awsapps.com/start",
            "https://example.awsapps.com/start/",
            "https://start.us-east-1.signin.aws/directory/d-123",
        ]
        for url in valid { XCTAssertTrue(IntegrationValidation.isValidStartURL(url), "should accept \(url)") }
        let invalid = [
            "http://example.awsapps.com/start",
            "https://example.com/start",
            "https://EXAMPLE.awsapps.com/start",
            "https://example.awsapps.com/start\n",
            "https://example.awsapps.com/start evil",
            "https://example.awsapps.com/start;rm -rf /",
            "https://example.awsapps.com/start$(whoami)",
        ]
        for url in invalid { XCTAssertFalse(IntegrationValidation.isValidStartURL(url), "should reject \(url.debugDescription)") }
    }

    func testRegionValidation() {
        XCTAssertTrue(IntegrationValidation.isValidRegion("us-east-1"))
        XCTAssertTrue(IntegrationValidation.isValidRegion("eu-west-2"))
        XCTAssertTrue(IntegrationValidation.isValidRegion("us-gov-west-1"))
        XCTAssertFalse(IntegrationValidation.isValidRegion("not-a-region"))
        XCTAssertFalse(IntegrationValidation.isValidRegion("US-EAST-1"))
        XCTAssertFalse(IntegrationValidation.isValidRegion("us-east-1\n"), "trailing newline is rejected")
    }

    func testIntegrationValidationReportsErrors() {
        let bad = Integration(displayName: "", startURL: "ftp://x", ssoRegion: "x", defaultRegion: "y")
        let errors = IntegrationValidation.validate(bad)
        XCTAssertTrue(errors.contains(.emptyDisplayName))
        XCTAssertTrue(errors.contains(.invalidStartURL))
        XCTAssertTrue(errors.contains(.invalidSSORegion))
        XCTAssertTrue(errors.contains(.noTierConfigured))
    }

    // the same credential name for both tiers is refused, so a name can never be ambiguous; two
    // distinct names validate cleanly.
    func testRefusesSameCredentialNameForBothTiers() {
        let shared = Integration(
            displayName: "Acme", startURL: "https://example.awsapps.com/start",
            ssoRegion: "us-east-1", defaultRegion: "us-east-1",
            readOnlyTier: CredentialTierConfig(credentialName: "same"),
            operatorTier: CredentialTierConfig(credentialName: "same"))
        XCTAssertTrue(IntegrationValidation.validate(shared).contains(.duplicateCredentialName("same")))

        let distinct = Integration(
            displayName: "Acme", startURL: "https://example.awsapps.com/start",
            ssoRegion: "us-east-1", defaultRegion: "us-east-1",
            readOnlyTier: CredentialTierConfig(credentialName: "agent"),
            operatorTier: CredentialTierConfig(credentialName: "operator"))
        XCTAssertFalse(IntegrationValidation.validate(distinct).contains {
            if case .duplicateCredentialName = $0 { return true } else { return false }
        })
    }

    // applyDefaults fills only blank fields on save; typed values are kept.
    func testApplyDefaultsTable() {
        let blank = IntegrationValidation.applyDefaults(
            Integration(displayName: "Acme Corp", startURL: "https://example.awsapps.com/start",
                        ssoRegion: "us-east-1", defaultRegion: ""))
        XCTAssertEqual(blank.defaultRegion, "us-east-1", "empty default region copies the SSO region")
        XCTAssertEqual(blank.ssoSessionName, "acme-corp", "empty session becomes a slug of the display name")
        XCTAssertEqual(blank.readOnlyTier.resolvedName, "agent")
        XCTAssertEqual(blank.operatorTier.resolvedName, "operator")

        let typed = IntegrationValidation.applyDefaults(
            Integration(displayName: "Acme Corp", startURL: "https://example.awsapps.com/start",
                        ssoRegion: "us-east-1", defaultRegion: "eu-west-1", ssoSessionName: "mine",
                        readOnlyTier: CredentialTierConfig(credentialName: "ro"),
                        operatorTier: CredentialTierConfig(credentialName: "op")))
        XCTAssertEqual(typed.defaultRegion, "eu-west-1", "a typed default region is kept")
        XCTAssertEqual(typed.ssoSessionName, "mine", "a typed session name is kept")
        XCTAssertEqual(typed.readOnlyTier.resolvedName, "ro")
        XCTAssertEqual(typed.operatorTier.resolvedName, "op")
    }
}
