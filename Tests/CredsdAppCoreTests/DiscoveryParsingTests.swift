import XCTest
@testable import CredsdAppCore

final class DiscoveryParsingTests: XCTestCase {
    private func integration() -> Integration {
        Integration(
            displayName: "Org",
            startURL: "https://example.awsapps.com/start",
            ssoRegion: "us-east-1",
            defaultRegion: "us-east-2",
            readOnlyTier: CredentialTierConfig(credentialName: "agent"),
            operatorTier: CredentialTierConfig(credentialName: "operator")
        )
    }

    func testParseAccounts() throws {
        let json = """
        {"accountList":[
          {"accountId":"123456789012","accountName":"Alpha","emailAddress":"a@example.com"},
          {"accountId":"210987654321","accountName":"Beta"}
        ]}
        """
        let accounts = try SsoOutputParser.parseAccounts(json)
        XCTAssertEqual(accounts.map(\.accountName), ["Alpha", "Beta"])
        XCTAssertEqual(accounts.first?.accountID, "123456789012")
    }

    func testParseRoleNames() throws {
        let json = """
        {"roleList":[{"roleName":"Admin","accountId":"1"},{"roleName":"ReadOnly","accountId":"1"}]}
        """
        XCTAssertEqual(try SsoOutputParser.parseRoleNames(json), ["Admin", "ReadOnly"])
    }

    func testParseInvalidThrows() {
        XCTAssertThrowsError(try SsoOutputParser.parseAccounts("not json"))
        XCTAssertThrowsError(try SsoOutputParser.parseRoleNames("{}"))
    }

    func testProfileSlugIsInjectionSafe() {
        let slug = ManagedProfileGenerator.slug(accountName: "My Account (prod!)", role: "Admin/Access")
        XCTAssertTrue(ProfileNameValidator.isValid(slug))
        XCTAssertFalse(slug.contains(" "))
        XCTAssertFalse(slug.contains("("))
    }

    // Twins: a single account/role yields one operator profile and one read-only (`-ro`) profile,
    // each using `creds get … --format credential-process`.
    func testProfilesGenerateTwinsUsingCredsGet() throws {
        var usedNames = Set<String>()
        let profiles = try ManagedProfileGenerator.profiles(
            accountID: "123456789012", accountName: "Alpha", role: "Admin",
            integration: integration(), credsGetPath: "/usr/local/bin/creds", usedNames: &usedNames
        )
        XCTAssertEqual(profiles.count, 2)
        let op = profiles.first { $0.tier == .operator }
        let ro = profiles.first { $0.tier == .readOnly }
        XCTAssertEqual(op?.name, "alpha-admin")
        XCTAssertEqual(ro?.name, "alpha-admin-ro")
        XCTAssertTrue(op?.text.contains("--credential operator --account 123456789012 --role Admin --format credential-process") ?? false)
        XCTAssertTrue(ro?.text.contains("--credential agent --account 123456789012 --role Admin --format credential-process") ?? false)
        XCTAssertTrue(op?.text.contains("region = us-east-2") ?? false)
    }

    func testProfilesRejectInvalidAccountID() {
        var usedNames = Set<String>()
        XCTAssertThrowsError(try ManagedProfileGenerator.profiles(
            accountID: "nope", accountName: "Alpha", role: "Admin",
            integration: integration(), credsGetPath: "/usr/local/bin/creds", usedNames: &usedNames
        ))
    }
}
