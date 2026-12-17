import Foundation

/// What a `creds logout` run actually did. `creds` exits 1 for every error, so the exit code alone
/// cannot say whether the session is gone: daemon unreachable, an unknown credential, a drifted
/// config and a write-lock timeout (nothing deleted) all exit 1. The one exit 1 that still deleted
/// the local session prints `warning: signed out of <name> here, but SSO did not end the session`
/// (credential-daemon `main.rs`, `cmd_logout`; the same text in v0.3.0 and v0.4.0).
public enum LogoutOutcome: Sendable, Equatable {
    /// Exit 0: the local session is deleted (and SSO ended it, or there was nothing at SSO to end).
    case signedOut
    /// Exit 1 with the warning line: the local session is deleted, SSO may keep its own session live.
    case signedOutLocalOnly(String)
    /// Anything else, including a timeout or a launch error: the session may still be live.
    case failed(String)

    public var isSignedOut: Bool {
        if case .failed = self { return false }
        return true
    }

    public static func classify(_ result: CommandResult, credential: String) -> LogoutOutcome {
        if result.exitCode == 0 { return .signedOut }
        let reason = result.sanitizedCombined.trimmingCharacters(in: .whitespacesAndNewlines)
        let stderr = result.standardError.drop(while: \.isWhitespace)
        if result.exitCode == 1, stderr.hasPrefix("warning: signed out of \(credential) here") {
            return .signedOutLocalOnly(reason)
        }
        return .failed(reason)
    }
}

/// Drives the local credsd daemon through the `creds` CLI. Concrete on purpose: tests inject a
/// fake `CommandRunner`, so no backend protocol is needed. It only ever runs `creds` subcommands
/// (`list`, `boundary show`, `login`, `logout`); it never runs `creds get` and never reads any key
/// or token.
public struct CredsdBackend: Sendable {
    private let runner: CommandRunner
    private let credsPath: String

    public init(runner: CommandRunner, credsPath: String) {
        self.runner = runner
        self.credsPath = credsPath
    }

    /// A single `creds list --format json` call's result: the sessions AND the daemon health
    /// derived from the same call, so one refresh runs `creds list` exactly once.
    public struct DaemonSnapshot: Sendable, Equatable {
        public let sessions: [CredentialSession]
        public let health: DaemonHealth
    }

    /// Runs `creds list --format json` once and returns both the sessions and the health. credsd-app
    /// requires the JSON form (credsd 0.3.0+); it does NOT fall back to parsing the text table.
    public func snapshot() throws -> DaemonSnapshot {
        guard FileManager.default.isExecutableFile(atPath: credsPath) else {
            return DaemonSnapshot(
                sessions: [],
                health: DaemonHealth(credsInstalled: false, credsPath: nil, daemonReachable: false,
                                     details: "creds CLI not found. Install credsd and set its path in config."))
        }
        let result = try runner.run(CommandSpec(executable: credsPath, arguments: ["list", "--format", "json"]))
        guard let sessions = CredsListParser.parseJSON(result.standardOutput) else {
            // when there is no JSON to parse, show the exit code and the first (masked) stderr
            // line, which says what actually went wrong, instead of a canned version message.
            let firstStderrLine = result.standardError.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? ""
            return DaemonSnapshot(
                sessions: [],
                health: DaemonHealth(credsInstalled: true, credsPath: credsPath, daemonReachable: false,
                                     details: "`creds list --format json` returned no JSON (exit \(result.exitCode)). \(firstStderrLine)"))
        }
        let health = DaemonHealth(
            credsInstalled: true,
            credsPath: credsPath,
            daemonReachable: result.succeeded,
            details: result.succeeded ? "creds responded to `creds list`." : result.sanitizedCombined)
        return DaemonSnapshot(sessions: sessions, health: health)
    }

    /// The outcome of `creds boundary show`: a present boundary with its digest, a confirmed absence
    /// (the daemon answered that the credential has no boundary), or unknown (the command errored, so
    /// nothing trustworthy can be shown). only exit 0 with the exact no-boundary line means
    /// `.absent`; a non-zero exit — or any output that is neither a boundary line nor that
    /// no-boundary line — is `.unknown`.
    public enum BoundaryReadout: Sendable, Equatable {
        case present(String)
        case absent
        case unknown
    }

    /// M-C: reads the Agent credential's boundary from `creds boundary show --credential <name>`,
    /// using STDOUT only (stderr is ignored). This drives the boundary STATUS indicator (and the
    /// pinned-digest compare) ONLY; it never gates a sign-in — both tiers always require Touch ID.
    /// Ref: https://github.com/aws/credential-daemon/blob/v0.3.0/docs/reference/commands.md (creds boundary show)
    public func boundaryReadout(credential: String) -> BoundaryReadout {
        guard FileManager.default.isExecutableFile(atPath: credsPath) else { return .unknown }
        guard let result = try? runner.run(
            CommandSpec(executable: credsPath, arguments: ["boundary", "show", "--credential", credential])
        ), result.succeeded else { return .unknown }
        let escaped = NSRegularExpression.escapedPattern(for: credential)
        let output = result.standardOutput
        if let match = output.range(of: "Boundary for '\(escaped)'\\s+sha256:([0-9a-f]+)", options: .regularExpression) {
            let line = String(output[match])
            if let sha = line.range(of: "sha256:[0-9a-f]+", options: .regularExpression) {
                return .present(String(line[sha].dropFirst("sha256:".count)))
            }
        }
        if output.range(of: "'\(escaped)' has no boundary", options: .regularExpression) != nil { return .absent }
        return .unknown
    }

    /// The boundary digest, or nil when the credential has no boundary or the read failed. Thin
    /// wrapper over `boundaryReadout` for the pin/compare path (both tiers still always use Touch ID).
    public func boundaryDigest(credential: String) -> String? {
        if case .present(let digest) = boundaryReadout(credential: credential) { return digest }
        return nil
    }

    /// Sets the Agent credential's permission boundary from a policy file, running
    /// `creds boundary set --credential <name> --policy file://<path>` and parsing the outcome.
    /// It never reads or logs the policy body or its path — only the outcome's public reason.
    /// Ref: https://github.com/aws/credential-daemon/blob/v0.3.0/docs/reference/commands.md#creds-boundary-set
    public func boundarySet(credential: String, policyFileURL: URL) throws -> CredsBoundaryOutcome {
        Diagnostics.shared.event(.creds, "creds.boundary.set.start", "credential=\(credential)", level: .notice)
        let result = try runner.run(CommandSpec(executable: credsPath, arguments: [
            "boundary", "set", "--credential", credential, "--policy", "file://\(policyFileURL.path)",
        ]))
        let outcome = CredsBoundaryParser.parse(stdout: result.standardOutput, stderr: result.standardError, exitCode: result.exitCode)
        Diagnostics.shared.event(.creds, "creds.boundary.set.end",
                                 fields: [.enumValue("outcome", outcome.reason), .exitCode(result.exitCode)],
                                 level: outcome == .saved ? .notice : .error)
        return outcome
    }

    /// Removes the Agent credential's boundary (`creds boundary unset --credential <name>`), so the
    /// Agent can again do everything its role allows. Replace/remove are the gated operations.
    public func boundaryUnset(credential: String) throws -> CredsBoundaryOutcome {
        Diagnostics.shared.event(.creds, "creds.boundary.unset.start", "credential=\(credential)", level: .notice)
        let result = try runner.run(CommandSpec(executable: credsPath, arguments: [
            "boundary", "unset", "--credential", credential,
        ]))
        let outcome = CredsBoundaryParser.parse(stdout: result.standardOutput, stderr: result.standardError, exitCode: result.exitCode)
        Diagnostics.shared.event(.creds, "creds.boundary.unset.end",
                                 fields: [.enumValue("outcome", outcome.reason), .exitCode(result.exitCode)],
                                 level: outcome == .saved ? .notice : .error)
        return outcome
    }

    public func logout(credential: String, timeout: TimeInterval? = nil) throws -> CommandResult {
        Diagnostics.shared.event(.creds, "creds.logout.start", "credential=\(credential)", level: .notice)
        let result = try runner.run(CommandSpec(executable: credsPath, arguments: ["logout", "--credential", credential],
                                                timeout: timeout))
        Diagnostics.shared.event(.creds, "creds.logout.end", fields: [.exitCode(result.exitCode)],
                                 level: result.succeeded ? .notice : .error)
        return result
    }

    /// `creds logout` classified (see `LogoutOutcome`). Never throws: a timeout or a launch error is a
    /// `.failed`, so no caller can swallow it with `try?` and read it as signed out.
    public func signOut(credential: String, timeout: TimeInterval? = nil) -> LogoutOutcome {
        do {
            return LogoutOutcome.classify(try logout(credential: credential, timeout: timeout), credential: credential)
        } catch {
            return .failed(AccountMasker.maskTwelveDigitIDs(in: "\(error)"))
        }
    }

    /// The raw `creds --version` output (trimmed), or nil if creds is missing or did not respond.
    /// Drives the doctor/preflight version check and the allow-list version gate.
    public func version() -> String? {
        guard FileManager.default.isExecutableFile(atPath: credsPath) else { return nil }
        guard let result = try? runner.run(CommandSpec(executable: credsPath, arguments: ["--version"])),
              result.succeeded else { return nil }
        let trimmed = result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public func health() -> DaemonHealth {
        (try? snapshot())?.health
            ?? DaemonHealth(
                credsInstalled: FileManager.default.isExecutableFile(atPath: credsPath),
                credsPath: FileManager.default.isExecutableFile(atPath: credsPath) ? credsPath : nil,
                daemonReachable: false,
                details: "creds did not respond to `creds list`.")
    }
}
