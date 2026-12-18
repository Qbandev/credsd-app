import SwiftUI
import CredsdAppCore

/// The per-row editor opened from a role row's ⋯ menu: rename that role's Agent
/// and Personal profiles and set their region. Changes are saved to `config.json` and applied to
/// `~/.aws/config` on the next Update account list. Presented as a sheet from `Panel.swift`.
struct RoleSettingsEditor: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let accountID: String
    let role: RoleEntry

    @State private var agentName = ""
    @State private var personalName = ""
    @State private var region = ""
    @State private var errors: [ProfileOverrideValidation.FieldError] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(UIText.ProfileEditor.title(role.roleName)).font(.headline)
            if role.readOnlyProfileName != nil {
                field(UIText.ProfileEditor.agentName, text: $agentName, placeholder: role.readOnlyProfileName ?? "")
            }
            if role.operatorProfileName != nil {
                field(UIText.ProfileEditor.personalName, text: $personalName, placeholder: role.operatorProfileName ?? "")
            }
            field(UIText.ProfileEditor.region, text: $region, placeholder: role.region ?? model.config.integration?.defaultRegion ?? "")
            if !errors.isEmpty {
                ForEach(errors.map(\.description), id: \.self) { message in
                    Text(message).font(.caption2).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(UIText.ProfileEditor.appliedNext).font(.caption2).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(UIText.Settings.cancel) { dismiss() }
                Button(UIText.Settings.save) { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 300)
        .onAppear(perform: seed)
    }

    private func field(_ label: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextField(placeholder, text: text).textFieldStyle(.roundedBorder)
        }
    }

    private func seed() {
        let agent = model.profileOverride(accountID: accountID, roleName: role.roleName, tier: .readOnly)
        let personal = model.profileOverride(accountID: accountID, roleName: role.roleName, tier: .operator)
        agentName = agent.profileName ?? ""
        personalName = personal.profileName ?? ""
        region = agent.region ?? personal.region ?? ""
    }

    private func save() {
        var collected: [ProfileOverrideValidation.FieldError] = []
        if role.readOnlyProfileName != nil {
            collected += model.saveProfileOverride(accountID: accountID, roleName: role.roleName, tier: .readOnly,
                                                    profileName: agentName, region: region)
        }
        // Stop if the Agent field failed, so one Save never writes a partial override pair.
        if collected.isEmpty, role.operatorProfileName != nil {
            collected += model.saveProfileOverride(accountID: accountID, roleName: role.roleName, tier: .operator,
                                                    profileName: personalName, region: region)
        }
        errors = collected
        if collected.isEmpty { dismiss() }
    }
}
