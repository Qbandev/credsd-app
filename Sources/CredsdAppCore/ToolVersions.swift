import Foundation

/// Checks the versions of the two command-line tools credsd-app depends on, so setup, the panel and
/// doctor can say "update this tool" instead of failing later in a confusing way.
///
/// The AWS CLI is used only for "Update account list": it signs in with
/// aws sso login --sso-session <name> and lists accounts and roles from an [sso-session] block. The
/// sso-session configuration, the --sso-session argument and loading sso-session profiles all arrived
/// in AWS CLI 2.9.0, so anything older cannot run discovery. AWS CLI v1 is not supported.
/// Refs: https://github.com/aws/aws-cli/blob/v2/CHANGELOG.rst (2.9.0: sso login --sso-session,
///       configure sso-session, sso-session profiles for the SSO credential provider)
///       https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-sso.html
public enum AwsCliVersion {
    public static let minimumMajor = 2
    public static let minimumMinor = 9
    public static let minimumPatch = 0
    public static let minimumDescription = "AWS CLI v2.9.0 or later"

    /// The version in an aws --version line, e.g. "aws-cli/2.43.7 Python/3.13 Darwin/25" gives (2,43,7).
    public static func parse(_ output: String) -> (major: Int, minor: Int, patch: Int)? {
        guard let range = output.range(of: #"aws-cli/[0-9]+\.[0-9]+\.[0-9]+"#, options: .regularExpression) else { return nil }
        let parts = output[range].dropFirst("aws-cli/".count).split(separator: ".").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return (parts[0], parts[1], parts[2])
    }

    /// The "aws-cli/X.Y.Z" token alone, for messages (the rest of the line names Python and the OS).
    public static func shortVersion(_ output: String) -> String {
        if let range = output.range(of: #"aws-cli/[0-9.]+"#, options: .regularExpression) { return String(output[range]) }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether output reports an AWS CLI v2 at or above the minimum.
    public static func isSupported(_ output: String) -> Bool {
        guard let version = parse(output), version.major == minimumMajor else { return false }
        return (version.minor, version.patch) >= (minimumMinor, minimumPatch)
    }

    /// Runs aws --version and returns its trimmed output (stdout, or stderr for old CLIs that print
    /// the version there), or nil when it fails. A short timeout so a wedged binary cannot hang.
    public static func read(awsPath: String, runner: CommandRunner) -> String? {
        guard let result = try? runner.run(CommandSpec(executable: awsPath, arguments: ["--version"], timeout: 10)),
              result.succeeded else { return nil }
        let stdout = result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        let stderr = result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
        return stdout.isEmpty ? (stderr.isEmpty ? nil : stderr) : stdout
    }

    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: (key: String, output: String)?

    /// read, cached while the binary at awsPath keeps the same size and modification date, so a
    /// panel refresh does not start the AWS CLI every time. An upgrade changes the file and re-reads.
    /// Only an answer is cached. A failed or timed-out probe is retried on the next refresh, so an
    /// unsupported AWS CLI cannot stay undetected after one slow start.
    public static func cachedRead(awsPath: String, runner: CommandRunner = SystemCommandRunner(),
                                  fileManager: FileManager = .default) -> String? {
        let resolved = (try? fileManager.destinationOfSymbolicLink(atPath: awsPath))
            .map { URL(fileURLWithPath: $0, relativeTo: URL(fileURLWithPath: awsPath).deletingLastPathComponent()).path }
            ?? awsPath
        let attributes = try? fileManager.attributesOfItem(atPath: resolved)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? -1
        let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1
        let key = "\(awsPath)|\(resolved)|\(size)|\(modified)"
        cacheLock.lock()
        if let cache, cache.key == key {
            cacheLock.unlock()
            return cache.output
        }
        cacheLock.unlock()
        guard let output = read(awsPath: awsPath, runner: runner) else { return nil }
        cacheLock.lock()
        cache = (key, output)
        cacheLock.unlock()
        return output
    }
}

/// The user-facing problem with a tool's version, or nil when it is supported or unknown. An unknown
/// version (the tool is missing or did not answer) is reported by the found or not-found checks, not
/// here, so one problem is never shown twice.
public enum ToolVersionIssue {
    public static func creds(_ output: String?) -> String? {
        guard let output, !output.isEmpty, !CredsVersion.isSupported(output) else { return nil }
        return UIText.Wizard.Setup.unsupportedVersion(reported: output, needed: CredsVersion.supportedDescription)
    }

    public static func aws(_ output: String?) -> String? {
        guard let output, !output.isEmpty, !AwsCliVersion.isSupported(output) else { return nil }
        return UIText.Wizard.Setup.unsupportedVersion(reported: AwsCliVersion.shortVersion(output),
                                                      needed: AwsCliVersion.minimumDescription)
    }
}
