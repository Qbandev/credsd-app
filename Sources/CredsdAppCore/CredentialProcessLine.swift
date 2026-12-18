import Foundation

/// THE single builder for every `credential_process` line credsd-app writes into `~/.aws/config`,
/// and the single parser (`parseCanonical`) that proves a value is exactly that form. Refresh roles
/// builds lines through it, and click-to-activate parses the clicked profile's value through it, so
/// the exact `creds get` form lives in one place and is validated once.
///
/// creds v0.4.0 defaults to raw ECS-shaped JSON (`{"AccessKeyId", "SecretAccessKey", "Token", …}`),
/// which the AWS SDKs do NOT accept from a `credential_process`. The SDK process-provider format
/// requires `"Version": 1` and a `SessionToken` field, which `creds get --format credential-process`
/// emits. So every line credsd-app writes ends in `--format credential-process`.
/// Refs:
///   creds v0.4.0 docs/reference/commands.md "creds get" (--format, "Default: raw JSON")
///   crates/credsd-core/src/get.rs (`None => Ok(Self::Raw)`), src/wire.rs ContainerCredentialResponse
///   https://docs.aws.amazon.com/sdkref/latest/guide/feature-process-credentials.html
public enum CredentialProcessLine {
    /// credsd binary path: an absolute path of `[A-Za-z0-9._/-]` only. AWS allows only these
    /// characters in a `credential_process` program path, and forbidding spaces keeps shell quoting
    /// out of scope (the SDK splits the line on spaces).
    public static let credsPathPattern = #"\A/[A-Za-z0-9._/-]+\z"#

    public enum BuildError: Error, Equatable, CustomStringConvertible {
        case invalidCredsPath(String)
        case accountAndRoleMustBePaired

        public var description: String {
            switch self {
            case .invalidCredsPath(let path):
                return "The creds path '\(path)' must be an absolute path using only [A-Za-z0-9._/-] (no spaces)."
            case .accountAndRoleMustBePaired:
                return "Account id and role must be given together or not at all."
            }
        }
    }

    /// The non-secret fields a `credential_process` line resolves to, once it has been proven to be
    /// exactly the canonical `creds get …` form credsd-app writes.
    public struct Parsed: Equatable, Sendable {
        public let credsPath: String
        /// The `--credential <name>` value — the tier is derived from THIS, never from a UI row.
        public let credential: String
        public let account: String?
        public let role: String?
    }

    public enum ParseError: Error, Equatable, CustomStringConvertible {
        case controlCharacter
        case notCredsGet
        case repeatedFlag(String)
        case notCanonical

        public var description: String {
            switch self {
            case .controlCharacter:
                return "The credential_process line contains a control character (e.g. a carriage return)."
            case .notCredsGet:
                return "The credential_process line is not a '<path> get …' command."
            case .repeatedFlag(let flag):
                return "The credential_process line repeats \(flag)."
            case .notCanonical:
                return "The credential_process line is not the exact form credsd-app writes; refusing to activate it."
            }
        }
    }

    /// parse a profile's own `credential_process` value and prove it is EXACTLY the canonical line
    /// `build` would produce from its own fields. This is the belt-and-suspenders gate before the
    /// value is copied into `[default]`: it rejects any control character (including CR), a repeated
    /// `--credential`/`--account`/`--role`, extra or reordered tokens, and double spaces, so a
    /// hand-edited or injected line can never be activated. The returned `credential` is what the tier
    /// must be derived from.
    public static func parseCanonical(_ value: String) throws -> Parsed {
        if value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            throw ParseError.controlCharacter
        }
        let tokens = value.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard tokens.count >= 2, tokens[1] == "get", !tokens.contains("") else {
            throw ParseError.notCredsGet
        }
        let credsPath = tokens[0]
        var credential: String?
        var account: String?
        var role: String?
        var index = 2
        func take(_ flag: String, into current: inout String?) throws {
            if current != nil { throw ParseError.repeatedFlag(flag) }
            current = tokens[safe: index + 1]
        }
        while index < tokens.count {
            switch tokens[index] {
            case "--credential": try take("--credential", into: &credential); index += 2
            case "--account": try take("--account", into: &account); index += 2
            case "--role": try take("--role", into: &role); index += 2
            case "--format": index += 2
            default: index += 1
            }
        }
        guard let credential else { throw ParseError.notCanonical }
        let rebuilt = try build(credsPath: credsPath, credential: credential, account: account, role: role)
        guard rebuilt == value else { throw ParseError.notCanonical }
        return Parsed(credsPath: credsPath, credential: credential, account: account, role: role)
    }

    /// Builds `<credsPath> get --credential <c> [--account <id> --role <r>] --format credential-process`.
    /// Every value is validated first, so a discovered or hand-entered value can never inject an
    /// extra token. Account id and role are optional but must be supplied together.
    public static func build(
        credsPath: String,
        credential: String,
        account: String?,
        role: String?
    ) throws -> String {
        guard credsPath.range(of: credsPathPattern, options: .regularExpression) != nil else {
            throw BuildError.invalidCredsPath(credsPath)
        }
        try ConfigValueValidator.validateCredentialName(credential)
        var parts = [credsPath, "get", "--credential", credential]
        switch (account, role) {
        case let (id?, roleName?):
            try ConfigValueValidator.validateAccountID(id)
            try ConfigValueValidator.validateRoleName(roleName)
            parts.append(contentsOf: ["--account", id, "--role", roleName])
        case (nil, nil):
            break
        default:
            throw BuildError.accountAndRoleMustBePaired
        }
        parts.append(contentsOf: ["--format", "credential-process"])
        return parts.joined(separator: " ")
    }
}
