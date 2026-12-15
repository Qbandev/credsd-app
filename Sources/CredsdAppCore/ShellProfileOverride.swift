import Foundation

/// Detects environment variables set by the user's shell that override the active `[default]` profile
/// for new terminals. credsd-app points `[default]` in `~/.aws/config` at the active profile,
/// but the AWS CLI/SDKs let several environment variables take precedence, so when one is exported
/// from the user's shell startup files the active profile never reaches a new terminal. This surfaces
/// that honestly instead of letting a click silently have no effect.
///
/// The detector is a PURE function over an environment dictionary (the app supplies the login-shell
/// environment via `ShellProfileOverrideProbe`), so it is fully unit-tested. It is deliberately
/// generic — nothing about any one machine — and never returns the VALUE of a secret-bearing variable
/// (`AWS_ACCESS_KEY_ID`, `AWS_SESSION_TOKEN`): it reports only that such a variable is set, so a key
/// or token can never leak into the UI, a log, or this struct.
public enum ShellProfileOverride {
    /// The variables that override `[default]` for new terminals, in the order they are reported when
    /// more than one is set. Precedence of the credential variables mirrors the AWS CLI/SDKs.
    public enum Variable: String, CaseIterable, Sendable, Equatable {
        case awsProfile = "AWS_PROFILE"
        case awsDefaultProfile = "AWS_DEFAULT_PROFILE"
        case awsAccessKeyID = "AWS_ACCESS_KEY_ID"
        case awsSessionToken = "AWS_SESSION_TOKEN"
        case awsConfigFile = "AWS_CONFIG_FILE"

        /// A variable whose value must never be shown (it carries, or implies, a credential).
        public var isSecret: Bool { self == .awsAccessKeyID || self == .awsSessionToken }
    }

    public struct Finding: Sendable, Equatable {
        public let variable: Variable
        /// The value to show, or nil for a secret-bearing variable (we say only that it is set).
        public let displayValue: String?

        public init(variable: Variable, displayValue: String?) {
            self.variable = variable
            self.displayValue = displayValue
        }
    }

    /// The first overriding variable set in `environment` (checked in `Variable.allCases` order), or
    /// nil when none overrides. `AWS_CONFIG_FILE` counts only when it points somewhere other than the
    /// default `~/.aws/config` (`defaultConfigPath`), since pointing at the same file is not an override.
    public static func detect(in environment: [String: String], defaultConfigPath: String) -> Finding? {
        for variable in Variable.allCases {
            guard let raw = environment[variable.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else { continue }
            if variable == .awsConfigFile {
                let resolved = URL(fileURLWithPath: AppConfigStore.expandTilde(raw)).standardizedFileURL
                let fallback = URL(fileURLWithPath: AppConfigStore.expandTilde(defaultConfigPath)).standardizedFileURL
                if resolved == fallback { continue }
            }
            return Finding(variable: variable, displayValue: variable.isSecret ? nil : raw)
        }
        return nil
    }

    /// The warning line shown in the Active header and the takeover sheet. Generic: it names the
    /// variable (and its value for non-secret variables), never prints a key/token, does not guess
    /// which file sets it, and points to the user's shell startup files (the UI links the README).
    public static func warning(for finding: Finding) -> String {
        let lead: String
        switch finding.variable {
        case .awsAccessKeyID, .awsSessionToken:
            lead = "New terminals have \(finding.variable.rawValue) set by your shell, so the active profile won't apply."
        case .awsConfigFile:
            lead = "New terminals have \(finding.variable.rawValue)=\(finding.displayValue ?? "") set by your shell, pointing AWS at another config file, so the active profile won't apply."
        case .awsProfile, .awsDefaultProfile:
            lead = "New terminals have \(finding.variable.rawValue)=\(finding.displayValue ?? "") set by your shell, so the active profile won't apply."
        }
        return lead + " Remove it from your shell startup files to use the active profile."
    }
}

/// The single shell probe: spawns the user's own login + interactive `$SHELL` with inherited
/// `AWS_*` scrubbed, so it observes exactly what the shell startup files export — what a brand-new
/// terminal would start with. It reads the variables that override `[default]` AND the
/// variables that still provide default credentials after deactivation, in one call.
///
/// a variable that carries, or implies, a credential (`AWS_ACCESS_KEY_ID`, `AWS_SESSION_TOKEN`,
/// the container-credential URIs) is NEVER read as a value — the shell emits only the literal `set`
/// when it is non-empty, so a key, token, or signed URI can never reach the probe output, a log, or
/// this process. The shell logic is split into pure functions so it is unit-tested with a fake runner.
public enum ShellProfileOverrideProbe {
    /// One variable the probe reads. `secret` variables are tested for presence only (never read).
    struct ProbedVariable: Sendable, Equatable { let name: String; let secret: Bool }

    /// Every variable the probe reads: the override set, plus the default-credential
    /// sources (shared-credentials file location, container-credential URIs, web-identity token file).
    static let probedVariables: [ProbedVariable] = [
        .init(name: "AWS_PROFILE", secret: false),
        .init(name: "AWS_DEFAULT_PROFILE", secret: false),
        .init(name: "AWS_ACCESS_KEY_ID", secret: true),
        .init(name: "AWS_SESSION_TOKEN", secret: true),
        .init(name: "AWS_CONFIG_FILE", secret: false),
        .init(name: "AWS_SHARED_CREDENTIALS_FILE", secret: false),
        .init(name: "AWS_CONTAINER_CREDENTIALS_RELATIVE_URI", secret: true),
        .init(name: "AWS_CONTAINER_CREDENTIALS_FULL_URI", secret: true),
        .init(name: "AWS_WEB_IDENTITY_TOKEN_FILE", secret: false),
    ]

    /// The marker that brackets each variable's value in the shell output, with the variable name
    /// embedded so every value can be extracted even when rc files print banners around it.
    static func marker(for name: String) -> String { "<<<CREDSD_SHELL_VAR:\(name)>>>" }
    static func marker(for variable: ShellProfileOverride.Variable) -> String { marker(for: variable.rawValue) }

    /// Whether `shell` is fish, whose parameter expansion differs from POSIX shells.
    static func isFishShell(_ shell: String) -> Bool { URL(fileURLWithPath: shell).lastPathComponent == "fish" }

    /// One `printf` per variable, each echoing its value bracketed by that variable's marker. A
    /// non-secret variable expands its value (`"$VAR"`); a secret variable expands only to `set`
    /// when non-empty, using the POSIX `${VAR:+set}` form or, for fish, `(set -q VAR; and printf set)`.
    static func shellCommand(isFish: Bool) -> String {
        probedVariables.map { variable in
            let mark = marker(for: variable.name)
            let expansion: String
            if variable.secret {
                expansion = isFish ? "(set -q \(variable.name); and printf set)" : "\"${\(variable.name):+set}\""
            } else {
                expansion = "\"$\(variable.name)\""
            }
            return "printf '%s%s%s' '\(mark)' \(expansion) '\(mark)'"
        }.joined(separator: "; ")
    }

    /// The login (`-l`) interactive (`-i`) shell running the probe command, with inherited `AWS_*`
    /// scrubbed so only what the shell startup files export is seen.
    static func spec(shell: String, timeout: TimeInterval) -> CommandSpec {
        CommandSpec(
            executable: shell,
            arguments: ["-l", "-i", "-c", shellCommand(isFish: isFishShell(shell))],
            timeout: timeout,
            scrubAwsEnvironment: true
        )
    }

    /// Extracts each variable's value from the marker-bracketed output into a `[name: value]` map.
    /// A variable whose markers are absent is omitted; a present-but-empty value is kept as "" (the
    /// detector then treats it as not set). Secret variables appear as `set` or "", never a value.
    static func parse(_ output: String) -> [String: String] {
        var result: [String: String] = [:]
        for variable in probedVariables {
            let mark = marker(for: variable.name)
            guard let first = output.range(of: mark) else { continue }
            let afterFirst = output[first.upperBound...]
            guard let second = afterFirst.range(of: mark) else { continue }
            result[variable.name] = String(afterFirst[..<second.lowerBound])
        }
        return result
    }

    /// Runs the probe and returns the parsed login-shell environment map (secret variables as `set`
    /// or absent). NEVER call on the main actor — it spawns a shell. Any failure (timeout, non-zero
    /// exit, missing markers) yields nil, so callers stay quiet rather than report wrongly.
    public static func readEnvironment(
        shell: String = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh",
        timeout: TimeInterval = 5,
        runner: CommandRunner = SystemCommandRunner()
    ) -> [String: String]? {
        guard let result = try? runner.run(spec(shell: shell, timeout: timeout)), result.succeeded else { return nil }
        return parse(result.standardOutput)
    }
}
