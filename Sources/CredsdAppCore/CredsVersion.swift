import Foundation

/// Parses the `creds --version` output and decides whether it is the supported credsd line.
/// credsd-app targets credsd 0.4.x (pre-release): discovery and sign-out use the 0.4 socket methods
/// (`credential/accounts`, `credential/roles`, `credential/logout`), and the `creds list --format json`
/// shape, the boundary output and `credentials.toml` layout this app reads are the ones 0.4.0 emits, so
/// a different major/minor is treated as unsupported (doctor fails; the allow-list is not parsed).
/// Ref: https://github.com/aws/credential-daemon tag v0.4.0
public enum CredsVersion {
    public static let supportedMajor = 0
    public static let supportedMinor = 4
    public static let supportedDescription = "credsd 0.4.x (pre-release)"

    /// The first `MAJOR.MINOR.PATCH` (patch optional) found in the output, e.g. "creds 0.4.1" → (0,4,1).
    public static func parse(_ output: String) -> (major: Int, minor: Int, patch: Int)? {
        guard let range = output.range(of: #"[0-9]+\.[0-9]+(\.[0-9]+)?"#, options: .regularExpression) else { return nil }
        let parts = output[range].split(separator: ".").map { Int($0) ?? -1 }
        guard parts.count >= 2, parts.allSatisfy({ $0 >= 0 }) else { return nil }
        return (parts[0], parts[1], parts.count >= 3 ? parts[2] : 0)
    }

    /// Whether `output` reports a supported 0.4.x version.
    public static func isSupported(_ output: String) -> Bool {
        guard let version = parse(output) else { return false }
        return version.major == supportedMajor && version.minor == supportedMinor
    }

    /// The user-facing problem with the reported version, or nil when it is supported or unknown. An
    /// unknown version (creds is missing or did not answer) is reported by the found / not-found
    /// checks, not here, so one problem is never shown twice.
    public static func issue(_ output: String?) -> String? {
        guard let output, !output.isEmpty, !isSupported(output) else { return nil }
        return UIText.Wizard.Setup.unsupportedVersion(reported: output, needed: supportedDescription)
    }
}
