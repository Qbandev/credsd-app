import SwiftUI
import CredsdAppCore

/// First-run setup, shown inline in the panel until an integration is configured. It is a thin shell
/// over `SetupWizardState` (CredsdAppCore): a stepped flow (tools → integration → credentials →
/// review) with Back/Next, where every readiness and validation decision lives in the model.
struct FirstRunView: View {
    @EnvironmentObject var model: AppModel
    @State private var seeded = false
    @State private var saveErrors: [IntegrationValidation.FieldError] = []
    #if canImport(AppKit)
    // after setup saves, open the review window so the first Update account list shows its
    // progress and results, and close the setup window behind it.
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    #endif

    // the wizard's progress is persisted on the model so it is not lost when the setup
    // window (or panel) closes. The view reads and writes it through this binding.
    private var state: SetupWizardState { model.setupWizard }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(UIText.Wizard.Setup.title, systemImage: "sparkles").font(.headline)
            StepIndicatorView(current: state.step)

            stepBody

            if !saveErrors.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(saveErrors.indices, id: \.self) {
                        Text(saveErrors[$0].description).font(.caption).foregroundStyle(.red)
                    }
                }
            }

            navigation
        }
        .padding(.vertical, 4)
        .onAppear { if !seeded { seeded = true; applyFacts() } }
        .onChange(of: model.setupFacts) { _, _ in applyFacts() }
    }

    @ViewBuilder private var stepBody: some View {
        switch state.step {
        case .tools: toolsStep
        case .integration: integrationStep
        case .credentials: credentialsStep
        case .review: reviewStep
        }
    }

    // MARK: - steps

    private var toolsStep: some View {
        // ImageRenderer does not run onAppear, so in snapshot mode read tool presence straight from
        // the fixture facts instead of the seeded wizard state.
        let credsFound = state.credsFound || (PanelRenderMode.isSnapshot && model.setupFacts.credsFound)
        let awsFound = state.awsFound || (PanelRenderMode.isSnapshot && model.setupFacts.awsFound)
        let credsIssue = credsFound ? ToolVersionIssue.creds(state.credsVersionOutput ?? model.setupFacts.credsVersion) : nil
        let awsIssue = awsFound ? ToolVersionIssue.aws(state.awsVersionOutput ?? model.setupFacts.awsVersion) : nil
        return VStack(alignment: .leading, spacing: 6) {
            toolRow(found: credsFound, name: UIText.Wizard.Setup.credsName, hint: UIText.Wizard.Setup.credsHint,
                    versionIssue: credsIssue)
            toolRow(found: awsFound, name: UIText.Wizard.Setup.awsName, hint: UIText.Wizard.Setup.awsHint,
                    versionIssue: awsIssue)
            if !(credsFound && awsFound) || credsIssue != nil || awsIssue != nil {
                Text(!(credsFound && awsFound) ? UIText.Wizard.Setup.installMissing : UIText.Wizard.Setup.updateUnsupported)
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if PanelRenderMode.isSnapshot {
                    Text(UIText.Wizard.Setup.recheck).buttonStyleTag(tint: .accentColor)
                } else {
                    Button(UIText.Wizard.Setup.recheck) { model.refresh() }.controlSize(.small).disabled(model.isBusy)
                }
            }
        }
    }

    /// One tool line: found and supported (green check), found at an unsupported version (orange,
    /// with what it reports and what is needed), or not found.
    private func toolRow(found: Bool, name: String, hint: String, versionIssue: String? = nil) -> some View {
        let unsupported = found && versionIssue != nil
        return HStack(spacing: 8) {
            Image(systemName: unsupported ? "exclamationmark.triangle.fill" : (found ? "checkmark.circle.fill" : "xmark.circle"))
                .foregroundStyle(unsupported ? .orange : (found ? .green : .secondary))
            Text(name).font(.callout.monospaced())
            Text(hint).font(.caption2).foregroundStyle(.secondary)
            Spacer()
            Text(unsupported ? (versionIssue ?? "") : (found ? UIText.Wizard.Setup.found : UIText.Wizard.Setup.notFound))
                .font(.caption2).foregroundStyle(unsupported ? .orange : .secondary)
                .lineLimit(2).multilineTextAlignment(.trailing)
        }
    }

    private var integrationStep: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(UIText.Wizard.Setup.integrationPrompt).font(.caption).foregroundStyle(.secondary)
            labeledField(UIText.Wizard.Setup.displayName, text: $model.setupWizard.displayName,
                         prompt: UIText.Wizard.Setup.displayNamePrompt)
            labeledField(UIText.Wizard.Setup.startURL, text: $model.setupWizard.startURL,
                         prompt: UIText.Wizard.Setup.startURLPrompt)
            labeledField(UIText.Wizard.Setup.ssoRegion, text: $model.setupWizard.ssoRegion,
                         prompt: UIText.Wizard.Setup.ssoRegionPrompt)
            if prefilledFromExistingSession {
                Text(UIText.Wizard.Setup.prefilled)
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private var credentialsStep: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(UIText.Wizard.Setup.credentialsPrompt)
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            labeledField(UIText.Wizard.Setup.credentialField(TierLabel.agent),
                         text: $model.setupWizard.agentCredentialName, prompt: UIText.Wizard.Setup.agentPrompt)
            labeledField(UIText.Wizard.Setup.credentialField(TierLabel.operator),
                         text: $model.setupWizard.personalCredentialName, prompt: UIText.Wizard.Setup.operatorPrompt)
            if !model.setupFacts.discoveredCredentialNames.isEmpty {
                Text(UIText.Wizard.Setup.discovered(model.setupFacts.discoveredCredentialNames.joined(separator: ", ")))
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var reviewStep: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(UIText.Wizard.Setup.reviewReady).font(.callout)
            reviewRow(UIText.Wizard.Setup.integrationRow, state.displayName)
            reviewRow(TierLabel.agent, state.agentCredentialName.isEmpty ? "—" : state.agentCredentialName)
            reviewRow(TierLabel.operator, state.personalCredentialName.isEmpty ? "—" : state.personalCredentialName)
            Text(UIText.Wizard.Setup.saveSummary)
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func reviewRow(_ title: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.caption)
        }
    }

    private func labeledField(_ title: String, text: Binding<String>, prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            if PanelRenderMode.isSnapshot {
                Text(text.wrappedValue.isEmpty ? prompt : text.wrappedValue)
                    .font(.caption).foregroundStyle(text.wrappedValue.isEmpty ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 7).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.gray.opacity(0.4)))
            } else {
                TextField(prompt, text: text).textFieldStyle(.roundedBorder).controlSize(.small)
            }
        }
    }

    private var navigation: some View {
        HStack {
            if state.canGoBack {
                if PanelRenderMode.isSnapshot { Text(UIText.Wizard.Setup.back).buttonStyleTag(tint: .gray) }
                else { Button(UIText.Wizard.Setup.back) { saveErrors = []; model.setupWizard.goBack() }.controlSize(.small) }
            }
            Spacer()
            if PanelRenderMode.isSnapshot {
                Text(state.step == .review ? UIText.Wizard.Setup.saveAndUpdate : UIText.Wizard.Setup.next)
                    .buttonStyleTag(tint: .accentColor, filled: true)
            } else if state.step == .review {
                Button(UIText.Wizard.Setup.saveAndUpdate) {
                    saveErrors = model.completeSetup(from: state)
                    if saveErrors.isEmpty { startReviewAfterSetup() }
                }
                    .controlSize(.small)
                    .disabled(!state.isReady(.review) || model.isBusy)
                    .keyboardShortcut(.defaultAction)
            } else {
                Button(UIText.Wizard.Setup.next) { model.setupWizard.advance() }
                    .controlSize(.small)
                    .disabled(!state.canAdvance)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    /// Opens the standalone review window (discovery progress → results) and closes the setup window
    /// behind it, so the new user lands on the first Update account list.
    private func startReviewAfterSetup() {
        #if canImport(AppKit)
        openWindow(id: StandaloneReviewWindow.identifier)
        dismissWindow(id: SetupWindow.identifier)
        #endif
    }

    // MARK: - seeding from discovered facts

    private var prefilledFromExistingSession: Bool {
        guard let detected = model.setupFacts.detectedStartURL else { return false }
        return state.startURL == detected
    }

    /// Copies the latest discovered facts into the wizard without clobbering anything the user typed:
    /// tool presence always tracks reality, but a text field is only prefilled while still empty.
    private func applyFacts() {
        let facts = model.setupFacts
        model.setupWizard.credsFound = facts.credsFound
        model.setupWizard.awsFound = facts.awsFound
        model.setupWizard.credsVersionOutput = facts.credsVersion
        model.setupWizard.awsVersionOutput = facts.awsVersion
        if state.startURL.isEmpty, let url = facts.detectedStartURL { model.setupWizard.startURL = url }
        if state.ssoRegion.isEmpty, let region = facts.detectedSsoRegion { model.setupWizard.ssoRegion = region }
        let suggestion = SetupWizard.suggestedCredentialNames(
            discovered: facts.discoveredCredentialNames,
            identityType: { facts.identityTypes[$0] })
        if state.agentCredentialName.isEmpty, let agent = suggestion.agent { model.setupWizard.agentCredentialName = agent }
        if state.personalCredentialName.isEmpty, let personal = suggestion.personal { model.setupWizard.personalCredentialName = personal }
    }
}

/// A compact row of the four setup steps, with the current one highlighted. Purely decorative.
struct StepIndicatorView: View {
    let current: SetupWizard.Step

    private static let titles: [SetupWizard.Step: String] = [
        .tools: UIText.Wizard.Setup.stepTools,
        .integration: UIText.Wizard.Setup.stepIntegration,
        .credentials: UIText.Wizard.Setup.stepCredentials,
        .review: UIText.Wizard.Setup.stepReview,
    ]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(SetupWizard.Step.allCases, id: \.self) { step in
                Text(StepIndicatorView.titles[step] ?? "")
                    .font(.caption2)
                    .fontWeight(step == current ? .semibold : .regular)
                    .foregroundStyle(step == current ? Color.primary : Color.secondary)
                if step != SetupWizard.Step.allCases.last {
                    Image(systemName: "chevron.right").font(.system(size: 7)).foregroundStyle(.secondary)
                }
            }
        }
    }
}
