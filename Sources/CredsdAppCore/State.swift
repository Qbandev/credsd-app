import Foundation

/// The one place that turns a profile name into copyable shell text. credsd-app never edits a shell
/// file; it only hands the user validated, shell-quoted strings to paste. Both forms are
/// built from a name that `ProfileNameValidator` has accepted, so an injected value can never reach
/// the clipboard as runnable text.
public enum ShellIntegration {
    /// `export AWS_PROFILE='<profile>'`, shell-quoted.
    public static func exportLine(for profile: String) throws -> String {
        let safe = try ProfileNameValidator.validated(profile)
        return "export AWS_PROFILE=\(shellQuote(safe))"
    }

    /// `--profile '<profile>'`, shell-quoted, for pasting after an `aws` command.
    public static func profileFlag(for profile: String) throws -> String {
        let safe = try ProfileNameValidator.validated(profile)
        return "--profile \(shellQuote(safe))"
    }

    /// Single-quotes a string for POSIX shells, escaping any embedded single quote. Even though
    /// validated profile names never contain quotes, quoting keeps every copyable string safe by
    /// construction.
    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
