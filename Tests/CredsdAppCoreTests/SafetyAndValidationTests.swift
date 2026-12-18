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
        XCTAssertEqual(ProfileOverrideValidation.FieldError.duplicateName.description, UIText.Errors.nameAlreadyUsedInConfig)
        XCTAssertEqual(ProfileOverrideValidation.validate(profileName: "", region: "nope", otherProfileNames: []), [.invalidRegion])
    }

    // the role editor saves the Agent and Personal names together: retyping a row's own current name
    // is not a collision, the two tiers cannot share a name, and any error saves neither half.
    func testRoleOverrideValidation() {
        let all: Set<String> = ["alpha-ro", "alpha-op", "beta-ro"]
        func check(_ agent: String?, _ personal: String?, region: String = "") -> [ProfileOverrideValidation.FieldError] {
            ProfileOverrideValidation.validateRole(agentName: agent, personalName: personal, region: region,
                                                   allNames: all, currentAgentName: "alpha-ro",
                                                   currentPersonalName: "alpha-op")
        }
        XCTAssertEqual(check("alpha-ro", "alpha-op"), [], "retyping the row's own names")
        XCTAssertEqual(check("", ""), [])
        XCTAssertEqual(check("beta-ro", nil), [.duplicateName])
        XCTAssertEqual(check("same", "same"), [.duplicateName])
        // a blank field keeps that tier's current name, so the other tier may not take it
        XCTAssertEqual(check("", "alpha-ro"), [.duplicateName], "Personal takes the unchanged Agent name")
        XCTAssertEqual(check("alpha-op", ""), [.duplicateName], "Agent takes the unchanged Personal name")
        XCTAssertEqual(check("alpha-op", "alpha-ro"), [], "swapping the two names")
        XCTAssertEqual(check("fine", "bad name"), [.invalidName])
        XCTAssertEqual(check("fine", "other", region: "nope"), [.invalidRegion], "one region error, not one per tier")
    }

    // One table for profile-name validation (merges the four profile-name tests): safe names pass;
    // injection, spaces, quotes and a trailing newline are rejected across the validators.
    func testProfileNameValidationTable() {
        let valid = ["agent-team_dev.01", "ok-name", "alpha-admin-ro"]
        for name in valid {
            XCTAssertTrue(ProfileNameValidator.isValid(name), "should accept \(name)")
            XCTAssertNoThrow(try ProfileNameValidator.validated(name))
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

    func testRegionValidation() {
        XCTAssertTrue(IntegrationValidation.isValidRegion("us-east-1"))
        XCTAssertTrue(IntegrationValidation.isValidRegion("eu-west-2"))
        XCTAssertTrue(IntegrationValidation.isValidRegion("us-gov-west-1"))
        XCTAssertFalse(IntegrationValidation.isValidRegion("not-a-region"))
        XCTAssertFalse(IntegrationValidation.isValidRegion("US-EAST-1"))
        XCTAssertFalse(IntegrationValidation.isValidRegion("us-east-1\n"), "trailing newline is rejected")
    }

    func testIntegrationValidationReportsErrors() {
        let bad = Integration(displayName: "", defaultRegion: "y")
        let errors = IntegrationValidation.validate(bad)
        XCTAssertTrue(errors.contains(.emptyDisplayName))
        XCTAssertTrue(errors.contains(.invalidDefaultRegion))
        XCTAssertTrue(errors.contains(.noTierConfigured))
    }

    // the same credential name for both tiers is refused, so a name can never be ambiguous; two
    // distinct names validate cleanly.
    func testRefusesSameCredentialNameForBothTiers() {
        let shared = Integration(
            displayName: "Acme", defaultRegion: "us-east-1",
            agentTier: CredentialTierConfig(credentialName: "same"),
            operatorTier: CredentialTierConfig(credentialName: "same"))
        XCTAssertTrue(IntegrationValidation.validate(shared).contains(.duplicateCredentialName("same")))

        let distinct = Integration(
            displayName: "Acme", defaultRegion: "us-east-1",
            agentTier: CredentialTierConfig(credentialName: "agent"),
            operatorTier: CredentialTierConfig(credentialName: "operator"))
        XCTAssertFalse(IntegrationValidation.validate(distinct).contains {
            if case .duplicateCredentialName = $0 { return true } else { return false }
        })
    }

    // applyDefaults fills only blank fields on save; typed values are kept.
    func testApplyDefaultsTable() {
        let blank = IntegrationValidation.applyDefaults(
            Integration(displayName: "Acme Corp", defaultRegion: ""))
        XCTAssertEqual(blank.defaultRegion, "", "the default region is required, so it is never invented")
        XCTAssertTrue(IntegrationValidation.validate(blank).contains(.invalidDefaultRegion))
        XCTAssertEqual(blank.agentTier.resolvedName, "agent")
        XCTAssertEqual(blank.operatorTier.resolvedName, "operator")

        let typed = IntegrationValidation.applyDefaults(
            Integration(displayName: "Acme Corp", defaultRegion: "eu-west-1",
                        agentTier: CredentialTierConfig(credentialName: "ro"),
                        operatorTier: CredentialTierConfig(credentialName: "op")))
        XCTAssertEqual(typed.defaultRegion, "eu-west-1", "a typed default region is kept")
        XCTAssertEqual(typed.agentTier.resolvedName, "ro")
        XCTAssertEqual(typed.operatorTier.resolvedName, "op")
    }
}
