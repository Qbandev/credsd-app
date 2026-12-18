import Foundation

/// Validates AWS profile names before they are placed into any copyable command or config line.
/// Profile names must match `[A-Za-z0-9._-]+` so they can never inject shell text.
public enum ProfileNameValidator {
    // `\A`/`\z` anchor the WHOLE string (unlike `^`/`$`, whose ICU `$` also matches before a final
    // newline), so a value like "name\n" is rejected.
    public static let pattern = #"\A[A-Za-z0-9._-]+\z"#

    public enum ValidationError: Error, Equatable, CustomStringConvertible {
        case empty
        case invalidCharacters(String)

        public var description: String {
            switch self {
            case .empty:
                return "Profile name is empty."
            case .invalidCharacters(let name):
                return "Profile name '\(name)' has characters outside [A-Za-z0-9._-]."
            }
        }
    }

    public static func isValid(_ name: String) -> Bool {
        !name.isEmpty && name.range(of: pattern, options: .regularExpression) != nil
    }

    /// Returns the name unchanged if valid, otherwise throws. Use this before building any command.
    @discardableResult
    public static func validated(_ name: String) throws -> String {
        guard !name.isEmpty else { throw ValidationError.empty }
        guard isValid(name) else { throw ValidationError.invalidCharacters(name) }
        return name
    }
}

/// Validates every value that is about to be written into `~/.aws/config`, so discovered or
/// hand-edited data can never inject extra config keys. None of these values is a secret; the
/// checks are structural (shape, no newlines) only.
public enum ConfigValueValidator {
    public enum ValueError: Error, Equatable, CustomStringConvertible {
        case invalidAccountID(String)
        case invalidRoleName(String)
        case invalidCredentialName(String)

        public var description: String {
            switch self {
            case .invalidAccountID: return "Account id is not 12 digits."
            case .invalidRoleName(let r): return "Role name '\(r)' has unexpected characters."
            case .invalidCredentialName(let c): return "Credential name '\(c)' is not a valid credsd name."
            }
        }
    }

    /// AWS account ids are exactly 12 digits. `\A`/`\z` anchor the whole string so a trailing
    /// newline cannot slip past.
    public static func isValidAccountID(_ value: String) -> Bool {
        value.range(of: #"\A[0-9]{12}\z"#, options: .regularExpression) != nil
    }

    /// Role names allow `A-Za-z0-9+=,.@_-`, up to 64 characters, matching the upstream credsd limit.
    /// Ref: https://github.com/aws/credential-daemon tag v0.4.0 (role-name validation).
    public static func isValidRoleName(_ value: String) -> Bool {
        !value.isEmpty && value.range(of: #"\A[A-Za-z0-9._+=,@-]{1,64}\z"#, options: .regularExpression) != nil
    }

    /// credsd credential names: letters, digits, `.`, `_`, `-`, 1-64 chars, not starting with `.`,
    /// and never `default`.
    public static func isValidCredentialName(_ value: String) -> Bool {
        guard value != "default", !value.hasPrefix("."),
              value.range(of: #"\A[A-Za-z0-9._-]{1,64}\z"#, options: .regularExpression) != nil else {
            return false
        }
        return true
    }

    public static func validateAccountID(_ value: String) throws {
        guard isValidAccountID(value) else { throw ValueError.invalidAccountID(value) }
    }

    public static func validateRoleName(_ value: String) throws {
        guard isValidRoleName(value) else { throw ValueError.invalidRoleName(value) }
    }

    public static func validateCredentialName(_ value: String) throws {
        guard isValidCredentialName(value) else { throw ValueError.invalidCredentialName(value) }
    }
}

/// Validates the user-entered integration fields. No org-specific values are assumed.
public enum IntegrationValidation {
    public enum FieldError: Error, Equatable, CustomStringConvertible {
        case emptyDisplayName
        case invalidID
        case invalidDefaultRegion
        case invalidCredentialName(String)
        case duplicateCredentialName(String)
        case noTierConfigured

        public var description: String {
            switch self {
            case .emptyDisplayName: return "Display name is required."
            case .invalidID: return "Integration id has characters outside [A-Za-z0-9._-]."
            case .invalidDefaultRegion: return "Default region is not a valid AWS region (e.g. us-east-1)."
            case .invalidCredentialName(let name): return "Credential name '\(name)' is not a valid credsd name."
            case .duplicateCredentialName(let name):
                return "Credential name '\(name)' is used by both tiers; each tier needs a distinct name."
            case .noTierConfigured: return "Configure at least one credential tier (Agent or Personal)."
            }
        }
    }

    /// AWS region pattern: `<area>-<direction>-<number>`, allowing gov/iso partitions. `\A`/`\z`
    /// anchor the whole string so a trailing newline cannot slip past.
    /// Ref: https://docs.aws.amazon.com/general/latest/gr/rande.html
    public static let regionPattern = #"\A[a-z]{2}(-gov|-iso[a-z]?)?-[a-z]+-[0-9]+\z"#

    public static func isValidRegion(_ region: String) -> Bool {
        region.range(of: regionPattern, options: .regularExpression) != nil
    }

    public static func validate(_ integration: Integration) -> [FieldError] {
        var errors: [FieldError] = []
        if integration.displayName.trimmingCharacters(in: .whitespaces).isEmpty {
            errors.append(.emptyDisplayName)
        }
        // The id is written into the managed-block marker, so it must be launch-safe.
        if !ProfileNameValidator.isValid(integration.id) { errors.append(.invalidID) }
        if !isValidRegion(integration.defaultRegion) { errors.append(.invalidDefaultRegion) }
        let tierNames = [integration.agentTier, integration.operatorTier].compactMap(\.resolvedName)
        for name in tierNames where !ConfigValueValidator.isValidCredentialName(name) {
            errors.append(.invalidCredentialName(name))
        }
        // each tier must have a DISTINCT credential name, so a name can never be ambiguous.
        var seen = Set<String>()
        for name in tierNames where !seen.insert(name).inserted {
            errors.append(.duplicateCredentialName(name))
        }
        if !integration.agentTier.isUsed && !integration.operatorTier.isUsed {
            errors.append(.noTierConfigured)
        }
        return errors
    }

    public static func isValid(_ integration: Integration) -> Bool {
        validate(integration).isEmpty
    }

    /// A blank draft for the Add form: every field empty so the form shows its placeholders. The
    /// editable defaults are applied by `applyDefaults` on save, never from the first
    /// keystroke, so a value the user typed is kept and an untouched field is filled in on save.
    public static func blankDraft() -> Integration {
        Integration(displayName: "", defaultRegion: "")
    }

    /// The default credsd credential names shown as placeholders and filled in on save. They are the
    /// wire credential NAMES (independent of the "Agent"/"Personal" display labels) and stay editable.
    public static let defaultAgentCredentialName = "agent"
    public static let defaultOperatorCredentialName = "operator"

    /// fills the editable defaults for any field the user left blank, on save: each empty tier
    /// name becomes its default. Anything the user typed is preserved. The default region has no
    /// default; it is required.
    public static func applyDefaults(_ integration: Integration) -> Integration {
        var result = integration
        if result.agentTier.resolvedName == nil {
            result.agentTier = CredentialTierConfig(credentialName: defaultAgentCredentialName)
        }
        if result.operatorTier.resolvedName == nil {
            result.operatorTier = CredentialTierConfig(credentialName: defaultOperatorCredentialName)
        }
        return result
    }
}

/// Validates a per-row profile override before it is stored. Both fields are optional: a
/// blank field means "keep the generated default". A name must be config-safe, must not be the
/// reserved `default` section, and must not collide with another profile; a region must be well-formed.
public enum ProfileOverrideValidation {
    public enum FieldError: Equatable, Sendable, CustomStringConvertible {
        case invalidName
        case reservedName
        case duplicateName
        case invalidRegion

        public var description: String {
            switch self {
            case .invalidName: return "Profile name must use only letters, numbers, dot, underscore or hyphen."
            case .reservedName: return "'default' is reserved. To make a profile the default, activate it."
            case .duplicateName: return UIText.Errors.nameAlreadyUsedInConfig
            case .invalidRegion: return "Region must look like 'us-east-1'."
            }
        }
    }

    /// `otherProfileNames` are the names of every OTHER managed profile, so a rename cannot collide.
    public static func validate(profileName: String, region: String, otherProfileNames: Set<String>) -> [FieldError] {
        var errors: [FieldError] = []
        let name = profileName.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty {
            if !ProfileNameValidator.isValid(name) { errors.append(.invalidName) }
            else if name == "default" { errors.append(.reservedName) }
            else if otherProfileNames.contains(name) { errors.append(.duplicateName) }
        }
        let trimmedRegion = region.trimmingCharacters(in: .whitespaces)
        if !trimmedRegion.isEmpty, !IntegrationValidation.isValidRegion(trimmedRegion) {
            errors.append(.invalidRegion)
        }
        return errors
    }

    /// One role's Agent and Personal names and its region, checked together so the editor saves both or
    /// neither. A nil name is a tier the role does not have. `currentAgentName`/`currentPersonalName`
    /// are the role's own profile names now, so retyping one is not a collision. A blank field keeps
    /// that tier's current name, and the two tiers may not end up with the same name.
    public static func validateRole(agentName: String?, personalName: String?, region: String,
                                    allNames: Set<String>,
                                    currentAgentName: String?, currentPersonalName: String?) -> [FieldError] {
        let others = allNames.subtracting([currentAgentName, currentPersonalName].compactMap { $0 })
        var errors = validate(profileName: "", region: region, otherProfileNames: others)
        for name in [agentName, personalName].compactMap({ $0 }) {
            errors += validate(profileName: name, region: "", otherProfileNames: others)
        }
        func effective(_ typed: String?, _ current: String?) -> String? {
            guard let typed else { return nil }
            let value = typed.trimmingCharacters(in: .whitespaces)
            return value.isEmpty ? current : value
        }
        if let agent = effective(agentName, currentAgentName), agent == effective(personalName, currentPersonalName) {
            errors.append(.duplicateName)
        }
        return errors.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }
}
