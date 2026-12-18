import XCTest
@testable import CredsdAppCore

final class ConfigAndRoleRefreshTests: XCTestCase {
    private func tempDir() -> URL { makeTempDir() }

    private func integration() -> Integration {
        Integration(
            displayName: "Org",
            defaultRegion: "us-east-1",
            agentTier: CredentialTierConfig(credentialName: "agent"),
            operatorTier: CredentialTierConfig(credentialName: "operator")
        )
    }

    func testSafeWriteRefusesCredentialsFile() {
        let url = tempDir().appendingPathComponent("credentials")
        XCTAssertThrowsError(try AWSConfigFile.safeWrite(newContents: "x", to: url)) {
            XCTAssertEqual($0 as? AWSConfigFile.WriteError, .refusedCredentialsFile)
        }
    }

    func testSafeWriteBacksUpAndWrites() throws {
        let url = tempDir().appendingPathComponent("config")
        try "[default]\n# old 123456789012\n".write(to: url, atomically: true, encoding: .utf8)
        let newContents = "[default]\noutput = json\n"
        let outcome = try AWSConfigFile.safeWrite(newContents: newContents, to: url)
        XCTAssertNotNil(outcome.backupPath)
        XCTAssertTrue(outcome.diff.contains("<acct>"))
        XCTAssertFalse(outcome.diff.contains("123456789012"))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), newContents)
    }

    // safeWrite is the ONE atomic validating writer for ~/.aws/config: it runs AWSConfigValidator
    // first and refuses a block the AWS CLI could not parse — WITHOUT writing or backing up — so an
    // unparseable config can never reach the file through any caller.
    func testValidatingWriterRefusesUnparseableConfigAndLeavesFileUntouched() throws {
        let url = tempDir().appendingPathComponent("config")
        try "[default]\nregion = eu-west-1\n".write(to: url, atomically: true, encoding: .utf8)
        // A key = value line before any [section] is exactly what botocore rejects.
        let invalid = "region = eu-west-1\n[default]\noutput = json\n"
        XCTAssertThrowsError(try AWSConfigFile.safeWrite(newContents: invalid, to: url)) {
            guard case AWSConfigFile.WriteError.invalidConfig = $0 else {
                return XCTFail("expected invalidConfig, got \($0)")
            }
        }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "[default]\nregion = eu-west-1\n",
                       "a rejected write must not change the file")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path + ".bak-" + AWSConfigFile.dayStamp(Date())),
                       "a rejected write must not create a backup")
    }

    func testSafeWriteKeepsExistingFileMode() throws {
        let url = tempDir().appendingPathComponent("config")
        try "[default]\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        try AWSConfigFile.safeWrite(newContents: "[default]\noutput = json\n", to: url)
        let mode = (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(mode, 0o644, "an existing file's mode must be preserved")
    }

    // re-read at apply time and abort if the file changed since the preview hash was taken.
    func testSafeWriteAbortsWhenFileChangedSincePreview() throws {
        let url = tempDir().appendingPathComponent("config")
        try "[default]\nregion = us-east-1\n".write(to: url, atomically: true, encoding: .utf8)
        let hash = AWSConfigFile.contentHash(of: try Data(contentsOf: url))
        let edited = "[profile other]\nregion = eu-west-1\n"
        try edited.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try AWSConfigFile.safeWrite(newContents: "[default]\noutput = json\n", to: url, expectedHash: hash)) {
            XCTAssertEqual($0 as? AWSConfigFile.WriteError, .changedSincePreview)
        }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), edited, "nothing is written when the file changed")
    }

    // a config that exists but cannot be read is an error, never an empty file: treating it as empty
    // would let a write replace the whole file with only the managed block (the day's backup already
    // exists, so nothing else stops it). A missing file is still empty.
    func testUnreadableConfigIsNeverTreatedAsEmpty() throws {
        let dir = tempDir()
        XCTAssertEqual(try AWSConfigFile.readIfPresent(dir.appendingPathComponent("missing")), Data())

        let url = dir.appendingPathComponent("config")
        let original = "[profile keep]\nregion = eu-west-1\n"
        try original.write(to: url, atomically: true, encoding: .utf8)
        try "".write(to: dir.appendingPathComponent("config.bak-\(AWSConfigFile.dayStamp(Date()))"),
                     atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        // root reads a 0o000 file anyway (the Linux CI container runs as root), so there is no
        // unreadable file to test with there
        try XCTSkipIf(getuid() == 0, "running as root: a 0o000 file is still readable")

        XCTAssertThrowsError(try AWSConfigFile.readIfPresent(url))
        XCTAssertThrowsError(try AWSConfigFile.safeWrite(newContents: "[default]\noutput = json\n", to: url,
                                                         expectedHash: AWSConfigFile.contentHash(of: Data())))
        let coordinator = RoleRefreshCoordinator(
            discovery: FixedDiscovery(accounts: [DiscoveredAccount(accountID: "111111111111", accountName: "Alpha", roles: ["Admin"])]),
            credsGetPath: executableStub(), configURL: url, loadAllowList: { _ in CredsAllowList(pairsByCredential: [:]) })
        XCTAssertThrowsError(try coordinator.prepare(integration: integration()))

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), original, "nothing was written")
    }

    /// A real executable file, so `RoleRefreshCoordinator.prepare` accepts the creds path in tests.
    private func executableStub(named name: String = "creds") -> String {
        writeExecutableScript(named: name)
    }

    // changedFieldNames reports which top-level settings differ, by name only, for the save log.
    func testChangedFieldNamesReportsOnlyDifferingFields() {
        let base = AppConfig(saveDiagnosticLog: false)
        XCTAssertEqual(base.changedFieldNames(from: base), [], "no changes → no field names")
        var changed = base
        changed.saveDiagnosticLog = true
        changed.credsBinaryPath = "/opt/homebrew/bin/creds"
        XCTAssertEqual(changed.changedFieldNames(from: base), ["credsBinaryPath", "saveDiagnosticLog"])
    }

    func testConfigRoundTrip() throws {
        let config = AppConfig(integration: integration(), saveDiagnosticLog: true)
        let url = tempDir().appendingPathComponent("config.json")
        try AppConfigStore.save(config, to: url)
        let loaded = try AppConfigStore.load(from: url)
        XCTAssertEqual(loaded.config.integration?.displayName, config.integration?.displayName)
        XCTAssertTrue(loaded.config.saveDiagnosticLog)
        XCTAssertTrue(loaded.dropped.isEmpty)
    }

    // a hand-edited invalid integration is dropped on load and reported, never used raw.
    func testLoadDropsInvalidIntegration() throws {
        let url = tempDir().appendingPathComponent("config.json")
        let json = #"{"integration":{"id":"bad","displayName":"Broken","startURL":"not-a-url","ssoRegion":"","defaultRegion":""}}"#
        try json.write(to: url, atomically: true, encoding: .utf8)
        let loaded = try AppConfigStore.load(from: url)
        XCTAssertNil(loaded.config.integration)
        XCTAssertEqual(loaded.dropped, ["Broken"])
    }

    // an old `newTerminalProfile` key in a stored integration is simply ignored on decode
    // (the field and the new-terminal flow were removed); decoding must not fail.
    func testDecoderIgnoresLegacyNewTerminalProfileKey() throws {
        let json = """
        {"id":"int","displayName":"Org","startURL":"https://example.awsapps.com/start",\
        "ssoRegion":"us-east-1","defaultRegion":"us-east-1",\
        "newTerminalProfile":{"accountID":"123456789012","roleName":"AdministratorAccess","tier":"read-only"}}
        """
        let integration = try JSONDecoder().decode(Integration.self, from: Data(json.utf8))
        XCTAssertEqual(integration.displayName, "Org", "a legacy key is ignored and the rest decodes")
    }

    // A config saved before the SSO fields were removed may have an empty default region (it was
    // filled from the SSO region on save): the stored SSO region seeds it, so no profile renders
    // with an empty region and the integration is kept. A stored default region always wins.
    func testStoredSsoRegionSeedsAnEmptyDefaultRegion() throws {
        let seeded = #"{"id":"int","displayName":"Org","ssoRegion":"eu-west-1","defaultRegion":"","readOnlyTier":{"credentialName":"agent"}}"#
        XCTAssertEqual(try JSONDecoder().decode(Integration.self, from: Data(seeded.utf8)).defaultRegion, "eu-west-1")
        let kept = #"{"id":"int","displayName":"Org","ssoRegion":"eu-west-1","defaultRegion":"us-west-2"}"#
        XCTAssertEqual(try JSONDecoder().decode(Integration.self, from: Data(kept.utf8)).defaultRegion, "us-west-2")

        let url = tempDir().appendingPathComponent("config.json")
        try #"{"integration":\#(seeded)}"#.write(to: url, atomically: true, encoding: .utf8)
        let loaded = try AppConfigStore.load(from: url)
        XCTAssertEqual(loaded.config.integration?.defaultRegion, "eu-west-1")
        XCTAssertTrue(loaded.dropped.isEmpty)
    }

    // config.json keeps the Agent tier under "readOnlyTier" (what every saved config holds and what
    // install-check.sh expects), whatever the Swift property is called.
    func testAgentTierIsStoredUnderItsOriginalKey() throws {
        let json = #"{"id":"int","displayName":"Org","defaultRegion":"eu-west-1","readOnlyTier":{"credentialName":"agent"}}"#
        let integration = try JSONDecoder().decode(Integration.self, from: Data(json.utf8))
        XCTAssertEqual(integration.credentialName(for: CredentialTier(rawValue: "read-only")!), "agent")
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(integration)) as? [String: Any]
        XCTAssertNotNil(encoded?["readOnlyTier"])
        XCTAssertEqual(Set(encoded?.keys.map { $0 } ?? []),
                       ["id", "displayName", "defaultRegion", "readOnlyTier", "operatorTier", "productionAccountIDs",
                        "accountNames", "profileOverrides"])
    }

    // a world-writable config.json is refused rather than trusted.
    func testLoadRefusesWorldWritableConfig() throws {
        let url = tempDir().appendingPathComponent("config.json")
        try #"{}"#.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: url.path)
        XCTAssertThrowsError(try AppConfigStore.load(from: url)) {
            XCTAssertEqual($0 as? FileSafety.FileError, .groupOrWorldWritable("config.json"))
        }
    }

    // when load drops an invalid integration, the raw config is backed up first.
    func testLoadBacksUpRawConfigBeforeDropping() throws {
        let dir = tempDir()
        let url = dir.appendingPathComponent("config.json")
        let raw = #"{"integration":{"id":"bad","displayName":"Broken","startURL":"not-a-url","ssoRegion":"","defaultRegion":""}}"#
        try raw.write(to: url, atomically: true, encoding: .utf8)
        _ = try AppConfigStore.load(from: url)
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("config.json.bak-") }
        XCTAssertEqual(backups.count, 1, "exactly one backup is made")
        let backupText = try String(contentsOf: dir.appendingPathComponent(backups[0]), encoding: .utf8)
        XCTAssertEqual(backupText, raw, "the backup holds the raw, undropped config")
    }

    // with .notWorseThan, a write that only rewrites the managed block must succeed even when the
    // user's config already has an unrelated parse error — but a write that NEWLY breaks a valid file
    // is still refused.
    func testNotWorseThanValidationToleratesPreexistingErrorsOnly() throws {
        let url = tempDir().appendingPathComponent("config")
        // The on-disk file is already invalid (a key before any [section]).
        let preexistingInvalid = "stray = line\n[default]\nregion = eu-west-1\n"
        try preexistingInvalid.write(to: url, atomically: true, encoding: .utf8)
        // A still-invalid new text (same pre-existing stray line) is accepted under .notWorseThan.
        let stillInvalid = "stray = line\n[default]\noutput = json\n"
        XCTAssertNoThrow(try AWSConfigFile.safeWrite(newContents: stillInvalid, to: url,
                                                     validation: .notWorseThan(previous: preexistingInvalid)))
        // But if the previous text was VALID, newly breaking it is refused even under .notWorseThan.
        let valid = "[default]\nregion = eu-west-1\n"
        try valid.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try AWSConfigFile.safeWrite(newContents: "oops = before section\n[default]\n", to: url,
                                                         validation: .notWorseThan(previous: valid))) {
            guard case AWSConfigFile.WriteError.invalidConfig = $0 else { return XCTFail("expected invalidConfig") }
        }
    }

    // dated backups do not accumulate forever — only the newest `backupsToKeep` are kept.
    func testOldBackupsArePrunedToTheLimit() throws {
        let dir = tempDir()
        let url = dir.appendingPathComponent("config")
        try "[default]\nregion = us-east-1\n".write(to: url, atomically: true, encoding: .utf8)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let start = DateComponents(calendar: calendar, year: 2026, month: 1, day: 1).date!
        // Back up on ten consecutive days; each day produces one dated backup.
        for day in 0..<10 {
            let date = calendar.date(byAdding: .day, value: day, to: start)!
            try AWSConfigFile.backUpOncePerDay(url, now: date)
        }
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix("config.bak-") }.sorted()
        XCTAssertEqual(backups.count, AWSConfigFile.backupsToKeep, "only the newest backups are kept")
        // The surviving backups are the most recent ones; the oldest days are gone.
        XCTAssertFalse(backups.contains("config.bak-20260101"), "the oldest backup is pruned")
        XCTAssertTrue(backups.contains("config.bak-20260110"), "the newest backup is kept")
    }

    // D-at most one rolling backup per file per day; same-day writes keep the day's anchor.
    func testBackupIsOnePerDay() throws {
        let dir = tempDir()
        let url = dir.appendingPathComponent("config")
        let v1 = "[default]\nregion = us-east-1\n"
        try v1.write(to: url, atomically: true, encoding: .utf8)
        try AWSConfigFile.safeWrite(newContents: "[default]\nregion = us-west-2\n", to: url)
        try AWSConfigFile.safeWrite(newContents: "[default]\noutput = json\n", to: url)
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("config.bak-") }
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent(backups[0]), encoding: .utf8), v1,
                       "the day's anchor is the first pre-change state, not clobbered by later writes")
    }

    func testLoadMissingConfigReturnsEmpty() throws {
        let url = tempDir().appendingPathComponent("absent.json")
        XCTAssertNil(try AppConfigStore.load(from: url).config.integration)
    }

    // Refresh roles generates twin read-only + operator profiles per account/role, each ending with
    // --format credential-process, and skips any (credential, account, role) already configured.
    func testRoleRefreshGeneratesTwinsAndSkipsExistingPairs() {
        let existingConfig = """
        [profile my-own-name]
        credential_process = /usr/local/bin/creds get --credential operator --account 123456789012 --role Admin --format credential-process
        """
        let accounts = [DiscoveredAccount(accountID: "123456789012", accountName: "Alpha", roles: ["Admin", "ReadOnly"])]
        let existingPairs = ManagedConfigBlock.existingPairs(in: existingConfig)
        let rendered = ManagedConfigBlock.render(
            accounts: accounts, integration: integration(), credsGetPath: "/usr/local/bin/creds", existingPairs: existingPairs
        )
        // The Personal (operator) Admin pair is already configured (under a different profile name) → skipped.
        XCTAssertTrue(rendered.skipped.contains { $0.contains("Admin") && $0.contains("Personal already configured") })
        // Its read-only twin is still new and rendered.
        XCTAssertTrue(rendered.text.contains("[profile alpha-admin-ro]"))
        // ReadOnly role is entirely new → both twins rendered.
        XCTAssertTrue(rendered.text.contains("[profile alpha-readonly]"))
        XCTAssertTrue(rendered.text.contains("[profile alpha-readonly-ro]"))
        XCTAssertTrue(rendered.text.contains("--credential agent"))
        XCTAssertTrue(rendered.text.contains("--format credential-process"))
    }

    // a second Refresh roles of the same discovery must reproduce an identical managed block.
    func testRoleRefreshReproducesIdenticalBlockAndKeepsProfiles() throws {
        let discovery = FixedDiscovery(accounts: [
            DiscoveredAccount(accountID: "111111111111", accountName: "Alpha", roles: ["Admin", "ReadOnly"]),
            DiscoveredAccount(accountID: "222222222222", accountName: "Beta", roles: ["Admin"]),
        ])
        let url = tempDir().appendingPathComponent("config")
        try "".write(to: url, atomically: true, encoding: .utf8)
        // inject an allow-list that serves every discovered pair (for both tier
        // credentials) so this test never reads the real credsd data dir. An EMPTY list would
        // mark every credential unknown and write nothing, so the pairs must be explicitly served.
        let served: Set<String> = ["111111111111\tAdmin", "111111111111\tReadOnly", "222222222222\tAdmin"]
        let coordinator = RoleRefreshCoordinator(discovery: discovery, credsGetPath: executableStub(),
                                          configURL: url, loadAllowList: { _ in CredsAllowList(pairsByCredential: ["agent": served, "operator": served]) })
        let integration = integration()

        let first = try coordinator.prepare(integration: integration)
        try RoleRefreshCoordinator.apply(first)
        let afterFirst = try String(contentsOf: url, encoding: .utf8)
        // Three account/role pairs × two tiers (read-only + operator twins) = six profiles.
        XCTAssertEqual(afterFirst.components(separatedBy: "credential_process").count - 1, 6,
                       "twin profiles are written for each of the three account/role pairs")

        let second = try coordinator.prepare(integration: integration)
        XCTAssertFalse(second.hasChanges, "a re-refresh of the same discovery changes nothing")
        XCTAssertEqual(second.mergedConfig.components(separatedBy: "credential_process").count - 1, 6,
                       "the rebuilt block still holds every profile; nothing is emptied")
        try RoleRefreshCoordinator.apply(second)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), afterFirst,
                       "re-refresh is idempotent: the block is byte-for-byte identical")
    }

    // a profile the latest discovery no longer returns is KEPT by default (carried into the
    // rebuilt block) and reported in removedProfileNames; applying while excluding it from the kept
    // set is the explicit opt-in "Remove N profiles".
    func testRoleRefreshKeepsStaleProfilesByDefaultAndRemovesOnlyWhenAsked() throws {
        let url = tempDir().appendingPathComponent("config")
        try "".write(to: url, atomically: true, encoding: .utf8)
        let integ = integration()
        let served: Set<String> = ["111111111111\tAdmin", "111111111111\tReadOnly", "222222222222\tAdmin"]
        let allowList = { (_: [String]) in CredsAllowList(pairsByCredential: ["agent": served, "operator": served]) }

        // First refresh discovers Alpha (Admin, ReadOnly) and Beta (Admin): six twin profiles.
        let full = RoleRefreshCoordinator(discovery: FixedDiscovery(accounts: [
            DiscoveredAccount(accountID: "111111111111", accountName: "Alpha", roles: ["Admin", "ReadOnly"]),
            DiscoveredAccount(accountID: "222222222222", accountName: "Beta", roles: ["Admin"]),
        ]), credsGetPath: executableStub(), configURL: url, loadAllowList: allowList)
        try RoleRefreshCoordinator.apply(full.prepare(integration: integ))

        // Second refresh no longer returns Alpha's ReadOnly role: its two twin profiles are now stale.
        let reduced = RoleRefreshCoordinator(discovery: FixedDiscovery(accounts: [
            DiscoveredAccount(accountID: "111111111111", accountName: "Alpha", roles: ["Admin"]),
            DiscoveredAccount(accountID: "222222222222", accountName: "Beta", roles: ["Admin"]),
        ]), credsGetPath: executableStub(), configURL: url, loadAllowList: allowList)
        let preview = try reduced.prepare(integration: integ)

        XCTAssertEqual(preview.removedProfileNames.count, 2, "the dropped role's two twins are reported as removable")
        // By DEFAULT the stale profiles are kept: the rebuilt block (in mergedConfig) still holds all
        // six, so a plain apply would write them back.
        XCTAssertEqual(preview.mergedConfig.components(separatedBy: "credential_process").count - 1, 6,
                       "by default the stale profiles are kept, so the block still holds all six")

        // the four still-discovered profiles were already in the block, so they come back as
        // .alreadyManaged (always kept), and only the two stale twins are removable.
        XCTAssertEqual(preview.reviewSummary.alreadyManaged.count, 4, "the current profiles are already managed, not new")
        XCTAssertTrue(preview.reviewSummary.newProfiles.isEmpty, "nothing is newly added on a re-refresh")

        // Opt-in removal via the real keep-set rule: keep the already-managed profiles and drop only
        // the stale names explicitly marked for removal. One apply per preview (the TOCTOU hash guard).
        let allNew = Set(preview.reviewSummary.newProfiles.map(\.name))
        let alreadyManaged = Set(preview.reviewSummary.alreadyManaged.map(\.name))
        let removing = Set(preview.removedProfileNames)
        let keep = try XCTUnwrap(ReviewSelection.profilesToKeep(
            allNew: allNew, selectedNew: allNew, alreadyManaged: alreadyManaged,
            removableStale: removing, removing: removing))
        try RoleRefreshCoordinator.apply(preview, keepingManagedProfileNames: keep, integrationID: integ.id)
        let afterRemoval = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(afterRemoval.components(separatedBy: "credential_process").count - 1, 4,
                       "removing the stale profiles leaves only the four current ones")
        for stale in preview.removedProfileNames {
            XCTAssertFalse(afterRemoval.contains("[profile \(stale)]"), "the removed stale profile is gone")
        }
    }

    // Refresh roles refuses, with a clear message, when the creds path is not an executable file.
    func testPrepareRefusesWhenCredsNotExecutable() {
        let discovery = FixedDiscovery(accounts: [DiscoveredAccount(accountID: "123456789012", accountName: "Alpha", roles: ["Admin"])])
        let url = tempDir().appendingPathComponent("config")
        let coordinator = RoleRefreshCoordinator(discovery: discovery, credsGetPath: "/no/such/creds", configURL: url)
        XCTAssertThrowsError(try coordinator.prepare(integration: integration())) {
            XCTAssertEqual($0 as? RoleRefreshCoordinator.RoleRefreshError, .credsNotExecutable("/no/such/creds"))
        }
    }

    // the preview masks every 12-digit account id in the diff. An INJECTED allow-list that
    // serves the pair (a served pair is written) means a masked account line appears, and no raw
    // id ever does.
    func testRoleRefreshPreviewMasksAccountIDs() throws {
        let discovery = FixedDiscovery(accounts: [DiscoveredAccount(accountID: "123456789012", accountName: "Alpha", roles: ["Admin"])])
        let url = tempDir().appendingPathComponent("config")
        try "".write(to: url, atomically: true, encoding: .utf8)
        let served: Set<String> = ["123456789012\tAdmin"]
        let coordinator = RoleRefreshCoordinator(discovery: discovery, credsGetPath: executableStub(),
                                          configURL: url, loadAllowList: { _ in CredsAllowList(pairsByCredential: ["agent": served, "operator": served]) })
        let preview = try coordinator.prepare(integration: integration())
        XCTAssertTrue(preview.allowListAvailable, "a readable allow-list with served pairs is available")
        XCTAssertEqual(preview.notAllowedCount, 0)
        XCTAssertTrue(preview.maskedDiff.contains("<acct>"))
        XCTAssertNil(preview.maskedDiff.range(of: #"[0-9]{12}"#, options: .regularExpression), "no raw account id in the preview")
    }

    // when a tier credential is absent from a readable credentials.toml it is unknown — Refresh
    // roles writes nothing for it and reports it, exactly as for an unreadable file.
    func testRoleRefreshMarksCredentialUnknownWhenAbsentFromReadableFile() throws {
        let discovery = FixedDiscovery(accounts: [DiscoveredAccount(accountID: "123456789012", accountName: "Alpha", roles: ["Admin"])])
        let url = tempDir().appendingPathComponent("config")
        try "".write(to: url, atomically: true, encoding: .utf8)
        // Readable file, but neither "agent" nor "operator" has a table → every pair is unknown.
        let coordinator = RoleRefreshCoordinator(discovery: discovery, credsGetPath: executableStub(),
                                          configURL: url, loadAllowList: { _ in CredsAllowList(pairsByCredential: [:]) })
        let preview = try coordinator.prepare(integration: integration())
        XCTAssertEqual(preview.unknownAllowListCount, 2, "both tier profiles for the pair are marked unknown")
        XCTAssertEqual(preview.notAllowedCount, 0)
        XCTAssertEqual(preview.mergedConfig.components(separatedBy: "credential_process").count - 1, 0,
                       "no profile is written for an unknown credential")
    }

    // an INJECTED allow-list that serves only the ReadOnly pair must drop the Admin
    // profiles (notAllowedCount > 0) and keep no disallowed profile in the merged config.
    func testRoleRefreshPreviewFiltersDisallowedPairsFromInjectedAllowList() throws {
        let discovery = FixedDiscovery(accounts: [DiscoveredAccount(accountID: "123456789012", accountName: "Alpha", roles: ["Admin", "ReadOnly"])])
        let url = tempDir().appendingPathComponent("config")
        try "".write(to: url, atomically: true, encoding: .utf8)
        let allowList = CredsAllowList(pairsByCredential: [
            "agent": ["123456789012\tReadOnly"],
            "operator": ["123456789012\tReadOnly"],
        ])
        let coordinator = RoleRefreshCoordinator(discovery: discovery, credsGetPath: executableStub(),
                                          configURL: url, loadAllowList: { _ in allowList })
        let preview = try coordinator.prepare(integration: integration())
        XCTAssertTrue(preview.allowListAvailable)
        XCTAssertGreaterThan(preview.notAllowedCount, 0, "the Admin pair is not served, so it is dropped")
        XCTAssertFalse(preview.mergedConfig.contains("--role Admin"), "no disallowed profile reaches the config")
        XCTAssertTrue(preview.mergedConfig.contains("--role ReadOnly"), "the allowed pair is still rendered")
    }

    // the structured review summary leads with X new / Y already configured / Z not
    // allowed, lists only the NEW profiles for the table, and says when there is nothing to write.
    func testReviewSummaryCategorizesPlannedProfiles() throws {
        let discovery = FixedDiscovery(accounts: [
            DiscoveredAccount(accountID: "123456789012", accountName: "Alpha", roles: ["Admin", "ReadOnly"]),
        ])
        let url = tempDir().appendingPathComponent("config")
        // Alpha/ReadOnly is already configured (both tiers present outside the block); Alpha/Admin is new.
        try """
        [profile alpha-readonly]
        credential_process = /x creds get --credential operator --account 123456789012 --role ReadOnly
        [profile alpha-readonly-ro]
        credential_process = /x creds get --credential agent --account 123456789012 --role ReadOnly
        """.write(to: url, atomically: true, encoding: .utf8)
        let served: Set<String> = ["123456789012\tAdmin", "123456789012\tReadOnly"]
        let coordinator = RoleRefreshCoordinator(discovery: discovery, credsGetPath: executableStub(),
                                          configURL: url, loadAllowList: { _ in CredsAllowList(pairsByCredential: ["agent": served, "operator": served]) })
        let summary = try coordinator.prepare(integration: integration()).reviewSummary
        // Admin has two tiers → 2 new; ReadOnly's two tiers are already configured → 2.
        XCTAssertEqual(summary.newCount, 2)
        XCTAssertEqual(summary.alreadyConfiguredCount, 2)
        XCTAssertTrue(summary.newProfiles.allSatisfy { $0.role == "Admin" })
        XCTAssertFalse(summary.newProfiles.isEmpty)
        XCTAssertTrue(summary.headline.contains("2 new profiles to add"))
        XCTAssertTrue(summary.newProfiles.contains { $0.tier == .operator } && summary.newProfiles.contains { $0.tier == .agent })
    }

    func testReviewSummarySaysNothingToWriteWhenAllConfigured() throws {
        let discovery = FixedDiscovery(accounts: [
            DiscoveredAccount(accountID: "123456789012", accountName: "Alpha", roles: ["Admin"]),
        ])
        let url = tempDir().appendingPathComponent("config")
        try """
        [profile alpha-admin]
        credential_process = /x creds get --credential operator --account 123456789012 --role Admin
        [profile alpha-admin-ro]
        credential_process = /x creds get --credential agent --account 123456789012 --role Admin
        """.write(to: url, atomically: true, encoding: .utf8)
        let served: Set<String> = ["123456789012\tAdmin"]
        let coordinator = RoleRefreshCoordinator(discovery: discovery, credsGetPath: executableStub(),
                                          configURL: url, loadAllowList: { _ in CredsAllowList(pairsByCredential: ["agent": served, "operator": served]) })
        let summary = try coordinator.prepare(integration: integration()).reviewSummary
        XCTAssertTrue(summary.newProfiles.isEmpty)
        XCTAssertEqual(summary.newCount, 0)
        XCTAssertEqual(summary.alreadyConfiguredCount, 2)
    }

    // a ~/.aws/config with invalid UTF-8 bytes makes Refresh roles prepare throw (notUTF8) and leaves
    // the file byte-for-byte unchanged, so credsd-app never lossily rewrites a non-UTF-8 config.
    func testRoleRefreshPrepareRefusesNonUTF8ConfigAndLeavesItByteIdentical() throws {
        let discovery = FixedDiscovery(accounts: [DiscoveredAccount(accountID: "123456789012", accountName: "Alpha", roles: ["Admin"])])
        let url = tempDir().appendingPathComponent("config")
        let invalid = Data([0x5B, 0x70, 0xFF, 0xFE, 0x0A])  // "[p" + lone 0xFF 0xFE + newline: not valid UTF-8
        try invalid.write(to: url)
        let coordinator = RoleRefreshCoordinator(discovery: discovery, credsGetPath: executableStub(),
                                          configURL: url, loadAllowList: { _ in CredsAllowList(pairsByCredential: [:]) })
        XCTAssertThrowsError(try coordinator.prepare(integration: integration())) {
            XCTAssertEqual($0 as? AWSConfigFile.ReadError, .notUTF8)
        }
        XCTAssertEqual(try Data(contentsOf: url), invalid, "a non-UTF-8 config is left byte-for-byte unchanged")
    }

    // each tier is listed with its own credential: a tier that is not signed in is not listed, its
    // existing profiles are carried untouched and never offered for removal, and the preview names it.
    func testUnsignedTierIsLeftUntouchedAndNotOfferedForRemoval() throws {
        let url = tempDir().appendingPathComponent("config")
        try "".write(to: url, atomically: true, encoding: .utf8)
        let integ = integration()
        let served: Set<String> = ["111111111111\tAdmin", "222222222222\tAdmin"]
        let allowList = { (_: [String]) in CredsAllowList(pairsByCredential: ["agent": served, "operator": served]) }
        let both = [DiscoveredAccount(accountID: "111111111111", accountName: "Alpha", roles: ["Admin"]),
                    DiscoveredAccount(accountID: "222222222222", accountName: "Beta", roles: ["Admin"])]
        let first = RoleRefreshCoordinator(discovery: FixedDiscovery(accounts: both), credsGetPath: executableStub(),
                                           configURL: url, loadAllowList: allowList)
        try RoleRefreshCoordinator.apply(first.prepare(integration: integ))

        // Personal is signed out and Agent now lists only Alpha. Beta's Agent profile is stale; both of
        // Personal's profiles belong to the unlisted tier and must not be reported as removable.
        let second = RoleRefreshCoordinator(
            discovery: FixedDiscovery(accounts: both, signedOut: ["operator"],
                                      overrides: ["agent": [both[0]]]),
            credsGetPath: executableStub(), configURL: url, loadAllowList: allowList)
        let preview = try second.prepare(integration: integ)
        XCTAssertEqual(preview.unlistedTiers, [.operator])
        XCTAssertEqual(preview.removedProfileNames, ["beta-admin-ro"], "only the listed tier's stale profile is removable")
        XCTAssertEqual(preview.mergedConfig.components(separatedBy: "credential_process").count - 1, 4,
                       "all four profiles are kept: Personal's two untouched, Agent's two carried")
        XCTAssertTrue(preview.mergedConfig.contains("[profile alpha-admin]"))
        XCTAssertTrue(preview.mergedConfig.contains("[profile beta-admin]"), "Personal's Beta profile is not dropped")
    }

    // unticking a new profile in the review must not delete the profiles of a tier that was not listed.
    func testApplyWithAKeepSetKeepsTheUnlistedTiersProfiles() throws {
        let url = tempDir().appendingPathComponent("config")
        try "".write(to: url, atomically: true, encoding: .utf8)
        let integ = integration()
        let served: Set<String> = ["111111111111\tAdmin", "222222222222\tAdmin"]
        let allowList = { (_: [String]) in CredsAllowList(pairsByCredential: ["agent": served, "operator": served]) }
        let both = [DiscoveredAccount(accountID: "111111111111", accountName: "Alpha", roles: ["Admin"]),
                    DiscoveredAccount(accountID: "222222222222", accountName: "Beta", roles: ["Admin"])]
        let first = RoleRefreshCoordinator(discovery: FixedDiscovery(accounts: both), credsGetPath: executableStub(),
                                           configURL: url, loadAllowList: allowList)
        try RoleRefreshCoordinator.apply(first.prepare(integration: integ))

        let second = RoleRefreshCoordinator(
            discovery: FixedDiscovery(accounts: both, signedOut: ["operator"], overrides: ["agent": [both[0]]]),
            credsGetPath: executableStub(), configURL: url, loadAllowList: allowList)
        let preview = try second.prepare(integration: integ)
        XCTAssertEqual(Set(preview.carriedProfileNames), ["alpha-admin", "beta-admin"])
        // the user ticks the only stale Agent profile for removal; Personal's two are not part of that choice.
        let keep = try XCTUnwrap(ReviewSelection.profilesToKeep(
            allNew: [], selectedNew: [], alreadyManaged: Set(preview.reviewSummary.alreadyManaged.map(\.name)),
            removableStale: Set(preview.removedProfileNames), removing: Set(preview.removedProfileNames)))
        try RoleRefreshCoordinator.apply(preview, keepingManagedProfileNames: keep, integrationID: integ.id)
        let written = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(written.contains("[profile alpha-admin]"))
        XCTAssertTrue(written.contains("[profile beta-admin]"), "Personal's profiles survive")
        XCTAssertFalse(written.contains("[profile beta-admin-ro]"), "the ticked stale Agent profile is removed")
    }

    // a tier whose credential credsd does not know yet is reported like a signed-out one, so the other
    // tier still updates.
    func testUnknownCredentialIsAnUnlistedTierNotAFailure() throws {
        let url = tempDir().appendingPathComponent("config")
        try "".write(to: url, atomically: true, encoding: .utf8)
        let coordinator = RoleRefreshCoordinator(
            discovery: FixedDiscovery(
                accounts: [DiscoveredAccount(accountID: "111111111111", accountName: "Alpha", roles: ["Admin"])],
                unknown: ["operator"]),
            credsGetPath: executableStub(), configURL: url,
            loadAllowList: { _ in CredsAllowList(pairsByCredential: ["agent": ["111111111111\tAdmin"]]) })
        let preview = try coordinator.prepare(integration: integration())
        XCTAssertEqual(preview.unlistedTiers, [.operator])
        XCTAssertTrue(preview.mergedConfig.contains("[profile alpha-admin-ro]"))
    }

    // a role only one tier's sign-in holds gets a profile for that tier only.
    func testEachTierGetsProfilesOnlyFromItsOwnListing() throws {
        let url = tempDir().appendingPathComponent("config")
        try "".write(to: url, atomically: true, encoding: .utf8)
        let served: Set<String> = ["111111111111\tAdmin", "222222222222\tAdmin"]
        let coordinator = RoleRefreshCoordinator(
            discovery: FixedDiscovery(
                accounts: [],
                overrides: [
                    "agent": [DiscoveredAccount(accountID: "111111111111", accountName: "Alpha", roles: ["Admin"]),
                              DiscoveredAccount(accountID: "222222222222", accountName: "Beta", roles: ["Admin"])],
                    "operator": [DiscoveredAccount(accountID: "111111111111", accountName: "Alpha", roles: ["Admin"])],
                ]),
            credsGetPath: executableStub(), configURL: url,
            loadAllowList: { _ in CredsAllowList(pairsByCredential: ["agent": served, "operator": served]) })
        let preview = try coordinator.prepare(integration: integration())
        XCTAssertTrue(preview.unlistedTiers.isEmpty)
        XCTAssertTrue(preview.mergedConfig.contains("[profile alpha-admin]"))
        XCTAssertTrue(preview.mergedConfig.contains("[profile alpha-admin-ro]"))
        XCTAssertTrue(preview.mergedConfig.contains("[profile beta-admin-ro]"))
        XCTAssertFalse(preview.mergedConfig.contains("[profile beta-admin]"), "Personal did not list Beta")
        XCTAssertEqual(preview.accounts.map(\.accountID), ["111111111111", "222222222222"],
                       "the preview's accounts are the union of both listings, each once")
    }

    func testNeitherTierSignedInThrowsSignInRequiredAndWritesNothing() throws {
        let url = tempDir().appendingPathComponent("config")
        try "".write(to: url, atomically: true, encoding: .utf8)
        let coordinator = RoleRefreshCoordinator(
            discovery: FixedDiscovery(accounts: [], signedOut: ["agent", "operator"]),
            credsGetPath: executableStub(), configURL: url, loadAllowList: { _ in CredsAllowList(pairsByCredential: [:]) })
        XCTAssertThrowsError(try coordinator.prepare(integration: integration())) {
            XCTAssertEqual($0 as? DiscoveryError, .signInRequired(tiers: [.agent, .operator]))
        }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "")
    }

    // any failure other than "no sign-in" (daemon unreachable, drift, refusal) stops the run: a
    // listing that did not happen is never read as an empty one.
    func testOtherDiscoveryErrorsPropagate() {
        struct Failing: AccountDiscovery {
            func discoverAccounts(credential: String, control: DiscoveryControl) throws -> [DiscoveredAccount] {
                throw CredsdSocketError.unreachable("no socket")
            }
        }
        let url = tempDir().appendingPathComponent("config")
        let coordinator = RoleRefreshCoordinator(discovery: Failing(), credsGetPath: executableStub(), configURL: url,
                                                 loadAllowList: { _ in CredsAllowList(pairsByCredential: [:]) })
        XCTAssertThrowsError(try coordinator.prepare(integration: integration())) {
            XCTAssertEqual($0 as? CredsdSocketError, .unreachable("no socket"))
        }
    }

    // Symlink refusal, one table: safeWrite refuses a symlinked target, and config load refuses a
    // symlinked config.json. A real regular file is accepted in both paths (the control case).
    func testSafeWriteAndConfigLoadRefuseSymlinks() throws {
        let dir = tempDir()
        // safeWrite: a symlink where the config should be is refused (it must not follow it).
        let realTarget = dir.appendingPathComponent("real-config")
        try "real\n".write(to: realTarget, atomically: true, encoding: .utf8)
        let symlink = dir.appendingPathComponent("config")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: realTarget)
        XCTAssertThrowsError(try AWSConfigFile.safeWrite(newContents: "new\n", to: symlink)) {
            XCTAssertEqual($0 as? AWSConfigFile.WriteError, .refusedSymlink)
        }
        XCTAssertEqual(try String(contentsOf: realTarget, encoding: .utf8), "real\n", "the symlink target is untouched")

        // config load: a symlinked config.json is refused as not a regular file.
        let realJSON = dir.appendingPathComponent("real-config.json")
        try #"{}"#.write(to: realJSON, atomically: true, encoding: .utf8)
        let jsonLink = dir.appendingPathComponent("config.json")
        try FileManager.default.createSymbolicLink(at: jsonLink, withDestinationURL: realJSON)
        XCTAssertThrowsError(try AppConfigStore.load(from: jsonLink))
    }
}

/// A discovery seam that returns a fixed set of accounts for every credential, except those listed in
/// `signedOut` (they answer "no sign-in", like credsd's REAUTH_REQUIRED) or `overrides` (their own
/// listing). For the role-refresh coordinator tests: no socket, no mock framework.
private struct FixedDiscovery: AccountDiscovery {
    let accounts: [DiscoveredAccount]
    var signedOut: Set<String> = []
    var unknown: Set<String> = []
    var overrides: [String: [DiscoveredAccount]] = [:]
    func discoverAccounts(credential: String, control: DiscoveryControl) throws -> [DiscoveredAccount] {
        if signedOut.contains(credential) { throw CredsdSocketError.reauthRequired }
        if unknown.contains(credential) { throw CredsdSocketError.credentialNotFound }
        return overrides[credential] ?? accounts
    }
}
