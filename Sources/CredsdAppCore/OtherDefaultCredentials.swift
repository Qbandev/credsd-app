import Foundation

/// "nothing active" honesty. After credsd-app deactivates its managed `[default]`, a new terminal
/// may STILL have AWS credentials from another source: a real `[default]` in the credentials file,
/// static keys in the shell environment, container-provided credentials, or a web-identity token.
/// This detects those sources so the deactivation message never claims "no AWS access" when access
/// in fact remains.
///
/// It is a PURE function over the credentials-file text and the login-shell environment map (the same
/// map `ShellProfileOverrideProbe` returns, in which secret variables appear only as `set`), so it is
/// fully unit-tested and never reads a credential value itself.
public enum OtherDefaultCredentials {
    public enum Source: String, Sendable, Equatable, CaseIterable {
        case credentialsFileDefault
        case environmentKeys
        case profileOverride
        case containerCredentials
        case webIdentity

        /// A short, generic clause naming the source, for the deactivation message. Never a value.
        public var clause: String {
            switch self {
            case .credentialsFileDefault: return "a [default] in your AWS credentials file"
            case .environmentKeys: return "AWS_ACCESS_KEY_ID set in your shell"
            case .profileOverride: return "AWS_PROFILE set in your shell"
            case .containerCredentials: return "container credentials in your shell"
            case .webIdentity: return "a web-identity token in your shell"
            }
        }
    }

    /// Every still-present default-credential source, in a stable order. Empty means deactivation
    /// genuinely leaves a new terminal with no default AWS access.
    public static func detect(credentialsFileText: String, shellEnvironment: [String: String]) -> [Source] {
        var found: [Source] = []
        if hasDefaultSection(credentialsFileText) { found.append(.credentialsFileDefault) }
        if isSet(shellEnvironment["AWS_ACCESS_KEY_ID"]) { found.append(.environmentKeys) }
        // AWS_PROFILE / AWS_DEFAULT_PROFILE point new terminals at a named profile instead of
        // [default], so a terminal still resolves credentials even after credsd-app's default is empty.
        if isSet(shellEnvironment["AWS_PROFILE"]) || isSet(shellEnvironment["AWS_DEFAULT_PROFILE"]) {
            found.append(.profileOverride)
        }
        if isSet(shellEnvironment["AWS_CONTAINER_CREDENTIALS_RELATIVE_URI"])
            || isSet(shellEnvironment["AWS_CONTAINER_CREDENTIALS_FULL_URI"]) { found.append(.containerCredentials) }
        if isSet(shellEnvironment["AWS_WEB_IDENTITY_TOKEN_FILE"]) { found.append(.webIdentity) }
        return found
    }

    /// The honest deactivation note. With no other source, deactivation really removed access; with
    /// one or more, the message names them so the user is not told "no AWS access" untruthfully.
    public static func deactivationMessage(sources: [Source]) -> String {
        guard !sources.isEmpty else {
            return "Deactivated. New terminals now have no default AWS access."
        }
        return "Deactivated credsd-app's managed default, but new terminals still get AWS credentials from "
            + sources.map(\.clause).joined(separator: ", ") + "."
    }

    /// The deactivation note when the login-shell environment probe did not succeed, so credsd-app
    /// cannot say whether other credential sources remain. It must not claim "no AWS access".
    public static func deactivationMessageShellUnknown() -> String {
        "Deactivated credsd-app's managed default. We couldn't check your shell environment, "
            + "so a new terminal may still have AWS credentials from another source."
    }

    /// True when the text has a real `[default]` section header anywhere.
    static func hasDefaultSection(_ text: String) -> Bool {
        for line in text.components(separatedBy: "\n") where INIHeader.sectionName(from: line) == "default" {
            return true
        }
        return false
    }

    private static func isSet(_ value: String?) -> Bool {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return !value.isEmpty
    }
}
