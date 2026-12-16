import XCTest
@testable import CredsdAppCore

final class GroupingAndShellTests: XCTestCase {
    private func makeConfig(productionAccountIDs: [String] = []) -> AppConfig {
        let integration = Integration(
            displayName: "Org",
            startURL: "https://example.awsapps.com/start",
            ssoRegion: "us-east-1",
            defaultRegion: "us-east-1",
            readOnlyTier: CredentialTierConfig(credentialName: "agent"),
            operatorTier: CredentialTierConfig(credentialName: "operator"),
            productionAccountIDs: productionAccountIDs,
            accountNames: ["123456789012": "Alpha", "210987654321": "Beta"]
        )
        return AppConfig(integration: integration)
    }

    private func profile(_ name: String, _ cred: String, _ id: String, _ role: String) -> AWSProfile {
        AWSProfile(name: name, credentialName: cred, accountID: id, roleName: role)
    }

    func testClassifyUsesAccountNamesAndDropsUnmanaged() {
        let profiles = [
            profile("alpha-admin", "operator", "123456789012", "Admin"),
            profile("alpha-admin-ro", "agent", "123456789012", "Admin"),
            profile("mystery", "unknown", "111111111111", "Admin"),
        ]
        let classified = ProfileGrouping.classify(profiles, config: makeConfig())
        XCTAssertEqual(classified.count, 2)
        XCTAssertEqual(classified.first { $0.profile.name == "alpha-admin" }?.accountDisplayName, "Alpha")
        XCTAssertEqual(classified.first { $0.profile.name == "alpha-admin" }?.tier, .operator)
        XCTAssertEqual(classified.first { $0.profile.name == "alpha-admin-ro" }?.tier, .readOnly)
    }

    // Validation rejects a credential name reused across tiers.
    func testValidationRejectsDuplicateCredentialNames() {
        let integration = Integration(
            displayName: "Org", startURL: "https://example.awsapps.com/start",
            ssoRegion: "us-east-1", defaultRegion: "us-east-1",
            readOnlyTier: CredentialTierConfig(credentialName: "dup"),
            operatorTier: CredentialTierConfig(credentialName: "dup")
        )
        XCTAssertTrue(IntegrationValidation.validate(integration).contains(.duplicateCredentialName("dup")))
    }

    // Groups are sorted alphabetically by account name; roles are paired read-only/operator rows.
    func testGroupPairsRolesAndSortsByAccountName() {
        let profiles = [
            profile("beta-admin", "operator", "210987654321", "Admin"),
            profile("alpha-admin", "operator", "123456789012", "Admin"),
            profile("alpha-admin-ro", "agent", "123456789012", "Admin"),
        ]
        let groups = ProfileGrouping.group(ProfileGrouping.classify(profiles, config: makeConfig()))
        XCTAssertEqual(groups.map(\.accountDisplayName), ["Alpha", "Beta"])
        let alpha = groups.first { $0.accountDisplayName == "Alpha" }
        XCTAssertEqual(alpha?.roles.count, 1)
        XCTAssertEqual(alpha?.roles.first?.readOnlyProfileName, "alpha-admin-ro")
        XCTAssertEqual(alpha?.roles.first?.operatorProfileName, "alpha-admin")
        // Beta has only an operator profile, so its read-only action is absent.
        XCTAssertNil(groups.first { $0.accountDisplayName == "Beta" }?.roles.first?.readOnlyProfileName)
    }

    // Production is an explicit manual mark by account id; no name guessing.
    func testManualProductionMarkByAccountID() {
        let config = makeConfig(productionAccountIDs: ["210987654321"])
        let groups = ProfileGrouping.group(ProfileGrouping.classify([
            profile("alpha-admin", "operator", "123456789012", "Admin"),
            profile("beta-admin", "operator", "210987654321", "Admin"),
        ], config: config))
        XCTAssertFalse(groups.first { $0.accountDisplayName == "Alpha" }?.isProduction ?? true)
        XCTAssertTrue(groups.first { $0.accountDisplayName == "Beta" }?.isProduction ?? false)
    }

    // Items 5/7 + managed = inside the markers (passed as managedProfileNames); everything
    // else is unmanaged and read-only, sorted by name; the managed ones are never duplicated here.
    func testUnmanagedListsHandWrittenProfilesOnly() {
        let profiles = [
            profile("alpha-admin", "operator", "123456789012", "Admin"),
            profile("alpha-admin-ro", "agent", "123456789012", "Admin"),
            AWSProfile(name: "xxx-dev-admin", credentialName: nil, accountID: nil, roleName: nil),
            profile("mystery", "unknown", "111111111111", "Admin"),
        ]
        let listing = ProfileGrouping.listing(profiles, config: makeConfig(),
                                              managedProfileNames: ["alpha-admin", "alpha-admin-ro"])
        XCTAssertEqual(listing.managed.map(\.accountDisplayName), ["Alpha"])
        XCTAssertEqual(listing.unmanaged.map(\.name), ["mystery", "xxx-dev-admin"])
    }

    func testUnmanagedIsEmptyWhenEveryProfileIsManaged() {
        let listing = ProfileGrouping.listing([
            profile("alpha-admin", "operator", "123456789012", "Admin"),
        ], config: makeConfig(), managedProfileNames: ["alpha-admin"])
        XCTAssertTrue(listing.unmanaged.isEmpty)
        XCTAssertEqual(listing.managed.count, 1)
    }

    // unified list: a hand-written profile whose credential_process is a creds get
    // for a configured tier, with an account and role, belongs in the MAIN list with a hand-written
    // badge — it is NOT managed (only the markers decide that) and it is NOT buried in "Other
    // profiles". Mirrors the user's real config shape: a region-only [default], script-generated
    // profiles outside the markers (with a `# tier = …` comment line), a creds-backed profile with
    // no account/role, and a managed block that holds only the sso-session.
    func testHandWrittenCredsProfilesAppearInMainListAsHandWritten() {
        let begin = ManagedConfigBlock.beginMarker(integrationID: "int-1")
        let end = ManagedConfigBlock.endMarker(integrationID: "int-1")
        let text = """
        [default]
        region = us-east-1

        [profile blockchain-dev-admin]
        # tier = rw-dev
        credential_process = /usr/local/bin/creds get --credential operator --account 123456789012 --role AdministratorAccess --format credential-process
        region = us-east-1

        [profile agent-blockchain-dev-admin]
        credential_process = /usr/local/bin/creds get --credential agent --account 123456789012 --role AdministratorAccess

        [profile agent-write]
        credential_process = /usr/local/bin/creds get --credential agent-write

        \(begin)
        [sso-session aws]
        sso_start_url = https://example.awsapps.com/start
        \(end)
        """
        var config = makeConfig()
        config.integration?.id = "int-1"
        let profiles = AWSConfigParser.parse(text)
        let managed = ManagedConfigBlock.managedProfileNames(in: text)
        let listing = ProfileGrouping.listing(profiles, config: config, managedProfileNames: managed)

        // The account+role pair shows in the main list, with both tier profiles flagged hand-written.
        XCTAssertEqual(listing.managed.map(\.accountDisplayName), ["Alpha"])
        let role = listing.managed.first?.roles.first
        XCTAssertEqual(role?.roleName, "AdministratorAccess")
        XCTAssertEqual(role?.readOnlyProfileName, "agent-blockchain-dev-admin")
        XCTAssertEqual(role?.operatorProfileName, "blockchain-dev-admin")
        XCTAssertTrue(role?.readOnlyIsHandWritten ?? false)
        XCTAssertTrue(role?.operatorIsHandWritten ?? false)
        XCTAssertEqual(role?.region, "us-east-1")

        // The region-only default and the account/role-less creds profile stay in "Other profiles".
        XCTAssertEqual(listing.unmanaged.map(\.name), ["agent-write", "default"])
    }

    // A managed profile and a hand-written profile for the SAME account/role/tier: the managed one is
    // shown (stable pairing) and the row is not flagged hand-written for that tier.
    func testManagedProfilePreferredOverHandWrittenForSameTier() {
        let begin = ManagedConfigBlock.beginMarker(integrationID: "int-1")
        let end = ManagedConfigBlock.endMarker(integrationID: "int-1")
        let text = """
        [profile hand-admin-ro]
        credential_process = /usr/local/bin/creds get --credential agent --account 123456789012 --role Admin

        \(begin)
        [profile alpha-admin-ro]
        credential_process = /usr/local/bin/creds get --credential agent --account 123456789012 --role Admin
        \(end)
        """
        var config = makeConfig()
        config.integration?.id = "int-1"
        let listing = ProfileGrouping.listing(AWSConfigParser.parse(text), config: config,
                                              managedProfileNames: ManagedConfigBlock.managedProfileNames(in: text))
        let role = listing.managed.first?.roles.first
        XCTAssertEqual(role?.readOnlyProfileName, "alpha-admin-ro")
        XCTAssertFalse(role?.readOnlyIsHandWritten ?? true)
    }

    func testFilterGroupsMatchesAccountAndRole() {
        let groups = ProfileGrouping.group(ProfileGrouping.classify([
            profile("alpha-admin", "operator", "123456789012", "Admin"),
            profile("beta-ro", "operator", "210987654321", "ReadOnly"),
        ], config: makeConfig()))
        XCTAssertEqual(ProfileGrouping.filterGroups(groups, query: "beta").count, 1)
        XCTAssertEqual(ProfileGrouping.filterGroups(groups, query: "readonly").count, 1)
        XCTAssertEqual(ProfileGrouping.filterGroups(groups, query: "").count, 2)
        // Search also matches the profile name itself.
        XCTAssertEqual(ProfileGrouping.filterGroups(groups, query: "beta-ro").count, 1)
    }

    // the copied strings are shell-quoted and only a valid profile name is accepted.
    func testShellStringsAreValidatedAndQuoted() throws {
        XCTAssertEqual(try ShellIntegration.exportLine(for: "alpha-admin"), "export AWS_PROFILE='alpha-admin'")
        XCTAssertEqual(try ShellIntegration.profileFlag(for: "alpha-admin"), "--profile 'alpha-admin'")
        XCTAssertThrowsError(try ShellIntegration.exportLine(for: "bad; rm -rf /"))
        XCTAssertThrowsError(try ShellIntegration.profileFlag(for: "bad name"))
    }

    // A leftover bare "agent" profile and the agent-<personal> twin point at the same role, both
    // hand-written: the twin is shown even though the bare one comes first, and the row lists both.
    func testHandWrittenAgentTwinPreferredOverLeftoverForSameRole() {
        let groups = ProfileGrouping.group(ProfileGrouping.classify([
            profile("alpha-dev", "operator", "123456789012", "Dev"),
            profile("agent", "agent", "123456789012", "Dev"),
            profile("agent-alpha-dev", "agent", "123456789012", "Dev"),
        ], config: makeConfig()))
        let role = groups.first?.roles.first
        XCTAssertEqual(role?.readOnlyProfileName, "agent-alpha-dev")
        XCTAssertEqual(role?.operatorProfileName, "alpha-dev")
        XCTAssertEqual(role?.readOnlyDuplicateNames, ["agent", "agent-alpha-dev"])
        XCTAssertEqual(role?.operatorDuplicateNames, [])
    }

    // Two hand-written Personal profiles for one role: the one whose Agent twin exists is shown.
    func testHandWrittenPersonalMatchingTwinPreferred() {
        let groups = ProfileGrouping.group(ProfileGrouping.classify([
            profile("legacy-dev", "operator", "123456789012", "Dev"),
            profile("alpha-dev", "operator", "123456789012", "Dev"),
            profile("agent-alpha-dev", "agent", "123456789012", "Dev"),
        ], config: makeConfig()))
        let role = groups.first?.roles.first
        XCTAssertEqual(role?.operatorProfileName, "alpha-dev")
        XCTAssertEqual(role?.operatorDuplicateNames, ["legacy-dev", "alpha-dev"])
        XCTAssertEqual(role?.readOnlyDuplicateNames, [])
    }

    // The generated "-ro" naming counts as a twin too.
    func testRoSuffixTwinPreferred() {
        let groups = ProfileGrouping.group(ProfileGrouping.classify([
            profile("old-agent", "agent", "123456789012", "Admin"),
            profile("alpha-admin-ro", "agent", "123456789012", "Admin"),
            profile("alpha-admin", "operator", "123456789012", "Admin"),
        ], config: makeConfig()))
        XCTAssertEqual(groups.first?.roles.first?.readOnlyProfileName, "alpha-admin-ro")
    }

    // No twin by name: keep ~/.aws/config order, not alphabetical order.
    func testDuplicatesWithoutTwinKeepFileOrder() {
        let groups = ProfileGrouping.group(ProfileGrouping.classify([
            profile("zeta", "agent", "123456789012", "Admin"),
            profile("beta", "agent", "123456789012", "Admin"),
            profile("personal", "operator", "123456789012", "Admin"),
        ], config: makeConfig()))
        let role = groups.first?.roles.first
        XCTAssertEqual(role?.readOnlyProfileName, "zeta")
        XCTAssertEqual(role?.readOnlyDuplicateNames, ["zeta", "beta"])
    }

    func testIsAgentTwin() {
        XCTAssertTrue(ProfileGrouping.isAgentTwin(agent: "agent-alpha-dev", personal: "alpha-dev"))
        XCTAssertTrue(ProfileGrouping.isAgentTwin(agent: "alpha-dev-ro", personal: "alpha-dev"))
        XCTAssertFalse(ProfileGrouping.isAgentTwin(agent: "agent", personal: "alpha-dev"))
    }

    func testDuplicateProfilesHelpText() {
        XCTAssertEqual(
            UIText.List.duplicateProfilesHelp(tierLabel: "Agent", names: ["agent", "agent-alpha-dev"], shown: "agent-alpha-dev"),
            "2 Agent profiles use this role: agent, agent-alpha-dev. Showing agent-alpha-dev. Remove the extra ones from ~/.aws/config if you no longer need them.")
    }

    // The shown twin's own region is used, not the region of an earlier duplicate in the file.
    func testShownTwinKeepsItsOwnRegion() {
        let groups = ProfileGrouping.group(ProfileGrouping.classify([
            AWSProfile(name: "alpha-dev", credentialName: "operator", accountID: "123456789012", roleName: "Dev", region: "us-east-2"),
            AWSProfile(name: "agent", credentialName: "agent", accountID: "123456789012", roleName: "Dev", region: "us-east-1"),
            AWSProfile(name: "agent-alpha-dev", credentialName: "agent", accountID: "123456789012", roleName: "Dev", region: "eu-west-1"),
        ], config: makeConfig()))
        let role = groups.first?.roles.first
        XCTAssertEqual(role?.readOnlyProfileName, "agent-alpha-dev")
        XCTAssertEqual(role?.readOnlyRegion, "eu-west-1")
        XCTAssertEqual(role?.operatorRegion, "us-east-2")
        XCTAssertEqual(role?.region, "eu-west-1")
    }

    // A shown profile with no region of its own falls back to the role's region.
    func testTierRegionFallsBackToRoleRegion() {
        let groups = ProfileGrouping.group(ProfileGrouping.classify([
            AWSProfile(name: "alpha-dev", credentialName: "operator", accountID: "123456789012", roleName: "Dev", region: "us-east-2"),
            AWSProfile(name: "agent-alpha-dev", credentialName: "agent", accountID: "123456789012", roleName: "Dev"),
        ], config: makeConfig()))
        let role = groups.first?.roles.first
        XCTAssertEqual(role?.readOnlyRegion, "us-east-2")
        XCTAssertEqual(role?.operatorRegion, "us-east-2")
    }

    // The app-owned [default] (active-default block) mirrors the active profile. It is neither shown in
    // place of that profile nor counted as a duplicate, and it does not land in "Other profiles".
    func testManagedActiveDefaultIsNotShownOrCountedAsDuplicate() {
        let text = """
        [profile alpha-dev]
        credential_process = /usr/local/bin/creds get --credential operator --account 123456789012 --role Dev
        region = us-east-2

        [profile agent-alpha-dev]
        credential_process = /usr/local/bin/creds get --credential agent --account 123456789012 --role Dev
        region = us-east-2

        \(ActiveDefault.beginMarker())
        # active: agent-alpha-dev
        [default]
        credential_process = /usr/local/bin/creds get --credential agent --account 123456789012 --role Dev
        region = us-west-2
        \(ActiveDefault.endMarker())
        """
        let listing = ProfileGrouping.listing(AWSConfigParser.parse(text), config: makeConfig(),
                                              managedProfileNames: ManagedConfigBlock.managedProfileNames(in: text))
        let role = listing.managed.first?.roles.first
        XCTAssertEqual(role?.readOnlyProfileName, "agent-alpha-dev")
        XCTAssertEqual(role?.readOnlyDuplicateNames, [])
        XCTAssertEqual(role?.readOnlyRegion, "us-east-2")
        XCTAssertTrue(role?.readOnlyIsHandWritten ?? false)
        XCTAssertFalse(listing.unmanaged.map(\.name).contains("default"))
    }

    // A [default] the user wrote outside the markers is their own profile and still counts.
    func testHandWrittenDefaultStillCountsAsDuplicate() {
        let text = """
        [default]
        credential_process = /usr/local/bin/creds get --credential agent --account 123456789012 --role Dev

        [profile agent-alpha-dev]
        credential_process = /usr/local/bin/creds get --credential agent --account 123456789012 --role Dev
        """
        let listing = ProfileGrouping.listing(AWSConfigParser.parse(text), config: makeConfig(),
                                              managedProfileNames: ManagedConfigBlock.managedProfileNames(in: text))
        XCTAssertEqual(listing.managed.first?.roles.first?.readOnlyDuplicateNames, ["default", "agent-alpha-dev"])
    }

    // Profile names can embed an account id, so the duplicate tooltip masks 12-digit runs.
    func testDuplicateProfilesHelpMasksAccountIDs() {
        let help = UIText.List.duplicateProfilesHelp(tierLabel: "Agent", names: ["agent", "agent-123456789012-dev"],
                                                     shown: "agent-123456789012-dev")
        XCTAssertFalse(help.contains("123456789012"))
        XCTAssertTrue(help.contains("agent-<acct>-dev"))
    }
}
