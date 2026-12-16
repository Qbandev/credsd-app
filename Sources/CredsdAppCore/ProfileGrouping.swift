import Foundation

/// A profile parsed from ~/.aws/config, annotated with the tier of its credential.
public struct ClassifiedProfile: Sendable, Equatable, Identifiable {
    public var id: String { profile.name }
    public let profile: AWSProfile
    public let tier: CredentialTier
    public let accountID: String?
    public let accountDisplayName: String
    public let roleName: String?
    public let isProduction: Bool

    public init(profile: AWSProfile, tier: CredentialTier, accountID: String?, accountDisplayName: String, roleName: String?, isProduction: Bool) {
        self.profile = profile
        self.tier = tier
        self.accountID = accountID
        self.accountDisplayName = accountDisplayName
        self.roleName = roleName
        self.isProduction = isProduction
    }
}

/// One role under an account, with the profile name to use for each tier (whichever exist). A role
/// may have a read-only profile, an operator profile, or both.
public struct RoleEntry: Sendable, Equatable, Identifiable {
    public var id: String { roleName }
    public let roleName: String
    public let readOnlyProfileName: String?
    public let operatorProfileName: String?
    /// True when the tier's profile lives OUTSIDE credsd-app's managed block — a hand-written profile
    /// the user (or their own script) wrote. credsd-app signs it in like any other creds-backed
    /// profile but never edits its lines; the UI badges it as hand-written.
    public let readOnlyIsHandWritten: Bool
    public let operatorIsHandWritten: Bool
    /// The `region` the role's profiles declare in ~/.aws/config, or nil when none declares
    /// one: the shown Agent profile's, else the shown Personal profile's, else any profile's. Never guessed.
    public let region: String?
    /// The region each shown tier profile declares itself, falling back to `region` when that
    /// profile has none. Rows and activation use these, so a twin chosen over an earlier duplicate
    /// never inherits the duplicate's region.
    public let readOnlyRegion: String?
    public let operatorRegion: String?
    /// Every profile name of the tier when MORE than one profile of that tier points at this
    /// account and role (in ~/.aws/config order), so the row can warn about the extras. Empty when
    /// the tier has zero or one profile.
    public let readOnlyDuplicateNames: [String]
    public let operatorDuplicateNames: [String]

    public init(roleName: String, readOnlyProfileName: String?, operatorProfileName: String?,
                readOnlyIsHandWritten: Bool = false, operatorIsHandWritten: Bool = false, region: String? = nil,
                readOnlyDuplicateNames: [String] = [], operatorDuplicateNames: [String] = [],
                readOnlyRegion: String? = nil, operatorRegion: String? = nil) {
        self.roleName = roleName
        self.readOnlyRegion = readOnlyRegion ?? region
        self.operatorRegion = operatorRegion ?? region
        self.readOnlyDuplicateNames = readOnlyDuplicateNames
        self.operatorDuplicateNames = operatorDuplicateNames
        self.readOnlyProfileName = readOnlyProfileName
        self.operatorProfileName = operatorProfileName
        self.readOnlyIsHandWritten = readOnlyIsHandWritten
        self.operatorIsHandWritten = operatorIsHandWritten
        self.region = region
    }
}

/// One account, exactly as the portal returns it, with its roles as rows. The account id is kept
/// (never shown) so the user's production mark can be stored and applied by id.
public struct AccountGroup: Sendable, Equatable, Identifiable {
    public var id: String { accountID ?? accountDisplayName }
    public let accountID: String?
    public let accountDisplayName: String
    public let isProduction: Bool
    public let roles: [RoleEntry]

    public init(accountID: String?, accountDisplayName: String, isProduction: Bool, roles: [RoleEntry]) {
        self.accountID = accountID
        self.accountDisplayName = accountDisplayName
        self.isProduction = isProduction
        self.roles = roles
    }

    /// the profile ROWS this account contributes — one per existing tier profile (read-only
    /// and/or operator) across its roles — matching the panel's one-row-per-profile list, so a count
    /// built from this can never disagree with the visible rows.
    public var profileRowCount: Int {
        roles.reduce(0) {
            $0 + (($1.readOnlyProfileName != nil) ? 1 : 0) + (($1.operatorProfileName != nil) ? 1 : 0)
        }
    }
}

public extension Array where Element == AccountGroup {
    /// total profile rows across these accounts. Used for the search summary and the list count.
    var profileRowCount: Int { reduce(0) { $0 + $1.profileRowCount } }
}

/// A profile in ~/.aws/config that credsd-app does NOT manage — the user's own hand-written profile,
/// or one whose `credential_process` does not reference a configured tier. It is shown read-only and
/// clearly labeled; credsd-app never signs it in or writes to it.
public struct UnmanagedProfile: Sendable, Equatable, Identifiable {
    public var id: String { name }
    public let name: String
    /// The credsd credential the profile's `credential_process` names, if any — shown so a
    /// hand-written profile that still uses credsd reads clearly. Never a secret.
    public let credentialName: String?
    /// The portal account name when it is known (never the id), and the role, when they can be read.
    public let accountDisplayName: String?
    public let roleName: String?
    public let region: String?

    public init(name: String, credentialName: String? = nil, accountDisplayName: String? = nil,
                roleName: String? = nil, region: String? = nil) {
        self.name = name
        self.credentialName = credentialName
        self.accountDisplayName = accountDisplayName
        self.roleName = roleName
        self.region = region
    }
}

/// the single decision every profile-copy site shares, so none can copy a production
/// Personal (operator) profile without the `operatorCopyProduction` gate (typed prd + Touch ID).
public enum ProfileCopyGate {
    /// The gate a copy of `profileName` must pass, or nil when the copy needs no production gate.
    /// It returns `operatorCopyProduction` only when the name is the operator profile of a
    /// production account; an Agent profile, or any profile on a non-production account, returns nil
    /// (copy directly). This is pure and account-group driven, so every call site — the row menu, the
    /// Recent list and the row's primary action — decides identically.
    public static func productionGate(forProfileName profileName: String,
                                      in groups: [AccountGroup]) -> PrivilegedAction? {
        for group in groups where group.isProduction {
            for role in group.roles where role.operatorProfileName == profileName {
                return .operatorCopyProduction(account: group.accountDisplayName, role: role.roleName)
            }
        }
        return nil
    }
}

public enum ProfileGrouping {
    /// The complete account list both surfaces render: the managed accounts (portal names, with
    /// roles) and the unmanaged hand-written profiles (read-only, labeled). Loaded from one read of
    /// the profiles so the two surfaces can never disagree.
    ///
    /// A profile belongs in the MAIN account list when its `credential_process` is
    /// a `creds get` for a configured tier AND it names an account and a role — whether it sits inside
    /// credsd-app's managed block or was hand-written by the user. `managedProfileNames` (the names
    /// declared INSIDE the markers, from `ManagedConfigBlock.managedProfileNames`) only decides the
    /// per-row hand-written badge, never whether the profile is shown. Everything else — profiles
    /// with no account/role, or whose `credential_process` is not a configured-tier `creds get` —
    /// stays in the read-only "Other profiles" list.
    public static func listing(_ profiles: [AWSProfile], config: AppConfig,
                               managedProfileNames: Set<String>) -> (managed: [AccountGroup], unmanaged: [UnmanagedProfile]) {
        let classified = classify(profiles, config: config)
        let mainProfiles = classified.filter { $0.accountID != nil && $0.roleName != nil }
        // Names already shown elsewhere: the main list, and any section inside the managed block
        // (e.g. the sso-session) that is not itself a main-list row.
        let shownElsewhere = Set(mainProfiles.map { $0.profile.name }).union(managedProfileNames)
        return (group(mainProfiles, managedProfileNames: managedProfileNames),
                unmanaged(profiles, config: config, excludingNames: shownElsewhere))
    }

    /// The read-only "Other profiles" list: every profile whose name is not already shown elsewhere
    /// (not in the main list and not inside the managed block) — non-creds profiles, and creds-backed
    /// profiles with no account/role. Labeled (credential, account name, role, region) when those can
    /// be read. Returned in name order so the list is stable.
    public static func unmanaged(_ profiles: [AWSProfile], config: AppConfig,
                                 excludingNames: Set<String>) -> [UnmanagedProfile] {
        profiles
            .filter { !excludingNames.contains($0.name) }
            .map { profile in
                let accountName = profile.accountID.flatMap { id -> String? in
                    let name = config.integration?.accountDisplayName(accountID: id, fallback: "") ?? ""
                    return name.isEmpty ? nil : name
                }
                return UnmanagedProfile(name: profile.name, credentialName: profile.credentialName,
                                        accountDisplayName: accountName, roleName: profile.roleName, region: profile.region)
            }
            .sorted { $0.name < $1.name }
    }

    /// Classifies profiles against the configured integration and drops any whose credential is not
    /// one of the two configured tiers.
    public static func classify(_ profiles: [AWSProfile], config: AppConfig) -> [ClassifiedProfile] {
        profiles.compactMap { profile in
            guard let credentialName = profile.credentialName,
                  let match = config.lookupCredential(credentialName) else { return nil }
            let accountName = match.integration.accountDisplayName(accountID: profile.accountID, fallback: profile.name)
            return ClassifiedProfile(
                profile: profile,
                tier: match.tier,
                accountID: profile.accountID,
                accountDisplayName: accountName,
                roleName: profile.roleName,
                isProduction: match.integration.isProduction(accountID: profile.accountID))
        }
    }

    /// Groups classified profiles by account (exactly as the portal returns them — no env/org
    /// headers, no name guessing), sorted alphabetically by account name. Within an account, the
    /// read-only and operator profiles for the same role are paired into one `RoleEntry`.
    public static func group(_ classified: [ClassifiedProfile], managedProfileNames: Set<String> = []) -> [AccountGroup] {
        // The app-owned [default] (the active-default block) mirrors the active profile's
        // credential_process, so it names the same account and role. It is not a profile of its own:
        // it must never be shown in place of the real profile or counted as a duplicate.
        let classified = classified.filter { !isManagedDefault($0.profile.name, managedProfileNames: managedProfileNames) }
        let byAccount = Dictionary(grouping: classified, by: { $0.accountID ?? $0.accountDisplayName })
        return byAccount.map { _, profiles in
            let accountID = profiles.first?.accountID
            let name = profiles.first?.accountDisplayName ?? (accountID ?? "account")
            let isProduction = profiles.contains { $0.isProduction }
            let byRole = Dictionary(grouping: profiles, by: { $0.roleName ?? $0.profile.name })
            let roles = byRole.map { roleName, roleProfiles -> RoleEntry in
                // Prefer a managed profile for each tier when both a managed and a hand-written one
                // exist, so the managed pairing stays stable; the badge reflects the chosen profile.
                let read = pick(roleProfiles, tier: .readOnly, preferManaged: managedProfileNames)
                let op = pick(roleProfiles, tier: .operator, preferManaged: managedProfileNames)
                let region = read?.profile.region ?? op?.profile.region
                    ?? roleProfiles.compactMap { $0.profile.region }.first
                return RoleEntry(roleName: roleName, readOnlyProfileName: read?.profile.name,
                                 operatorProfileName: op?.profile.name,
                                 readOnlyIsHandWritten: read.map { !managedProfileNames.contains($0.profile.name) } ?? false,
                                 operatorIsHandWritten: op.map { !managedProfileNames.contains($0.profile.name) } ?? false,
                                 region: region,
                                 readOnlyDuplicateNames: duplicateNames(roleProfiles, tier: .readOnly),
                                 operatorDuplicateNames: duplicateNames(roleProfiles, tier: .operator),
                                 readOnlyRegion: read?.profile.region,
                                 operatorRegion: op?.profile.region)
            }.sorted { $0.roleName < $1.roleName }
            return AccountGroup(accountID: accountID, accountDisplayName: name, isProduction: isProduction, roles: roles)
        }
        .sorted { lhs, rhs in
            if lhs.accountDisplayName != rhs.accountDisplayName { return lhs.accountDisplayName < rhs.accountDisplayName }
            return (lhs.accountID ?? "") < (rhs.accountID ?? "")
        }
    }

    /// Chooses the profile name to show for `tier` within a role. A managed profile wins over a
    /// hand-written one so the managed pairing stays stable when both exist. When several
    /// hand-written profiles of the tier share the role, the one that is the twin of a profile in the
    /// other tier wins (see `isAgentTwin`), so a leftover like a bare `agent` profile never hides
    /// `agent-<personal>`. Otherwise the first one in ~/.aws/config order is shown.
    private static func pick(_ profiles: [ClassifiedProfile], tier: CredentialTier,
                             preferManaged managedProfileNames: Set<String>) -> ClassifiedProfile? {
        let candidates = profiles.filter { $0.tier == tier }
        if let managed = candidates.first(where: { managedProfileNames.contains($0.profile.name) }) {
            return managed
        }
        guard candidates.count > 1 else { return candidates.first }
        let otherNames = profiles.filter { $0.tier != tier }.map(\.profile.name)
        let twin = candidates.first { candidate in
            otherNames.contains { other in
                tier == .readOnly
                    ? isAgentTwin(agent: candidate.profile.name, personal: other)
                    : isAgentTwin(agent: other, personal: candidate.profile.name)
            }
        }
        return twin ?? candidates.first
    }

    /// True for the `[default]` section credsd-app owns (declared inside a managed block, which only
    /// the active-default block does). A `[default]` the user wrote outside the markers is theirs and
    /// is grouped like any other profile.
    static func isManagedDefault(_ name: String, managedProfileNames: Set<String>) -> Bool {
        name == "default" && managedProfileNames.contains("default")
    }

    /// True when `agent` is the Agent twin of the Personal profile `personal` by name: either
    /// `agent-<personal>` (the common hand-written convention) or `<personal>-ro` (the name
    /// credsd-app generates).
    public static func isAgentTwin(agent: String, personal: String) -> Bool {
        agent == "agent-\(personal)" || agent == "\(personal)-ro"
    }

    /// Every profile name of `tier` in the role when there is more than one, in file order.
    private static func duplicateNames(_ profiles: [ClassifiedProfile], tier: CredentialTier) -> [String] {
        let names = profiles.filter { $0.tier == tier }.map(\.profile.name)
        return names.count > 1 ? names : []
    }

    /// Case-insensitive filter over account name, role names, and the tier profile names, for the
    /// search field (search matches profile name, account name, and role).
    public static func filterGroups(_ groups: [AccountGroup], query: String) -> [AccountGroup] {
        let trimmed = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !trimmed.isEmpty else { return groups }
        return groups.compactMap { group in
            if group.accountDisplayName.lowercased().contains(trimmed) { return group }
            let roles = group.roles.filter { role in
                if role.roleName.lowercased().contains(trimmed) { return true }
                return [role.readOnlyProfileName, role.operatorProfileName]
                    .compactMap { $0?.lowercased() }
                    .contains { $0.contains(trimmed) }
            }
            guard !roles.isEmpty else { return nil }
            return AccountGroup(accountID: group.accountID, accountDisplayName: group.accountDisplayName,
                                isProduction: group.isProduction, roles: roles)
        }
    }
}
