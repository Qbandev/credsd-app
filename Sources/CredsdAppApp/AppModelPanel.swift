import Foundation
import CredsdAppCore

/// Panel-redesign support on AppModel: the per-tier session state the tier cards render, the
/// error-banner kind, the Recent list, a copy that records Recent, and a single "Sign out all".
extension AppModel {
    /// True when an integration is configured but the credsd daemon is not answering, so no tier's
    /// real session state can be trusted. Matches the daemon-not-running banner.
    var daemonUnreachable: Bool {
        config.integration != nil && (preflight?.daemonReady == false)
    }

    /// The session state one tier card shows. credsd-app tracks signed-in as a boolean per tier, so
    /// this maps that onto the card's state machine. When the daemon is unreachable the state is
    /// `.unknown` (never a stale "Signed in"); only the tier whose sign-in is in flight shows
    /// `.signingIn`, so a single Cancel appears on the right card.
    func tierSessionState(for tier: CredentialTier) -> TierSessionState {
        if daemonUnreachable { return .unknown }
        if signingInTier == tier { return .signingIn }
        // use the per-tier status so a session that is expiring or expired shows as such, not a
        // flat signed-in/out. `.from` maps active→signedIn, expiring/expired through, others→signedOut.
        let status = tier == .readOnly ? readOnlyStatus : operatorStatus
        return TierSessionState.from(status: status, isSigningIn: false)
    }

    /// The error banner to show over the list, or nil. A banner never re-runs first-run:
    /// it sits above the existing list while an integration is configured.
    var panelErrorKind: PanelErrorKind? {
        if configLoadError != nil { return .couldNotLoadSettings }
        if let agentName = config.integration?.readOnlyTier.resolvedName,
           identityTypeMismatches[agentName] != nil {
            return .identityMismatch(name: agentName)
        }
        if config.integration != nil, let preflight, !preflight.daemonReady {
            // an unsupported creds version also fails daemonReady. Say so, not "credsd is not running".
            if preflight.items.contains(where: { $0.title == "creds version supported" && !$0.passed }) {
                return .credsVersionUnsupported
            }
            let credsInstalled = preflight.items.first { $0.title.contains("installed") }?.passed ?? true
            return credsInstalled ? .daemonNotRunning : .credsNotInstalled
        }
        // once a refresh has run (preflight present), surface a missing AWS CLI. It blocks only
        // "Update account list"; daily Copy/Sign in still work, so the banner is non-fatal.
        if config.integration != nil, preflight != nil, !setupFacts.awsFound {
            return .awsNotFound
        }
        // an AWS CLI older than 2.9.0 cannot sign in with an sso-session, so discovery would fail.
        if config.integration != nil, preflight != nil, ToolVersionIssue.aws(setupFacts.awsVersion) != nil {
            return .awsVersionUnsupported
        }
        return nil
    }

    /// The pure panel presentation (first-run / empty / list, search summary, banner) from current state.
    var panelState: PanelState {
        PanelState(
            hasIntegration: config.integration != nil,
            totalProfiles: accountGroups.reduce(0) { $0 + $1.roles.count },
            query: searchText,
            matchCount: filteredGroups.profileRowCount,
            matchAccountCount: filteredGroups.count,
            errorKind: panelErrorKind)
    }

    /// Every profile name currently known (managed + hand-written), so Recent can drop names that no
    /// longer exist.
    private func allKnownProfileNames() -> Set<String> {
        var names = allManagedProfileNames()
        for profile in unmanagedProfiles { names.insert(profile.name) }
        return names
    }

    /// The Recent profile names still present, most-recent first. Hidden while
    /// searching is a view concern.
    func recentProfileNames() -> [String] {
        RecentProfiles.present(config.recentProfiles, existingProfileNames: allKnownProfileNames())
    }

    /// Records a copied profile as the most recent and persists it (names only, this Mac only). No
    /// full refresh — copying must stay instant.
    func recordRecentCopy(_ profileName: String) {
        let updated = RecentProfiles.record(profileName, into: config.recentProfiles)
        guard updated != config.recentProfiles else { return }
        config.recentProfiles = updated
        try? AppConfigStore.save(config)
    }

    /// The panel's row/Recent "Copy": copies the validated export line, toasts the profile name, and
    /// records it in Recent. Logs a count-only notice (never the name).
    func copyProfileForPanel(_ profileName: String) {
        do {
            let line = try ShellIntegration.exportLine(for: profileName)
            copyToClipboard(line, note: UIText.Toast.copiedExport(profileName))
            recordRecentCopy(profileName)
            Diagnostics.shared.event(.app, "copy.profile", level: .notice)
        } catch {
            note("Invalid profile name; nothing copied.", isError: true)
        }
    }

    /// The review window's current phase, derived from the live discovery/write state,
    /// or nil when nothing is in flight (the window then closes). Writing wins over a stale preview;
    /// a finished write shows Done until the window is dismissed.
    var reviewPhase: ReviewPhase? {
        if isWritingConfig { return .writing }
        if let preview = roleRefreshPreview { return .results(hasNewProfiles: preview.reviewSummary.newCount > 0) }
        if let progress = rolesDiscoveryProgress {
            if isCancellingDiscovery { return .cancelling }
            return progress.total > 0 ? .readingRoles(done: progress.done, total: progress.total) : .findingAccounts
        }
        if let added = lastWriteAddedCount { return .done(added: added) }
        return nil
    }

    /// Dismisses the review window's state: clears a finished write's Done and, if a discovery is
    /// still running, cancels it (which writes nothing and signs the SSO session out).
    func dismissReview() {
        lastWriteAddedCount = nil
        if isDiscoveringRoles { cancelDiscovery() }
    }

    /// Signs out both tiers (footer "Sign out all"). This is UNGATED — signing out can only
    /// reduce access, so it needs no Touch ID, exactly like the tier cards' own Sign out. A remote
    /// Identity Center logout that fails still signed the local session out (`.signedOutLocalOnly`), so
    /// it is not an error; any other failure is, because the session may still be live.
    func signOutAll() {
        let credentials = [readOnlyCredentialName, operatorCredentialName].compactMap { $0 }
        guard !credentials.isEmpty else { return }
        guard let credsPath = resolvedCredsPath() else { note("creds CLI not found.", isError: true); return }
        busyMessage = "Signing out…"
        Diagnostics.shared.event(.creds, "signout.all", fields: [.count("credentials", credentials.count)], level: .notice)
        Task.detached(priority: .userInitiated) { [weak self] in
            let backend = CredsdBackend(runner: SystemCommandRunner(), credsPath: credsPath)
            // sign out every credential even when an earlier one fails, then judge them together.
            let outcomes = credentials.map { backend.signOut(credential: $0) }
            let hardFailure = outcomes.contains { !$0.isSignedOut }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.busyMessage = nil
                self.note(hardFailure ? "Some sessions could not be fully signed out."
                                      : UIText.Toast.signedOutBoth,
                          severity: hardFailure ? .warning : .info)
                self.refresh()
            }
        }
    }
}
