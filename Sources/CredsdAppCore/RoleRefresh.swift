import Foundation

/// The non-destructive result of preparing a role refresh: what would change, for the user to confirm.
public struct RoleRefreshPreview: Sendable, Equatable {
    public let accounts: [DiscoveredAccount]
    public let mergedConfig: String
    public let maskedDiff: String
    public let skippedPairs: [String]
    public let configURL: URL
    /// The config's content hash at prepare time, used to detect edits before apply (TOCTOU).
    public let configHash: String
    /// how many profiles were dropped because creds would refuse the pair (ROLE_NOT_ALLOWED).
    public let notAllowedCount: Int
    /// how many profiles were dropped because the credential's allow-list is unknown (unreadable
    /// credentials.toml, unsupported creds version, or an unparseable table) — Refresh roles wrote nothing.
    public let unknownAllowListCount: Int
    /// whether the credentials.toml allow-list could be read for at least one credential. When
    /// false, no filtering happened and the sheet shows the fixed ROLE_NOT_ALLOWED explanation.
    public let allowListAvailable: Bool
    /// every profile considered, with its disposition, for the structured review window.
    public let plannedProfiles: [ManagedConfigBlock.PlannedProfile]
    /// managed profile names this integration's block had before the refresh that the latest
    /// discovery no longer returns. They are KEPT by default (carried into `mergedConfig`); the
    /// review offers an explicit, opt-in "Remove N profiles" section to delete them. Sorted.
    public let removedProfileNames: [String]
    /// configured tiers that were not signed in, so were not listed. Their profiles are left exactly
    /// as they are, and the review says to sign in to update them.
    public let unlistedTiers: [CredentialTier]
    /// profiles of the unlisted tiers, carried into `mergedConfig` untouched. `apply` always keeps
    /// them, whatever the review ticked, because they were never offered for adding or removal.
    public let carriedProfileNames: [String]

    public init(
        accounts: [DiscoveredAccount],
        mergedConfig: String,
        maskedDiff: String,
        skippedPairs: [String],
        configURL: URL,
        configHash: String,
        notAllowedCount: Int = 0,
        unknownAllowListCount: Int = 0,
        allowListAvailable: Bool = false,
        plannedProfiles: [ManagedConfigBlock.PlannedProfile] = [],
        removedProfileNames: [String] = [],
        unlistedTiers: [CredentialTier] = [],
        carriedProfileNames: [String] = []
    ) {
        self.accounts = accounts
        self.mergedConfig = mergedConfig
        self.maskedDiff = maskedDiff
        self.skippedPairs = skippedPairs
        self.configURL = configURL
        self.configHash = configHash
        self.notAllowedCount = notAllowedCount
        self.unknownAllowListCount = unknownAllowListCount
        self.allowListAvailable = allowListAvailable
        self.plannedProfiles = plannedProfiles
        self.removedProfileNames = removedProfileNames
        self.unlistedTiers = unlistedTiers
        self.carriedProfileNames = carriedProfileNames
    }

    public var hasChanges: Bool { !maskedDiff.hasPrefix("No changes") }

    /// A structured summary for the review window: the counts to lead with and the
    /// profiles grouped by disposition. Pure, so it is unit-tested without any UI.
    public var reviewSummary: ReviewSummary { ReviewSummary(plannedProfiles) }
}

/// Groups a preview's planned profiles for the redesigned review window: the counts to
/// lead with ("X new, Y already configured, Z not allowed by creds") and the profiles per category,
/// so the window shows a table of only the NEW profiles and collapsed lists for the rest.
public struct ReviewSummary: Sendable, Equatable {
    public let newProfiles: [ManagedConfigBlock.PlannedProfile]
    public let alreadyConfigured: [ManagedConfigBlock.PlannedProfile]
    /// profiles already in credsd-app's block and still discovered. Re-rendered and always kept.
    public let alreadyManaged: [ManagedConfigBlock.PlannedProfile]
    public let notAllowed: [ManagedConfigBlock.PlannedProfile]
    public let unknownAllowList: [ManagedConfigBlock.PlannedProfile]
    public let nameCollisions: [ManagedConfigBlock.PlannedProfile]

    public init(_ planned: [ManagedConfigBlock.PlannedProfile]) {
        newProfiles = planned.filter { $0.disposition == .new }
        alreadyConfigured = planned.filter { $0.disposition == .alreadyConfigured }
        alreadyManaged = planned.filter { $0.disposition == .alreadyManaged }
        notAllowed = planned.filter { $0.disposition == .notAllowed }
        unknownAllowList = planned.filter { $0.disposition == .unknownAllowList }
        nameCollisions = planned.filter { $0.disposition == .nameCollision }
    }

    public var newCount: Int { newProfiles.count }
    public var alreadyConfiguredCount: Int { alreadyConfigured.count + alreadyManaged.count }
    public var notAllowedCount: Int { notAllowed.count }

    /// How many not-allowed profiles each tier has, Agent first, tiers with none left out. Discovery
    /// yields one profile per tier for each account and role, so the total is a profile count, not a
    /// role count: 91 roles the sign-in can see give 182 profiles, and each tier's credsd credential
    /// serves only its own pairs.
    public var notAllowedByTier: [TierCount] {
        CredentialTier.allCases.sorted().compactMap { tier in
            let count = notAllowed.filter { $0.tier == tier }.count
            return count == 0 ? nil : TierCount(tier: tier, count: count)
        }
    }

    /// One tier and a count, for the not-allowed breakdown.
    public struct TierCount: Sendable, Equatable {
        public let tier: CredentialTier
        public let count: Int
        public init(tier: CredentialTier, count: Int) {
            self.tier = tier
            self.count = count
        }
    }

    /// The one-line summary the window leads with. The not-allowed part counts profiles (one per tier
    /// for each discovered role), so it says "not allowed" without calling them roles.
    public var headline: String {
        "\(newCount) new profile\(newCount == 1 ? "" : "s") to add, "
        + "\(alreadyConfiguredCount) already configured, "
        + "\(notAllowedCount) not allowed by creds"
    }

    /// The title of the collapsed not-allowed section, with the per-tier breakdown.
    public var notAllowedTitle: String {
        UIText.Review.notAllowedTitle(count: notAllowedCount,
                                      byTier: notAllowedByTier.map { ($0.tier.displayName, $0.count) })
    }
}

/// Coordinates "Update account list": discover, build a managed-block merge and masked diff preview,
/// then (only after the user confirms) write with a timestamped backup. Discovery reads the local
/// credsd socket and runs only here, on an explicit user action.
public struct RoleRefreshCoordinator: Sendable {
    public enum RoleRefreshError: Error, Equatable, CustomStringConvertible {
        case credsNotExecutable(String)
        public var description: String {
            switch self {
            case .credsNotExecutable(let path):
                return "The creds path '\(path)' is not an executable file. Set \"credsBinaryPath\" to its full path in \(AppConfigStore.defaultConfigURL().path); nothing was discovered or written."
            }
        }
    }

    private let discovery: AccountDiscovery
    private let credsGetPath: String
    private let configURL: URL
    /// the allow-list is injected (by credential names) so tests never read the real credsd
    /// data dir. The default reads the non-secret `credentials.toml` best effort, after confirming
    /// `creds --version` is the supported 0.4.x line.
    private let loadAllowList: @Sendable ([String]) -> CredsAllowList

    public init(
        discovery: AccountDiscovery,
        credsGetPath: String,
        configURL: URL,
        loadAllowList: (@Sendable ([String]) -> CredsAllowList)? = nil
    ) {
        self.discovery = discovery
        self.credsGetPath = credsGetPath
        self.configURL = configURL
        if let loadAllowList {
            self.loadAllowList = loadAllowList
        } else {
            let credsPath = credsGetPath
            self.loadAllowList = { names in
                let version = (try? SystemCommandRunner().run(
                    CommandSpec(executable: credsPath, arguments: ["--version"])))?.standardOutput
                return CredsAllowList.load(credentialNames: names, credsVersionOutput: version)
            }
        }
    }

    public func prepare(integration: Integration, control: DiscoveryControl = DiscoveryControl()) throws -> RoleRefreshPreview {
        // the generated profiles call this creds binary, so refuse up front if it is not a real
        // executable rather than writing profiles that could never run.
        guard FileManager.default.isExecutableFile(atPath: credsGetPath) else {
            throw RoleRefreshError.credsNotExecutable(credsGetPath)
        }
        // each signed-in tier is listed with its own credential, and its profiles come only from its
        // own listing. A tier that is not signed in is not listed and its profiles are left alone.
        var listed: [CredentialTier: [DiscoveredAccount]] = [:]
        var unlisted: [CredentialTier] = []
        for tier in [CredentialTier.readOnly, .operator] {
            guard let credential = integration.credentialName(for: tier) else { continue }
            do {
                listed[tier] = try discovery.discoverAccounts(credential: credential, control: control)
            } catch CredsdSocketError.reauthRequired {
                unlisted.append(tier)
            } catch CredsdSocketError.credentialNotFound {
                unlisted.append(tier)
            }
        }
        guard !listed.isEmpty else { throw DiscoveryError.signInRequired(tiers: unlisted) }
        var seen = Set<String>()
        let accounts = [CredentialTier.readOnly, .operator].flatMap { listed[$0] ?? [] }.filter { seen.insert($0.accountID).inserted }
        // read the config bytes ONCE and hash exactly those bytes, so the preview's hash
        // matches the bytes that were merged, not a second (possibly different) read.
        let existingData = (try? Data(contentsOf: configURL)) ?? Data()
        let existingConfig = try AWSConfigFile.decodeText(existingData)
        // M-E: reserve every section that exists outside THIS integration's own block (other
        // credsd-app blocks and orphan blocks included), so Refresh roles never emits a duplicate section.
        let reserved = ManagedConfigBlock.reservedSectionNames(excludingIntegrationID: integration.id, in: existingConfig)
        // "Already configured" must mean a pair the user has OUTSIDE this integration's own block.
        // Counting the block's own pairs would make every re-refresh skip them all, emptying the
        // rebuilt block. Drop this integration's block before collecting existing pairs so a
        // repeated Refresh roles of the same discovery reproduces an identical block (idempotent).
        let configWithoutOwnBlock = ManagedConfigBlock.removeManagedBlock(integrationID: integration.id, from: existingConfig)
        let existingPairs = ManagedConfigBlock.existingPairs(in: configWithoutOwnBlock)
        // read the per-credential allowed pairs (injected loader; default reads credentials.toml
        // best effort after a version check). Unknown credentials are written as nothing and marked.
        let allowList = loadAllowList([integration.readOnlyTier.resolvedName, integration.operatorTier.resolvedName].compactMap { $0 })
        // The names already in THIS integration's own block before the refresh, so a re-rendered
        // profile that is still discovered can be marked .alreadyManaged (kept, never offered as a
        // new row that could be unticked and deleted).
        let oldOwnNames = ManagedConfigBlock.managedProfileNames(in: existingConfig)
            .subtracting(ManagedConfigBlock.managedProfileNames(in: configWithoutOwnBlock))
        // the integration block never writes `[default]`; `[default]` is owned by the
        // ActiveDefault engine (click-to-activate), so Refresh roles no longer decides a managed default.
        let rendered = ManagedConfigBlock.render(accountsByTier: listed, integration: integration, credsGetPath: credsGetPath,
                                                 reservedSectionNames: reserved, existingPairs: existingPairs,
                                                 allowList: allowList, previouslyManagedNames: oldOwnNames)
        // A profile in this integration's OLD block that the latest discovery no longer returns would
        // be deleted by a plain re-render. Keep such profiles by DEFAULT — carry their old sections
        // into the rebuilt block — so a role refresh never silently deletes a profile. The review
        // window offers an explicit, opt-in "Remove N profiles" section to delete them.
        let newOwnNames = ManagedConfigBlock.managedProfileNames(in: rendered.text)
        let removedNames = oldOwnNames.subtracting(newOwnNames)
        // an unlisted tier was not read, so its profiles are carried as they are and never offered for
        // removal; only a listed tier's no-longer-returned profiles are.
        let unlistedCredentials = Set(unlisted.compactMap { integration.credentialName(for: $0) })
        let unlistedProfileNames = Set(AWSConfigParser.parse(existingConfig)
            .filter { $0.credentialName.map(unlistedCredentials.contains) == true }.map(\.name))
        let removableNames = removedNames.subtracting(unlistedProfileNames)
        let carriedNames = removedNames.intersection(unlistedProfileNames)
        let keptStaleSections = ManagedConfigBlock.managedProfileSections(
            integrationID: integration.id, named: removedNames, in: existingConfig)
        let renderedText = ManagedConfigBlock.insertingSectionsBeforeEndMarker(
            keptStaleSections, inBlock: rendered.text, integrationID: integration.id)
        let merged = try ManagedConfigBlock.merge(existingConfig: existingConfig, newBlock: renderedText, integrationID: integration.id)
        let diff = ConfigDiff.unified(old: existingConfig, new: merged, label: configURL.lastPathComponent)
        return RoleRefreshPreview(
            accounts: accounts,
            mergedConfig: merged,
            maskedDiff: diff,
            skippedPairs: rendered.skipped,
            configURL: configURL,
            configHash: AWSConfigFile.contentHash(of: existingData),
            notAllowedCount: rendered.notAllowedCount,
            unknownAllowListCount: rendered.unknownAllowListCount,
            allowListAvailable: allowList.hasAnyKnownList,
            plannedProfiles: rendered.plannedProfiles,
            removedProfileNames: removableNames.sorted(),
            unlistedTiers: unlisted,
            carriedProfileNames: carriedNames.sorted()
        )
    }

    /// Writes the previewed config after a timestamped backup. Re-reads the file first and aborts
    /// if it changed since the preview. Call only after user confirmation.
    ///
    /// review-window checkboxes: when `keepingManagedProfileNames` and `integrationID` are given,
    /// only those NEW profiles are written (the rest are dropped from the generated block); nil keeps
    /// the whole preview, so existing callers are unchanged.
    @discardableResult
    public func apply(_ preview: RoleRefreshPreview, keepingManagedProfileNames keep: Set<String>? = nil,
                      integrationID: String? = nil, now: Date = Date()) throws -> AWSConfigFile.SafeWriteOutcome {
        var contents = preview.mergedConfig
        if let keep, let integrationID {
            contents = ManagedConfigBlock.keepingManagedProfiles(
                in: contents, integrationID: integrationID,
                keepProfileNames: keep.union(preview.carriedProfileNames))
        }
        return try AWSConfigFile.safeWrite(
            newContents: contents,
            to: preview.configURL,
            expectedHash: preview.configHash,
            now: now
        )
    }
}
