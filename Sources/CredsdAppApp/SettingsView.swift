import SwiftUI
import CredsdAppCore
#if canImport(AppKit)
import AppKit
#endif
#if canImport(ServiceManagement)
import ServiceManagement
#endif
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

/// Settings in a separate window: the single integration (add/edit/remove with a confirm), the
/// production-marked accounts, and general preferences (the diagnostic log). There is no
/// "Show in Dock" preference — credsd-app is always menu-bar-first. There is no automatic-role
/// refresh toggle; updating the account list is always an explicit action from the menu bar panel.
struct SettingsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        TabView {
            SettingsProfilesPane().tabItem { Label(UIText.Settings.paneProfiles, systemImage: "person.2") }
            SettingsProductionPane().tabItem { Label(UIText.Settings.paneProduction, systemImage: "exclamationmark.shield") }
            SettingsGeneralPane().tabItem { Label(UIText.Settings.paneGeneral, systemImage: "gearshape") }
        }
        .frame(width: 580, height: 560)
        .environmentObject(model)
    }
}

/// A labelled card used to group related settings. Plain shapes only, so SwiftUI ImageRenderer draws
/// it in the CI screen renders (a `Form`/`GroupBox` renders as an empty placeholder there).
struct SettingsCard<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold))
            if let subtitle {
                Text(subtitle).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.gray.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.gray.opacity(0.18)))
    }
}

/// A toggle row that renders in CI: a real `Toggle` in the app, a static On/Off pill in snapshot mode
/// (a `Toggle` draws as an opaque placeholder under ImageRenderer).
struct SettingsToggleRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout)
                if let subtitle {
                    Text(subtitle).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if PanelRenderMode.isSnapshot {
                PanelTag(text: isOn ? "On" : "Off", color: isOn ? .green : .gray)
            } else {
                Toggle("", isOn: $isOn).labelsHidden()
            }
        }
    }
}

/// A snapshot-safe single-choice row: a label and one capsule button per option, the selected one
/// filled (a native `Picker` draws as an opaque placeholder under ImageRenderer). Used for the
/// Personal time-box.
struct SettingsChoiceRow: View {
    struct Option: Identifiable { let id: String; let label: String; let isSelected: Bool; let select: () -> Void }
    let title: String
    var subtitle: String? = nil
    let options: [Option]

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout)
                if let subtitle {
                    Text(subtitle).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            HStack(spacing: 6) {
                ForEach(options) { option in
                    Button(option.label) { option.select() }
                        .buttonStyle(option.isSelected ? PanelActionStyle(filled: true) : PanelActionStyle(tint: .gray))
                }
            }
        }
    }
}

/// Wraps pane content in a scroll view in the app; renders it unwrapped in snapshot mode (ImageRenderer
/// does not lay out a ScrollView's content). DRY across the three panes.
struct SettingsPane<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        if PanelRenderMode.isSnapshot {
            VStack(alignment: .leading, spacing: 14) { content }.padding(16)
        } else {
            ScrollView { VStack(alignment: .leading, spacing: 14) { content }.padding(16) }
        }
    }
}

/// Profiles pane: the single IAM Identity Center sign-in, the two credential tiers, the Agent
/// policy, and the read-only hand-written profiles.
struct SettingsProfilesPane: View {
    @EnvironmentObject var model: AppModel
    @State private var editing: Integration?
    @State private var isAddingNew = false
    @State private var removalPreview: ManagedBlockRemovalPreview?

    var body: some View {
        SettingsPane {
            signInCard
            tierCard(UIText.Settings.Profiles.agentGroup, name: model.readOnlyCredentialName, isAgent: true)
            SettingsAgentPolicyCard().environmentObject(model)
            tierCard(UIText.Settings.Profiles.personalGroup, name: operatorCredentialName, isAgent: false)
            giveBackCard
            handWrittenCard
        }
        .sheet(item: $editing) { integration in
            IntegrationEditorView(integration: integration, isNew: isAddingNew) { saved in model.applyIntegration(saved) }
                .environmentObject(model)
        }
        .sheet(item: $removalPreview) { preview in
            ManagedBlockRemovalSheet(preview: preview) { model.applyManagedBlockRemoval(preview) }
                .environmentObject(model)
        }
    }

    private var operatorCredentialName: String? { model.config.integration?.operatorTier.resolvedName }

    @ViewBuilder private var signInCard: some View {
        SettingsCard(title: UIText.Settings.Profiles.signInGroup) {
            if let integration = model.config.integration {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(integration.displayName).font(.callout.weight(.medium))
                        Text(UIText.Settings.Profiles.identityCenter).font(.caption2).foregroundStyle(.secondary)
                        // only the sso-session name and SSO region — never the start URL or its host.
                        Text(UIText.Settings.Profiles.ssoSessionDetail(
                            name: integration.ssoSessionName ?? integration.displayName, region: integration.ssoRegion))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(UIText.Settings.Profiles.change) { isAddingNew = false; editing = integration }
                        .buttonStyle(PanelActionStyle())
                    // a labeled "Remove…" (not a bare trash icon) with the existing
                    // confirm sheet, so its purpose is obvious and it is never a silent one-click delete.
                    Button(role: .destructive) { removalPreview = model.managedBlockRemovalPreview(for: integration) } label: {
                        Label(UIText.Settings.Profiles.removeIntegration, systemImage: "trash")
                    }
                    .buttonStyle(PanelActionStyle(tint: .red))
                    .accessibilityLabel(Text(UIText.A11y.removeIntegration))
                }
            } else {
                HStack {
                    Text("No integration yet. Add one to describe your AWS IAM Identity Center sign-in.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Add") { isAddingNew = true; editing = IntegrationValidation.blankDraft() }
                        .buttonStyle(PanelActionStyle(filled: true))
                }
            }
        }
    }

    private func tierCard(_ title: String, name: String?, isAgent: Bool) -> some View {
        // the card title ("Agent · …" / "Personal · …") is the main label. The credsd credential
        // name is shown only as small secondary text here in Settings.
        SettingsCard(title: title) {
            HStack(spacing: 6) {
                Text(UIText.Settings.Profiles.credsCredential(name ?? "—"))
                    .font(.caption2).foregroundStyle(.secondary)
                if isAgent, name != nil {
                    PanelTag(text: UIText.Settings.Profiles.agentTypeOk, color: TierStyle.color(for: .readOnly))
                }
                Spacer()
            }
            if !isAgent {
                Text(UIText.Settings.Profiles.personalNote).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    /// "Give [default] back" — restore the user's own `[default]` in ~/.aws/config and stop
    /// managing it. Shown only once credsd-app actually owns `[default]` (a takeover has happened).
    @ViewBuilder private var giveBackCard: some View {
        if model.credsdManagesDefault {
            SettingsCard(title: UIText.ActiveProfile.giveBack) {
                HStack(alignment: .top) {
                    Text(UIText.ActiveProfile.giveBackExplain)
                        .font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(UIText.ActiveProfile.giveBack) { model.giveBackDefault() }
                        .buttonStyle(PanelActionStyle())
                        .disabled(model.isBusy)
                }
            }
        }
    }

    @ViewBuilder private var handWrittenCard: some View {
        if !model.unmanagedProfiles.isEmpty {
            // E: say where these come from, show a "creds" badge per profile that uses a credsd
            // credential, and offer a button to reveal ~/.aws/config in Finder.
            SettingsCard(title: UIText.Settings.Profiles.handWritten(model.unmanagedProfiles.count),
                         subtitle: UIText.Settings.Profiles.handWrittenSource) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(model.unmanagedProfiles) { profile in
                        HStack(spacing: 6) {
                            Image(systemName: "pencil").font(.caption2).foregroundStyle(.secondary)
                            Text(profile.name).font(.caption)
                            if profile.credentialName != nil {
                                PanelTag(text: UIText.Settings.Profiles.usesCredsBadge, color: .accentColor)
                                    .accessibilityLabel(Text(UIText.A11y.usesCreds))
                            }
                            Spacer()
                        }
                    }
                    HStack {
                        Button(UIText.Settings.Profiles.openConfig) { revealConfigInFinder() }
                            .buttonStyle(PanelActionStyle())
                        Spacer()
                    }
                }
            }
        }
    }

    private func revealConfigInFinder() {
        #if canImport(AppKit)
        NSWorkspace.shared.activateFileViewerSelecting([AWSConfigFile.configURL()])
        #endif
    }
}

/// The Agent policy card: status, Load JSON, Save template, Remove. Gated by the Agent tier being
/// signed in (AWS checks the policy using that session). Remove is confirmed, never silent.
struct SettingsAgentPolicyCard: View {
    @EnvironmentObject var model: AppModel
    @State private var confirmingRemove = false

    var body: some View {
        SettingsCard(title: UIText.Settings.Profiles.policy, subtitle: statusText) {
            HStack(spacing: 8) {
                Button(hasPolicy ? UIText.Settings.Profiles.replacePolicy : UIText.Settings.Profiles.loadPolicy) { loadPolicy() }
                    .buttonStyle(PanelActionStyle(filled: !hasPolicy))
                Button(UIText.Settings.Profiles.saveTemplate) { saveTemplate() }
                    .buttonStyle(PanelActionStyle())
                if hasPolicy {
                    Button(UIText.Settings.Profiles.removePolicy) { confirmingRemove = true }
                        .buttonStyle(PanelActionStyle(tint: .red))
                }
                Spacer()
            }
        }
        .confirmationDialog(UIText.PolicyFlow.removeConfirm, isPresented: $confirmingRemove, titleVisibility: .visible) {
            Button(UIText.PolicyFlow.remove, role: .destructive) { model.removeAgentPolicy() }
            Button(UIText.PolicyFlow.cancel, role: .cancel) {}
        }
    }

    private var hasPolicy: Bool {
        switch model.agentBoundaryStatus {
        case .confirmed, .changed: return true
        case .noBoundary, .unknown, .notApplicable: return false
        }
    }

    private var statusText: String {
        switch model.agentBoundaryStatus {
        case .confirmed: return UIText.PolicyFlow.saved
        case .changed: return UIText.Policy.changedOutside
        case .noBoundary, .notApplicable: return UIText.Settings.Profiles.noPolicyLong
        case .unknown: return UIText.Policy.statusUnavailable
        }
    }

    private func loadPolicy() {
        #if canImport(AppKit)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url) else { model.note("Could not read that file.", isError: true); return }
        model.applyAgentPolicy(data)
        #endif
    }

    private func saveTemplate() {
        #if canImport(AppKit)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = UIText.PolicyFlow.templateDefaultName
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.saveAgentPolicyTemplate(to: url)
        #endif
    }
}

/// Production pane: mark accounts so Personal sign-in asks you to type prd. Account IDs are
/// never shown; unmarking passes the typed-"prd" gate.
struct SettingsProductionPane: View {
    @EnvironmentObject var model: AppModel
    @State private var query = ""
    @State private var activeGate: GateRequest?

    var body: some View {
        SettingsPane {
            SettingsCard(title: UIText.Settings.paneProduction,
                         subtitle: UIText.Settings.Production.intro) {
                if model.accountGroups.isEmpty {
                    Text("No managed accounts yet — use Update account list to add them.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(UIText.Settings.Production.defaultNote)
                        .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Text(UIText.Settings.Production.markedCount(markedCount, of: model.accountGroups.count))
                            .font(.caption2).foregroundStyle(.secondary)
                        Spacer()
                    }
                    // with dozens of accounts the search is essential. The real app uses a
                    // live TextField; ImageRenderer draws it opaque, so the render shows a stand-in box.
                    if PanelRenderMode.isSnapshot {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(.secondary)
                            Text(UIText.Settings.Production.search).font(.callout).foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.gray.opacity(0.4)))
                    } else {
                        TextField(UIText.Settings.Production.search, text: $query).textFieldStyle(.roundedBorder)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(filteredGroups) { group in
                            if let accountID = group.accountID {
                                SettingsToggleRow(title: group.accountDisplayName, isOn: Binding(
                                    get: { group.isProduction },
                                    set: { markProduction(accountID: accountID, name: group.accountDisplayName, $0) }))
                            }
                        }
                    }
                }
            }
        }
        .sheet(item: $activeGate) { GateSheet(request: $0) }
    }

    private var filteredGroups: [AccountGroup] {
        guard !query.isEmpty else { return model.accountGroups }
        return model.accountGroups.filter { $0.accountDisplayName.localizedCaseInsensitiveContains(query) }
    }

    private var markedCount: Int { model.accountGroups.filter { $0.isProduction }.count }

    // Marking is unprotected; unmarking opens the typed-"prd" gate before it takes effect.
    private func markProduction(accountID: String, name: String, _ isProduction: Bool) {
        if isProduction {
            model.setProduction(accountID: accountID, true)
        } else {
            let gate = Gate.requirements(for: .unmarkProduction(account: name))
            activeGate = GateRequest(gate: gate) { model.setProduction(accountID: accountID, false) }
        }
    }
}

/// General pane: Open at login (off by default) and the diagnostic log.
struct SettingsGeneralPane: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var updateChecker = UpdateChecker()

    static var appVersion: String { (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "unknown" }

    var body: some View {
        SettingsPane {
            SettingsCard(title: UIText.Settings.paneGeneral) {
                SettingsToggleRow(title: UIText.Settings.General.openAtLogin, isOn: loginItemBinding)
                Divider()
                SettingsToggleRow(title: UIText.Settings.General.saveDiagnosticLog,
                                  subtitle: UIText.Settings.General.logNote, isOn: diagnosticLogBinding)
                Button(UIText.Settings.General.openLogFolder) { openLogFolder() }
                    .buttonStyle(PanelActionStyle())
            }
            SettingsCard(title: UIText.Settings.General.personalTimeBoxTitle) {
                SettingsChoiceRow(
                    title: UIText.Settings.General.personalTimeBoxLabel,
                    subtitle: UIText.Settings.General.personalTimeBoxNote,
                    options: ActivationTimeBox.Duration.allCases.map { duration in
                        SettingsChoiceRow.Option(
                            id: duration.rawValue, label: duration.label,
                            isSelected: model.config.personalActivationTimeBox == duration,
                            select: { setPersonalTimeBox(duration) })
                    })
            }
            updateCard
            // B-review: show the version only when it is known; a bundle with no version (e.g. the
            // headless renderer) would otherwise read "credsd-app unknown", which looks broken.
            if Self.appVersion != "unknown" {
                Text(UIText.Settings.General.version(Self.appVersion))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    // the update check. The button and the launch checkbox both read ONLY the latest GitHub
    // release; nothing is ever downloaded or installed. The "Open release page" button opens the
    // release in the browser.
    @ViewBuilder private var updateCard: some View {
        SettingsCard(title: UIText.Settings.General.checkForUpdates) {
            HStack {
                Button(UIText.Settings.General.checkForUpdates) { updateChecker.check() }
                    .buttonStyle(PanelActionStyle())
                    .disabled(updateChecker.state == .checking)
                Spacer()
                if updateChecker.state == .checking {
                    Text(UIText.Settings.General.checkingForUpdates).font(.caption).foregroundStyle(.secondary)
                }
            }
            SettingsToggleRow(title: UIText.Settings.General.checkForUpdatesAtLaunch, isOn: launchCheckBinding)
            updateResult
        }
    }

    @ViewBuilder private var updateResult: some View {
        switch updateChecker.state {
        case .updateAvailable(let version, let url):
            HStack {
                Text(UIText.Settings.General.updateAvailable(version)).font(.caption).foregroundStyle(.primary)
                Spacer()
                Button(UIText.Settings.General.openReleasePage) { openURL(url) }
                    .buttonStyle(PanelActionStyle(tint: .accentColor))
            }
        case .upToDate:
            Text(UIText.Settings.General.upToDate).font(.caption).foregroundStyle(.secondary)
        case .failed:
            Text(UIText.Settings.General.updateCheckFailed).font(.caption).foregroundStyle(.secondary)
        case .idle, .checking:
            // A launch check that found an update still surfaces here even before a manual check.
            if let update = model.availableUpdate {
                HStack {
                    Text(UIText.Settings.General.updateAvailable(update.version)).font(.caption)
                    Spacer()
                    Button(UIText.Settings.General.openReleasePage) { openURL(update.url) }
                        .buttonStyle(PanelActionStyle(tint: .accentColor))
                }
            }
        }
    }

    private var launchCheckBinding: Binding<Bool> {
        Binding(get: { model.config.checkForUpdatesAtLaunch },
                set: { var c = model.config; c.checkForUpdatesAtLaunch = $0; model.update(config: c); model.note("Settings saved.") })
    }

    private func setPersonalTimeBox(_ duration: ActivationTimeBox.Duration) {
        guard model.config.personalActivationTimeBox != duration else { return }
        var c = model.config
        c.personalActivationTimeBox = duration
        model.update(config: c)
        model.note("Settings saved.")
    }

    private func openURL(_ url: URL) {
        #if canImport(AppKit)
        NSWorkspace.shared.open(url)
        #endif
    }

    private var diagnosticLogBinding: Binding<Bool> {
        Binding(get: { model.config.saveDiagnosticLog },
                set: { var c = model.config; c.saveDiagnosticLog = $0; model.update(config: c); model.note("Settings saved.") })
    }

    // Decision 9: SMAppService.mainApp, off by default; failures surface as a note, never silently.
    private var loginItemBinding: Binding<Bool> {
        Binding(get: { LoginItem.isEnabled },
                set: { enabled in LoginItem.setEnabled(enabled) { message in model.note(message, isError: true) } })
    }

    private func openLogFolder() {
        let directory = Diagnostics.defaultLogDirectory()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        #if canImport(AppKit)
        NSWorkspace.shared.open(directory)
        #endif
    }
}

/// Open-at-login via `SMAppService.mainApp`. Kept tiny and failure-reporting; never
/// throws into the UI.
enum LoginItem {
    static var isEnabled: Bool {
        #if canImport(ServiceManagement)
        if #available(macOS 13, *) { return SMAppService.mainApp.status == .enabled }
        #endif
        return false
    }

    static func setEnabled(_ enabled: Bool, onError: (String) -> Void) {
        #if canImport(ServiceManagement)
        if #available(macOS 13, *) {
            do {
                if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                onError("Could not change the login item.")
            }
        }
        #endif
    }
}

/// Add/edit the integration. First run asks only for the name, start URL and SSO region; everything
/// else has a sensible default and lives under Advanced. Validation runs before saving.
struct IntegrationEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Integration
    @State private var errors: [IntegrationValidation.FieldError] = []
    @State private var showAdvanced = false
    let isNew: Bool
    let onSave: (Integration) -> Void

    init(integration: Integration, isNew: Bool, onSave: @escaping (Integration) -> Void) {
        _draft = State(initialValue: integration)
        self.isNew = isNew
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(isNew ? "Add integration" : "Edit integration").font(.headline).padding(.bottom, 8)
            ScrollView {
                Form {
                    Section("Identity Center") {
                        TextField("Display name", text: $draft.displayName)
                        TextField("Start URL (https://…/start)", text: $draft.startURL)
                        TextField("SSO region", text: $draft.ssoRegion)
                    }
                    // the defaults are shown as placeholders and filled in on save (never
                    // from the first keystroke), so a value the user types is kept and an untouched
                    // field is completed only when they save.
                    DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                        TextField("Default region", text: $draft.defaultRegion,
                                  prompt: Text(draft.ssoRegion.isEmpty ? "filled in from the SSO region when you save" : draft.ssoRegion))
                        TextField("SSO session name (for Update account list)", text: sessionBinding,
                                  prompt: Text(sessionPlaceholder))
                        TextField("\(TierLabel.agent) credential name", text: tierBinding(\.readOnlyTier),
                                  prompt: Text(IntegrationValidation.defaultAgentCredentialName))
                        TextField("\(TierLabel.operator) credential name", text: tierBinding(\.operatorTier),
                                  prompt: Text(IntegrationValidation.defaultOperatorCredentialName))
                    }
                }
            }
            if !errors.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(errors.indices, id: \.self) { Text(errors[$0].description).font(.caption).foregroundStyle(.red) }
                }
                .padding(.vertical, 6)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Save") { save() }.keyboardShortcut(.defaultAction)
            }
            .padding(.top, 8)
        }
        .padding(16)
        .frame(width: 520, height: 460)
    }

    private var sessionBinding: Binding<String> {
        Binding(get: { draft.ssoSessionName ?? "" }, set: { draft.ssoSessionName = $0.isEmpty ? nil : $0 })
    }

    /// The sso-session default shown as a placeholder: the slug of the display name (`slug` never
    /// returns "", so there is no empty-string fallback).
    private var sessionPlaceholder: String {
        ManagedProfileGenerator.slug(accountName: draft.displayName, role: "")
    }

    private func tierBinding(_ keyPath: WritableKeyPath<Integration, CredentialTierConfig>) -> Binding<String> {
        Binding(get: { draft[keyPath: keyPath].credentialName ?? "" }, set: { draft[keyPath: keyPath].credentialName = $0.isEmpty ? nil : $0 })
    }

    private func save() {
        // fill any blank editable default (default region, sso-session, tier names) here,
        // then validate the completed draft.
        draft = IntegrationValidation.applyDefaults(draft)
        errors = IntegrationValidation.validate(draft)
        guard errors.isEmpty else { showAdvanced = true; return }
        onSave(draft)
        dismiss()
    }
}
