import Foundation

/// A strict INI validator for `~/.aws/config`, the safety net required before credsd-app writes the
/// file (takeover, activate, deactivate, give-back, and the role-refresh / sso-session merges). It
/// mirrors the parts of Python `configparser` that the AWS CLI and botocore rely on, so a block that
/// `aws` would reject with "Unable to parse config file" is caught here first and the write is
/// refused — the exact failure that a bare `credential_process` command line (missing its
/// `credential_process = ` key) caused in the field.
///
/// The rules, kept deliberately small but matched to what the AWS CLI (botocore's raw config parser)
/// actually accepts:
///   * every non-blank, non-comment line must sit inside a `[section]`;
///   * a `[section]` header must be well formed (`[name]` with a non-empty name);
///   * no section header may appear twice (which includes never two `[default]` sections);
///   * inside a section, a top-level line must be `key = value` or `key: value` with a non-empty,
///     whitespace-free key, and a key must not repeat within its section;
///   * an INDENTED line after a key is accepted as a continuation / nested value (e.g. the lines
///     under `s3 =`), exactly as botocore's nested-config parsing allows.
///
/// Comment lines (`#` or `;`) and blank lines are always allowed, so the managed-block marker
/// comments and the `# active:` line pass.
public enum AWSConfigValidator {
    public enum ValidationError: Error, Equatable, CustomStringConvertible {
        /// A `key = value` (or otherwise non-comment) line appeared before any `[section]` header.
        case lineOutsideSection(line: Int, text: String)
        /// A top-level line inside a section is neither a comment, blank, nor `key = value`/`key: value`.
        case notKeyValue(line: Int, text: String)
        /// The same `[section]` header appears more than once (AWS tooling rejects duplicate sections).
        case duplicateSection(String)
        /// A line that opens with `[` is not a well-formed `[name]` header (no closing `]`, empty name).
        case malformedSectionHeader(line: Int, text: String)
        /// The same key appears twice in one section (configparser/botocore reject duplicate options).
        case duplicateKey(section: String, key: String, line: Int)

        public var description: String {
            switch self {
            case .lineOutsideSection(let line, let text):
                return "~/.aws/config line \(line) is outside any [section]: \(text)"
            case .notKeyValue(let line, let text):
                return "~/.aws/config line \(line) is not 'key = value': \(text)"
            case .duplicateSection(let name):
                return "~/.aws/config defines [\(name)] more than once; AWS tooling rejects duplicate sections."
            case .malformedSectionHeader(let line, let text):
                return "~/.aws/config line \(line) is not a well-formed [section] header: \(text)"
            case .duplicateKey(let section, let key, let line):
                return "~/.aws/config line \(line) repeats key '\(key)' in [\(section)]; AWS tooling rejects duplicate keys."
            }
        }
    }

    /// Validates `text`, returning the first problem found (so the caller can refuse the write and
    /// show/log it) or success when the whole file parses.
    public static func validate(_ text: String) -> Result<Void, ValidationError> {
        var seenSections = Set<String>()
        var currentSection: String?
        var keysInSection = Set<String>()
        var sawKeyInSection = false
        var lineNumber = 0
        for rawLine in text.components(separatedBy: "\n") {
            lineNumber += 1
            var line = rawLine
            if line.hasSuffix("\r") { line.removeLast() }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("#") || trimmed.hasPrefix(";") { continue }

            // An indented line after a key is a continuation / nested value (botocore's nested config,
            // e.g. the settings under `s3 =`). This check runs BEFORE the `[section]` test so that an
            // INDENTED `[...]` line is read as a continued value rather than a new section header,
            // which is how botocore treats it.
            let isIndented = line.first == " " || line.first == "\t"
            if isIndented && sawKeyInSection { continue }

            if trimmed.hasPrefix("[") {
                guard let section = INIHeader.sectionName(from: rawLine), !section.isEmpty else {
                    return .failure(.malformedSectionHeader(line: lineNumber, text: trimmed))
                }
                if !seenSections.insert(section).inserted { return .failure(.duplicateSection(section)) }
                currentSection = section
                keysInSection = []
                sawKeyInSection = false
                continue
            }

            guard let section = currentSection else {
                return .failure(.lineOutsideSection(line: lineNumber, text: trimmed))
            }

            guard let key = keyValueKey(trimmed) else {
                return .failure(.notKeyValue(line: lineNumber, text: trimmed))
            }
            if !keysInSection.insert(key).inserted {
                return .failure(.duplicateKey(section: section, key: key, line: lineNumber))
            }
            sawKeyInSection = true
        }
        return .success(())
    }

    /// Convenience boolean form of `validate`.
    public static func isValid(_ text: String) -> Bool {
        if case .success = validate(text) { return true }
        return false
    }

    /// The key of a `key = value` or `key: value` line, lowercased for case-insensitive duplicate
    /// detection, or nil when the line has no delimiter, an empty key, or a key with internal
    /// whitespace. Delegates to the shared `INILine.keyValue`, the single `key = value` / `key: value`
    /// splitter, so parser, validator and the active-default readers agree on what a key line is.
    private static func keyValueKey(_ trimmed: String) -> String? {
        INILine.keyValue(trimmed)?.key
    }
}
