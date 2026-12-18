import XCTest
@testable import CredsdAppCore

extension ManagedConfigBlock {
    /// Test shorthand: both tiers listed the same accounts, the common case.
    static func render(
        accounts: [DiscoveredAccount], integration: Integration, credsGetPath: String,
        reservedSectionNames: Set<String> = [], existingPairs: Set<String> = [],
        allowList: CredsAllowList? = nil, previouslyManagedNames: Set<String> = []
    ) -> Rendered {
        render(accountsByTier: [.readOnly: accounts, .operator: accounts], integration: integration,
               credsGetPath: credsGetPath, reservedSectionNames: reservedSectionNames,
               existingPairs: existingPairs, allowList: allowList, previouslyManagedNames: previouslyManagedNames)
    }
}

final class ManagedConfigBlockTests: XCTestCase {
    private func integration() -> Integration {
        Integration(
            id: "int-1",
            displayName: "Test",
            defaultRegion: "us-east-2",
            readOnlyTier: CredentialTierConfig(credentialName: "agent"),
            operatorTier: CredentialTierConfig(credentialName: "operator")
        )
    }

    private var accounts: [DiscoveredAccount] {
        [DiscoveredAccount(accountID: "123456789012", accountName: "Alpha", roles: ["AdministratorAccess"])]
    }

    private func render(_ accounts: [DiscoveredAccount], _ integration: Integration) -> String {
        ManagedConfigBlock.render(accounts: accounts, integration: integration, credsGetPath: "/usr/local/bin/creds").text
    }

    // removeManagedBlock deletes only the matching block, leaving other lines intact.
    func testRemoveManagedBlockRemovesOnlyThatBlock() {
        let config = """
        [profile keep-me]
        region = us-east-1

        \(ManagedConfigBlock.beginMarker(integrationID: "int-1"))
        [profile alpha]
        region = us-east-2
        \(ManagedConfigBlock.endMarker(integrationID: "int-1"))
        """
        let result = ManagedConfigBlock.removeManagedBlock(integrationID: "int-1", from: config)
        XCTAssertTrue(result.contains("[profile keep-me]"))
        XCTAssertFalse(result.contains("[profile alpha]"))
        XCTAssertFalse(result.contains("credsd-app managed block (int-1)"))
    }

    // D-the shared INI header parser trims a trailing \r and an inline comment.
    func testINIHeaderTrimsCarriageReturnAndComment() {
        XCTAssertEqual(INIHeader.sectionName(from: "[profile foo]\r"), "profile foo")
        XCTAssertEqual(INIHeader.sectionName(from: "[sso-session  bar]  # note"), "sso-session bar")
        XCTAssertNil(INIHeader.sectionName(from: "not a header"))
    }

    // Twins: each account/role renders an operator profile and a read-only `-ro` profile.
    func testRenderWrapsTwinProfilesInMarkers() {
        let block = render(accounts, integration())
        XCTAssertTrue(block.contains(ManagedConfigBlock.beginMarker(integrationID: "int-1")))
        XCTAssertTrue(block.contains(ManagedConfigBlock.endMarker(integrationID: "int-1")))
        XCTAssertTrue(block.contains("[profile alpha-administratoraccess]"))
        XCTAssertTrue(block.contains("[profile alpha-administratoraccess-ro]"))
        XCTAssertTrue(block.contains("creds get --credential operator --account 123456789012 --role AdministratorAccess --format credential-process"))
        XCTAssertTrue(block.contains("creds get --credential agent --account 123456789012 --role AdministratorAccess --format credential-process"))
    }

    func testRenderSkipsInvalidAccountID() {
        let bad = [DiscoveredAccount(accountID: "12", accountName: "Bad", roles: ["ReadOnly"])]
        let rendered = ManagedConfigBlock.render(accounts: bad, integration: integration(), credsGetPath: "/usr/local/bin/creds")
        XCTAssertEqual(rendered.skipped, ["Bad / ReadOnly"])
        XCTAssertFalse(rendered.text.contains("[profile bad"))
    }

    func testMergePreservesLinesOutsideBlock() throws {
        let existing = """
        [profile hand-written]
        region = eu-west-1

        """
        let merged = try ManagedConfigBlock.merge(existingConfig: existing, newBlock: render(accounts, integration()), integrationID: "int-1")
        XCTAssertTrue(merged.contains("[profile hand-written]"))
        XCTAssertTrue(merged.contains("region = eu-west-1"))
        XCTAssertTrue(merged.contains("[profile alpha-administratoraccess]"))
    }

    func testMergeReplacesOnlyOwnBlock() throws {
        let integration = integration()
        let first = render(accounts, integration)
        let merged = try ManagedConfigBlock.merge(existingConfig: "[profile keep]\n", newBlock: first, integrationID: "int-1")

        let updatedAccounts = [DiscoveredAccount(accountID: "210987654321", accountName: "Beta", roles: ["ReadOnly"])]
        let second = render(updatedAccounts, integration)
        let remerged = try ManagedConfigBlock.merge(existingConfig: merged, newBlock: second, integrationID: "int-1")

        XCTAssertTrue(remerged.contains("[profile keep]"))
        XCTAssertTrue(remerged.contains("beta-readonly"))
        XCTAssertFalse(remerged.contains("alpha-administratoraccess"))
        XCTAssertEqual(remerged.components(separatedBy: ManagedConfigBlock.beginMarker(integrationID: "int-1")).count - 1, 1)
    }

    // malformed markers must abort the merge and never delete lines.
    func testMergeThrowsOnDuplicateBeginMarker() {
        let begin = ManagedConfigBlock.beginMarker(integrationID: "int-1")
        let end = ManagedConfigBlock.endMarker(integrationID: "int-1")
        let existing = "\(begin)\n[profile a]\n\(end)\n\(begin)\n[profile b]\n\(end)\n"
        XCTAssertThrowsError(try ManagedConfigBlock.merge(existingConfig: existing, newBlock: render(accounts, integration()), integrationID: "int-1")) {
            XCTAssertEqual($0 as? ManagedBlockError, .duplicateBeginMarker)
        }
    }

    func testMergeThrowsOnMissingEndMarker() {
        let begin = ManagedConfigBlock.beginMarker(integrationID: "int-1")
        let existing = "\(begin)\n[profile a]\n# no end marker here\n"
        XCTAssertThrowsError(try ManagedConfigBlock.merge(existingConfig: existing, newBlock: render(accounts, integration()), integrationID: "int-1")) {
            XCTAssertEqual($0 as? ManagedBlockError, .missingEndMarker)
        }
    }

    func testAssertNoSectionConflictThrowsOnDuplicateSsoSession() {
        let existing = "[sso-session corp]\nsso_region = us-east-1\n"
        let block = "[sso-session corp]\nsso_region = us-east-1\n"
        XCTAssertThrowsError(try ManagedConfigBlock.assertNoSectionConflict(newBlock: block, existingConfig: existing)) {
            XCTAssertEqual($0 as? ManagedBlockError, .sectionConflict(["sso-session corp"]))
        }
    }

    func testRenderSkipsProfileThatConflictsWithExistingSection() {
        let reserved: Set<String> = ["profile alpha-administratoraccess"]
        let rendered = ManagedConfigBlock.render(accounts: accounts, integration: integration(),
                                                 credsGetPath: "/usr/local/bin/creds", reservedSectionNames: reserved)
        XCTAssertFalse(rendered.text.contains("[profile alpha-administratoraccess]\n"))
        XCTAssertTrue(rendered.skipped.contains { $0.contains("alpha-administratoraccess already exists") })
        // The read-only twin has a distinct name, so it is still rendered.
        XCTAssertTrue(rendered.text.contains("[profile alpha-administratoraccess-ro]"))
    }

    // M-E: a section inside ANOTHER integration's credsd-app block is reserved, so re-refreshing this
    // integration can never produce a second block with the same `[profile]` section.
    func testReservedSectionNamesReserveOtherCredsdAppBlocksSoNoDuplicateIsProduced() {
        let otherBlock = """
        \(ManagedConfigBlock.beginMarker(integrationID: "int-2"))
        [profile alpha-administratoraccess]
        region = us-east-1
        \(ManagedConfigBlock.endMarker(integrationID: "int-2"))
        """
        let reserved = ManagedConfigBlock.reservedSectionNames(excludingIntegrationID: "int-1", in: otherBlock)
        XCTAssertTrue(reserved.contains("profile alpha-administratoraccess"))
        let rendered = ManagedConfigBlock.render(accounts: accounts, integration: integration(),
                                                 credsGetPath: "/usr/local/bin/creds", reservedSectionNames: reserved)
        XCTAssertFalse(rendered.text.contains("[profile alpha-administratoraccess]\n"))
        XCTAssertTrue(rendered.skipped.contains { $0.contains("already exists") })
    }

    // M-E: this integration's OWN block is excluded from the reserved set, so a re-refresh rebuilds it.
    func testReservedSectionNamesExcludeOwnBlock() {
        let ownBlock = """
        \(ManagedConfigBlock.beginMarker(integrationID: "int-1"))
        [profile alpha-administratoraccess]
        \(ManagedConfigBlock.endMarker(integrationID: "int-1"))
        """
        let reserved = ManagedConfigBlock.reservedSectionNames(excludingIntegrationID: "int-1", in: ownBlock)
        XCTAssertFalse(reserved.contains("profile alpha-administratoraccess"))
    }

    // an operator (Personal) profile whose plain slug would end in `-ro` gets `-op` instead, so
    // it can never be mistaken for a read-only (Agent) `-ro` twin.
    func testOperatorProfileGetsOpSuffixWhenPlainSlugEndsInRo() throws {
        var usedNames = Set<String>()
        let profiles = try ManagedProfileGenerator.profiles(
            accountID: "123456789012", accountName: "Alpha", role: "ro",
            integration: integration(), credsGetPath: "/usr/local/bin/creds", usedNames: &usedNames)
        XCTAssertEqual(profiles.first { $0.tier == .operator }?.name, "alpha-ro-op")
        XCTAssertEqual(profiles.first { $0.tier == .readOnly }?.name, "alpha-ro-ro")
    }

    // RemovalPlan removes this integration's profile block and leaves the outer hand-written lines
    // byte-identical. With no blocks present, hasBlocks is false.
    func testRemovalPlanRemovesTheBlockAndKeepsOuterLinesByteIdentical() {
        let integration = Integration(
            id: "int-1", displayName: "Test", defaultRegion: "us-east-2",
            readOnlyTier: CredentialTierConfig(credentialName: "agent"),
            operatorTier: CredentialTierConfig(credentialName: "operator"))
        let outer = "[profile keep-me]\nregion = eu-west-1\n"
        let config = try! ManagedConfigBlock.merge(
            existingConfig: outer, newBlock: render(accounts, integration), integrationID: "int-1")

        let plan = RemovalPlan.make(configText: config, integration: integration)
        XCTAssertTrue(plan.hasBlocks)
        XCTAssertEqual(plan.newConfig, outer, "removing the block leaves the outer lines byte-identical")

        let empty = RemovalPlan.make(configText: outer, integration: integration)
        XCTAssertFalse(empty.hasBlocks)
        XCTAssertEqual(empty.newConfig, outer, "with no blocks the config is untouched")
        XCTAssertTrue(empty.maskedDiff.contains("No credsd-app blocks to delete"))
    }

    // The launch migration removes the `sso-session-*` block earlier versions wrote, and only that.
    private func legacySessionBlock(_ name: String) -> String {
        [ManagedConfigBlock.beginMarker(integrationID: "sso-session-\(name)"),
         "[sso-session \(name)]",
         "sso_start_url = https://example.awsapps.com/start",
         "sso_region = us-east-1",
         ManagedConfigBlock.endMarker(integrationID: "sso-session-\(name)")].joined(separator: "\n")
    }

    func testLegacySsoSessionBlockIsRemovedAndOtherLinesAreKept() {
        let outer = "[profile keep-me]\nregion = eu-west-1\n"
        let config = outer + "\n" + legacySessionBlock("corp") + "\n"
        let cleaned = ManagedConfigBlock.removingLegacySsoSessionBlocks(from: config)
        XCTAssertNotNil(cleaned)
        XCTAssertFalse(cleaned?.contains("sso-session") ?? true)
        XCTAssertTrue(cleaned?.hasPrefix(outer) ?? false, "the hand-written lines are untouched")
    }

    func testLegacySsoSessionBlockIsKeptWhileAProfileStillReferencesIt() {
        for reference in ["sso_session = corp", "sso_session: corp", "SSO_SESSION=corp"] {
            let config = "[profile hand]\n\(reference)\n\n" + legacySessionBlock("corp") + "\n"
            XCTAssertNil(ManagedConfigBlock.removingLegacySsoSessionBlocks(from: config), reference)
        }
    }

    func testLegacySsoSessionRemovalLeavesHandWrittenSessionsAndUnmarkedConfigAlone() {
        XCTAssertNil(ManagedConfigBlock.removingLegacySsoSessionBlocks(from: "[sso-session corp]\nsso_region = us-east-1\n"),
                     "an unmarked sso-session is the user's and is never touched")
        XCTAssertNil(ManagedConfigBlock.removingLegacySsoSessionBlocks(from: "[profile a]\nregion = us-east-1\n"))
        let integrationBlock = render(accounts, integration())
        XCTAssertNil(ManagedConfigBlock.removingLegacySsoSessionBlocks(from: integrationBlock),
                     "the integration's own block is not an sso-session block")
    }

    func testLegacySsoSessionBlockIsKeptWhileAProfileStillUsesIt() {
        let config = legacySessionBlock("corp") + "\n\n[profile mine]\nsso_session = corp\nsso_account_id = 123456789012\n"
        XCTAssertNil(ManagedConfigBlock.removingLegacySsoSessionBlocks(from: config),
                     "removing it would break a profile that references the session")
        let both = legacySessionBlock("corp") + "\n\n" + legacySessionBlock("old")
            + "\n\n[profile mine]\nsso_session = corp\n"
        let cleaned = ManagedConfigBlock.removingLegacySsoSessionBlocks(from: both)
        XCTAssertTrue(cleaned?.contains("[sso-session corp]") ?? false)
        XCTAssertFalse(cleaned?.contains("[sso-session old]") ?? true, "an unreferenced one is still removed")
    }

    // render emits only the pairs creds will serve, and counts the rest (ROLE_NOT_ALLOWED).
    func testRenderDropsAndCountsPairsNotAllowedByCreds() {
        let allowList = CredsAllowList(pairsByCredential: [
            "operator": ["123456789012\tAdministratorAccess"],
            "agent": []
        ])
        let rendered = ManagedConfigBlock.render(accounts: accounts, integration: integration(),
                                                 credsGetPath: "/usr/local/bin/creds", allowList: allowList)
        XCTAssertTrue(rendered.text.contains("[profile alpha-administratoraccess]"), "operator pair is allowed")
        XCTAssertFalse(rendered.text.contains("[profile alpha-administratoraccess-ro]"), "agent pair is not allowed")
        XCTAssertEqual(rendered.notAllowedCount, 1)
    }

    // Remove on a config that is not valid UTF-8 refuses (refusedReason set) and changes
    // nothing — no decoded text, no diff, no removed block.
    func testRemovalPlanRefusesNonUTF8Config() {
        let invalid = Data([0x5B, 0x70, 0xFF, 0xFE, 0x0A])  // "[p" + lone 0xFF 0xFE + newline
        let plan = RemovalPlan.make(configData: invalid, integration: integration())
        XCTAssertNotNil(plan.refusedReason, "a non-UTF-8 config is refused")
        XCTAssertFalse(plan.hasBlocks)
        XCTAssertEqual(plan.newConfig, "", "nothing is produced for a refused plan")

        // A valid UTF-8 config with a managed block is still removed normally.
        let valid = Data("""
        # >>> credsd-app managed block (int-1) >>> DO NOT EDIT INSIDE
        [profile x]
        # <<< credsd-app managed block (int-1) <<<
        """.utf8)
        let ok = RemovalPlan.make(configData: valid, integration: integration())
        XCTAssertNil(ok.refusedReason)
        XCTAssertTrue(ok.hasBlocks)
    }

    // a credential whose allow-list is unknown has nothing written for it, and the count is
    // reported so the preview can say the profiles were skipped (not silently guessed).
    func testRenderWritesNothingForUnknownAllowList() {
        let allowList = CredsAllowList(pairsByCredential: ["operator": ["123456789012\tAdministratorAccess"]],
                                       unknownCredentials: ["agent"])
        let rendered = ManagedConfigBlock.render(accounts: accounts, integration: integration(),
                                                 credsGetPath: "/usr/local/bin/creds", allowList: allowList)
        XCTAssertTrue(rendered.text.contains("[profile alpha-administratoraccess]"), "known operator pair is written")
        XCTAssertFalse(rendered.text.contains("alpha-administratoraccess-ro"), "unknown agent pair is not written")
        XCTAssertEqual(rendered.unknownAllowListCount, 1)
        XCTAssertEqual(rendered.notAllowedCount, 0)
    }

    // the integration block never renders a `[default]` — `[default]` ownership moved to the
    // ActiveDefault engine (covered by ActiveDefaultTests). Here we only assert the block has none.
    func testRenderNeverWritesManagedDefault() {
        let text = ManagedConfigBlock.render(accounts: accounts, integration: integration(),
                                             credsGetPath: "/usr/local/bin/creds").text
        XCTAssertFalse(text.contains("[default]"), "the integration block must not contain a [default]")
    }

    // a per-row override renames the profile and sets its region in the rendered block.
    func testRenderAppliesPerRowNameAndRegionOverride() {
        var withOverride = integration()
        let key = Integration.profileOverrideKey(accountID: "123456789012", roleName: "AdministratorAccess", tier: .operator)
        withOverride.profileOverrides[key] = ProfileOverride(profileName: "my-admin", region: "eu-west-1")
        let text = ManagedConfigBlock.render(accounts: accounts, integration: withOverride,
                                             credsGetPath: "/usr/local/bin/creds").text
        XCTAssertTrue(text.contains("[profile my-admin]"), "override name is used")
        XCTAssertTrue(text.contains("region = eu-west-1"), "override region is used")
        XCTAssertFalse(text.contains("[profile alpha-administratoraccess]"), "generated name is replaced")
    }

    // A malformed stored override can never inject config text: it is ignored and the default is used.
    func testRenderIgnoresInvalidStoredOverrideName() {
        var withOverride = integration()
        let key = Integration.profileOverrideKey(accountID: "123456789012", roleName: "AdministratorAccess", tier: .operator)
        withOverride.profileOverrides[key] = ProfileOverride(profileName: "bad name\n[inject]", region: nil)
        let text = ManagedConfigBlock.render(accounts: accounts, integration: withOverride,
                                             credsGetPath: "/usr/local/bin/creds").text
        XCTAssertFalse(text.contains("[inject]"), "an invalid override cannot inject a section")
        XCTAssertTrue(text.contains("[profile alpha-administratoraccess]"), "falls back to the generated name")
    }
}
