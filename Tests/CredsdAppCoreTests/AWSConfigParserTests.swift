import XCTest
@testable import CredsdAppCore

final class AWSConfigParserTests: XCTestCase {
    private let sample = """
    [default]

    [profile alpha-admin]
    # tier = operator
    credential_process = /usr/local/bin/creds get --credential operator --account 123456789012 --role AdministratorAccess
    region = us-east-2

    [profile alpha-admin-ro]
    credential_process = /usr/local/bin/creds get --credential agent --account 123456789012 --role AdministratorAccess
    region = us-east-2
    """

    func testParsesProfilesAndFields() {
        let profiles = AWSConfigParser.parse(sample)
        XCTAssertEqual(profiles.count, 3)
        let op = profiles.first { $0.name == "alpha-admin" }
        XCTAssertEqual(op?.credentialName, "operator")
        XCTAssertEqual(op?.accountID, "123456789012")
        XCTAssertEqual(op?.roleName, "AdministratorAccess")
        XCTAssertEqual(op?.region, "us-east-2")
    }

    // the role row shows the region declared in ~/.aws/config, taken through grouping.
    func testGroupingCarriesRegionOntoTheRole() {
        let groups = ProfileGrouping.group(ProfileGrouping.classify(AWSConfigParser.parse(sample), config: config()))
        XCTAssertEqual(groups.first?.roles.first?.region, "us-east-2")
    }

    private func config() -> AppConfig {
        let integration = Integration(
            displayName: "Test",
            startURL: "https://example.awsapps.com/start",
            ssoRegion: "us-east-1",
            defaultRegion: "us-east-2",
            readOnlyTier: CredentialTierConfig(credentialName: "agent"),
            operatorTier: CredentialTierConfig(credentialName: "operator")
        )
        return AppConfig(integration: integration)
    }

    func testTierClassification() {
        let classified = ProfileGrouping.classify(AWSConfigParser.parse(sample), config: config())
        XCTAssertEqual(classified.first { $0.profile.name == "alpha-admin" }?.tier, .operator)
        XCTAssertEqual(classified.first { $0.profile.name == "alpha-admin-ro" }?.tier, .readOnly)
    }

    // the shared INIHeader parser matches configparser's greedy `[(.+)]`, so the header runs to
    // the LAST `]`, and internal whitespace in the name is collapsed.
    func testINIHeaderUsesLastClosingBracket() {
        XCTAssertEqual(INIHeader.sectionName(from: "[profile weird]name]"), "profile weird]name")
        XCTAssertEqual(INIHeader.sectionName(from: "[sso-session  acme]"), "sso-session acme")
        XCTAssertNil(INIHeader.sectionName(from: "region = eu-west-1"))
    }

    // the shared INILine splitter accepts both `=` and `:`, uses the first delimiter, lowercases
    // the key, trims the value, and rejects empty or whitespace-containing keys.
    func testINILineSplitsBothDelimiters() {
        XCTAssertEqual(INILine.keyValue("Region = eu-west-1")?.key, "region")
        XCTAssertEqual(INILine.keyValue("Region = eu-west-1")?.value, "eu-west-1")
        XCTAssertEqual(INILine.keyValue("output: json")?.value, "json")
        // The first delimiter wins: a URL value with a ':' after the '=' keeps the whole value.
        XCTAssertEqual(INILine.keyValue("sso_start_url = https://example.test/start")?.value,
                       "https://example.test/start")
        XCTAssertNil(INILine.keyValue("# a comment"))
        XCTAssertNil(INILine.keyValue("my key = value"))
        XCTAssertNil(INILine.keyValue("novalue"))
    }
}
