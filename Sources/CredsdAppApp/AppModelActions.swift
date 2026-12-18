import Foundation
import SwiftUI
import CredsdAppCore
#if canImport(AppKit)
import AppKit
#endif

/// The outcome of a background action: a message and whether it is an error (— so a failed
/// write is shown in red, not as success text).
struct BackgroundOutcome: Sendable {
    let text: String
    let isError: Bool
}

/// User-triggered actions. Both tiers always pass the single Touch-ID gate in the view before these
/// run (Personal additionally types "prd" on a production account). Sign-in happens only here, from
/// an explicit click — never automatically.
extension AppModel {
    /// Persists config and refreshes. it does NOT note "Settings saved." itself — the caller
    /// that genuinely saved a setting notes that, so action-specific messages are not overwritten.
    func update(config newConfig: AppConfig) {
        // the pending sign-out list belongs to the teardown code; a caller's copy may predate a sign-out
        // that started since, so it never overwrites the live list
        var newConfig = newConfig
        newConfig.pendingPersonalSignOut = config.pendingPersonalSignOut
        // renaming or removing the Personal credential leaves its session behind: sign it out
        let outgoing = PersonalTeardown.outgoingCredential(
            old: operatorCredentialName, new: newConfig.integration?.operatorTier.resolvedName,
            newManaged: newConfig.managedCredentials().map(\.name))
        if let outgoing, !newConfig.pendingPersonalSignOut.contains(outgoing) {
            newConfig.pendingPersonalSignOut.append(outgoing)
        }
        let changedFields = newConfig.changedFieldNames(from: config)
        config = newConfig
        do {
            try AppConfigStore.save(newConfig)
            unsavedPendingSignOut = nil
            // record which settings changed — field NAMES only, never values — so the save is
            // auditable in the Unified Log without ever publishing a setting's content.
            Diagnostics.shared.event(.config, "settings.save", fields: [
                .token("changed", changedFields.isEmpty ? "none" : changedFields.joined(separator: ",")),
            ], level: .notice)
        } catch {
            note("Could not save settings: \(error.localizedDescription)", isError: true)
            Diagnostics.shared.event(.config, "settings.save.error", "\(error)", level: .error)
        }
        Diagnostics.shared.configure(
            subsystem: Bundle.main.bundleIdentifier,
            fileLoggingEnabled: newConfig.saveDiagnosticLog
        )
        refresh()
    }

    /// Runs a background action that returns its own outcome (failures are shown in red).
    func runOnBackground(_ message: String, _ work: @escaping @Sendable () -> BackgroundOutcome?) {
        busyMessage = message
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome = work()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.busyMessage = nil
                if let outcome { self.note(outcome.text, isError: outcome.isError) }
                self.refresh()
            }
        }
    }

    var readOnlyCredentialName: String? { config.integration?.readOnlyTier.resolvedName }
    var operatorCredentialName: String? { config.integration?.operatorTier.resolvedName }
    var anyProductionMarked: Bool { !(config.integration?.productionAccountIDs.isEmpty ?? true) }

    /// The single safe `creds` path every action and the backend resolve to: the vetted locator
    /// (symlinks followed to the final target, owner/permission and parent-directory checks),
    /// with the login-shell PATH cached once per launch. Returns the resolved target to run, or
    /// nil (fail closed) when no safe `creds` is found — callers surface a clear message. This is the
    /// same resolution `CredsdAppContext` and `doctor` use, so every path agrees.
    func resolvedCredsPath() -> String? {
        ExecutableLocator.locateCreds(
            configuredPath: config.credsBinaryPath,
            loginShellPATH: LoginShellPATH.cachedOrDefault(),
            home: FileManager.default.homeDirectoryForCurrentUser.path
        )
    }

    /// The message shown when no safe `creds` is found: there is no Settings field for the creds
    /// path, so it names `credsBinaryPath` and the real `config.json` path to edit.
    func credsNotFoundMessage() -> String {
        "creds CLI not found. Set \"credsBinaryPath\" to its full path in \(AppConfigStore.defaultConfigURL().path)."
    }

    // MARK: - sign-in (streaming device code + Cancel, 300s timeout)

    /// Runs `creds login` for one credential, surfacing the device code as credsd prints it and
    /// pinning the Agent boundary digest afterwards when asked. The gate (Touch ID, plus typed "prd"
    /// for a production Personal sign-in) has already passed in the view before this is called.
    func signInCredential(credential: String,
                          pinBoundaryAfter: Bool, acceptedBoundaryChange: Bool = false) {
        // fail closed if the credential's declared identity_type contradicts its tier (the
        // Agent tier must be identity_type "agent"; Personal must not be). A mismatch means the
        // read-only assumption behind the Agent tier is not what credsd will actually serve, so do
        // NOT start a sign-in. (The map is empty when the identity_type is unknown, so an unreadable
        // credentials.toml never blocks a legitimate sign-in.)
        if let mismatch = identityTypeMismatches[credential] {
            note("Refusing to sign in: \(mismatch). Fix the credential's identity_type with credsd, then try again.", isError: true)
            return
        }
        guard let credsPath = resolvedCredsPath() else {
            note(credsNotFoundMessage(), isError: true); return
        }
        // a Personal sign-out still running would end the session this sign-in is about to create
        if credential == operatorCredentialName, personalSignOutInFlight {
            pendingActivateAfterSignIn = nil
            note(UIText.ActiveProfile.personalSignOutRunning, isError: true)
            return
        }
        lastExitTeardownAt = nil
        busyMessage = "Signing in \(credential)…"
        deviceCode = nil
        deviceCodeTracker = DeviceCodeTracker()
        loginURL = nil
        loginOutputBuffer = ""
        isSigningIn = true
        // remember which tier is signing in so only that card shows the signing-in state and
        // the single Cancel. Derived from the credential name the tiers resolve to.
        signingInTier = credential == operatorCredentialName ? .operator : .readOnly
        loginWasCanceled = false
        let login = CredsLogin(credsPath: credsPath, credential: credential)
        activeLogin = login

        // the DeviceCodeTracker consumes each streamed stderr line, keeping a verification
        // host printed before the code. The code is only published to the panel, never logged
        // (CredsLogin redacts it from the result).
        let onLine: @Sendable (String) -> Void = { [weak self] line in
            Task { @MainActor in
                guard let self else { return }
                if let display = self.deviceCodeTracker.consume(line) { self.deviceCode = display }
                // the default sign-in prints "Open this URL in a browser…" then the URL (a `--remote`
                // credential prints a device code instead). Detect it across the two-line prompt, open
                // it once through NSWorkspace (no argv, unlike an `open` child) when it is an AWS https
                // URL, and keep it for a Copy button. It is never passed to another process or logged
                // (the result's stderr is redacted by CredsLogin).
                self.loginOutputBuffer += line + "\n"
                // only while the sign-in is live: a line queued before Cancel must not reopen the browser
                if self.isSigningIn, self.loginURL == nil,
                   let url = DeviceCodePrompt.loginURL(inOutput: self.loginOutputBuffer) {
                    self.loginURL = url
                    #if canImport(AppKit)
                    if let openable = DeviceCodePrompt.openableLoginURL(url) { NSWorkspace.shared.open(openable) }
                    #endif
                }
            }
        }

        login.run(onLine: onLine) { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                self.activeLogin = nil
                self.isSigningIn = false
                self.signingInTier = nil
                self.deviceCode = nil
                self.loginURL = nil
                self.loginOutputBuffer = ""
                self.busyMessage = nil
                // the tier that just finished signing in, used to match a pending
                // sign-in-then-activate intent to the right credential.
                let signedInTier: CredentialTier = credential == self.operatorCredentialName ? .operator : .readOnly
                if self.loginWasCanceled {
                    self.loginWasCanceled = false
                    // A canceled sign-in must leave nothing active: drop any pending activation.
                    self.pendingActivateAfterSignIn = nil
                    self.note("Sign-in canceled.")
                    self.refresh(); return
                }
                switch result {
                case .success(let commandResult) where commandResult.succeeded:
                    self.note("\(credential) signed in.")
                    // a deliberate fresh sign-in supersedes any unconfirmed earlier sign-out of this
                    // credential, and the previous session's time limit: the refresh starts a new one.
                    if signedInTier == .operator {
                        self.confirmPersonalSignedOut([credential])
                        self.clearPersonalTimeBox()
                    }
                    if pinBoundaryAfter { self.pinAgentBoundary(credential: credential, acceptedChange: acceptedBoundaryChange) }
                    self.refresh()
                    // the tier that just signed in has no profiles yet (a new user, or a tier added later):
                    // signing in is what discovery was waiting for, so look for them now, once per
                    // credential per launch. It only reads credsd; nothing is written until Apply.
                    if self.config.integration != nil, self.reviewPhase == nil, !self.tierHasProfiles(signedInTier),
                       self.autoFoundAccountsFor.insert(credential).inserted {
                        self.startAccountListUpdate()
                    }
                    // if this sign-in was started to activate a row, activate it now.
                    if let intent = self.pendingActivateAfterSignIn, intent.tier == signedInTier {
                        self.pendingActivateAfterSignIn = nil
                        self.beginActivation(profileName: intent.profileName, tier: intent.tier,
                                             accountID: intent.accountID, roleName: intent.roleName,
                                             region: intent.region)
                    }
                case .success(let commandResult):
                    // Mask account ids before surfacing (the device code is already redacted).
                    let detail = commandResult.sanitizedCombined.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.pendingActivateAfterSignIn = nil
                    self.note("Sign-in failed for \(credential) (exit \(commandResult.exitCode)). \(detail)", isError: true)
                    self.refresh()
                case .failure(let error):
                    self.pendingActivateAfterSignIn = nil
                    self.note("Sign-in failed for \(credential): \(error)", isError: true)
                    self.refresh()
                }
            }
        }
    }

    /// Cancels a running sign-in (the panel's Cancel button terminates the `creds login` child).
    /// `activeLogin` is NOT cleared here — the completion clears it, so the `CredsLogin` (and
    /// its `Process`) stay alive until the child is reaped and the terminationHandler fires.
    func cancelLogin() {
        loginWasCanceled = true
        activeLogin?.cancel()
        isSigningIn = false
        signingInTier = nil
        deviceCode = nil
        loginURL = nil
    }

    /// Pins the Agent credential's current boundary digest after a Touch-ID-gated sign-in, so the
    /// Agent row turns amber if the boundary later changes. The boundary never gates anything.
    /// pin only when there is no pin yet, or when the user accepted a changed boundary in the
    /// gate (`acceptedChange`). A changed boundary is NOT re-pinned silently, so the amber "changed"
    /// state does not self-clear.
    private func pinAgentBoundary(credential: String, acceptedChange: Bool) {
        guard let credsPath = resolvedCredsPath() else { return }
        Task.detached(priority: .utility) { [weak self] in
            let backend = CredsdBackend(runner: SystemCommandRunner(), credsPath: credsPath)
            let liveDigest = backend.boundaryDigest(credential: credential)
            await MainActor.run { [weak self] in
                guard let self, var integration = self.config.integration else { return }
                guard BoundaryIndicator.shouldPin(liveDigest: liveDigest,
                                                  pinned: integration.agentBoundaryDigest,
                                                  acceptedChange: acceptedChange),
                      let digest = liveDigest else { return }
                integration.agentBoundaryDigest = digest
                var updated = self.config
                updated.integration = integration
                self.update(config: updated)
            }
        }
    }

    // MARK: - per-role Agent / Personal

    /// 'Agent' signs in the read-only credential (Touch ID only, gated in the view).
    /// `acceptBoundaryChange` is passed by the caller: the explicit Agent sign-in passes it from the
    /// gate the user confirmed, while the activate-to-sign-in path passes false so clicking a row
    /// to activate never silently re-pins a changed boundary.
    func activateAgent(acceptBoundaryChange: Bool) {
        guard let credential = readOnlyCredentialName else {
            note("No Agent credential is configured. Add one in Settings.", isError: true); return
        }
        signInCredential(credential: credential,
                         pinBoundaryAfter: true, acceptedBoundaryChange: acceptBoundaryChange)
    }

    /// 'Personal' signs in the operator credential (the view already passed the gate).
    func activatePersonal() {
        guard let credential = operatorCredentialName else {
            note("No Personal credential is configured. Add one in Settings.", isError: true); return
        }
        signInCredential(credential: credential, pinBoundaryAfter: false)
    }

    // MARK: - Activate all / Sign out (one Touch ID per batch, gated in the view)

    func activateAllAgent() {
        guard let credential = readOnlyCredentialName else {
            note("No Agent credential is configured. Add one in Settings.", isError: true); return
        }
        signInCredential(credential: credential,
                         pinBoundaryAfter: true, acceptedBoundaryChange: agentBoundaryStatus == .changed)
    }

    func activateAllPersonal() {
        guard let credential = operatorCredentialName else {
            note("No Personal credential is configured. Add one in Settings.", isError: true); return
        }
        signInCredential(credential: credential, pinBoundaryAfter: false)
    }

    func signOutAgent() {
        guard let credential = readOnlyCredentialName else { return }
        logoutCredential(credential: credential, success: "\(TierLabel.agent) signed out.", failure: "Sign-out failed for \(credential)")
    }

    func signOutPersonal() {
        guard let credential = operatorCredentialName else { return }
        logoutCredential(credential: credential, success: "\(TierLabel.operator) signed out.", failure: "Sign-out failed for \(credential)")
    }

    private func logoutCredential(credential: String, success: String, failure: String) {
        busyMessage = "Signing out \(credential)…"
        Task.detached(priority: .userInitiated) { [weak self] in
            let text: String
            let severity: AppModel.MessageSeverity
            switch CredsdClient.live().signOut(credential: credential) {
            case .signedOut:
                text = success; severity = .info
            case .signedOutLocalOnly(let reason):
                // credsd deleted the local session but the IAM Identity Center logout failed. The
                // credential IS signed out locally, so this is amber, not red.
                text = "\(success) The IAM Identity Center sign-out did not complete. \(reason)"
                severity = .warning
            case .failed(let reason):
                // daemon unreachable, drift, lock timeout: no answer that the session is gone, so
                // it is a failure and the session may still be live.
                text = "\(failure). \(reason)"; severity = .error
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.busyMessage = nil
                self.note(text, severity: severity)
                self.refresh()
            }
        }
    }

    // MARK: - clipboard

    func copyExportLine(for profileName: String) {
        copyValidated(profileName, make: ShellIntegration.exportLine(for:))
    }

    func copyProfileFlag(for profileName: String) {
        copyValidated(profileName, make: ShellIntegration.profileFlag(for:))
    }

    private func copyValidated(_ profileName: String, make: (String) throws -> String) {
        do {
            let line = try make(profileName)
            copyToClipboard(line, note: "Copied: \(line)")
        } catch {
            note("Invalid profile name; nothing copied.", isError: true)
        }
    }

    func copyToClipboard(_ text: String, note message: String) {
        #if canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
        note(message)
    }

    // MARK: - production marking

    /// Marks an account production by its id (never shown). Marking is unprotected; UNMARKING is
    /// gated by a typed "prd" in the view, so this setter trusts its caller.
    func setProduction(accountID: String, _ isProduction: Bool) {
        guard var integration = config.integration else { return }
        integration.productionAccountIDs.removeAll { $0 == accountID }
        if isProduction { integration.productionAccountIDs.append(accountID) }
        var updated = config
        updated.integration = integration
        update(config: updated)
        note("Settings saved.")
    }

    func isProduction(accountID: String?) -> Bool {
        config.integration?.isProduction(accountID: accountID) ?? false
    }

    // MARK: - per-row profile override

    /// The stored override for one tier of a role, so the editor can pre-fill its fields.
    func profileOverride(accountID: String, roleName: String, tier: CredentialTier) -> ProfileOverride {
        guard let integration = config.integration else { return ProfileOverride() }
        return integration.profileOverrides[Integration.profileOverrideKey(accountID: accountID, roleName: roleName, tier: tier)] ?? ProfileOverride()
    }

    /// Every managed profile name currently shown, so a rename can be checked for collisions. Used by
    /// the editor to exclude the row's own names before validating.
    func allManagedProfileNames() -> Set<String> {
        var names = Set<String>()
        for group in accountGroups {
            for role in group.roles {
                if let name = role.readOnlyProfileName { names.insert(name) }
                if let name = role.operatorProfileName { names.insert(name) }
            }
        }
        return names
    }

    /// Validate and store one tier's override (profile name + region). Blank fields clear the
    /// override (back to the generated default). On a validation error nothing is stored. The
    /// `[profile …]` lines are rewritten on the next Refresh roles, so a success notes that.
    @discardableResult
    func saveProfileOverride(accountID: String, roleName: String, tier: CredentialTier,
                             profileName: String, region: String) -> [ProfileOverrideValidation.FieldError] {
        guard var integration = config.integration else { return [] }
        let key = Integration.profileOverrideKey(accountID: accountID, roleName: roleName, tier: tier)
        // Exclude this row's own current name so renaming to a sanitized form of itself is not a collision.
        var others = allManagedProfileNames()
        if let current = integration.profileOverrides[key]?.profileName { others.remove(current) }
        let errors = ProfileOverrideValidation.validate(profileName: profileName, region: region, otherProfileNames: others)
        guard errors.isEmpty else { return errors }
        let override = ProfileOverride(
            profileName: profileName.trimmingCharacters(in: .whitespaces).isEmpty ? nil : profileName.trimmingCharacters(in: .whitespaces),
            region: region.trimmingCharacters(in: .whitespaces).isEmpty ? nil : region.trimmingCharacters(in: .whitespaces))
        if override.isEmpty { integration.profileOverrides[key] = nil } else { integration.profileOverrides[key] = override }
        var updated = config
        updated.integration = integration
        update(config: updated)
        note("Profile settings saved. Run Update account list to apply them to ~/.aws/config.")
        return []
    }

    /// Persists an integration. The single path both the Settings Add/Edit form and the first-run
    /// wizard save through (DRY), so they behave identically.
    func applyIntegration(_ saved: Integration) {
        var updated = config
        updated.integration = saved
        update(config: updated)
        note("Settings saved.") // the saving caller notes, not update(config:).
    }

    /// finish the first-run wizard. Build the integration from the collected entries (filling
    /// the same editable defaults the Add form uses), persist it, and kick off the first Refresh roles.
    /// Returns any validation errors (the wizard already gates Next, so this is belt-and-suspenders);
    /// on an error it changes nothing.
    @discardableResult
    func completeSetup(from state: SetupWizardState) -> [IntegrationValidation.FieldError] {
        var draft = IntegrationValidation.blankDraft()
        draft.displayName = state.displayName
        draft.defaultRegion = state.defaultRegion
        if !state.agentCredentialName.isEmpty {
            draft.readOnlyTier = CredentialTierConfig(credentialName: state.agentCredentialName)
        }
        if !state.personalCredentialName.isEmpty {
            draft.operatorTier = CredentialTierConfig(credentialName: state.personalCredentialName)
        }
        draft = IntegrationValidation.applyDefaults(draft)
        let errors = IntegrationValidation.validate(draft)
        guard errors.isEmpty else { return errors }
        applyIntegration(draft)
        // Start discovery directly when a tier is already signed in: clicking "Save and Update account
        // list" IS the consent, exactly like the panel's Update account list, which also calls
        // `runRoleRefresh` directly. The view opens the review window to show progress. With no
        // session there is nothing to list, so the user lands on the empty panel, whose Sign in
        // buttons start the discovery themselves once the sign-in completes. The check reads the
        // `creds list` sessions by the draft's credential names, because `readOnlySignedIn` and
        // `operatorSignedIn` are false until an integration exists.
        let tierNames = [draft.readOnlyTier.resolvedName, draft.operatorTier.resolvedName].compactMap { $0 }
        if tierNames.contains(where: { sessionStatuses[$0]?.isSignedIn ?? false }) { runRoleRefresh(integration: draft) }
        return []
    }

    // MARK: - role refresh

    /// Update account list from somewhere with no SwiftUI `openWindow` of its own (a finished
    /// sign-in, Settings): starts the discovery and opens the review window. Does nothing while a
    /// review is already on screen.
    func startAccountListUpdate() {
        guard let integration = config.integration, reviewPhase == nil else { return }
        runRoleRefresh(integration: integration)
        openWindowByID?(StandaloneReviewWindow.identifier)
    }

    private func tierHasProfiles(_ tier: CredentialTier) -> Bool {
        accountGroups.contains { $0.roles.contains { (tier == .readOnly ? $0.readOnlyProfileName : $0.operatorProfileName) != nil } }
    }

    func runRoleRefresh(integration: Integration) {
        // reset the cancel flag and show live progress so the user can stop a long discovery
        // (47 accounts). Discovery only reads the credsd socket, so a cancel leaves nothing to clean up.
        discoveryCancel.reset()
        isCancellingDiscovery = false
        lastWriteAddedCount = nil
        rolesDiscoveryProgress = DiscoveryProgress(done: 0, total: 0)
        Diagnostics.shared.event(.roleRefresh, "refresh.start", level: .notice)
        let cancelFlag = discoveryCancel
        let control = DiscoveryControl(
            onProgress: { completed, total in
                Task { @MainActor [weak self] in self?.rolesDiscoveryProgress = DiscoveryProgress(done: completed, total: total) }
            },
            isCancelled: { cancelFlag.isCancelled })
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let credsPath = (try? CredsdAppContext.live())?.credsPath else {
                await MainActor.run { [weak self] in
                    self?.endDiscovery()
                    if let self { self.note(self.credsNotFoundMessage(), isError: true) }
                }
                return
            }
            let coordinator = RoleRefreshCoordinator(discovery: CredsdSocketDiscovery(), credsGetPath: credsPath,
                                                     configURL: AWSConfigFile.configURL())
            do {
                let preview = try coordinator.prepare(integration: integration, control: control)
                Diagnostics.shared.event(.roleRefresh, "refresh.result", fields: [
                    .count("accounts", preview.accounts.count),
                ], level: .notice)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.endDiscovery()
                    // remember account names after every successful discovery, not only on write.
                    self.rememberAccountNames(preview.accounts, integrationID: integration.id)
                    // Stamp when the roles were last read, so the panel can show "Last refreshed …".
                    self.recordRoleRefreshCompleted()
                    self.roleRefreshPreview = preview
                    Diagnostics.shared.event(.roleRefresh, "review.shown", fields: [
                        .count("new", preview.reviewSummary.newCount),
                        .count("configured", preview.reviewSummary.alreadyConfiguredCount),
                    ], level: .notice)
                }
            } catch DiscoveryError.cancelled {
                // User cancel is not an error: discovery only read the socket, so nothing was written.
                Diagnostics.shared.event(.roleRefresh, "review.cancel", level: .notice)
                await MainActor.run { [weak self] in
                    self?.endDiscovery()
                    self?.note("Update account list cancelled. No changes were written.")
                }
            } catch let error as DiscoveryError {
                // nothing signed in is an expected state, not a failure: say what to do.
                Diagnostics.shared.event(.roleRefresh, "refresh.signin.required", level: .notice)
                await MainActor.run { [weak self] in
                    self?.endDiscovery()
                    self?.note("\(error)", severity: .warning)
                }
            } catch {
                // socket errors mask account ids in their description.
                Diagnostics.shared.event(.roleRefresh, "refresh.error", "\(error)", level: .error)
                await MainActor.run { [weak self] in
                    self?.endDiscovery()
                    self?.note("Update account list failed: \(error)", isError: true)
                }
            }
        }
    }

    /// Cancels an in-flight discovery. The detached task observes the flag, stops issuing role reads,
    /// and throws `DiscoveryError.cancelled`.
    func cancelDiscovery() {
        guard isDiscoveringRoles, !isCancellingDiscovery else { return }
        discoveryCancel.cancel()
        isCancellingDiscovery = true
    }

    /// Clears the discovery busy/progress state. One place, so every exit path (success, cancel,
    /// error, missing tool) leaves the UI consistent.
    @MainActor
    private func endDiscovery() {
        busyMessage = nil
        rolesDiscoveryProgress = nil
        isCancellingDiscovery = false
    }

    /// Applies the previewed update. `keepingNewProfiles` (review checkboxes) limits the write to
    /// the ticked NEW profile names; nil writes every new profile. `removingStale` is the set
    /// of no-longer-discovered profiles the user explicitly chose to delete; by default none are
    /// removed, so stale profiles are kept.
    func applyRoleRefresh(keepingNewProfiles keep: Set<String>? = nil, removingStale remove: Set<String> = []) {
        guard let preview = roleRefreshPreview, let integrationID = config.integration?.id else { return }
        let accounts = preview.accounts
        let addedCount = keep?.count ?? preview.reviewSummary.newCount
        // the engine keeps every `[profile X]` whose name is in the keep set and drops the rest.
        // ReviewSelection.profilesToKeep encodes the rule (tested in Core): nil keeps the whole
        // rebuilt block when nothing was unticked or removed; otherwise the ticked new profiles plus
        // every stale profile NOT ticked for removal, so an untick never deletes a stale profile.
        let allNew = Set(preview.reviewSummary.newProfiles.map(\.name))
        // already-managed profiles (re-rendered, still discovered) are always kept, so unticking
        // a new profile never deletes a profile the user already had in the block.
        let alreadyManaged = Set(preview.reviewSummary.alreadyManaged.map(\.name))
        let keepNames = ReviewSelection.profilesToKeep(
            allNew: allNew, selectedNew: keep ?? allNew, alreadyManaged: alreadyManaged,
            removableStale: Set(preview.removedProfileNames), removing: remove)
        Diagnostics.shared.event(.roleRefresh, "review.apply", fields: [
            .count("new", addedCount),
        ], level: .notice)
        busyMessage = "Updating ~/.aws/config…"
        isWritingConfig = true
        roleRefreshPreview = nil
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let credsPath = (try? CredsdAppContext.live())?.credsPath else {
                await MainActor.run { [weak self] in
                    self?.busyMessage = nil
                    if let self { self.note(self.credsNotFoundMessage(), isError: true) }
                }
                return
            }
            let coordinator = RoleRefreshCoordinator(discovery: CredsdSocketDiscovery(), credsGetPath: credsPath,
                                                     configURL: AWSConfigFile.configURL())
            do {
                let outcome = try coordinator.apply(preview, keepingManagedProfileNames: keepNames, integrationID: integrationID)
                await self?.finishRoleRefresh(integrationID: integrationID, accounts: accounts, added: addedCount,
                                       message: "Updated ~/.aws/config." + (outcome.backupPath.map { " Backup: \($0)." } ?? ""))
            } catch {
                await MainActor.run { [weak self] in
                    self?.busyMessage = nil
                    self?.isWritingConfig = false
                    self?.note("Write failed: \(error)", isError: true)
                    self?.refresh()
                }
            }
        }
    }

    /// Remembers each account's display name (keyed by account id, never shown) and persists it.
    @MainActor
    private func rememberAccountNames(_ accounts: [DiscoveredAccount], integrationID: String) {
        guard var integration = config.integration, integration.id == integrationID else { return }
        var changed = false
        for account in accounts where !account.accountName.isEmpty {
            // when an account id is seen for the FIRST time and its name looks like production
            // ("prod"/"prd"), start it marked so the typed-`prd` gate applies by default. Only on
            // first sight — re-discovery never re-marks an account the user unmarked in Settings.
            let firstSeen = integration.accountNames[account.accountID] == nil
            if firstSeen, ProductionNameHeuristic.looksLikeProduction(accountName: account.accountName),
               !integration.productionAccountIDs.contains(account.accountID) {
                integration.productionAccountIDs.append(account.accountID)
                changed = true
            }
            if integration.accountNames[account.accountID] != account.accountName {
                integration.accountNames[account.accountID] = account.accountName
                changed = true
            }
        }
        guard changed else { return }
        var updated = config
        updated.integration = integration
        update(config: updated)
    }

    @MainActor
    private func finishRoleRefresh(integrationID: String, accounts: [DiscoveredAccount], added: Int, message: String) {
        busyMessage = nil
        isWritingConfig = false
        lastWriteAddedCount = added
        rememberAccountNames(accounts, integrationID: integrationID)
        note(message)
        refresh()
        // A Refresh roles may have changed the shell environment's relevance; re-run the one shell
        // probe (override detection) so the Active header's warning reflects the current shell.
        probeShellProfileOverrideIfNeeded(force: true)
    }

    /// Records the time of a successful role refresh (a portal read) and persists it, so the panel
    /// shows how fresh the listed accounts and roles are. Role refresh is manual and on-demand.
    @MainActor
    private func recordRoleRefreshCompleted(now: Date = Date()) {
        var updated = config
        updated.lastRoleRefreshAt = now
        update(config: updated)
    }

    // MARK: - remove integration + managed blocks (M-E: one Remove action with a preview)

    /// A preview of removing the integration's managed blocks from ~/.aws/config. Always returned,
    /// even when there are no blocks to delete (then `hasBlocks` is false and the sheet says so), so
    /// there is a SINGLE Remove flow rather than two destructive choices.
    func managedBlockRemovalPreview(for integration: Integration) -> ManagedBlockRemovalPreview {
        let configURL = AWSConfigFile.configURL()
        let originalData = (try? Data(contentsOf: configURL)) ?? Data()
        // The removal logic (UTF-8 decode, own block, masked diff, hasBlocks,
        // refusal) lives in Core's RemovalPlan so it is tested there; the view only renders this.
        let plan = RemovalPlan.make(configData: originalData, integration: integration, label: configURL.lastPathComponent)
        // a non-UTF-8 config is refused — nothing is written and the integration is NOT
        // dropped. Surface the reason and return a refused preview the apply path will not act on.
        if let refusedReason = plan.refusedReason {
            note(refusedReason, isError: true)
            return ManagedBlockRemovalPreview(
                integrationID: integration.id, integrationName: integration.displayName,
                maskedDiff: "", newConfig: "", configURL: configURL,
                configHash: AWSConfigFile.contentHash(of: originalData), hasBlocks: false, refused: true)
        }
        return ManagedBlockRemovalPreview(
            integrationID: integration.id, integrationName: integration.displayName,
            maskedDiff: plan.maskedDiff, newConfig: plan.newConfig, configURL: configURL,
            configHash: AWSConfigFile.contentHash(of: originalData), hasBlocks: plan.hasBlocks)
    }

    /// Deletes the integration's managed blocks (if any) and then drops the integration from
    /// config.json. Aborts the write if ~/.aws/config changed since the preview (TOCTOU guard).
    func applyManagedBlockRemoval(_ preview: ManagedBlockRemovalPreview) {
        // a refused preview (e.g. non-UTF-8 config) changes nothing — not the file, not the
        // stored integration.
        guard !preview.refused else {
            note("Nothing was removed. Fix ~/.aws/config first.", isError: true)
            return
        }
        guard preview.hasBlocks else {
            var updatedConfig = config
            updatedConfig.integration = nil
            note("Removed \(preview.integrationName). No ~/.aws/config blocks to delete.")
            update(config: updatedConfig)
            return
        }
        busyMessage = "Removing \(preview.integrationName)…"
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let outcome = try AWSConfigFile.safeWrite(
                    newContents: preview.newConfig, to: preview.configURL, expectedHash: preview.configHash)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.busyMessage = nil
                    var updatedConfig = self.config
                    updatedConfig.integration = nil
                    self.note("Removed \(preview.integrationName) and its ~/.aws/config blocks." + (outcome.backupPath.map { " Backup: \($0)." } ?? ""))
                    self.update(config: updatedConfig)
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.busyMessage = nil
                    self?.note("Could not remove managed blocks: \(error)", isError: true)
                    self?.refresh()
                }
            }
        }
    }
}

/// A preview of removing an integration's managed blocks from ~/.aws/config.
struct ManagedBlockRemovalPreview: Identifiable, Equatable {
    let integrationID: String
    let integrationName: String
    let maskedDiff: String
    let newConfig: String
    let configURL: URL
    let configHash: String
    /// Whether there is actually a managed block to delete. False → the integration is dropped with
    /// no write.
    let hasBlocks: Bool
    /// true when Remove refused (e.g. a non-UTF-8 config). The apply path must change nothing.
    var refused: Bool = false
    var id: String { integrationID }
}
