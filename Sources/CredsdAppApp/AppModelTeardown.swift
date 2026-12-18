import Foundation
import CredsdAppCore

/// Why Personal is being signed out of credsd. Logged by name only.
enum TeardownReason: String {
    case timeBoxExpired, deactivated, switchedToAgent, launch, retry
}

/// Signs the Personal credential out of credsd, so a same-user process can no longer `creds get` it
/// after the app is done with it. Fail closed: `config.pendingPersonalSignOut` holds each credential
/// until its sign-out is confirmed, and refresh, wake and launch retry it.
extension AppModel {
    /// Sign Personal out off the main actor. While one is already running the new targets are only
    /// recorded, and that run starts them when it finishes. A retry also waits while a Personal sign-in
    /// runs, so it can never sign out the session being created. `only` limits the run to those names.
    func signOutPersonalInBackground(reason: TeardownReason, only: [String]? = nil) {
        if reason == .retry, isSigningIn, signingInTier == .operator { return }
        let targets = only ?? PersonalTeardown.signOutTargets(pending: config.pendingPersonalSignOut,
                                                              current: operatorCredentialName, fresh: reason != .retry)
        guard !targets.isEmpty else { return }
        // record the intent first, even while a run is in flight: it must never be lost
        setPendingPersonalSignOut(config.pendingPersonalSignOut + targets.filter { !config.pendingPersonalSignOut.contains($0) })
        guard !personalSignOutInFlight else { return }
        let known = Set(config.pendingPersonalSignOut)
        personalSignOutInFlight = true
        Diagnostics.shared.event(.creds, "teardown.personal", fields: [.token("reason", reason.rawValue)], level: .notice)
        Task.detached(priority: .userInitiated) { [weak self] in
            let client = CredsdClient.live()
            let confirmed = targets.filter {
                client.signOut(credential: $0, timeout: PersonalTeardown.backgroundLogoutTimeout).isSignedOut
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.personalSignOutInFlight = false
                self.confirmPersonalSignedOut(confirmed)
                // names queued while this run was going start now; the ones that failed here wait for the next retry
                let queued = self.config.pendingPersonalSignOut.filter { !known.contains($0) }
                if !queued.isEmpty { self.signOutPersonalInBackground(reason: .retry, only: queued) }
                if self.personalSignOutInFlight { return }  // the follow-up run reports and refreshes
                if self.config.pendingPersonalSignOut.isEmpty {
                    self.refresh()
                } else {
                    // a failure does NOT refresh: a refresh would retry at once, in a loop. The
                    // 5-minute timer and wake retry at their own pace.
                    self.reportPersonalSignOutFailure()
                }
            }
        }
    }

    /// One banner and one notification per failure episode, not one per retry, so a session that
    /// could not be signed out is never left live without a warning.
    private func reportPersonalSignOutFailure() {
        guard !config.pendingPersonalSignOut.isEmpty, !personalSignOutFailureNotified else { return }
        personalSignOutFailureNotified = true
        note(UIText.ActiveProfile.personalSignOutFailed, isError: true)
        SystemNotifier.post(title: UIText.ActiveProfile.personalSignOutFailedTitle,
                            body: UIText.ActiveProfile.personalSignOutFailed)
    }

    /// Quit and power-off: deactivate `[default]`, then sign Personal out within `PersonalTeardown.exitCap`.
    /// Runs once per exit however many exit paths fire; the launch-time sign-out is the backstop when
    /// this one times out. A sign-in still running is cancelled first: if its browser step finished
    /// after the app quit, it would leave a Personal session with no app to end it.
    func signOutPersonalAtExit() {
        if activeLogin != nil { cancelLogin() }
        guard PersonalTeardown.exitTeardownDue(lastRun: lastExitTeardownAt, now: Date()) else { return }
        lastExitTeardownAt = Date()
        _ = deactivateActiveProfileSynchronously()
        let targets = PersonalTeardown.signOutTargets(pending: config.pendingPersonalSignOut,
                                                      current: operatorCredentialName, fresh: true)
        guard !targets.isEmpty else { return }
        setPendingPersonalSignOut(targets)
        let client = CredsdClient.live()
        // one budget for the whole exit, the current credential first, not exitCap per credential
        let deadline = Date().addingTimeInterval(PersonalTeardown.exitCap)
        var confirmed: [String] = []
        for credential in targets {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { break }
            if client.signOut(credential: credential, timeout: left).isSignedOut { confirmed.append(credential) }
        }
        confirmPersonalSignedOut(confirmed)
    }

    /// Retries a sign-out that was started but never confirmed. A reachable daemon with no Personal
    /// session needs nothing more; an unreachable daemon says nothing about the session, so it retries.
    func retryPendingPersonalSignOut() {
        guard !config.pendingPersonalSignOut.isEmpty else { return }
        let remaining = PersonalTeardown.stillPending(config.pendingPersonalSignOut,
                                                      daemonReachable: daemonReachable, statuses: sessionStatuses)
        confirmPersonalSignedOut(config.pendingPersonalSignOut.filter { !remaining.contains($0) })
        if !remaining.isEmpty { signOutPersonalInBackground(reason: .retry) }
    }

    /// Records a user's Personal sign-out before it runs, so a failed one is retried on refresh, wake
    /// and launch like every other Personal sign-out.
    func recordPendingPersonalSignOut(_ credential: String) {
        guard !config.pendingPersonalSignOut.contains(credential) else { return }
        setPendingPersonalSignOut(config.pendingPersonalSignOut + [credential])
    }

    /// These credentials are confirmed signed out: they leave the pending list, and a list that
    /// empties ends the failure episode.
    func confirmPersonalSignedOut(_ credentials: [String]) {
        guard !credentials.isEmpty else { return }
        setPendingPersonalSignOut(config.pendingPersonalSignOut.filter { !credentials.contains($0) })
        if config.pendingPersonalSignOut.isEmpty { personalSignOutFailureNotified = false }
    }

    private func setPendingPersonalSignOut(_ pending: [String]) {
        // an unchanged list is still saved again while an earlier save failed, so the intent reaches disk
        guard config.pendingPersonalSignOut != pending || unsavedPendingSignOut != nil else { return }
        config.pendingPersonalSignOut = pending
        do {
            try AppConfigStore.save(config)
            unsavedPendingSignOut = nil
        } catch {
            // refresh reloads config from disk, which would drop this intent: keep it in memory until it saves
            unsavedPendingSignOut = pending
            Diagnostics.shared.event(.config, "teardown.flag.save.error", "\(error)", level: .error)
            if !pending.isEmpty { note(UIText.ActiveProfile.pendingSignOutNotSaved, isError: true) }
        }
    }
}
