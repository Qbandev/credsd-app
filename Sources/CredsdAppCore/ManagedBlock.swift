import Foundation

public enum ManagedBlockError: Error, Equatable, CustomStringConvertible {
    case duplicateBeginMarker
    case missingEndMarker
    case sectionConflict([String])

    public var description: String {
        switch self {
        case .duplicateBeginMarker:
            return "~/.aws/config has more than one credsd-app begin marker for this block. Fix it by hand first; nothing was written."
        case .missingEndMarker:
            return "~/.aws/config has a credsd-app begin marker without its end marker. Fix it by hand first; nothing was written."
        case .sectionConflict(let names):
            let list = names.map { "[\($0)]" }.joined(separator: ", ")
            return "~/.aws/config already defines \(list) outside credsd-app's markers. "
                + "AWS tooling rejects a duplicate section, so credsd-app will not add it. "
                + "Rename or remove the existing section first; nothing was written."
        }
    }
}

/// Assembles and merges a credsd-app-managed block in ~/.aws/config. The merge only ever touches
/// lines between the integration's begin/end markers; everything outside is preserved verbatim.
/// If the markers are malformed (missing end, or duplicated begin) the merge refuses to run so no
/// user line is ever deleted.
public enum ManagedConfigBlock {
    public static func beginMarker(integrationID: String) -> String {
        "# >>> credsd-app managed block (\(integrationID)) >>> DO NOT EDIT INSIDE"
    }

    public static func endMarker(integrationID: String) -> String {
        "# <<< credsd-app managed block (\(integrationID)) <<<"
    }

    /// One profile Refresh roles considered, with what it decided to do with it.
    /// Lets the review window show a structured table of only the NEW profiles, and collapsed lists
    /// of the already-configured and not-allowed ones, instead of a single wall of diff text. The
    /// account id is kept for keying/selection but is masked wherever it is shown.
    public struct PlannedProfile: Sendable, Equatable, Identifiable {
        public enum Disposition: String, Sendable, Equatable {
            case new                // would be written
            case alreadyConfigured  // the user already has this (credential, account, role)
            case alreadyManaged     // already in credsd-app's block and still discovered — kept as-is
            case notAllowed         // creds would refuse the pair (ROLE_NOT_ALLOWED)
            case unknownAllowList    // the credential's allow-list could not be read
            case nameCollision      // a section with this name already exists outside the block
        }
        public var id: String { "\(name)\t\(accountID)\t\(role)\t\(tier.rawValue)" }
        public let name: String
        public let tier: CredentialTier
        public let accountID: String
        public let accountName: String
        public let role: String
        public let region: String
        public let disposition: Disposition

        public init(name: String, tier: CredentialTier, accountID: String, accountName: String,
                    role: String, region: String, disposition: Disposition) {
            self.name = name
            self.tier = tier
            self.accountID = accountID
            self.accountName = accountName
            self.role = role
            self.region = region
            self.disposition = disposition
        }
    }

    public struct Rendered: Sendable, Equatable {
        public let text: String
        /// Account/role pairs skipped because a value failed validation or was already configured.
        public let skipped: [String]
        /// profiles skipped because creds would refuse the pair (not the credential's stored or
        /// `--allow-role` pair), counted so the preview can say "N roles not allowed by creds".
        public let notAllowedCount: Int
        /// profiles skipped because the credential's allow-list is unknown (unreadable file,
        /// unsupported creds version, or an unparseable table), so Refresh roles wrote nothing for them.
        public let unknownAllowListCount: Int
        /// every profile considered, with its disposition, for the structured review.
        public let plannedProfiles: [PlannedProfile]

        public init(text: String, skipped: [String], notAllowedCount: Int = 0, unknownAllowListCount: Int = 0,
                    plannedProfiles: [PlannedProfile] = []) {
            self.text = text
            self.skipped = skipped
            self.notAllowedCount = notAllowedCount
            self.unknownAllowListCount = unknownAllowListCount
            self.plannedProfiles = plannedProfiles
        }
    }

    /// Builds the full managed block (markers + generated profiles) for the accounts each signed-in
    /// tier listed with its own credential. For each (account, role) it writes one profile per tier
    /// that listed it (read-only and operator), so each role row in the UI can offer Agent and/or
    /// Personal. A tier that was not listed contributes nothing. A profile is skipped
    /// and reported when a value is invalid, when its (credential, account, role) is already
    /// configured, or when its profile name would duplicate a section the user has outside the
    /// markers (which AWS tooling would reject).
    public static func render(
        accountsByTier: [CredentialTier: [DiscoveredAccount]],
        integration: Integration,
        credsGetPath: String,
        reservedSectionNames: Set<String> = [],
        existingPairs: Set<String> = [],
        allowList: CredsAllowList? = nil,
        previouslyManagedNames: Set<String> = []
    ) -> Rendered {
        var sections: [String] = [beginMarker(integrationID: integration.id)]
        sections.append("# Generated by credsd-app's Update account list. Edit integration settings, not this block.")
        var usedNames = Set<String>()
        var skipped: [String] = []
        var notAllowedCount = 0
        var unknownAllowListCount = 0
        var plannedProfiles: [PlannedProfile] = []
        func plan(_ profile: ManagedProfileGenerator.GeneratedProfile, _ accountName: String,
                  _ disposition: PlannedProfile.Disposition) {
            plannedProfiles.append(PlannedProfile(
                name: profile.name, tier: profile.tier, accountID: profile.accountID, accountName: accountName,
                role: profile.role, region: profile.region, disposition: disposition))
        }
        // one entry per (account, role), with the tiers whose own listing held it.
        struct Pair: Hashable { let accountID: String; let accountName: String; let role: String }
        var tiersByPair: [Pair: Set<CredentialTier>] = [:]
        for (tier, accounts) in accountsByTier {
            for account in accounts {
                for role in account.roles {
                    tiersByPair[Pair(accountID: account.accountID, accountName: account.accountName, role: role), default: []].insert(tier)
                }
            }
        }
        for pair in tiersByPair.keys.sorted(by: { ($0.accountName, $0.role, $0.accountID) < ($1.accountName, $1.role, $1.accountID) }) {
            let generated: [ManagedProfileGenerator.GeneratedProfile]
            do {
                generated = try ManagedProfileGenerator.profiles(
                    accountID: pair.accountID, accountName: pair.accountName, role: pair.role,
                    integration: integration, credsGetPath: credsGetPath,
                    tiers: tiersByPair[pair] ?? [], usedNames: &usedNames)
            } catch {
                skipped.append("\(pair.accountName) / \(pair.role)")
                continue
            }
            for profile in generated {
                // a pair creds would refuse (ROLE_NOT_ALLOWED), or one whose allow-list is
                // unknown, is never written; each is counted so the preview can explain why.
                if let allowList {
                    switch allowList.decision(credential: profile.credential, accountID: profile.accountID, role: profile.role) {
                    case .allowed: break
                    case .notAllowed: notAllowedCount += 1; plan(profile, pair.accountName, .notAllowed); continue
                    case .unknown: unknownAllowListCount += 1; plan(profile, pair.accountName, .unknownAllowList); continue
                    }
                }
                let pairKey = ManagedConfigBlock.pairKey(credential: profile.credential, accountID: profile.accountID, role: profile.role)
                if existingPairs.contains(pairKey) {
                    skipped.append("\(pair.accountName) / \(pair.role) (\(profile.tier.displayName) already configured)")
                    plan(profile, pair.accountName, .alreadyConfigured)
                } else if reservedSectionNames.contains("profile \(profile.name)") {
                    skipped.append("\(pair.accountName) / \(pair.role) (\(profile.name) already exists)")
                    plan(profile, pair.accountName, .nameCollision)
                } else {
                    // a profile already in credsd-app's own block that is still discovered is
                    // re-rendered and marked .alreadyManaged (not .new), so the review treats it as
                    // "already set up" and the keep-set always keeps it — unticking never deletes it.
                    sections.append(profile.text)
                    plan(profile, pair.accountName,
                         previouslyManagedNames.contains(profile.name) ? .alreadyManaged : .new)
                }
            }
        }
        // the integration block never writes `[default]`. `[default]` ownership lives solely in
        // the ActiveDefault engine (click-to-activate), so there is never a second `[default]`.
        sections.append(endMarker(integrationID: integration.id))
        return Rendered(text: sections.joined(separator: "\n\n"), skipped: skipped,
                        notAllowedCount: notAllowedCount, unknownAllowListCount: unknownAllowListCount,
                        plannedProfiles: plannedProfiles)
    }

    /// Earlier versions wrote a separate `sso-session-<name>` marked block holding an
    /// `[sso-session <name>]` section for the AWS CLI sign-in that discovery used. Discovery now asks
    /// credsd, so those blocks are dead weight: returns `config` without them, or nil when there is
    /// nothing to remove. A block is kept when a profile outside it still points at its session
    /// (`sso_session = <name>`), since removing it would break that hand-written profile. Hand-written
    /// `[sso-session]` sections carry no credsd-app markers and are never touched.
    public static func removingLegacySsoSessionBlocks(from config: String) -> String? {
        let affixes = beginMarker(integrationID: "\u{1}").components(separatedBy: "\u{1}")
        let idPrefix = affixes[0] + "sso-session-"
        var result = config
        for line in config.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix(idPrefix), trimmed.hasSuffix(affixes[1]) else { continue }
            let id = String(trimmed.dropFirst(affixes[0].count).dropLast(affixes[1].count))
            let session = String(id.dropFirst("sso-session-".count))
            let withoutBlock = removeManagedBlock(integrationID: id, from: result)
            let referenced = withoutBlock.components(separatedBy: "\n").contains { raw in
                let parts = raw.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                return parts.count == 2 && parts[0] == "sso_session" && parts[1] == session
            }
            if !referenced { result = withoutBlock }
        }
        return result == config ? nil : result
    }

    /// Removes the marked block for `integrationID` (begin marker … end marker, inclusive), leaving
    /// every other line untouched. A no-op if the block is absent or its markers malformed.
    public static func removeManagedBlock(integrationID: String, from config: String) -> String {
        let begin = beginMarker(integrationID: integrationID)
        let end = endMarker(integrationID: integrationID)
        let lines = config.components(separatedBy: "\n")
        guard let beginIndex = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == begin }),
              let endOffset = lines[beginIndex...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == end }) else {
            return config
        }
        var start = beginIndex
        if start > 0, lines[start - 1].trimmingCharacters(in: .whitespaces).isEmpty { start -= 1 }
        let result = Array(lines[..<start]) + Array(lines[(endOffset + 1)...])
        return result.joined(separator: "\n")
    }

    /// Every `[section]` header name in `config`, inside or outside credsd-app's markers.
    public static func allSectionNames(in config: String) -> Set<String> {
        var result = Set<String>()
        for raw in config.components(separatedBy: "\n") {
            if let name = INIHeader.sectionName(from: raw) { result.insert(name) }
        }
        return result
    }

    /// M-E: the section names credsd-app must not emit for this integration — every section anywhere
    /// EXCEPT inside this integration's own managed block (so other credsd-app blocks and orphan
    /// blocks are all reserved), which stops a re-refresh producing a duplicate.
    public static func reservedSectionNames(excludingIntegrationID integrationID: String, in config: String) -> Set<String> {
        allSectionNames(in: removeManagedBlock(integrationID: integrationID, from: config))
    }

    /// The profile NAMES credsd-app owns: those declared INSIDE any credsd-app managed block,
    /// normalised the same way `AWSConfigParser` names profiles (`[profile foo]` → `foo`, `[default]`
    /// → `default`). "managed" means a section lives inside the markers — never that its
    /// `credential_process` happens to use a credsd credential — so a hand-written `[profile agent]`
    /// outside the markers is treated as the user's own, not managed.
    public static func managedProfileNames(in config: String) -> Set<String> {
        var names = Set<String>()
        var insideManaged = false
        for raw in config.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("# >>> credsd-app managed block") { insideManaged = true; continue }
            if line.hasPrefix("# <<< credsd-app managed block") { insideManaged = false; continue }
            guard insideManaged, let section = INIHeader.sectionName(from: line) else { continue }
            names.insert(AWSConfigParser.profileName(fromSection: section))
        }
        return names
    }

    /// Section names that appear OUTSIDE every credsd-app managed block in `config`. These are the
    /// user's own sections; credsd-app must never add a managed section that duplicates one of them.
    public static func sectionsOutsideManagedBlocks(in config: String) -> Set<String> {
        var result = Set<String>()
        var insideManaged = false
        for raw in config.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("# >>> credsd-app managed block") { insideManaged = true; continue }
            if line.hasPrefix("# <<< credsd-app managed block") { insideManaged = false; continue }
            guard !insideManaged, let name = INIHeader.sectionName(from: line) else { continue }
            result.insert(name)
        }
        return result
    }

    /// A stable key for a (credential, account, role) triple, used to skip pairs that already exist
    /// anywhere in ~/.aws/config. A nil credential yields a key that matches nothing real.
    public static func pairKey(credential: String?, accountID: String, role: String) -> String {
        "\(credential ?? "\u{0}")\t\(accountID)\t\(role)"
    }

    /// Every (credential, account, role) triple already present in `config`, across all profiles
    /// inside and outside credsd-app's markers, so Refresh roles never re-adds a pair the user already has.
    public static func existingPairs(in config: String) -> Set<String> {
        var result = Set<String>()
        for profile in AWSConfigParser.parse(config) {
            guard let credential = profile.credentialName,
                  let accountID = profile.accountID,
                  let role = profile.roleName else { continue }
            result.insert(pairKey(credential: credential, accountID: accountID, role: role))
        }
        return result
    }

    /// The section names a rendered managed block introduces (e.g. "profile x").
    public static func sectionNames(in block: String) -> Set<String> {
        var result = Set<String>()
        for raw in block.components(separatedBy: "\n") {
            if let name = INIHeader.sectionName(from: raw) { result.insert(name) }
        }
        return result
    }

    /// Refuses to write `newBlock` if any section it introduces already exists outside credsd-app's
    /// markers, because AWS tooling (botocore's strict configparser) rejects a config with a
    /// duplicate section and then fails every `aws`/SDK call.
    public static func assertNoSectionConflict(newBlock: String, existingConfig: String) throws {
        let conflicts = sectionNames(in: newBlock)
            .intersection(sectionsOutsideManagedBlocks(in: existingConfig))
            .sorted()
        if !conflicts.isEmpty { throw ManagedBlockError.sectionConflict(conflicts) }
    }

    /// (review-window checkboxes): returns `config` with every `[profile X]` section INSIDE this
    /// integration's managed block whose profile name is NOT in `keepProfileNames` removed, leaving
    /// the markers, any managed `[default]`, and every line outside the
    /// block untouched. Lets the review window write only the NEW profiles the user ticked without
    /// re-discovering or re-rendering. Profile names are unique, so dropping by name is unambiguous.
    public static func keepingManagedProfiles(in config: String, integrationID: String,
                                              keepProfileNames: Set<String>) -> String {
        let begin = beginMarker(integrationID: integrationID)
        let end = endMarker(integrationID: integrationID)
        let lines = config.components(separatedBy: "\n")
        guard let beginIndex = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == begin }),
              let endIndex = lines[beginIndex...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == end })
        else { return config }

        var result = Array(lines[...beginIndex])
        var dropping = false
        for raw in lines[(beginIndex + 1)..<endIndex] {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let section = INIHeader.sectionName(from: line) {
                // Keep a managed [default]; drop only an unticked [profile X].
                dropping = section.hasPrefix("profile ")
                    && !keepProfileNames.contains(AWSConfigParser.profileName(fromSection: section))
            }
            if !dropping { result.append(raw) }
        }
        result.append(contentsOf: lines[endIndex...])
        return result.joined(separator: "\n")
    }

    /// the verbatim lines of every `[profile X]` section INSIDE `integrationID`'s managed
    /// block whose profile name is in `names`, in block order. Used to carry profiles the latest
    /// discovery no longer returns into the rebuilt block, so a role refresh keeps them by default
    /// instead of silently deleting them. Returns "" when none match or the markers are missing.
    public static func managedProfileSections(integrationID: String, named names: Set<String>, in config: String) -> String {
        let begin = beginMarker(integrationID: integrationID)
        let end = endMarker(integrationID: integrationID)
        let lines = config.components(separatedBy: "\n")
        guard let beginIndex = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == begin }),
              let endIndex = lines[beginIndex...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == end })
        else { return "" }
        var collected: [String] = []
        var keeping = false
        for raw in lines[(beginIndex + 1)..<endIndex] {
            if let section = INIHeader.sectionName(from: raw) {
                keeping = section.hasPrefix("profile ")
                    && names.contains(AWSConfigParser.profileName(fromSection: section))
            }
            if keeping { collected.append(raw) }
        }
        while collected.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { collected.removeLast() }
        return collected.joined(separator: "\n")
    }

    /// Inserts `sections` (verbatim profile sections) just before the end marker of `integrationID`'s
    /// managed block in `block`, separated by a blank line. A no-op when `sections` is empty or the
    /// end marker is missing.
    public static func insertingSectionsBeforeEndMarker(_ sections: String, inBlock block: String, integrationID: String) -> String {
        guard !sections.isEmpty else { return block }
        let end = endMarker(integrationID: integrationID)
        var lines = block.components(separatedBy: "\n")
        guard let endIndex = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == end }) else { return block }
        lines.insert(contentsOf: [""] + sections.components(separatedBy: "\n"), at: endIndex)
        return lines.joined(separator: "\n")
    }

    /// Replaces an existing managed block for the integration, or appends one, without altering any
    /// line outside the markers. Throws if the markers are malformed so data is never lost.
    public static func merge(existingConfig: String, newBlock: String, integrationID: String) throws -> String {
        let begin = beginMarker(integrationID: integrationID)
        let end = endMarker(integrationID: integrationID)
        let lines = existingConfig.components(separatedBy: "\n")

        let beginIndexes = lines.indices.filter { lines[$0].trimmingCharacters(in: .whitespaces) == begin }
        guard beginIndexes.count <= 1 else { throw ManagedBlockError.duplicateBeginMarker }

        guard let beginIndex = beginIndexes.first else {
            var merged = existingConfig
            if !merged.isEmpty && !merged.hasSuffix("\n") { merged += "\n" }
            if !merged.isEmpty { merged += "\n" }
            return merged + newBlock + "\n"
        }

        guard let endIndex = lines[beginIndex...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == end }) else {
            throw ManagedBlockError.missingEndMarker
        }
        let before = Array(lines[..<beginIndex])
        let after = Array(lines[(endIndex + 1)...])
        let rebuilt = before + newBlock.components(separatedBy: "\n") + after
        return rebuilt.joined(separator: "\n")
    }
}

/// Builds injection-safe profile names and credential_process lines for discovered accounts/roles.
/// Profiles always serve credentials natively through `creds get`.
public enum ManagedProfileGenerator {
    /// An ASCII, config-safe profile slug matching [A-Za-z0-9._-]+.
    public static func slug(accountName: String, role: String) -> String {
        func clean(_ value: String) -> String {
            let mapped = value.lowercased().unicodeScalars.map { scalar -> Character in
                let isAsciiLetter = (scalar.value >= 97 && scalar.value <= 122)
                let isDigit = (scalar.value >= 48 && scalar.value <= 57)
                let isAllowed = scalar == "." || scalar == "_" || scalar == "-"
                return (isAsciiLetter || isDigit || isAllowed) ? Character(scalar) : "-"
            }
            var result = String(mapped)
            while result.contains("--") { result = result.replacingOccurrences(of: "--", with: "-") }
            return result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        }
        let base = clean(accountName)
        let roleSlug = clean(role)
        let name = roleSlug.isEmpty ? base : "\(base)-\(roleSlug)"
        return name.isEmpty ? "account" : name
    }

    public struct GeneratedProfile: Sendable, Equatable {
        public let name: String
        public let tier: CredentialTier
        public let credential: String
        public let accountID: String
        public let role: String
        public let region: String
        public let text: String
    }

    /// The profiles for a single account/role pair: one per configured tier in `tiers` (read-only, operator).
    /// The read-only profile name gets a `-ro` suffix. Validates the account id, role and credential
    /// names before rendering, dedupes names against `usedNames`, and throws on any invalid value so
    /// the caller can skip and report it. The `credential_process` line always comes from the one
    /// `CredentialProcessLine.build`.
    public static func profiles(
        accountID: String,
        accountName: String,
        role: String,
        integration: Integration,
        credsGetPath: String,
        tiers: Set<CredentialTier> = Set(CredentialTier.allCases),
        usedNames: inout Set<String>
    ) throws -> [GeneratedProfile] {
        try ConfigValueValidator.validateAccountID(accountID)
        try ConfigValueValidator.validateRoleName(role)
        let base = slug(accountName: accountName, role: role)
        var result: [GeneratedProfile] = []
        // Operator first (the primary profile keeps the plain slug), then read-only with `-ro`.
        if tiers.contains(.operator), let op = integration.operatorTier.resolvedName {
            result.append(try make(tier: .operator, credential: op, base: base, suffix: nil,
                                    accountID: accountID, role: role, integration: integration,
                                    credsGetPath: credsGetPath, usedNames: &usedNames))
        }
        if tiers.contains(.readOnly), let ro = integration.readOnlyTier.resolvedName {
            result.append(try make(tier: .readOnly, credential: ro, base: base, suffix: "ro",
                                    accountID: accountID, role: role, integration: integration,
                                    credsGetPath: credsGetPath, usedNames: &usedNames))
        }
        return result
    }

    private static func make(
        tier: CredentialTier, credential: String, base: String, suffix: String?,
        accountID: String, role: String, integration: Integration,
        credsGetPath: String, usedNames: inout Set<String>
    ) throws -> GeneratedProfile {
        let line = try CredentialProcessLine.build(credsPath: credsGetPath, credential: credential, account: accountID, role: role)
        let override = integration.profileOverrides[Integration.profileOverrideKey(accountID: accountID, roleName: role, tier: tier)]
        // A valid per-row name override wins over the generated slug; a malformed one is
        // ignored here so a bad stored value can never inject config text — the editor validates it.
        let desired: String
        if let overrideName = override?.profileName, ProfileNameValidator.isValid(overrideName), overrideName != "default" {
            desired = overrideName
        } else if let suffix {
            // the read-only twin carries the `-ro` suffix; if the operator twin's base already
            // ends in `-ro`, give it `-op` so a Personal profile can never be mistaken for an Agent one.
            desired = "\(base)-\(suffix)"
        } else if base.hasSuffix("-ro") {
            desired = "\(base)-op"
        } else {
            desired = base
        }
        let name = dedupe(desired, accountID: accountID, in: &usedNames)
        let region = (override?.region).flatMap { IntegrationValidation.isValidRegion($0) ? $0 : nil } ?? integration.defaultRegion
        let text = """
        [profile \(name)]
        # tier = \(tier.rawValue)
        credential_process = \(line)
        region = \(region)
        """
        return GeneratedProfile(name: name, tier: tier, credential: credential, accountID: accountID, role: role, region: region, text: text)
    }

    /// On a slug collision use a STABLE suffix — the last 4 digits of the account id — so the same
    /// account keeps the same profile name across refreshes, instead of an order-dependent `-2`.
    private static func dedupe(_ name: String, accountID: String, in used: inout Set<String>) -> String {
        guard used.contains(name) else { used.insert(name); return name }
        let suffix = String(accountID.suffix(4))
        var candidate = "\(name)-\(suffix)"
        var counter = 2
        while used.contains(candidate) {
            candidate = "\(name)-\(suffix)-\(counter)"
            counter += 1
        }
        used.insert(candidate)
        return candidate
    }
}

/// An ordered line diff (LCS) used to preview config changes. Output is masked for account ids so
/// a preview never reveals a 12-digit number, and a removed line is always shown even if the same
/// text also appears elsewhere in the new file.
public enum ConfigDiff {
    public static func unified(old: String, new: String, label: String) -> String {
        if old == new { return "No changes to \(label)." }
        let oldLines = old.components(separatedBy: "\n")
        let newLines = new.components(separatedBy: "\n")
        let lcs = longestCommonSubsequence(oldLines, newLines)

        var result = ["--- \(label) (current)", "+++ \(label) (proposed)"]
        var i = 0, j = 0, k = 0
        while i < oldLines.count || j < newLines.count {
            if k < lcs.count && i < oldLines.count && oldLines[i] == lcs[k]
                && j < newLines.count && newLines[j] == lcs[k] {
                result.append("  \(oldLines[i])")
                i += 1; j += 1; k += 1
            } else if i < oldLines.count && (k >= lcs.count || oldLines[i] != lcs[k]) {
                result.append("- \(oldLines[i])")
                i += 1
            } else if j < newLines.count {
                result.append("+ \(newLines[j])")
                j += 1
            }
        }
        return AccountMasker.maskTwelveDigitIDs(in: result.joined(separator: "\n"))
    }

    private static func longestCommonSubsequence(_ a: [String], _ b: [String]) -> [String] {
        let n = a.count, m = b.count
        var table = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var result: [String] = []
        var i = 0, j = 0
        while i < n && j < m {
            if a[i] == b[j] { result.append(a[i]); i += 1; j += 1 }
            else if table[i + 1][j] >= table[i][j + 1] { i += 1 }
            else { j += 1 }
        }
        return result
    }
}
