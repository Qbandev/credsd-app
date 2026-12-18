import Foundation

/// Configuration for one credential tier inside the integration. A tier may be left unused (no
/// credential name). No org-specific values are baked in.
public struct CredentialTierConfig: Codable, Sendable, Equatable {
    /// The credsd credential name for this tier. Empty or nil means the tier is unused.
    public var credentialName: String?

    public init(credentialName: String? = nil) {
        self.credentialName = credentialName
    }

    public var isUsed: Bool {
        guard let credentialName else { return false }
        return !credentialName.trimmingCharacters(in: .whitespaces).isEmpty
    }

    public var resolvedName: String? { isUsed ? credentialName : nil }
}

/// A per-row override the user set for one managed profile: a custom profile name and/or a
/// region that differ from the generated defaults. Stored in config.json and applied the next time
/// the managed block is rendered; nil fields keep the generated default.
public struct ProfileOverride: Codable, Sendable, Equatable {
    public var profileName: String?
    public var region: String?

    public init(profileName: String? = nil, region: String? = nil) {
        self.profileName = profileName
        self.region = region
    }

    public var isEmpty: Bool {
        (profileName?.isEmpty ?? true) && (region?.isEmpty ?? true)
    }
}

/// The user's single AWS IAM Identity Center integration. All fields come from the user; the app
/// ships only example placeholders, never real values. Exactly two credential tiers are managed:
/// an Agent credential and a Personal (operator) credential.
public struct Integration: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var displayName: String
    public var defaultRegion: String
    public var agentTier: CredentialTierConfig
    public var operatorTier: CredentialTierConfig
    /// Account ids treated as production. An account is production iff its id is in this list. The
    /// list is seeded once, when an account is first discovered, from `ProductionNameHeuristic` (a
    /// "prod"/"prd" name starts marked), after which it is the user's explicit choice: they can
    /// mark or unmark any account in Settings > Production and re-discovery never re-marks one they
    /// unmarked. The id is never shown in the UI, only used to decide gating.
    public var productionAccountIDs: [String]
    /// Optional account-id to display-name map (names only, never surfaced as ids).
    public var accountNames: [String: String]
    /// App-managed, not user input: the Agent credential's boundary digest, pinned after a
    /// Touch-ID-gated Agent sign-in. The boundary never gates anything; this only lets the Agent row
    /// turn amber when the live digest stops matching the pinned one. nil = nothing pinned yet.
    public var agentBoundaryDigest: String?
    /// Per-row profile-name/region overrides, keyed by `profileOverrideKey`. Applied when
    /// the managed block is rendered; an absent key keeps the generated profile name and region.
    public var profileOverrides: [String: ProfileOverride]

    /// A stable key for one managed profile (one tier of an account/role), used to look up its
    /// override. The account id is only a map key here; it is never shown.
    public static func profileOverrideKey(accountID: String, roleName: String, tier: CredentialTier) -> String {
        "\(accountID)\t\(roleName)\t\(tier.rawValue)"
    }

    public init(
        id: String = UUID().uuidString,
        displayName: String,
        defaultRegion: String,
        agentTier: CredentialTierConfig = CredentialTierConfig(),
        operatorTier: CredentialTierConfig = CredentialTierConfig(),
        productionAccountIDs: [String] = [],
        accountNames: [String: String] = [:],
        agentBoundaryDigest: String? = nil,
        profileOverrides: [String: ProfileOverride] = [:]
    ) {
        self.id = id
        self.displayName = displayName
        self.defaultRegion = defaultRegion
        self.agentTier = agentTier
        self.operatorTier = operatorTier
        self.productionAccountIDs = productionAccountIDs
        self.accountNames = accountNames
        self.agentBoundaryDigest = agentBoundaryDigest
        self.profileOverrides = profileOverrides
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        // A config saved before the SSO fields were removed may have no default region (it was
        // filled from the SSO region on save); fall back to that stored value so no profile renders
        // with an empty region. The other old SSO keys (start URL, sso-session name) are ignored.
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        let storedDefault = try c.decodeIfPresent(String.self, forKey: .defaultRegion) ?? ""
        defaultRegion = storedDefault.isEmpty ? ((try? legacy.decodeIfPresent(String.self, forKey: .ssoRegion)) ?? "") : storedDefault
        agentTier = try c.decodeIfPresent(CredentialTierConfig.self, forKey: .agentTier) ?? CredentialTierConfig()
        operatorTier = try c.decodeIfPresent(CredentialTierConfig.self, forKey: .operatorTier) ?? CredentialTierConfig()
        productionAccountIDs = try c.decodeIfPresent([String].self, forKey: .productionAccountIDs) ?? []
        accountNames = try c.decodeIfPresent([String: String].self, forKey: .accountNames) ?? [:]
        agentBoundaryDigest = try c.decodeIfPresent(String.self, forKey: .agentBoundaryDigest)
        // the old new-terminal `[default]` mirror was removed; a stored `newTerminalProfile`
        // from older builds is simply ignored (not decoded). `[default]` is now owned by the
        // ActiveDefault engine via AppConfig.defaultTakeover.
        profileOverrides = try c.decodeIfPresent([String: ProfileOverride].self, forKey: .profileOverrides) ?? [:]
    }

    /// `agentTier` is stored as "readOnlyTier", its name before the Agent rename, so every saved
    /// config.json keeps working.
    private enum CodingKeys: String, CodingKey {
        case id, displayName, defaultRegion, operatorTier, productionAccountIDs, accountNames,
             agentBoundaryDigest, profileOverrides
        case agentTier = "readOnlyTier"
    }

    private enum LegacyKeys: String, CodingKey { case ssoRegion }

    public func credentialName(for tier: CredentialTier) -> String? {
        switch tier {
        case .agent: return agentTier.resolvedName
        case .operator: return operatorTier.resolvedName
        }
    }

    /// The tier a credential name maps to, if any. A well-formed config has distinct names per tier
    /// (enforced by validation); if a name is somehow shared it resolves to the operator tier so the
    /// UI never under-states a credential's power.
    public func tier(forCredentialName name: String) -> CredentialTier? {
        if name == operatorTier.resolvedName { return .operator }
        if name == agentTier.resolvedName { return .agent }
        return nil
    }

    /// Production is driven by `productionAccountIDs`: the account is production only when its id is
    /// in that list. The list is seeded by the first-seen name heuristic and then edited by the
    /// user; this accessor itself does no name matching.
    public func isProduction(accountID: String?) -> Bool {
        guard let accountID else { return false }
        return productionAccountIDs.contains(accountID)
    }

    public func accountDisplayName(accountID: String?, fallback: String) -> String {
        guard let accountID, let mapped = accountNames[accountID], !mapped.isEmpty else { return fallback }
        return mapped
    }
}

/// the production default for a NEWLY discovered account. An account whose display name contains
/// "prod" or "prd" (case-insensitive) starts marked production, so a prod-looking account is covered
/// by the typed-`prd` gate without the user having to remember to mark it. This is only the default
/// applied once, when an account id is first seen; the user can unmark any account in
/// Settings > Production, and re-discovery never re-marks one they unmarked. Explicit marks still
/// win — the heuristic only seeds the first-seen default. (Settings > Production states this.)
public enum ProductionNameHeuristic {
    public static func looksLikeProduction(accountName: String) -> Bool {
        let name = accountName.lowercased()
        return name.contains("prod") || name.contains("prd")
    }
}
