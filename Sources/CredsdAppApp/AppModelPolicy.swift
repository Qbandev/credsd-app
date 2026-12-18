import Foundation
import CredsdAppCore

/// Agent-policy actions: set, remove and save-template. The policy is checked locally,
/// written to a short-lived private temp file, and applied with `creds boundary set`; the body and
/// path are never logged. creds checks the policy with AWS using the live Agent session, so applying
/// requires the Agent tier to be signed in.
extension AppModel {
    /// Checks `data` locally, then applies it as the Agent credential's boundary. Reports the outcome
    /// (saved / waiting for approval / rejected / failed) with the shared PolicyFlow copy.
    func applyAgentPolicy(_ data: Data) {
        guard let credential = readOnlyCredentialName else {
            note("No Agent credential is configured.", isError: true); return
        }
        guard readOnlySignedIn else { note(UIText.PolicyFlow.signInFirst, isError: true); return }
        guard let credsPath = resolvedCredsPath() else { note(credsNotFoundMessage(), isError: true); return }
        let checked: AgentPolicy.Checked
        switch AgentPolicy.check(data) {
        case .failure(let error): note(error.description, isError: true); return
        case .success(let value): checked = value
        }
        let bytes = checked.compacted
        busyMessage = "Setting the Agent policy…"
        Task.detached(priority: .userInitiated) { [weak self] in
            let backend = CredsdBackend(runner: SystemCommandRunner(), credsPath: credsPath)
            let outcome: CredsBoundaryOutcome
            do {
                outcome = try PolicyTempFile.withTempFile(bytes) {
                    try backend.boundarySet(credential: credential, policyFileURL: $0)
                }
            } catch {
                outcome = .failed(reason: "\(error)")
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.busyMessage = nil
                switch outcome {
                case .saved: self.note(UIText.PolicyFlow.saved)
                case .pendingApproval: self.note(UIText.PolicyFlow.waitingForApproval, severity: .warning)
                case .rejectedByAWS: self.note(UIText.PolicyFlow.awsRejected, isError: true)
                case .failed(let reason): self.note("Policy not set: \(reason)", isError: true)
                }
                self.refresh()
            }
        }
    }

    /// Removes the Agent credential's boundary (the gated "Remove" action in Settings).
    func removeAgentPolicy() {
        guard let credential = readOnlyCredentialName else {
            note("No Agent credential is configured.", isError: true); return
        }
        guard let credsPath = resolvedCredsPath() else { note(credsNotFoundMessage(), isError: true); return }
        busyMessage = "Removing the Agent policy…"
        Task.detached(priority: .userInitiated) { [weak self] in
            let backend = CredsdBackend(runner: SystemCommandRunner(), credsPath: credsPath)
            let outcome: CredsBoundaryOutcome
            do {
                outcome = try backend.boundaryUnset(credential: credential)
            } catch {
                outcome = .failed(reason: "\(error)")
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.busyMessage = nil
                // a removal that AWS still has to approve is NOT a failure — it is pending,
                // so it reuses the same "waiting for approval" copy the apply path uses.
                switch outcome {
                case .saved: self.note("Agent policy removed.")
                case .pendingApproval: self.note(UIText.PolicyFlow.waitingForApproval, severity: .warning)
                case .rejectedByAWS: self.note(UIText.PolicyFlow.awsRejected, isError: true)
                case .failed(let reason): self.note("Could not remove the Agent policy: \(reason)", isError: true)
                }
                self.refresh()
            }
        }
    }

    /// Writes the bundled read-only template to `url`. It is a starting point to edit and is
    /// never applied by this action.
    func saveAgentPolicyTemplate(to url: URL) {
        do {
            try AgentPolicy.readOnlyTemplateData.write(to: url)
            Diagnostics.shared.event(.app, "policy.template.saved", level: .notice)
            note("Template saved. Edit it, then load it to apply.")
        } catch {
            note("Could not save the template.", isError: true)
        }
    }
}
