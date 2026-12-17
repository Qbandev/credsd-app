import Foundation

/// A non-secret snapshot of whether each managed tier is signed in, for the panel's per-tier status
/// dots and the sign-out controls. Signed in = a managed credential of that tier is active/expiring.
public struct StatusSnapshot: Sendable, Equatable {
    public let readOnlySignedIn: Bool
    public let operatorSignedIn: Bool

    public init(readOnlySignedIn: Bool, operatorSignedIn: Bool) {
        self.readOnlySignedIn = readOnlySignedIn
        self.operatorSignedIn = operatorSignedIn
    }
}

public enum StatusBuilder {
    public static func build(config: AppConfig, sessions: [CredentialSession]) -> StatusSnapshot {
        func session(_ name: String) -> CredentialSession? { sessions.first { $0.name == name } }
        let managed = config.managedCredentials()
        func signedIn(_ tier: CredentialTier) -> Bool {
            managed.filter { $0.tier == tier }.contains { session($0.name)?.isSignedIn ?? false }
        }
        return StatusSnapshot(readOnlySignedIn: signedIn(.readOnly), operatorSignedIn: signedIn(.operator))
    }

    /// the most-usable session status among a tier's managed credentials, so the tier card can
    /// show "expiring"/"expired" rather than only a signed-in/out boolean. `.noSession` when no
    /// managed credential of that tier has a session.
    public static func tierStatus(config: AppConfig, sessions: [CredentialSession], tier: CredentialTier) -> CredentialStatus {
        func session(_ name: String) -> CredentialSession? { sessions.first { $0.name == name } }
        let statuses = config.managedCredentials()
            .filter { $0.tier == tier }
            .compactMap { session($0.name)?.status }
        func rank(_ status: CredentialStatus) -> Int {
            switch status {
            case .active: return 0
            case .expiring: return 1
            case .expired: return 2
            case .signInRequired: return 3
            default: return 4
            }
        }
        return statuses.min { rank($0) < rank($1) } ?? .noSession
    }
}

/// A single first-run check outcome.
public struct PreflightItem: Sendable, Equatable, Identifiable {
    public var id: String { title }
    public let title: String
    public let passed: Bool
    public let detail: String
    public init(title: String, passed: Bool, detail: String) {
        self.title = title
        self.passed = passed
        self.detail = AccountMasker.maskTwelveDigitIDs(in: detail)
    }
}

public struct PreflightReport: Sendable, Equatable {
    public let items: [PreflightItem]
    public let tierExplanation: String
    public var allPassed: Bool { items.allSatisfy { $0.passed } }
    /// Only the daemon checks; an integration can be added before creds is reachable.
    public var daemonReady: Bool { items.filter { $0.title.contains("creds") }.allSatisfy { $0.passed } }
}

public enum Preflight {
    public static func run(config: AppConfig, health: DaemonHealth, credsVersionOutput: String? = nil,
                           awsVersionOutput: String? = nil) -> PreflightReport {
        var items: [PreflightItem] = []
        items.append(PreflightItem(
            title: "creds CLI installed",
            passed: health.credsInstalled,
            detail: health.credsInstalled ? "Found at \(health.credsPath ?? "unknown")." : "Not found. Install credsd and set credsBinaryPath in config."
        ))
        // credsd-app targets credsd 0.4.x; any other version fails clearly. Only checked when a
        // version string was read (the CLI and app pass it; pure Core callers may omit it).
        if let credsVersionOutput {
            let supported = CredsVersion.isSupported(credsVersionOutput)
            items.append(PreflightItem(
                title: "creds version supported",
                passed: supported,
                detail: supported
                    ? "creds reports \(credsVersionOutput) (\(CredsVersion.supportedDescription))."
                    : "creds reports \(credsVersionOutput); credsd-app needs \(CredsVersion.supportedDescription)."
            ))
        }
        items.append(PreflightItem(title: "credsd daemon reachable", passed: health.daemonReachable, detail: health.details))
        // the AWS CLI runs only "Update account list" discovery, which needs sso-session support
        // (AWS CLI 2.9.0). Checked only when a version was read. The title avoids the word "creds" so
        // it never counts as a daemon check (daemonReady).
        if let awsVersionOutput {
            let supported = AwsCliVersion.isSupported(awsVersionOutput)
            let short = AwsCliVersion.shortVersion(awsVersionOutput)
            items.append(PreflightItem(
                title: "AWS CLI version supported",
                passed: supported,
                detail: supported
                    ? "aws reports \(short) (\(AwsCliVersion.minimumDescription))."
                    : "aws reports \(short). credsd-app needs \(AwsCliVersion.minimumDescription) to update the account list."
            ))
        }
        let hasIntegration = config.integration != nil
        items.append(PreflightItem(
            title: "Integration configured",
            passed: hasIntegration,
            detail: hasIntegration ? "Integration \(config.integration?.displayName ?? "") configured." : "Add your AWS integration in Settings."
        ))
        let credentialsConfigured = !config.managedCredentials().isEmpty
        items.append(PreflightItem(
            title: "Credential names configured",
            passed: credentialsConfigured,
            detail: credentialsConfigured ? "Managed credentials: " + config.managedCredentials().map(\.name).joined(separator: ", ") : "Set at least one tier's credential name."
        ))
        return PreflightReport(items: items, tierExplanation: tierExplanation)
    }

    public static let tierExplanation = """
    credsd-app manages two credsd credential tiers (both always require Touch ID):
      • \(TierLabel.agentDescription) Touch ID protects each sign-in. credsd's boundary for it is \
    shown only as a status ("Boundary set"/"Boundary confirmed", or an amber "No boundary"/"Boundary changed"), never as a prompt-free pass.
      • \(TierLabel.operatorDescription)
    Profiles use credential_process = creds get … --format credential-process. Refresh roles generates one \
    \(TierLabel.agent) and one \(TierLabel.operator) profile per account/role. Nothing is written to any shell file.
    """
}
