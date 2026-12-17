import Foundation

/// The (account, role) pairs each credsd credential will actually serve. `creds get --account/--role`
/// serves ONLY a credential's stored pair or its `--allow-role` pairs; any other pair is refused as
/// `ROLE_NOT_ALLOWED`. There is no command that lists them, so credsd-app reads them, read-only and
/// best effort, from the non-secret `credentials.toml` (the `account_id`, `role_name`, and
/// `allowed_roles` of each credential's table).
///
/// the read is best effort and conservative. It parses only when `creds --version` is the
/// supported 0.4.x line. When the file is missing or unreadable (e.g. a system install a user
/// cannot read), or a credential's table uses a quoted/dotted section name or an unrecognised key,
/// that credential's allow-list is `unknown`: Refresh roles writes nothing for it and marks it in the
/// preview, instead of guessing. A credential simply absent from a readable file is also treated as
/// `unknown` — `decision` returns `.unknown` for it rather than assuming every pair is
/// allowed — so Refresh roles never writes a profile that `creds` might refuse.
/// Refs: https://github.com/aws/credential-daemon tag v0.3.0 (creds get; ROLE_NOT_ALLOWED)
///       https://github.com/aws/credential-daemon tag v0.3.0 docs (aws-idc-sso table: account_id,
///       role_name, allowed_roles; Layout callers/<uid>/credentials.toml)
public struct CredsAllowList: Sendable, Equatable {
    /// credential name → set of "<accountID>\t<role>" pairs that credential serves (a known table).
    public let pairsByCredential: [String: Set<String>]
    /// credential names whose allow-list could not be determined (unreadable file, unsupported creds
    /// version, or an unparseable table). Refresh roles writes nothing for these and marks them unknown.
    public let unknownCredentials: Set<String>
    /// credential name → the `type` value its credentials.toml table declares (e.g.
    /// `aws-idc-sso`, `aws-login`), when the table was readable and parseable. The `creds list`
    /// `kind` field cannot be used for this — in v0.3.0 it is `session_credentials`/`access_token`
    /// for every AWS credential — so the provider type is read from the table instead.
    public let typesByCredential: [String: String]

    /// credential name → the `identity_type` value its table declares (`agent` for the
    /// read-only Agent tier, a non-`agent` value such as `user` for a human/Personal tier), when the
    /// table was readable and parseable. Used to fail a sign-in closed if a credential's declared
    /// identity_type contradicts the tier it is configured as.
    public let identityTypesByCredential: [String: String]

    public init(pairsByCredential: [String: Set<String>], unknownCredentials: Set<String> = [],
                typesByCredential: [String: String] = [:],
                identityTypesByCredential: [String: String] = [:]) {
        self.pairsByCredential = pairsByCredential
        self.unknownCredentials = unknownCredentials
        self.typesByCredential = typesByCredential
        self.identityTypesByCredential = identityTypesByCredential
    }

    /// The declared provider type of `credential`, when known (e.g. `aws-idc-sso`). nil when the
    /// table was absent/unreadable or declared no `type`.
    public func credentialType(_ credential: String) -> String? { typesByCredential[credential] }

    /// a tier credential whose type is KNOWN and is NOT `aws-idc-sso`. Refresh roles and the
    /// sign-in device-code hint assume aws-idc-sso, so the UI/doctor warn for these. nil when the
    /// type is unknown (no assumption is made) or already aws-idc-sso.
    public func nonSsoType(_ credential: String) -> String? {
        guard let type = typesByCredential[credential], type != "aws-idc-sso" else { return nil }
        return type
    }

    /// The declared `identity_type` of `credential`, when known. nil when the table was
    /// absent/unreadable or declared no `identity_type`.
    public func identityType(_ credential: String) -> String? { identityTypesByCredential[credential] }

    /// + a clear notice when the credential's identity contradicts the tier it is
    /// configured as — the Agent (read-only) tier must be an `agent` identity, and a non-Agent
    /// (Personal) tier must NOT be. credsd writes `identity_type = "agent"` only for agent
    /// credentials and OMITS the key for human ones (upstream `credentials.rs`), so a credential
    /// whose table is cleanly readable but declares no `identity_type` is a human (non-agent).
    /// Returns nil only when the identity cannot be determined — the credential's table was absent,
    /// unreadable (e.g. a system install), or unparseable — so a legitimate sign-in is never blocked
    /// just because the non-secret table could not be read. The sign-in path treats a non-nil result
    /// as fail-closed (no sign-in).
    public func identityTypeMismatch(credential: String, isAgentTier: Bool) -> String? {
        let declaredType = identityTypesByCredential[credential]
        let isAgentIdentity: Bool
        if let declaredType {
            isAgentIdentity = (declaredType == "agent")
        } else if pairsByCredential[credential] != nil {
            // A cleanly readable table with no identity_type: credsd omits the key for humans.
            isAgentIdentity = false
        } else {
            return nil
        }
        if isAgentTier && !isAgentIdentity {
            let detail = declaredType.map { "its identity_type is '\($0)', not 'agent'" }
                ?? "it declares no identity_type, which credsd does only for human credentials"
            return "credential '\(credential)' is configured as the Agent (read-only) tier, but \(detail)"
        }
        if !isAgentTier && isAgentIdentity {
            return "credential '\(credential)' is configured as the Personal tier, but its identity_type is 'agent'"
        }
        return nil
    }

    /// The decision for one (credential, account, role): whether creds would serve it.
    public enum Decision: Sendable, Equatable {
        case allowed
        case notAllowed
        case unknown
    }

    private static func key(_ accountID: String, _ role: String) -> String { "\(accountID)\t\(role)" }

    public func decision(credential: String, accountID: String, role: String) -> Decision {
        if unknownCredentials.contains(credential) { return .unknown }
        // A credential with no table in a readable file is treated like an unreadable file —
        // UNKNOWN, not allowed. Refresh roles then writes nothing for it and marks it in the preview,
        // rather than writing a profile creds might refuse.
        guard let pairs = pairsByCredential[credential] else { return .unknown }
        return pairs.contains(Self.key(accountID, role)) ? .allowed : .notAllowed
    }

    /// Whether `credential` may fetch `accountID`/`role`. `true` only for a confirmed-allowed pair;
    /// an unknown allow-list is not "allowed" (Refresh roles must not write it).
    public func allows(credential: String, accountID: String, role: String) -> Bool {
        decision(credential: credential, accountID: accountID, role: role) == .allowed
    }

    /// Whether any requested credential produced a known allow-list (used for the preview note).
    public var hasAnyKnownList: Bool { !pairsByCredential.isEmpty }

    /// Reads the allowed pairs for `credentialNames`. Returns an all-unknown list when creds is not
    /// the supported 0.4.x version or no `credentials.toml` is readable.
    public static func load(
        credentialNames: [String],
        credsVersionOutput: String? = nil,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        uid: String = String(getuid()),
        fileManager: FileManager = .default
    ) -> CredsAllowList {
        let names = credentialNames.filter { !$0.isEmpty }
        func allUnknown() -> CredsAllowList { CredsAllowList(pairsByCredential: [:], unknownCredentials: Set(names)) }

        // only parse against the credsd layout this app was written for.
        guard CredsVersion.isSupported(credsVersionOutput ?? "") else { return allUnknown() }
        guard let url = locate(home: home, uid: uid, fileManager: fileManager),
              let raw = try? String(contentsOf: url, encoding: .utf8) else { return allUnknown() }
        // Drop TOML triple-quoted strings (e.g. a multi-line `boundary_policy = '''<json>'''`) so
        // their contents never look like a `[header]` or an `account_id = "…"` line to the scanner.
        let text = stripTripleQuotedStrings(raw)
        var map: [String: Set<String>] = [:]
        var unknown = Set<String>()
        var types: [String: String] = [:]
        var identityTypes: [String: String] = [:]
        for name in names {
            switch classify(name: name, in: text) {
            case .known(let pairs): map[name] = pairs
            case .unknown: unknown.insert(name)
            case .absent: break
            }
            // read the declared provider type and identity_type whenever the credential's
            // table is present and readable, independent of the pair classification above.
            if let region = credentialRegion(named: name, in: text) {
                if let type = credentialType(in: region) { types[name] = type }
                if let identityType = identityType(in: region) { identityTypes[name] = identityType }
            }
        }
        return CredsAllowList(pairsByCredential: map, unknownCredentials: unknown,
                              typesByCredential: types, identityTypesByCredential: identityTypes)
    }

    private static let typeKeyValue = try! NSRegularExpression(pattern: #"(?m)^\s*type\s*=\s*"([^"]*)""#)
    private static let identityTypeKeyValue = try! NSRegularExpression(pattern: #"(?m)^\s*identity_type\s*=\s*"([^"]*)""#)

    /// The `type = "..."` value declared at the top level of a credential's TOML region, or nil.
    static func credentialType(in region: String) -> String? {
        let range = NSRange(region.startIndex..., in: region)
        guard let match = typeKeyValue.firstMatch(in: region, range: range),
              let valueRange = Range(match.range(at: 1), in: region) else { return nil }
        return String(region[valueRange])
    }

    /// The `identity_type = "..."` value declared at the top level of a credential's TOML region, or
    /// nil. `type` and `identity_type` are distinct keys; the `type` regex alone would not match
    /// `identity_type` (its line starts with `identity_`), so the two never collide.
    static func identityType(in region: String) -> String? {
        let range = NSRange(region.startIndex..., in: region)
        guard let match = identityTypeKeyValue.firstMatch(in: region, range: range),
              let valueRange = Range(match.range(at: 1), in: region) else { return nil }
        return String(region[valueRange])
    }

    /// The first existing `<data dir>/callers/<uid>/credentials.toml`. credsd's `CREDSD_DATA_DIR`
    /// override is deliberately NOT honoured here, matching `CommandRunner`, which never forwards it
    /// to the `creds` child; both resolve the data dir the same way (the per-user and system installs).
    static func locate(home: URL, uid: String, fileManager: FileManager) -> URL? {
        let dataDirs = [
            home.appendingPathComponent("Library/Application Support/credsd"),
            URL(fileURLWithPath: "/Library/Application Support/credsd"),
        ]
        for dir in dataDirs {
            let candidate = dir.appendingPathComponent("callers/\(uid)/credentials.toml")
            if fileManager.fileExists(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    private enum Classification { case known(Set<String>), unknown, absent }

    /// Classifies one credential's table: a clean `[name]` table with only recognised keys is
    /// `known`; a quoted/dotted section name or an unrecognised key makes it `unknown`; no matching
    /// table at all is `absent` — and `decision` then treats an absent credential as `.unknown`,
    /// so nothing is written for it.
    private static func classify(name: String, in text: String) -> Classification {
        var hasCleanHeader = false
        var hasSuspiciousHeader = false
        for line in text.components(separatedBy: "\n") {
            switch headerMatch(line, name: name) {
            case .clean: hasCleanHeader = true
            case .suspicious: hasSuspiciousHeader = true
            case .none: break
            }
        }
        if hasSuspiciousHeader && !hasCleanHeader { return .unknown }
        guard hasCleanHeader, let region = credentialRegion(named: name, in: text) else { return .absent }
        if hasUnrecognisedKey(in: region) { return .unknown }
        return .known(pairs(in: region))
    }

    private enum HeaderMatch { case clean, suspicious, none }

    /// How a header line relates to `name`: a bare `[name]`/`[name.sub]` is `clean`; a header whose
    /// first segment equals `name` only after stripping quotes (`["name"]`, `['name']`) is
    /// `suspicious`; anything else is `none`.
    private static func headerMatch(_ line: String, name: String) -> HeaderMatch {
        var text = line.trimmingCharacters(in: .whitespaces)
        guard text.hasPrefix("[") else { return .none }
        while text.hasPrefix("[") { text.removeFirst() }
        while text.hasSuffix("]") { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespaces)
        let firstSegment = (text.split(separator: ".", maxSplits: 1).first.map(String.init) ?? text)
            .trimmingCharacters(in: .whitespaces)
        if firstSegment == name { return .clean }
        let unquoted = firstSegment.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        return unquoted == name ? .suspicious : .none
    }

    /// The keys credsd v0.4.0 actually writes into an `aws-idc-sso` credential table. A top-level key
    /// outside this set makes the table unknown, so credsd-app never guesses the meaning of a shape
    /// it does not know. Only the keys upstream writes are listed — no speculative ones — so that a
    /// genuinely unexpected key is still caught.
    /// Ref: https://github.com/aws/credential-daemon tag v0.4.0 —
    ///   `crates/credsd-core/src/config/credentials.rs` (the entry-level `tags`/`boundary_policy`,
    ///   written as an inline `tags = {…}` table) and the `SsoConfig` fields `start_url`,
    ///   `sso_region`, `account_id`, `role_name`, `identity_type`, `allowed_roles`, `remote`,
    ///   `callback_port` (plus the `type = "aws-idc-sso"` serde tag).
    private static let recognisedKeys: Set<String> = [
        "type", "identity_type", "account_id", "role_name", "allowed_roles",
        "boundary_policy", "start_url", "sso_region", "tags", "remote", "callback_port",
    ]

    private static let topLevelKey = try! NSRegularExpression(pattern: #"(?m)^\s*([A-Za-z0-9_]+)\s*="#)

    /// Whether `region` has any top-level `key =` line whose key is not recognised. Subtable headers
    /// (`[[name.allowed_roles]]`) carry only recognised keys, so they do not trip this.
    static func hasUnrecognisedKey(in region: String) -> Bool {
        let range = NSRange(region.startIndex..., in: region)
        var unrecognised = false
        topLevelKey.enumerateMatches(in: region, range: range) { match, _, stop in
            guard let match, let keyRange = Range(match.range(at: 1), in: region) else { return }
            if !recognisedKeys.contains(String(region[keyRange])) { unrecognised = true; stop.pointee = true }
        }
        return unrecognised
    }

    /// Removes TOML triple-quoted strings (`'''…'''` and `"""…"""`, possibly multi-line) so a value
    /// such as a `boundary_policy` holding JSON is never mis-parsed as headers or key/value lines.
    static func stripTripleQuotedStrings(_ text: String) -> String {
        var result = text
        for delimiter in ["'''", "\"\"\""] {
            result = result.replacingOccurrences(
                of: "\(delimiter)[\\s\\S]*?\(delimiter)", with: "", options: .regularExpression)
        }
        return result
    }

    /// The first segment of a TOML header line (`[name]` or `[[name.sub]]`) → `name`, else nil.
    private static func headerName(_ line: String) -> String? {
        var text = line.trimmingCharacters(in: .whitespaces)
        guard text.hasPrefix("[") else { return nil }
        while text.hasPrefix("[") { text.removeFirst() }
        while text.hasSuffix("]") { text.removeLast() }
        let first = text.split(separator: ".", maxSplits: 1).first.map(String.init) ?? text
        return first.trimmingCharacters(in: .whitespaces)
    }

    /// The lines of one credential's table, from its `[name]` header to the next DIFFERENT
    /// credential's header. Subtables of the same credential (e.g. `[[name.allowed_roles]]`) stay in.
    static func credentialRegion(named name: String, in text: String) -> String? {
        let lines = text.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { headerName($0) == name }) else { return nil }
        var end = lines.count
        var index = start + 1
        while index < lines.count {
            if let header = headerName(lines[index]), header != name { end = index; break }
            index += 1
        }
        return lines[start..<end].joined(separator: "\n")
    }

    private static let keyValue = try! NSRegularExpression(pattern: #"(account_id|role_name)\s*=\s*"([^"]*)""#)

    /// Every (account_id, role_name) pair in a credential's region — its stored pair plus all
    /// `allowed_roles` pairs, in BOTH TOML shapes (inline `[{ account_id = …, role_name = … }]` and
    /// array-of-tables `[[name.allowed_roles]]`). credsd is the file's only writer, so the two keys
    /// come in order; this pairs each `account_id` with the next `role_name` (or the reverse).
    static func pairs(in region: String) -> Set<String> {
        var result = Set<String>()
        var pendingAccount: String?
        var pendingRole: String?
        let range = NSRange(region.startIndex..., in: region)
        keyValue.enumerateMatches(in: region, range: range) { match, _, _ in
            guard let match,
                  let keyRange = Range(match.range(at: 1), in: region),
                  let valueRange = Range(match.range(at: 2), in: region) else { return }
            let value = String(region[valueRange])
            if String(region[keyRange]) == "account_id" { pendingAccount = value } else { pendingRole = value }
            if let account = pendingAccount, let role = pendingRole {
                result.insert(key(account, role))
                pendingAccount = nil
                pendingRole = nil
            }
        }
        return result
    }
}
