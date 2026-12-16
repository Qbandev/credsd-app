import Foundation

/// The pure state machine behind the first-run setup flow. It holds what each step needs and
/// decides when a step is complete and how Back/Next move between steps, so the SwiftUI wizard stays
/// a thin shell: it renders the current step and calls `advance()` / `goBack()`. All validation reuses
/// the same rules the rest of the app uses (`IntegrationValidation`, `Validation`), so the wizard can
/// never accept a value Save would later reject.
public enum SetupWizard {
    /// The ordered steps. `tools` confirms the two CLIs are present; `integration` collects the start
    /// URL and SSO region (prefilled from any sso-session already in ~/.aws/config); `credentials`
    /// picks the Agent and Personal credsd credential names (suggested from `creds list`); `review`
    /// saves and runs the first Refresh roles.
    public enum Step: Int, CaseIterable, Sendable, Equatable {
        case tools, integration, credentials, review
    }

    /// Which tier a discovered credsd credential looks like, from its declared `identity_type`:
    /// credsd writes `identity_type = "agent"` only for agent credentials, and omits it for humans,
    /// so a missing/!= "agent" type suggests the Personal tier.
    public enum SuggestedTier: String, Sendable, Equatable { case agent, personal }

    public static func suggestedTier(forIdentityType identityType: String?) -> SuggestedTier {
        identityType == "agent" ? .agent : .personal
    }

    /// Suggests an Agent and a Personal credential name from the discovered names, in the order they
    /// were discovered (stable): the first agent-typed name and the first non-agent name. Either may
    /// be nil when no candidate of that kind was found.
    public static func suggestedCredentialNames(
        discovered: [String],
        identityType: (String) -> String?
    ) -> (agent: String?, personal: String?) {
        var agent: String?
        var personal: String?
        for name in discovered {
            switch suggestedTier(forIdentityType: identityType(name)) {
            case .agent: if agent == nil { agent = name }
            case .personal: if personal == nil { personal = name }
            }
        }
        return (agent, personal)
    }

    /// Why the credentials step cannot continue, or `.none` when it can. It adds two rules the
    /// pure name validation cannot express on its own: the two tiers must not share one credsd
    /// credential, and the Agent tier's credential must actually be an agent identity (credsd writes
    /// `identity_type = "agent"` only for agents). The resolver is injected so this stays pure and
    /// testable; the wizard view uses it to enable or block Continue.
    public enum CredentialStepIssue: Sendable, Equatable {
        case none
        case noCredentialChosen
        case invalidCredentialName
        case sameCredentialBothTiers
        case agentCredentialIsNotAgentIdentity
    }

    public static func credentialStepIssue(
        agentCredentialName: String,
        personalCredentialName: String,
        identityType: (String) -> String?
    ) -> CredentialStepIssue {
        let agent = agentCredentialName.trimmingCharacters(in: .whitespaces)
        let personal = personalCredentialName.trimmingCharacters(in: .whitespaces)
        let chosen = [agent, personal].filter { !$0.isEmpty }
        guard !chosen.isEmpty else { return .noCredentialChosen }
        guard chosen.allSatisfy({ ConfigValueValidator.isValidCredentialName($0) }) else {
            return .invalidCredentialName
        }
        if !agent.isEmpty, agent == personal { return .sameCredentialBothTiers }
        if !agent.isEmpty, suggestedTier(forIdentityType: identityType(agent)) != .agent {
            return .agentCredentialIsNotAgentIdentity
        }
        return .none
    }
}

/// The mutable first-run state the wizard view binds to. It carries the user's entries plus the facts
/// the surrounding app discovered (whether creds/aws were found); the readiness of each step is
/// derived, never stored, so it cannot drift from the entries.
public struct SetupWizardState: Sendable, Equatable {
    public var step: SetupWizard.Step
    public var credsFound: Bool
    public var awsFound: Bool
    public var displayName: String
    public var startURL: String
    public var ssoRegion: String
    public var agentCredentialName: String
    public var personalCredentialName: String
    /// The raw creds --version and aws --version output, when read. nil means unknown, which does not
    /// block (presence is checked separately). A version that was read and is unsupported blocks.
    public var credsVersionOutput: String?
    public var awsVersionOutput: String?

    public init(
        step: SetupWizard.Step = .tools,
        credsFound: Bool = false,
        awsFound: Bool = false,
        displayName: String = "",
        startURL: String = "",
        ssoRegion: String = "",
        agentCredentialName: String = "",
        personalCredentialName: String = "",
        credsVersionOutput: String? = nil,
        awsVersionOutput: String? = nil
    ) {
        self.step = step
        self.credsFound = credsFound
        self.awsFound = awsFound
        self.displayName = displayName
        self.startURL = startURL
        self.ssoRegion = ssoRegion
        self.agentCredentialName = agentCredentialName
        self.personalCredentialName = personalCredentialName
        self.credsVersionOutput = credsVersionOutput
        self.awsVersionOutput = awsVersionOutput
    }

    /// Why the installed creds cannot be used, or nil when it is supported or its version is unknown.
    public var credsVersionIssue: String? { credsFound ? ToolVersionIssue.creds(credsVersionOutput) : nil }
    /// Why the installed AWS CLI cannot be used, or nil when it is supported or its version is unknown.
    public var awsVersionIssue: String? { awsFound ? ToolVersionIssue.aws(awsVersionOutput) : nil }

    /// Both CLIs must be present, at a supported version, before the user can configure an
    /// integration that depends on them.
    public var toolsReady: Bool { credsFound && awsFound && credsVersionIssue == nil && awsVersionIssue == nil }

    /// A display name, a valid start URL (same shapes the Add form accepts) and a valid SSO region.
    public var integrationReady: Bool {
        !displayName.trimmingCharacters(in: .whitespaces).isEmpty
            && IntegrationValidation.isValidStartURL(startURL)
            && IntegrationValidation.isValidRegion(ssoRegion)
    }

    /// At least one tier must have a valid credsd credential name; any name provided must be valid
    /// and the two tiers must not share one credential. The agent-identity rule needs a
    /// `creds` lookup, so it lives in `SetupWizard.credentialStepIssue`, which the view also uses.
    public var credentialsReady: Bool {
        let names = [agentCredentialName, personalCredentialName].filter { !$0.isEmpty }
        guard !names.isEmpty else { return false }
        guard names.allSatisfy({ ConfigValueValidator.isValidCredentialName($0) }) else { return false }
        if !agentCredentialName.isEmpty, agentCredentialName == personalCredentialName { return false }
        return true
    }

    /// Whether the given step's requirements are met.
    public func isReady(_ step: SetupWizard.Step) -> Bool {
        switch step {
        case .tools: return toolsReady
        case .integration: return integrationReady
        case .credentials: return credentialsReady
        case .review: return toolsReady && integrationReady && credentialsReady
        }
    }

    /// Next is allowed only when the current step is satisfied and there is a step after it.
    public var canAdvance: Bool { isReady(step) && step != SetupWizard.Step.allCases.last }
    /// Back is allowed on every step except the first.
    public var canGoBack: Bool { step != SetupWizard.Step.allCases.first }

    public mutating func advance() {
        guard canAdvance, let next = SetupWizard.Step(rawValue: step.rawValue + 1) else { return }
        step = next
    }

    public mutating func goBack() {
        guard canGoBack, let previous = SetupWizard.Step(rawValue: step.rawValue - 1) else { return }
        step = previous
    }
}
