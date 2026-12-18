import Foundation
import CredsdAppCore

/// click-to-activate: credsd-app owns `~/.aws/config` `[default]`, so a single
/// click chooses the active profile that new terminals use, and deactivating leaves nothing
/// connected. Every text transform lives in Core's `ActiveDefault`; this layer only reads the file,
/// calls one transform, and writes through `AWSConfigFile.safeWrite` (backup + diff + atomic). The
/// one-time takeover of the user's own `[default]` is confirmed first in a sheet that shows the diff.
extension AppModel {

    // MARK: Active-profile state

    /// Whether `profileName` is the profile credsd-app currently has active as `[default]`.
    func isActiveProfile(_ profileName: String) -> Bool { activeProfileName == profileName }

    /// True while credsd-app owns `[default]` with a profile active (something connected).
    var hasActiveProfile: Bool { activeProfileName != nil }

    /// Whether credsd-app manages `[default]` at all (takeover done), so Settings can offer
    /// "Give [default] back". Read from the persisted takeover record.
    var credsdManagesDefault: Bool { config.defaultTakeover != nil }

    /// (tier, account name, role name) for an active profile name, located in the known account
    /// groups, or nil when the active profile is not among the listed accounts (e.g. before the
    /// first refresh).
    func activeProfileInfo(for profileName: String) -> (tier: CredentialTier, account: String, role: String)? {
        for group in accountGroups {
            for role in group.roles {
                if role.agentProfileName == profileName { return (.agent, group.accountDisplayName, role.roleName) }
                if role.operatorProfileName == profileName { return (.operator, group.accountDisplayName, role.roleName) }
            }
        }
        return nil
    }

    /// The header line: `Active: <role> on <account> (Agent|Personal)` when a profile is active, or
    /// the plain "Nothing is active…" line otherwise. Account is a display name, never a 12-digit id.
    var activeProfileHeaderLine: String {
        guard let name = activeProfileName else { return UIText.ActiveProfile.nothingActive }
        guard let info = activeProfileInfo(for: name) else {
            return UIText.ActiveProfile.headerUnknown(name)
        }
        let tierLabel = info.tier == .agent ? TierLabel.agent : TierLabel.operator
        return UIText.ActiveProfile.header(role: info.role, account: info.account, tier: tierLabel)
    }

    /// the remaining-time text for the signed-in Personal session (e.g. "59m left"), shown on the
    /// Personal card. nil when no Personal session is time-boxed.
    var personalActivationRemainingLine: String? {
        guard let expiry = personalActivationExpiry else { return nil }
        return ActivationTimeBox.remainingDescription(expiry: expiry)
    }

    // MARK: Activate

    /// Entry point for a row click. Refuses when `~/.aws/credentials` has a static-key `[default]`
    /// (it would shadow the one credsd-app manages), then runs the single gate — Agent is one click,
    /// Personal needs Touch ID, production Personal also needs typed prd. Only a discovered profile
    /// (account id + role known) can be activated.
    func requestActivate(profileName: String, tier: CredentialTier, accountID: String?, roleName: String,
                         region: String?, accountName: String, isProduction: Bool,
                         onGate: (GateRequest) -> Void) {
        guard accountID != nil else {
            note("Only a discovered profile can be activated.", isError: true)
            return
        }
        // Read ~/.aws/credentials at the location the user's shell resolves (honouring
        // AWS_SHARED_CREDENTIALS_FILE), not the app's own environment, so the shadowing check matches
        // what a new terminal would actually load.
        let credentialsEnvironment = shellAwsEnvironment ?? ProcessInfo.processInfo.environment
        let credentialsURL = AWSConfigFile.credentialsURL(environment: credentialsEnvironment)
        let credentialsText = (try? AWSConfigFile.decodeText((try? Data(contentsOf: credentialsURL)) ?? Data())) ?? ""
        if ActiveDefault.credentialsFileBlocksActivation(credentialsText: credentialsText) {
            note(UIText.ActiveProfile.credentialsDefaultBlocks, isError: true)
            return
        }
        // a row click must never silently accept a changed Agent boundary — that is only ever
        // accepted through the explicit Agent sign-in. Refuse Agent activation while the boundary is
        // in the changed state so the user reviews it in Settings first.
        if tier == .agent, agentBoundaryStatus == .changed {
            note(UIText.ActiveProfile.agentBoundaryChangedBlocksActivation, isError: true)
            return
        }
        // treat an unknown status as signed-in (don't force a sign-in on a transient or
        // daemon-unreachable read), matching the auto-deactivate rule.
        let status = tier == .agent ? agentStatus : operatorStatus
        let needsSignIn = !(status.isSignedIn || status == .unknown)

        if needsSignIn {
            // activating while signed out signs the tier in first, so it must pass the normal
            // per-tier SIGN-IN gate (Touch ID) — not the one-click activate-default gate. For Agent it
            // must NOT auto-accept or re-pin a changed boundary: that is only ever accepted through the
            // explicit Agent sign-in, never as a side effect of clicking a row to activate.
            let signInAction: PrivilegedAction = tier == .agent
                ? .agentSignIn(target: "\(accountName) / \(roleName)",
                               boundaryChanged: agentBoundaryStatus == .changed)
                : .operatorSignIn(account: accountName, role: roleName, isProduction: isProduction)
            let perform: () -> Void = { [weak self] in
                guard let self else { return }
                let intent = ActivationIntent(profileName: profileName, tier: tier, region: region)
                if tier == .agent { self.activateAgent(acceptBoundaryChange: false, activateAfter: intent) }
                else { self.activatePersonal(activateAfter: intent) }
            }
            // the per-tier sign-in gate's own text speaks only of signing in, but this click will
            // also make the profile the default for new terminals — append that so consent is honest.
            let signInGate = Gate.requirements(for: signInAction)
            let activateGate = PrivilegedActionGate(
                title: signInGate.title,
                warning: signInGate.warning + " " + UIText.ActiveProfile.signInThenActivateNote(accountName, roleName),
                typedConfirmationWord: signInGate.typedConfirmationWord,
                requiresTouchID: signInGate.requiresTouchID)
            onGate(GateRequest(gate: activateGate, perform: perform))
            return
        }

        // Already signed in: the activation itself is governed by the activate-default gate — Agent is
        // one click (no Touch ID, no typed word), Personal needs Touch ID (plus prd on production).
        let gate = Gate.requirements(for: .activateDefault(
            tier: tier, account: accountName, role: roleName, isProduction: isProduction))
        let perform: () -> Void = { [weak self] in
            self?.beginActivation(profileName: profileName, tier: tier, region: region)
        }
        if gate.requiresTouchID || gate.requiresTypedWord {
            onGate(GateRequest(gate: gate, perform: perform))
        } else {
            perform()
        }
    }

    /// derive the tier from the credential_process's own `--credential` value, so activation
    /// trusts the command actually written into the profile — not the clicked row. Returns nil (and
    /// the caller refuses) when the value is not the canonical form, or when its credential matches
    /// neither configured tier, or matches a DIFFERENT tier than the row claimed.
    private func tierFromCredentialProcess(_ value: String, expected: CredentialTier) -> CredentialTier? {
        guard let parsed = try? CredentialProcessLine.parseCanonical(value) else { return nil }
        // only activate a credential_process whose binary is the SAME creds credsd-app resolved,
        // after following symlinks — a profile must never point activation at an arbitrary program.
        guard let resolvedCreds = resolvedCredsPath(),
              URL(fileURLWithPath: parsed.credsPath).resolvingSymlinksInPath().path
                == URL(fileURLWithPath: resolvedCreds).resolvingSymlinksInPath().path else {
            return nil
        }
        let derived: CredentialTier?
        if parsed.credential == agentCredentialName { derived = .agent }
        else if parsed.credential == operatorCredentialName { derived = .operator }
        else { derived = nil }
        guard let derived, derived == expected else { return nil }
        return derived
    }

    /// After the gate passes: activate immediately when credsd-app already owns `[default]`, or ask
    /// the user to confirm the one-time takeover (showing the exact diff) when it does not yet.
    func beginActivation(profileName: String, tier: CredentialTier, region: String?) {
        guard let read = readConfig() else { return }
        if ActiveDefault.isOwned(configText: read.text) {
            performActivation(profileName: profileName, tier: tier, region: region, baseConfigText: read.text,
                              takeover: config.defaultTakeover ?? DefaultTakeover(originalDefaultSection: ""),
                              expectedHash: read.hash)
            return
        }
        switch ActiveDefault.takeoverPlan(configText: read.text) {
        case .success(let plan):
            pendingActivation = PendingActivation(profileName: profileName, tier: tier,
                                                  region: region, takeoverDiff: plan.diff,
                                                  profilesSourcingDefault: plan.profilesSourcingDefault)
        case .failure:
            // Already owned (raced with another write): activate on the current text.
            performActivation(profileName: profileName, tier: tier, region: region, baseConfigText: read.text,
                              takeover: config.defaultTakeover ?? DefaultTakeover(originalDefaultSection: ""),
                              expectedHash: read.hash)
        }
    }

    /// Confirms the one-time takeover from the sheet, then activates the pending profile in a single
    /// write: move the user's `[default]` into the managed block and set the active profile on top.
    func confirmTakeoverAndActivate() {
        guard let pending = pendingActivation else { return }
        pendingActivation = nil
        guard let read = readConfig() else { return }
        switch ActiveDefault.takeoverPlan(configText: read.text) {
        case .success(let plan):
            // Copy the profile's own credential_process verbatim from the config being edited; the
            // plan preserves every other section, so the profile section is still present in it.
            guard let value = AWSConfigParser.credentialProcessValue(forProfile: pending.profileName,
                                                                     in: plan.newConfigText) else {
                note(UIText.ActiveProfile.noCredentialProcess(pending.profileName), isError: true)
                return
            }
            guard let derivedTier = tierFromCredentialProcess(value, expected: pending.tier) else {
                note(UIText.ActiveProfile.activationFailed(pending.profileName,
                     reason: "its credential_process does not match the \(pending.tier.displayName) credential"), isError: true)
                return
            }
            do {
                let activated = try ActiveDefault.activate(configText: plan.newConfigText,
                                                           profileName: pending.profileName,
                                                           credentialProcessValue: value, region: pending.region,
                                                           takeover: plan.takeover, tier: derivedTier)
                var persisted = config
                persisted.defaultTakeover = plan.takeover
                writeConfig(activated, expectedHash: read.hash, persist: persisted,
                            successNote: UIText.ActiveProfile.activated(pending.profileName))
            } catch {
                note(UIText.ActiveProfile.activationFailed(pending.profileName, reason: "\(error)"), isError: true)
            }
        case .failure:
            performActivation(profileName: pending.profileName, tier: pending.tier,
                              region: pending.region, baseConfigText: read.text,
                              takeover: config.defaultTakeover ?? DefaultTakeover(originalDefaultSection: ""),
                              expectedHash: read.hash)
        }
    }

    /// Cancels a pending takeover without changing anything.
    func cancelTakeover() { pendingActivation = nil }

    private func performActivation(profileName: String, tier: CredentialTier,
                                   region: String?, baseConfigText: String, takeover: DefaultTakeover,
                                   expectedHash: String) {
        // Reuse the profile's own credential_process exactly as written in ~/.aws/config, rather than
        // rebuilding it: that keeps the real creds path and arguments and can never emit a bare line.
        guard let value = AWSConfigParser.credentialProcessValue(forProfile: profileName, in: baseConfigText) else {
            note(UIText.ActiveProfile.noCredentialProcess(profileName), isError: true)
            return
        }
        guard let derivedTier = tierFromCredentialProcess(value, expected: tier) else {
            note(UIText.ActiveProfile.activationFailed(profileName,
                 reason: "its credential_process does not match the \(tier.displayName) credential"), isError: true)
            return
        }
        do {
            let newText = try ActiveDefault.activate(configText: baseConfigText, profileName: profileName,
                                                     credentialProcessValue: value, region: region,
                                                     takeover: takeover, tier: derivedTier)
            // leaving Personal for Agent must not leave the Personal session signed in.
            let signOutPersonal = PersonalTeardown.shouldSignOutOnSwitch(
                from: ActiveDefault.activeTier(in: baseConfigText), to: derivedTier)
            writeConfig(newText, expectedHash: expectedHash, persist: nil,
                        successNote: UIText.ActiveProfile.activated(profileName),
                        afterSuccess: signOutPersonal ? { [weak self] in
                            self?.signOutPersonalInBackground(reason: .switchedToAgent)
                        } : nil)
        } catch {
            note(UIText.ActiveProfile.activationFailed(profileName, reason: "\(error)"), isError: true)
        }
    }

    // MARK: Deactivate

    /// Empties `[default]` (restoring the user's preferred region/output) so new terminals have no
    /// AWS access. A no-op when credsd-app does not own `[default]` or nothing is active.
    ///
    /// Personal is signed out whether or not the write succeeds: a failed rewrite of `[default]` must
    /// not leave the session usable. `automatic` is the session-gone path: the session is already
    /// gone, so a failed write neither signs out again nor refreshes at once (either would loop);
    /// the scheduled refresh or a wake retries it.
    func deactivateActiveProfile(reason: String? = nil, automatic: Bool = false) {
        guard let read = readConfig() else {
            // [default] cannot be emptied, so at least end the Personal session it may point at
            if !automatic, let name = activeProfileName, activeProfileInfo(for: name)?.tier == .operator {
                signOutPersonalInBackground(reason: .deactivated)
            }
            return
        }
        guard ActiveDefault.isOwned(configText: read.text),
              ActiveDefault.activeProfileName(in: read.text) != nil else {
            activeProfileName = nil
            return
        }
        let takeover = config.defaultTakeover ?? DefaultTakeover(originalDefaultSection: "")
        let wasPersonal = ActiveDefault.activeTier(in: read.text) == .operator
        let signOut: (() -> Void)? = wasPersonal ? { [weak self] in
            self?.signOutPersonalInBackground(reason: .deactivated)
        } : nil
        let newText: String
        do {
            newText = try ActiveDefault.deactivate(configText: read.text, takeover: takeover)
        } catch {
            note("Could not update ~/.aws/config: \(error)", isError: true)
            if !automatic { signOut?() }
            return
        }
        let base = honestDeactivationMessage()
        writeConfig(newText, expectedHash: read.hash, persist: nil,
                    validation: .notWorseThan(previous: read.text),
                    successNote: reason.map { "\($0) \(base)" } ?? base,
                    afterSuccess: signOut, afterFailure: automatic ? nil : signOut,
                    refreshOnFailure: !automatic)
    }

    // MARK: Personal time-box

    /// start, keep, or expire the Personal time-box from the status just loaded. Called on every
    /// refresh. The box follows the signed-in Personal session, not `[default]`, so a session that was
    /// never activated is limited too. The Agent tier is never time-boxed.
    func updatePersonalTimeBox() {
        switch PersonalTeardown.timeBoxDecision(personalStatus: operatorStatus,
                                                pendingSignOut: operatorCredentialName.map(config.pendingPersonalSignOut.contains) ?? false,
                                                daemonReachable: daemonReachable,
                                                expiry: personalActivationExpiry, now: Date()) {
        case .clear:
            clearPersonalTimeBox()
        case .start:
            let expiry = ActivationTimeBox.expiry(start: Date(), duration: config.personalActivationTimeBox)
            personalActivationExpiry = expiry
            scheduleTimeBoxTimer(expiry: expiry)
        case .expire:
            // the box stays set until expirePersonalTimeBox succeeds, so a failed deactivating write
            // is retried on the next refresh rather than leaving Personal live with no time-box.
            expirePersonalTimeBox()
        case .keep:
            break
        }
    }

    private func scheduleTimeBoxTimer(expiry: Date) {
        timeBoxTimer?.invalidate()
        let timer = Timer(timeInterval: max(1, expiry.timeIntervalSinceNow), repeats: false) { _ in
            Task { @MainActor in AppModel.current?.expirePersonalTimeBox() }
        }
        RunLoop.main.add(timer, forMode: .common)
        timeBoxTimer = timer
    }

    /// Ends a Personal session whose time limit elapsed: deactivates `[default]` when it holds Personal,
    /// signs Personal out of credsd, and notes it so the user knows why the session ended. Fail CLOSED:
    /// the time-box is cleared only once the deactivating write has succeeded. If the write fails,
    /// retry once synchronously; if it still fails, keep the box set (so each later refresh retries)
    /// and raise a persistent error banner plus a system notification — Personal must never stay live
    /// silently.
    func expirePersonalTimeBox() {
        guard personalActivationExpiry != nil else { return }
        var detail = UIText.ActiveProfile.personalTimeBoxSigningOut
        // an unreadable config might still point [default] at Personal, so it takes the deactivate path
        let personalActive = readConfig(noteFailure: false).map { ActiveDefault.activeTier(in: $0.text) == .operator } ?? true
        if activeProfileName != nil, personalActive {
            guard deactivateActiveProfileSynchronously() || deactivateActiveProfileSynchronously() else {
                note(UIText.ActiveProfile.personalTimeBoxExpiryWriteFailed, isError: true)
                SystemNotifier.post(title: UIText.ActiveProfile.personalTimeBoxExpired,
                                    body: UIText.ActiveProfile.personalTimeBoxExpiryWriteFailed)
                // [default] still points at Personal, but without a credsd session it serves nothing.
                signOutPersonalInBackground(reason: .timeBoxExpired)
                return
            }
            detail = honestDeactivationMessage() + " " + detail
        }
        clearPersonalTimeBox()
        note(UIText.ActiveProfile.personalTimeBoxExpired + " " + detail)
        // the time-box usually elapses with the panel closed, so post a system notification too —
        // otherwise the user never sees that their Personal session ended.
        SystemNotifier.post(title: UIText.ActiveProfile.personalTimeBoxExpired, body: detail)
        signOutPersonalInBackground(reason: .timeBoxExpired)
    }

    func clearPersonalTimeBox() {
        timeBoxTimer?.invalidate()
        timeBoxTimer = nil
        if personalActivationExpiry != nil { personalActivationExpiry = nil }
    }

    /// deactivation must not claim "no AWS access" when a new terminal would still get default
    /// credentials from another source. Judge that from the login-shell AWS environment the one probe
    /// read (secret variables as `set`, never values) and the credentials file at the shell's resolved
    /// location, so the message states the truth.
    private func honestDeactivationMessage() -> String {
        // When the login-shell probe did not succeed we have no trustworthy view of the user's shell,
        // so we must not claim "no AWS access" — say we could not check instead.
        guard let environment = shellAwsEnvironment else {
            return OtherDefaultCredentials.deactivationMessageShellUnknown()
        }
        let credentialsURL = AWSConfigFile.credentialsURL(environment: environment)
        let credentialsText = (try? AWSConfigFile.decodeText((try? Data(contentsOf: credentialsURL)) ?? Data())) ?? ""
        let sources = OtherDefaultCredentials.detect(credentialsFileText: credentialsText, shellEnvironment: environment)
        return OtherDefaultCredentials.deactivationMessage(sources: sources)
    }

    /// Called from every refresh: deactivate when the active profile's session is gone (expired or
    /// signed out), so new terminals never run a credential_process whose session cannot answer. This
    /// is what makes sign-out, sign-out-all and session expiry all deactivate. Skipped while the
    /// daemon is unreachable (the status cannot be trusted then).
    func deactivateActiveProfileIfSessionExpired() {
        guard !daemonUnreachable, let name = activeProfileName else { return }
        // prefer the tier recorded in the managed block, so a session loss can deactivate by tier
        // even when the active profile is not in the discovered row list (e.g. before a refresh, or a
        // hand-removed row); fall back to the row's tier when the block predates the marker.
        let recordedTier = readConfig(noteFailure: false).flatMap { ActiveDefault.activeTier(in: $0.text) }
        guard let tier = recordedTier ?? activeProfileInfo(for: name)?.tier else { return }
        let status = tier == .agent ? agentStatus : operatorStatus
        // Keep it active while usable (active/expiring) or while the status is unknown (don't act on
        // a transient read); otherwise the session is gone, so deactivate.
        if status.isSignedIn || status == .unknown { return }
        deactivateActiveProfile(automatic: true)
    }

    /// Used at quit and launch, where there is no refresh cycle to await: empties `[default]` on the
    /// calling thread so the write completes before the app proceeds. The config file is tiny, so the
    /// synchronous write is cheap. A no-op when credsd-app does not own `[default]` or nothing is active.
    @discardableResult
    func deactivateActiveProfileSynchronously() -> Bool {
        guard let read = readConfig() else { return false }
        guard ActiveDefault.isOwned(configText: read.text),
              ActiveDefault.activeProfileName(in: read.text) != nil else { return false }
        let takeover = config.defaultTakeover ?? DefaultTakeover(originalDefaultSection: "")
        do {
            let newText = try ActiveDefault.deactivate(configText: read.text, takeover: takeover)
            // emptying [default] must not be blocked by a user's unrelated parse error elsewhere
            // in the file, so validate that this write introduces no NEW error, not the whole file.
            try AWSConfigFile.safeWrite(newContents: newText, to: AWSConfigFile.configURL(),
                                        expectedHash: read.hash,
                                        validation: .notWorseThan(previous: read.text))
            activeProfileName = nil
            return true
        } catch {
            return false
        }
    }

    // MARK: Launch self-repair

    /// Launch self-repair: if credsd-app owns `[default]` but its managed block no longer
    /// parses as valid AWS config (e.g. a past bug wrote a line without the `credential_process =`
    /// key), rewrite the block deactivated so the AWS CLI works again, and leave a one-line notice.
    /// A no-op when the block is absent or already valid. Synchronous (like the launch deactivate):
    /// the file is tiny and this must settle before the first terminal reads it.
    @discardableResult
    func repairManagedDefaultIfInvalid() -> Bool {
        guard let read = readConfig() else { return false }
        let takeover = config.defaultTakeover ?? DefaultTakeover(originalDefaultSection: "")
        guard let repaired = ActiveDefault.repairedConfigIfInvalid(configText: read.text, takeover: takeover) else {
            return false
        }
        do {
            // Like deactivation, launch self-repair rewrites only the managed block, so a user error
            // elsewhere must not block the repair.
            try AWSConfigFile.safeWrite(newContents: repaired, to: AWSConfigFile.configURL(),
                                        expectedHash: read.hash,
                                        validation: .notWorseThan(previous: read.text))
            activeProfileName = nil
            note(UIText.ActiveProfile.repairedManagedDefault)
            return true
        } catch {
            return false
        }
    }

    /// Launch migration: removes the `sso-session-*` block earlier versions wrote for the AWS CLI
    /// sign-in that discovery used, through the one safe writer, and says so once (afterwards there
    /// is nothing left to remove). A no-op when there is no such block.
    @discardableResult
    func removeLegacySsoSessionBlocks() -> Bool {
        guard let read = readConfig() else { return false }
        guard let cleaned = ManagedConfigBlock.removingLegacySsoSessionBlocks(from: read.text) else { return false }
        do {
            try AWSConfigFile.safeWrite(newContents: cleaned, to: AWSConfigFile.configURL(),
                                        expectedHash: read.hash,
                                        validation: .notWorseThan(previous: read.text))
            note(UIText.ActiveProfile.removedSsoSessionBlock)
            return true
        } catch {
            return false
        }
    }

    // MARK: Give [default] back (Settings)

    /// Removes credsd-app's managed `[default]` block and restores the user's original `[default]`
    /// verbatim, then stops managing it (clears the persisted takeover record). Like Deactivate, it
    /// signs Personal out when Personal was the active profile, whether or not the write succeeds.
    func giveBackDefault() {
        guard let read = readConfig() else {
            // [default] cannot be given back, so at least end the Personal session it may point at
            if let name = activeProfileName, activeProfileInfo(for: name)?.tier == .operator {
                signOutPersonalInBackground(reason: .deactivated)
            }
            return
        }
        let takeover = config.defaultTakeover ?? DefaultTakeover(originalDefaultSection: "")
        var persisted = config
        persisted.defaultTakeover = nil
        guard ActiveDefault.isOwned(configText: read.text) else {
            // credsd-app's managed block is already gone. if we still hold the user's original
            // [default] and the file has none, write it back BEFORE clearing the record, so give-back
            // never drops the saved default. Otherwise there is nothing to restore — just stop managing.
            if let restored = ActiveDefault.restoreOriginalDefaultIfMissing(configText: read.text, takeover: takeover) {
                writeConfig(restored, expectedHash: read.hash, persist: persisted,
                            successNote: UIText.ActiveProfile.gaveBack)
            } else {
                update(config: persisted)
                note(UIText.ActiveProfile.gaveBack)
            }
            activeProfileName = nil
            return
        }
        let newText = ActiveDefault.giveBack(configText: read.text, takeover: takeover)
        let signOut: (() -> Void)? = ActiveDefault.activeTier(in: read.text) == .operator ? { [weak self] in
            self?.signOutPersonalInBackground(reason: .deactivated)
        } : nil
        writeConfig(newText, expectedHash: read.hash, persist: persisted,
                    successNote: UIText.ActiveProfile.gaveBack, afterSuccess: signOut, afterFailure: signOut)
        activeProfileName = nil
    }

    // MARK: Shared helpers

    /// The current `~/.aws/config` text and the hash of its bytes, or nil (with an error note unless
    /// `noteFailure` is false) when the file exists but cannot be read or is not UTF-8. No write may
    /// start from a guess: an unreadable file read as empty would be replaced by the managed block.
    private func readConfig(noteFailure: Bool = true) -> (text: String, hash: String)? {
        do {
            let data = try AWSConfigFile.readIfPresent(AWSConfigFile.configURL())
            return (try AWSConfigFile.decodeText(data), AWSConfigFile.contentHash(of: data))
        } catch {
            if noteFailure { note("Could not read ~/.aws/config, so nothing was changed: \(error.localizedDescription)", isError: true) }
            return nil
        }
    }

    /// Writes new `~/.aws/config` text off the main actor through `safeWrite` (backup + atomic), then
    /// refreshes and runs `afterSuccess` (only after a successful write) or `afterFailure` (only after a
    /// failed one; `refreshOnFailure: false` skips the refresh a failure normally triggers). When `persist` is given it is saved first (e.g. the takeover record). The
    /// `expectedHash` is the TOCTOU guard: the write is refused if the file changed since it was read.
    private func writeConfig(_ newText: String, expectedHash: String, persist: AppConfig?,
                             validation: AWSConfigFile.WriteValidation = .wholeFile, successNote: String,
                             afterSuccess: (() -> Void)? = nil, afterFailure: (() -> Void)? = nil,
                             refreshOnFailure: Bool = true) {
        // the user is changing what the app serves, so a cancelled power-off's exit latch is over
        lastExitTeardownAt = nil
        let url = AWSConfigFile.configURL()
        busyMessage = "Updating ~/.aws/config…"
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let outcome = try AWSConfigFile.safeWrite(newContents: newText, to: url,
                                                          expectedHash: expectedHash, validation: validation)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.busyMessage = nil
                    if let persist { self.update(config: persist) } else { self.refresh() }
                    self.note(successNote + (outcome.backupPath.map { " Backup: \($0)." } ?? ""))
                    afterSuccess?()
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.busyMessage = nil
                    self?.note("Could not update ~/.aws/config: \(error)", isError: true)
                    if refreshOnFailure { self?.refresh() }
                    afterFailure?()
                }
            }
        }
    }
}

/// A pending activation waiting on the one-time `[default]` takeover confirmation. It carries
/// everything needed to activate once the user confirms, plus the diff shown in the confirm sheet.
struct PendingActivation: Identifiable, Equatable {
    let id = UUID()
    let profileName: String
    let tier: CredentialTier
    let region: String?
    let takeoverDiff: String
    /// profiles that set `source_profile = default`, so the confirm sheet can warn the user
    /// that after takeover they will follow whatever credsd-app activates. Empty when none do.
    let profilesSourcingDefault: [String]
}

/// what to activate once a just-started tier sign-in succeeds, when a row was clicked to
/// activate while its tier had no usable session. Carries the same data `beginActivation` needs.
struct ActivationIntent: Equatable {
    let profileName: String
    let tier: CredentialTier
    let region: String?
}
