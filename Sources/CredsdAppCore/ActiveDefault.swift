import Foundation

/// A one-time record that credsd-app has taken over `[default]` in ~/.aws/config (the
/// click-to-activate model). It keeps the user's original `[default]` bytes verbatim
/// so "Give [default] back" can restore them exactly, and the region/output to use while nothing is
/// active, so deactivating always restores the user's preferred region/output rather than the last
/// active profile's region.
public struct DefaultTakeover: Codable, Sendable, Equatable {
    /// The verbatim lines of the user's hand-written `[default]` section at takeover time, or "" when
    /// there was no `[default]` at all. Used only to restore on "Give [default] back".
    public var originalDefaultSection: String
    /// The region to put on `[default]` when nothing is active (from the user's original default).
    public var preservedRegion: String?
    /// The output format to keep on `[default]` in both states (from the user's original default).
    public var preservedOutput: String?

    public init(originalDefaultSection: String, preservedRegion: String? = nil, preservedOutput: String? = nil) {
        self.originalDefaultSection = originalDefaultSection
        self.preservedRegion = preservedRegion
        self.preservedOutput = preservedOutput
    }
}

/// the engine that makes credsd-app own `[default]` in ~/.aws/config so a single click chooses
/// the active profile and new terminals pick it up with no export (click-to-activate model). Everything here is
/// a PURE text transform — no file I/O — so takeover, activate, deactivate and give-back are fully
/// unit-tested; the app layer only reads the file, calls one of these, and writes through
/// `AWSConfigFile.safeWrite`.
///
/// Why own `[default]`: the AWS CLI/SDKs use the `[default]` profile when none is named, and a
/// config profile's `credential_process` is run to fetch credentials, so writing the active
/// profile's `credential_process` into `[default]` makes every tool that forgets `--profile` use the
/// active profile — and clearing it leaves nothing connected by default.
/// Refs: AWS CLI configuration — credential precedence and `credential_process`
/// (https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-files.html,
/// https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-sourcing-external.html).
public enum ActiveDefault {
    /// The integration-id slot used for the managed-block markers, so the one `[default]` block is
    /// distinct from any integration's managed block and reuses the shared marker/merge helpers.
    public static let blockID = "active-default"

    public static func beginMarker() -> String { ManagedConfigBlock.beginMarker(integrationID: blockID) }
    public static func endMarker() -> String { ManagedConfigBlock.endMarker(integrationID: blockID) }

    // MARK: Ownership state

    /// True when credsd-app already owns `[default]` (the managed active-default block is present).
    public static func isOwned(configText: String) -> Bool {
        configText.components(separatedBy: "\n")
            .contains { $0.trimmingCharacters(in: .whitespaces) == beginMarker() }
    }

    /// The profile name currently active, read back from the `# active:` marker inside the block, or
    /// nil when nothing is active (or credsd-app does not own `[default]`).
    public static func activeProfileName(in configText: String) -> String? {
        markerValue("# active:", in: configText).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// the tier of the active profile, read back from the `# tier:` marker inside the block, so
    /// expiry and session checks can deactivate BY TIER even when the active profile is not in the
    /// discovered row list. Nil when nothing is active or the block predates the tier marker.
    public static func activeTier(in configText: String) -> CredentialTier? {
        markerValue("# tier:", in: configText).flatMap(CredentialTier.init(rawValue:))
    }

    /// Reads the value after a `# key:` comment marker, scanning ONLY the lines between the managed
    /// active-default block's begin/end markers (first match). Restricting the scan to the block means
    /// a `# active:` or `# tier:` comment a user wrote elsewhere in the file can never fake an active
    /// profile or tier. Returns nil when credsd-app does not own `[default]`.
    private static func markerValue(_ marker: String, in configText: String) -> String? {
        var insideBlock = false
        for raw in configText.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line == beginMarker() { insideBlock = true; continue }
            if line == endMarker() { break }
            if insideBlock, line.hasPrefix(marker) {
                return line.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    // MARK: Takeover

    public struct TakeoverPlan: Sendable, Equatable {
        /// The new config text: the user's own `[default]` removed, the managed active-default block
        /// added in the deactivated state (nothing connected).
        public let newConfigText: String
        /// What to persist so the takeover can be rolled back and deactivation restores region/output.
        public let takeover: DefaultTakeover
        /// A unified diff (old → new) to show in the one-time confirm sheet.
        public let diff: String
        /// names of profiles that declare `source_profile = default`. Once credsd-app owns
        /// `[default]`, those profiles would source whatever is active, so the confirm sheet warns
        /// and lists them. Empty when none do.
        public let profilesSourcingDefault: [String]
    }

    /// the names of every profile section that sets `source_profile = default` — i.e. profiles
    /// that derive their credentials from `[default]`. After takeover, `[default]` is whatever
    /// credsd-app has active, so these profiles follow the active profile; the takeover sheet lists
    /// them so the change is never silent. Managed-block sections are ignored.
    public static func profilesSourcingDefault(in configText: String) -> [String] {
        var names: [String] = []
        var insideManaged = false
        var current: String?
        for raw in configText.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("# >>> credsd-app managed block") { insideManaged = true; continue }
            if line.hasPrefix("# <<< credsd-app managed block") { insideManaged = false; continue }
            if let section = INIHeader.sectionName(from: raw) {
                current = insideManaged ? nil : AWSConfigParser.profileName(fromSection: section)
                continue
            }
            guard let name = current, name != "default" else { continue }
            if let kv = INILine.keyValue(raw), kv.key == "source_profile", kv.value == "default",
               !names.contains(name) {
                names.append(name)
            }
        }
        return names
    }

    public enum TakeoverError: Error, Equatable, CustomStringConvertible {
        case alreadyOwned
        case defaultHasStaticKeys
        public var description: String {
            switch self {
            case .alreadyOwned: return "credsd-app already owns [default]."
            case .defaultHasStaticKeys:
                return "Your [default] holds static AWS keys. credsd-app won't move long-lived secrets; "
                     + "remove them from [default] (or move them to a named profile) first."
            }
        }
    }

    /// Plans the one-time takeover: move the user's hand-written `[default]` (its region and output)
    /// into the managed block and leave `[default]` empty of credentials, so nothing is connected
    /// until the user activates a profile. The user's original `[default]` is captured verbatim for
    /// "Give [default] back". Fails only when credsd-app already owns `[default]`.
    public static func takeoverPlan(configText: String) -> Result<TakeoverPlan, TakeoverError> {
        if isOwned(configText: configText) { return .failure(.alreadyOwned) }
        let original = sectionLinesOutsideManagedBlocks(named: "default", in: configText)
        let fields = defaultFields(fromSectionLines: original ?? [])
        // never copy long-lived secrets out of the user's hand-written [default]. If it carries
        // static AWS keys, refuse the takeover rather than moving them into the managed block.
        if fields.hasStaticKeys { return .failure(.defaultHasStaticKeys) }
        let takeover = DefaultTakeover(
            originalDefaultSection: (original ?? []).joined(separator: "\n"),
            preservedRegion: fields.region,
            preservedOutput: fields.output)
        let withoutUserDefault = removingSectionOutsideManagedBlocks(named: "default", from: configText)
        let block = deactivatedBlock(takeover: takeover)
        let newConfig = (try? ManagedConfigBlock.merge(existingConfig: withoutUserDefault, newBlock: block, integrationID: blockID))
            ?? appending(block: block, to: withoutUserDefault)
        let diff = ConfigDiff.unified(old: configText, new: newConfig, label: "config")
        return .success(TakeoverPlan(newConfigText: newConfig, takeover: takeover, diff: diff,
                                     profilesSourcingDefault: profilesSourcingDefault(in: configText)))
    }

    // MARK: Activate / deactivate / give back

    public enum ActivationError: Error, Equatable, CustomStringConvertible {
        case notOwned
        case emptyCredentialProcess
        case credentialProcessContainsNewline
        case credentialProcessAlreadyHasKey
        case credentialProcessNotCanonical(String)
        case invalidRegion(String)
        case resultNotParseable(String)

        public var description: String {
            switch self {
            case .notOwned:
                return "credsd-app does not own [default]; take it over first."
            case .emptyCredentialProcess:
                return "The profile has no credential_process to copy; nothing was changed."
            case .credentialProcessContainsNewline:
                return "The credential_process value spans multiple lines; refusing to write it."
            case .credentialProcessAlreadyHasKey:
                return "The credential_process value already includes its key; refusing to write it twice."
            case .credentialProcessNotCanonical(let detail):
                return "Refused: \(detail)"
            case .invalidRegion(let region):
                return "Refused: '\(region)' is not a valid AWS region."
            case .resultNotParseable(let detail):
                return "Refused: the resulting [default] would not parse — \(detail)"
            }
        }
    }

    /// Writes the active profile's `credential_process` VALUE (the bare command, no `credential_process = `
    /// key — `activatedBlock` adds the key) and region into `[default]`. Requires that credsd-app
    /// already owns `[default]`. The merged config is validated with `AWSConfigValidator` before it is
    /// returned, so a block the AWS CLI could not parse is refused rather than written.
    public static func activate(configText: String, profileName: String, credentialProcessValue: String,
                                region: String?, takeover: DefaultTakeover, tier: CredentialTier? = nil) throws -> String {
        guard isOwned(configText: configText) else { throw ActivationError.notOwned }
        let block = try activatedBlock(profileName: profileName, credentialProcessValue: credentialProcessValue,
                                       region: region ?? takeover.preservedRegion, output: takeover.preservedOutput,
                                       tier: tier)
        let merged = try ManagedConfigBlock.merge(existingConfig: configText, newBlock: block, integrationID: blockID)
        if case .failure(let error) = AWSConfigValidator.validate(merged) {
            throw ActivationError.resultNotParseable(error.description)
        }
        return merged
    }

    /// Empties `[default]` of credentials, restoring the user's preferred region/output. A no-op when
    /// credsd-app does not own `[default]`.
    public static func deactivate(configText: String, takeover: DefaultTakeover) -> String {
        guard isOwned(configText: configText) else { return configText }
        let block = deactivatedBlock(takeover: takeover)
        return (try? ManagedConfigBlock.merge(existingConfig: configText, newBlock: block, integrationID: blockID)) ?? configText
    }

    /// Restores the user's original `[default]` from the takeover RECORD when credsd-app's managed
    /// block is already gone (so `giveBack` would be a no-op) but no real `[default]` exists in the
    /// file. Returns nil when there is nothing to restore — a real `[default]` already exists, or the
    /// record has no captured original. This closes the gap where "Give [default] back" cleared
    /// the saved record without putting the user's default back.
    public static func restoreOriginalDefaultIfMissing(configText: String, takeover: DefaultTakeover) -> String? {
        guard !takeover.originalDefaultSection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        guard sectionLinesOutsideManagedBlocks(named: "default", in: configText) == nil else { return nil }
        var result = configText
        if !result.isEmpty && !result.hasSuffix("\n") { result += "\n" }
        if !result.isEmpty { result += "\n" }
        return result + takeover.originalDefaultSection + "\n"
    }

    /// Removes credsd-app's managed `[default]` block and restores the user's original `[default]`
    /// verbatim ("Give [default] back"). A no-op when credsd-app does not own `[default]`.
    public static func giveBack(configText: String, takeover: DefaultTakeover) -> String {
        guard isOwned(configText: configText) else { return configText }
        var result = ManagedConfigBlock.removeManagedBlock(integrationID: blockID, from: configText)
        let original = takeover.originalDefaultSection.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty else { return result }
        // only skip re-adding the original when a REAL `[default]` section already exists OUTSIDE
        // every managed block. The old substring check for "[default]" was fooled by the string
        // appearing in a comment or value, which could drop the user's saved default on give-back.
        if sectionLinesOutsideManagedBlocks(named: "default", in: result) != nil { return result }
        if !result.isEmpty && !result.hasSuffix("\n") { result += "\n" }
        if !result.isEmpty { result += "\n" }
        return result + takeover.originalDefaultSection + "\n"
    }

    // MARK: Launch repair

    /// Launch safety: if credsd-app owns `[default]` but the config does NOT parse — e.g. a
    /// block written by an older build that emitted a key-less `credential_process` line — return a
    /// repaired config with the managed block rewritten in the deactivated state (always parseable),
    /// so the AWS CLI works again and nothing is active. Returns nil when the config already parses,
    /// when credsd-app does not own `[default]`, or when the breakage is outside the managed block
    /// (so rewriting the block would not fix it) — in which case the caller must not write.
    public static func repairedConfigIfInvalid(configText: String, takeover: DefaultTakeover) -> String? {
        guard isOwned(configText: configText) else { return nil }
        if AWSConfigValidator.isValid(configText) { return nil }
        let block = deactivatedBlock(takeover: takeover)
        guard let repaired = try? ManagedConfigBlock.merge(existingConfig: configText, newBlock: block, integrationID: blockID),
              AWSConfigValidator.isValid(repaired) else { return nil }
        return repaired
    }

    // MARK: Credentials-file refusal

    /// `~/.aws/credentials` wins over `~/.aws/config` for `[default]`, so a static-key
    /// `[default]` there would shadow the one credsd-app manages. Activation must refuse when the
    /// credentials file has a `[default]` carrying static keys.
    /// Ref: AWS CLI — credentials precedence
    /// (https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-files.html).
    public static func credentialsFileBlocksActivation(credentialsText: String) -> Bool {
        guard let lines = sectionLines(named: "default", in: credentialsText) else { return false }
        return defaultFields(fromSectionLines: lines).hasStaticKeys
    }

    // MARK: Block rendering

    static func deactivatedBlock(takeover: DefaultTakeover) -> String {
        var lines = [
            beginMarker(),
            "# credsd-app's [default] has no credentials. Other sources (credentials file, AWS_PROFILE)",
            "# may still apply. Use 'Give [default] back' in Settings to restore your own default.",
            "[default]",
        ]
        if let region = takeover.preservedRegion, !region.isEmpty { lines.append("region = \(region)") }
        if let output = takeover.preservedOutput, !output.isEmpty { lines.append("output = \(output)") }
        lines.append(endMarker())
        return lines.joined(separator: "\n")
    }

    /// Builds the activated managed block. It emits the `credential_process = ` KEY itself and takes
    /// only the bare command VALUE, so a caller can never produce a key-less `[default]` line (the
    /// field bug). The value is rejected when it is empty, spans lines, already carries the key, is not
    /// the exact canonical `creds get …` form (— control chars, repeated/extra/reordered tokens), or
    /// when a region is supplied that is not a well-formed AWS region.
    static func activatedBlock(profileName: String, credentialProcessValue: String,
                               region: String?, output: String?, tier: CredentialTier? = nil) throws -> String {
        guard !credentialProcessValue.contains("\n") else { throw ActivationError.credentialProcessContainsNewline }
        let value = credentialProcessValue.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { throw ActivationError.emptyCredentialProcess }
        if let equals = value.firstIndex(of: "=") {
            let head = value[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            if head == "credential_process" { throw ActivationError.credentialProcessAlreadyHasKey }
        }
        // prove the value is EXACTLY what CredentialProcessLine.build would produce from its own
        // fields, so an edited/injected line is refused rather than written into [default].
        do {
            _ = try CredentialProcessLine.parseCanonical(value)
        } catch {
            throw ActivationError.credentialProcessNotCanonical("\(error)")
        }
        if let region, !region.isEmpty, !IntegrationValidation.isValidRegion(region) {
            throw ActivationError.invalidRegion(region)
        }
        var lines = [
            beginMarker(),
            "# credsd-app owns [default]. Active profile set by clicking a row in credsd-app.",
            "# active: \(profileName)",
        ]
        if let tier { lines.append("# tier: \(tier.rawValue)") }
        lines.append(contentsOf: [
            "[default]",
            "credential_process = \(value)",
        ])
        if let region, !region.isEmpty { lines.append("region = \(region)") }
        if let output, !output.isEmpty { lines.append("output = \(output)") }
        lines.append(endMarker())
        return lines.joined(separator: "\n")
    }

    // MARK: INI section helpers

    struct DefaultFields: Equatable {
        var region: String?
        var output: String?
        var hasStaticKeys: Bool
    }

    /// Reads `region`, `output`, and whether any static credential key is present, from the body
    /// lines of a `[default]` section (the header line may be included and is ignored).
    static func defaultFields(fromSectionLines sectionLines: [String]) -> DefaultFields {
        var fields = DefaultFields(region: nil, output: nil, hasStaticKeys: false)
        let staticKeys = ["aws_access_key_id", "aws_secret_access_key", "aws_session_token"]
        for raw in sectionLines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") || line.hasPrefix("#") || line.isEmpty { continue }
            guard let kv = INILine.keyValue(raw) else { continue }
            switch kv.key {
            case "region": fields.region = kv.value
            case "output": fields.output = kv.value
            case let k where staticKeys.contains(k): fields.hasStaticKeys = true
            default: break
            }
        }
        return fields
    }

    /// The raw lines (header + body) of the first `[name]` section anywhere in `text`.
    static func sectionLines(named name: String, in text: String) -> [String]? {
        collectSection(named: name, in: text, outsideManagedBlocksOnly: false)
    }

    /// The raw lines of the first `[name]` section that lies OUTSIDE every credsd-app managed block.
    static func sectionLinesOutsideManagedBlocks(named name: String, in text: String) -> [String]? {
        collectSection(named: name, in: text, outsideManagedBlocksOnly: true)
    }

    private static func collectSection(named name: String, in text: String,
                                       outsideManagedBlocksOnly: Bool) -> [String]? {
        let lines = text.components(separatedBy: "\n")
        var insideManaged = false
        var collecting = false
        var collected: [String] = []
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("# >>> credsd-app managed block") { insideManaged = true; if collecting { break }; continue }
            if line.hasPrefix("# <<< credsd-app managed block") { insideManaged = false; continue }
            if let section = INIHeader.sectionName(from: raw) {
                if collecting { break } // reached the next section
                let matches = AWSConfigParser.profileName(fromSection: section) == name
                    && (!outsideManagedBlocksOnly || !insideManaged)
                if matches { collecting = true; collected.append(raw) }
                continue
            }
            if collecting { collected.append(raw) }
        }
        return collecting ? collected : nil
    }

    /// Removes the first `[name]` section outside managed blocks, dropping a single blank line before
    /// it for tidiness. Lines inside any managed block are untouched.
    static func removingSectionOutsideManagedBlocks(named name: String, from text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        var insideManaged = false
        var result: [String] = []
        var index = 0
        while index < lines.count {
            let raw = lines[index]
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("# >>> credsd-app managed block") { insideManaged = true; result.append(raw); index += 1; continue }
            if line.hasPrefix("# <<< credsd-app managed block") { insideManaged = false; result.append(raw); index += 1; continue }
            if !insideManaged, let section = INIHeader.sectionName(from: raw),
               AWSConfigParser.profileName(fromSection: section) == name {
                if result.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { result.removeLast() }
                index += 1
                while index < lines.count {
                    let next = lines[index].trimmingCharacters(in: .whitespaces)
                    if next.hasPrefix("# >>> credsd-app managed block") || INIHeader.sectionName(from: lines[index]) != nil { break }
                    index += 1
                }
                continue
            }
            result.append(raw)
            index += 1
        }
        return result.joined(separator: "\n")
    }

    private static func appending(block: String, to config: String) -> String {
        var merged = config
        if !merged.isEmpty && !merged.hasSuffix("\n") { merged += "\n" }
        if !merged.isEmpty { merged += "\n" }
        return merged + block + "\n"
    }
}
