import XCTest
@testable import CredsdAppCore

/// the `[default]` ownership engine behind click-to-activate. Pure text transforms, so
/// takeover, activate, deactivate and give-back are all unit-tested here.
final class ActiveDefaultTests: XCTestCase {
    /// The bare credential_process VALUE (no `credential_process = ` key — `activate` adds the key).
    /// It must be the exact canonical `creds get …` form (absolute path, 12-digit account), since this
    /// test now proves the value round-trips through `CredentialProcessLine.build` before writing it.
    private let credValue = "/usr/local/bin/creds get --credential agent --account 123456789012 --role Admin --format credential-process"

    private func parse(_ text: String) -> [AWSProfile] { AWSConfigParser.parse(text) }

    // MARK: Takeover

    func testTakeoverMovesUserDefaultIntoManagedBlockEmptyOfCredentials() {
        let config = """
        [default]
        region = eu-west-1
        output = json

        [profile keep]
        region = us-east-1
        """
        guard case .success(let plan) = ActiveDefault.takeoverPlan(configText: config) else {
            return XCTFail("takeover should succeed")
        }
        XCTAssertTrue(ActiveDefault.isOwned(configText: plan.newConfigText))
        XCTAssertNil(ActiveDefault.activeProfileName(in: plan.newConfigText), "nothing active right after takeover")
        XCTAssertEqual(plan.takeover.preservedRegion, "eu-west-1")
        XCTAssertEqual(plan.takeover.preservedOutput, "json")
        XCTAssertTrue(plan.takeover.originalDefaultSection.contains("region = eu-west-1"))

        // The managed [default] carries only region/output, no credential_process.
        let def = parse(plan.newConfigText).first { $0.name == "default" }
        XCTAssertNotNil(def)
        XCTAssertNil(def?.credentialName, "deactivated default must have no credentials")
        XCTAssertEqual(def?.region, "eu-west-1")
        // The user's other section survives untouched.
        XCTAssertNotNil(parse(plan.newConfigText).first { $0.name == "keep" })
        XCTAssertFalse(plan.diff.isEmpty)
    }

    func testTakeoverWithNoExistingDefault() {
        let config = "[profile foo]\nregion = us-east-1\n"
        guard case .success(let plan) = ActiveDefault.takeoverPlan(configText: config) else {
            return XCTFail("takeover should succeed")
        }
        XCTAssertTrue(ActiveDefault.isOwned(configText: plan.newConfigText))
        XCTAssertEqual(plan.takeover.originalDefaultSection, "")
        XCTAssertNil(plan.takeover.preservedRegion)
        XCTAssertNotNil(parse(plan.newConfigText).first { $0.name == "foo" })
    }

    // a hand-written [default] that holds static AWS keys must NOT be taken over, so the keys are
    // never moved into the managed block.
    func testTakeoverRefusesWhenDefaultHasStaticKeys() {
        let config = """
        [default]
        aws_access_key_id = AKIAEXAMPLE
        aws_secret_access_key = secret
        region = eu-west-1
        """
        XCTAssertEqual(ActiveDefault.takeoverPlan(configText: config), .failure(.defaultHasStaticKeys))
    }

    func testTakeoverRefusesWhenAlreadyOwned() {
        let config = "[default]\nregion = eu-west-1\n"
        guard case .success(let plan) = ActiveDefault.takeoverPlan(configText: config) else {
            return XCTFail("first takeover should succeed")
        }
        XCTAssertEqual(ActiveDefault.takeoverPlan(configText: plan.newConfigText), .failure(.alreadyOwned))
    }

    // MARK: Activate / deactivate

    func testActivateWritesParseableCredentialProcessWithKeyAndProfileRegion() throws {
        let plan = try ActiveDefault.takeoverPlan(configText: "[default]\nregion = eu-west-1\noutput = json\n").get()
        let activated = try ActiveDefault.activate(configText: plan.newConfigText, profileName: "acme-admin",
                                                   credentialProcessValue: credValue, region: "us-east-1",
                                                   takeover: plan.takeover)
        // The written line carries the key, and the whole config parses (the field bug would fail here).
        XCTAssertTrue(activated.contains("credential_process = \(credValue)"))
        XCTAssertTrue(AWSConfigValidator.isValid(activated), "activate must produce a parseable config")
        XCTAssertEqual(ActiveDefault.activeProfileName(in: activated), "acme-admin")
        let def = parse(activated).first { $0.name == "default" }
        XCTAssertEqual(def?.credentialName, "agent")
        XCTAssertEqual(def?.region, "us-east-1", "active uses the profile's region")
        XCTAssertTrue(activated.contains("output = json"), "output preserved while active")
    }

    func testActivateFallsBackToPreservedRegionWhenProfileHasNone() throws {
        let plan = try ActiveDefault.takeoverPlan(configText: "[default]\nregion = eu-west-1\n").get()
        let activated = try ActiveDefault.activate(configText: plan.newConfigText, profileName: "p",
                                                   credentialProcessValue: credValue, region: nil, takeover: plan.takeover)
        XCTAssertEqual(parse(activated).first { $0.name == "default" }?.region, "eu-west-1")
    }

    func testDeactivateRestoresPreservedRegionAndClearsCredentials() throws {
        let plan = try ActiveDefault.takeoverPlan(configText: "[default]\nregion = eu-west-1\noutput = json\n").get()
        let activated = try ActiveDefault.activate(configText: plan.newConfigText, profileName: "p",
                                                   credentialProcessValue: credValue, region: "us-east-1",
                                                   takeover: plan.takeover)
        let deactivated = try ActiveDefault.deactivate(configText: activated, takeover: plan.takeover)
        XCTAssertNil(ActiveDefault.activeProfileName(in: deactivated))
        XCTAssertTrue(AWSConfigValidator.isValid(deactivated))
        let def = parse(deactivated).first { $0.name == "default" }
        XCTAssertNil(def?.credentialName)
        XCTAssertEqual(def?.region, "eu-west-1", "deactivate restores the user's region, not the active one")
    }

    // a damaged block (its end marker gone) cannot be rewritten. Deactivate must say so, not hand the
    // text back unchanged: that write "succeeds", the app says Deactivated, and [default] still serves.
    func testDeactivateThrowsWhenTheBlockCannotBeRewritten() throws {
        let plan = try ActiveDefault.takeoverPlan(configText: "[default]\nregion = eu-west-1\n").get()
        let activated = try ActiveDefault.activate(configText: plan.newConfigText, profileName: "p",
                                                   credentialProcessValue: credValue, region: nil, takeover: plan.takeover)
        let damaged = activated.components(separatedBy: "\n")
            .filter { $0.trimmingCharacters(in: .whitespaces) != ActiveDefault.endMarker() }
            .joined(separator: "\n")
        XCTAssertNotNil(ActiveDefault.activeProfileName(in: damaged))
        XCTAssertThrowsError(try ActiveDefault.deactivate(configText: damaged, takeover: plan.takeover))
    }

    /// Round-trip the real sequence that broke in the field: activate, deactivate, activate again —
    /// every intermediate config must parse and leave exactly one [default].
    func testRoundTripActivateDeactivateActivateStaysParseable() throws {
        let plan = try ActiveDefault.takeoverPlan(configText: "[default]\nregion = eu-west-1\noutput = json\n").get()
        let first = try ActiveDefault.activate(configText: plan.newConfigText, profileName: "a",
                                               credentialProcessValue: credValue, region: "us-east-1", takeover: plan.takeover)
        XCTAssertTrue(AWSConfigValidator.isValid(first))
        let off = try ActiveDefault.deactivate(configText: first, takeover: plan.takeover)
        XCTAssertTrue(AWSConfigValidator.isValid(off))
        XCTAssertNil(ActiveDefault.activeProfileName(in: off))
        let again = try ActiveDefault.activate(configText: off, profileName: "b",
                                               credentialProcessValue: "/usr/local/bin/creds get --credential op --account 123456789012 --role Admin --format credential-process",
                                               region: "ap-south-1", takeover: plan.takeover)
        XCTAssertTrue(AWSConfigValidator.isValid(again))
        XCTAssertEqual(ActiveDefault.activeProfileName(in: again), "b")
        XCTAssertEqual(parse(again).filter { $0.name == "default" }.count, 1, "never two [default] sections")
    }

    func testActivateRejectsNotOwned() {
        let config = "[default]\nregion = eu-west-1\n"
        XCTAssertThrowsError(try ActiveDefault.activate(configText: config, profileName: "p",
                                                        credentialProcessValue: credValue, region: "us-east-1",
                                                        takeover: DefaultTakeover(originalDefaultSection: ""))) { error in
            XCTAssertEqual(error as? ActiveDefault.ActivationError, .notOwned)
        }
    }

    func testActivatedBlockRejectsEmptyNewlineAndAlreadyKeyedValues() {
        XCTAssertThrowsError(try ActiveDefault.activatedBlock(profileName: "p", credentialProcessValue: "  ",
                                                              region: nil, output: nil)) { error in
            XCTAssertEqual(error as? ActiveDefault.ActivationError, .emptyCredentialProcess)
        }
        XCTAssertThrowsError(try ActiveDefault.activatedBlock(profileName: "p", credentialProcessValue: "creds get\nregion = x",
                                                              region: nil, output: nil)) { error in
            XCTAssertEqual(error as? ActiveDefault.ActivationError, .credentialProcessContainsNewline)
        }
        XCTAssertThrowsError(try ActiveDefault.activatedBlock(profileName: "p",
                                                              credentialProcessValue: "credential_process = creds get --credential x",
                                                              region: nil, output: nil)) { error in
            XCTAssertEqual(error as? ActiveDefault.ActivationError, .credentialProcessAlreadyHasKey)
        }
    }

    // the activated block refuses a value that is not the exact canonical `creds get …` form.
    func testActivatedBlockRejectsNonCanonicalValues() {
        let base = "/usr/local/bin/creds get --credential agent --account 123456789012 --role Admin --format credential-process"
        // A carriage return hidden in the value.
        XCTAssertThrowsError(try ActiveDefault.activatedBlock(profileName: "p",
            credentialProcessValue: base + "\r", region: nil, output: nil))
        // A repeated --credential.
        XCTAssertThrowsError(try ActiveDefault.activatedBlock(profileName: "p",
            credentialProcessValue: "/usr/local/bin/creds get --credential agent --credential operator --format credential-process",
            region: nil, output: nil))
        // An injected extra token (does not round-trip through build).
        XCTAssertThrowsError(try ActiveDefault.activatedBlock(profileName: "p",
            credentialProcessValue: base + " ; rm -rf /", region: nil, output: nil))
        // A relative creds path.
        XCTAssertThrowsError(try ActiveDefault.activatedBlock(profileName: "p",
            credentialProcessValue: "creds get --credential agent --format credential-process", region: nil, output: nil))
    }

    // a supplied region that is not a well-formed AWS region is refused.
    func testActivatedBlockRejectsInvalidRegion() {
        let value = "/usr/local/bin/creds get --credential agent --format credential-process"
        XCTAssertThrowsError(try ActiveDefault.activatedBlock(profileName: "p",
            credentialProcessValue: value, region: "not a region", output: nil)) { error in
            XCTAssertEqual(error as? ActiveDefault.ActivationError, .invalidRegion("not a region"))
        }
        // A valid canonical value with a good region still succeeds.
        XCTAssertNoThrow(try ActiveDefault.activatedBlock(profileName: "p",
            credentialProcessValue: value, region: "us-east-1", output: nil))
    }

    // MARK: Launch repair

    func testRepairRewritesAnInvalidManagedBlockDeactivated() throws {
        // The exact field breakage: a bare command line inside the managed [default], no key.
        let broken = """
        # >>> credsd-app managed block (active-default) >>> DO NOT EDIT INSIDE
        # active: dev-admin
        [default]
        /usr/local/bin/creds get --credential op --account 111 --role Admin --format credential-process
        region = us-east-1
        # <<< credsd-app managed block (active-default) <<<
        """
        XCTAssertFalse(AWSConfigValidator.isValid(broken))
        let takeover = DefaultTakeover(originalDefaultSection: "", preservedRegion: "eu-west-1", preservedOutput: "json")
        let repaired = try XCTUnwrap(ActiveDefault.repairedConfigIfInvalid(configText: broken, takeover: takeover))
        XCTAssertTrue(AWSConfigValidator.isValid(repaired), "repaired config must parse")
        XCTAssertNil(ActiveDefault.activeProfileName(in: repaired), "repair leaves nothing active")
        XCTAssertEqual(parse(repaired).first { $0.name == "default" }?.region, "eu-west-1")
    }

    func testRepairIsNilWhenConfigAlreadyParsesOrNotOwned() throws {
        let plan = try ActiveDefault.takeoverPlan(configText: "[default]\nregion = eu-west-1\n").get()
        XCTAssertNil(ActiveDefault.repairedConfigIfInvalid(configText: plan.newConfigText, takeover: plan.takeover),
                     "a valid owned config needs no repair")
        XCTAssertNil(ActiveDefault.repairedConfigIfInvalid(configText: "[default]\nbroken line\n",
                                                           takeover: DefaultTakeover(originalDefaultSection: "")),
                     "not owned by credsd-app: do not touch it")
    }

    // MARK: Copy the profile's own credential_process

    func testCredentialProcessValueCopiesTheProfilesVerbatimValue() {
        let config = """
        [profile work]
        credential_process = /usr/local/bin/creds get --credential op --account 111 --role Admin --format credential-process
        region = us-east-1
        """
        XCTAssertEqual(AWSConfigParser.credentialProcessValue(forProfile: "work", in: config),
                       "/usr/local/bin/creds get --credential op --account 111 --role Admin --format credential-process")
        XCTAssertNil(AWSConfigParser.credentialProcessValue(forProfile: "missing", in: config))
        XCTAssertNil(AWSConfigParser.credentialProcessValue(forProfile: "work",
                                                            in: "[profile work]\nregion = us-east-1\n"),
                     "a profile with no credential_process yields nil")
    }

    // MARK: Give back

    func testGiveBackRestoresOriginalDefaultVerbatim() throws {
        let config = """
        [default]
        region = eu-west-1
        output = json

        [profile keep]
        region = us-east-1
        """
        let plan = try ActiveDefault.takeoverPlan(configText: config).get()
        let activated = try ActiveDefault.activate(configText: plan.newConfigText, profileName: "p",
                                                   credentialProcessValue: credValue, region: "us-east-1", takeover: plan.takeover)
        let restored = ActiveDefault.giveBack(configText: activated, takeover: plan.takeover)
        XCTAssertFalse(ActiveDefault.isOwned(configText: restored))
        let def = parse(restored).first { $0.name == "default" }
        XCTAssertNil(def?.credentialName, "restored default has no credentials")
        XCTAssertEqual(def?.region, "eu-west-1")
        XCTAssertNotNil(parse(restored).first { $0.name == "keep" })
    }

    // a bare "[default]" appearing only in a comment must NOT be mistaken for a real default
    // section, so give-back still restores the user's original default.
    func testGiveBackRestoresWhenDefaultAppearsOnlyInAComment() throws {
        let config = """
        # the user mentions [default] in a note here
        [default]
        region = eu-west-1

        [profile keep]
        region = us-east-1
        """
        let plan = try ActiveDefault.takeoverPlan(configText: config).get()
        let restored = ActiveDefault.giveBack(configText: plan.newConfigText, takeover: plan.takeover)
        XCTAssertFalse(ActiveDefault.isOwned(configText: restored))
        XCTAssertEqual(parse(restored).first { $0.name == "default" }?.region, "eu-west-1",
                       "the real [default] section is restored, not fooled by the comment")
    }

    // the activated block records the tier, so expiry can deactivate by tier even when the
    // active profile is not in the discovered row list.
    func testActivatedBlockRecordsTier() throws {
        let plan = try ActiveDefault.takeoverPlan(configText: "[default]\nregion = eu-west-1\n").get()
        let activated = try ActiveDefault.activate(configText: plan.newConfigText, profileName: "acme-admin",
                                                   credentialProcessValue: credValue, region: "us-east-1",
                                                   takeover: plan.takeover, tier: .operator)
        XCTAssertEqual(ActiveDefault.activeTier(in: activated), .operator)
        XCTAssertEqual(ActiveDefault.activeProfileName(in: activated), "acme-admin")
        // A block written without a tier (older build / Agent omitted) reads back nil, not a crash.
        let noTier = try ActiveDefault.activate(configText: plan.newConfigText, profileName: "p",
                                                credentialProcessValue: credValue, region: nil, takeover: plan.takeover)
        XCTAssertNil(ActiveDefault.activeTier(in: noTier))
    }

    // takeover lists every profile that sources from [default], so the confirm sheet can warn.
    func testTakeoverListsProfilesSourcingDefault() {
        let config = """
        [default]
        region = eu-west-1

        [profile dev]
        source_profile = default
        role_arn = arn:aws:iam::123456789012:role/Dev

        [profile other]
        source_profile = base
        """
        guard case .success(let plan) = ActiveDefault.takeoverPlan(configText: config) else {
            return XCTFail("takeover should succeed")
        }
        XCTAssertEqual(plan.profilesSourcingDefault, ["dev"])
    }

    // a `# active:` or `# tier:` comment the user wrote OUTSIDE the managed block must never be
    // read as an active profile/tier — the markers are honoured only between the block's begin/end.
    func testActiveMarkersAreReadOnlyInsideTheManagedBlock() throws {
        let plan = try ActiveDefault.takeoverPlan(configText: "[default]\nregion = eu-west-1\n").get()
        // The managed block is present but deactivated (nothing active).
        XCTAssertNil(ActiveDefault.activeProfileName(in: plan.newConfigText))
        // A forged comment ABOVE the managed block must not fake an active profile or tier.
        let forged = "# active: spoofed\n# tier: operator\n" + plan.newConfigText
        XCTAssertNil(ActiveDefault.activeProfileName(in: forged),
                     "a # active: comment outside the managed block must be ignored")
        XCTAssertNil(ActiveDefault.activeTier(in: forged),
                     "a # tier: comment outside the managed block must be ignored")
    }

    // when the managed block is already gone but the file has no real [default], the saved
    // original is restored from the takeover record rather than silently dropped.
    func testRestoreOriginalDefaultIfMissingBringsBackSavedDefault() {
        let takeover = DefaultTakeover(originalDefaultSection: "[default]\nregion = eu-west-1",
                                       preservedRegion: "eu-west-1", preservedOutput: nil)
        let text = "[profile keep]\nregion = us-east-1\n"
        let restored = try! XCTUnwrap(ActiveDefault.restoreOriginalDefaultIfMissing(configText: text, takeover: takeover))
        XCTAssertEqual(parse(restored).first { $0.name == "default" }?.region, "eu-west-1")
        XCTAssertNotNil(parse(restored).first { $0.name == "keep" })
    }

    func testRestoreOriginalDefaultIsNilWhenRealDefaultExistsOrNoRecord() {
        let takeover = DefaultTakeover(originalDefaultSection: "[default]\nregion = eu-west-1")
        XCTAssertNil(ActiveDefault.restoreOriginalDefaultIfMissing(configText: "[default]\nregion = us-east-1\n",
                                                                   takeover: takeover),
                     "a real [default] already present must not be duplicated")
        XCTAssertNil(ActiveDefault.restoreOriginalDefaultIfMissing(configText: "[profile a]\nregion = x\n",
                                                                   takeover: DefaultTakeover(originalDefaultSection: "")),
                     "no saved original means nothing to restore")
    }

    func testGiveBackWithNoOriginalJustRemovesBlock() {
        let plan = try! ActiveDefault.takeoverPlan(configText: "[profile foo]\nregion = us-east-1\n").get()
        let restored = ActiveDefault.giveBack(configText: plan.newConfigText, takeover: plan.takeover)
        XCTAssertFalse(ActiveDefault.isOwned(configText: restored))
        XCTAssertNil(parse(restored).first { $0.name == "default" })
    }

    // MARK: Credentials-file refusal

    func testCredentialsFileWithStaticDefaultBlocksActivation() {
        let creds = "[default]\naws_access_key_id = AKIAEXAMPLE\naws_secret_access_key = secret\n"
        XCTAssertTrue(ActiveDefault.credentialsFileBlocksActivation(credentialsText: creds))
    }

    func testCredentialsFileWithoutStaticDefaultDoesNotBlock() {
        XCTAssertFalse(ActiveDefault.credentialsFileBlocksActivation(credentialsText: "[default]\nregion = eu-west-1\n"))
        XCTAssertFalse(ActiveDefault.credentialsFileBlocksActivation(credentialsText: "[other]\naws_access_key_id = x\n"))
        XCTAssertFalse(ActiveDefault.credentialsFileBlocksActivation(credentialsText: ""))
    }
}
