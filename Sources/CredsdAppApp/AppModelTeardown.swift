import Foundation
import CredsdAppCore

/// Why Personal is being signed out of credsd. Logged by name only.
enum TeardownReason: String {
    case timeBoxExpired, deactivated, switchedToAgent, launch, retry
}

/// Signs the Personal credential out of credsd, so a same-user process can no longer `creds get` it
/// after the app is done with it. Fail closed: `config.pendingPersonalSignOut` stays set until a
/// sign-out is confirmed, and refresh, wake and launch retry it.
extension AppModel {
    /// Sign Personal out off the main actor. A no-op while one is already running.
    func signOutPersonalInBackground(reason: TeardownReason) {
        guard let credential = operatorCredentialName, !personalSignOutInFlight else { return }
        // record the intent first: a missing or rejected CLI must not lose it, or the retry never runs
        setPendingPersonalSignOut(true)
        guard let credsPath = resolvedCredsPath() else { note("creds CLI not found.", isError: true); return }
        personalSignOutInFlight = true
        Diagnostics.shared.event(.creds, "teardown.personal", fields: [.token("reason", reason.rawValue)], level: .notice)
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome = CredsdBackend(runner: SystemCommandRunner(), credsPath: credsPath).signOut(credential: credential)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.personalSignOutInFlight = false
                if outcome.isSignedOut {
                    self.clearPendingPersonalSignOut()
                    self.refresh()
                } else if self.config.pendingPersonalSignOut, !self.personalSignOutFailureNotified {
                    // one banner and one notification per failure episode, not one per retry. A failure
                    // does NOT refresh: a refresh would retry at once, in a loop. The 5-minute timer
                    // and wake retry at their own pace.
                    self.personalSignOutFailureNotified = true
                    self.note(UIText.ActiveProfile.personalSignOutFailed, isError: true)
                    SystemNotifier.post(title: UIText.ActiveProfile.personalSignOutFailedTitle,
                                        body: UIText.ActiveProfile.personalSignOutFailed)
                }
            }
        }
    }

    /// Quit and power-off: deactivate `[default]`, then sign Personal out within `PersonalTeardown.exitCap`.
    /// Runs once per exit however many exit paths fire; the launch-time sign-out is the backstop when
    /// this one times out.
    func signOutPersonalAtExit() {
        // power-off then quit fire back to back: run once. A cancelled power-off leaves the app
        // running, so the latch expires and a later quit tears down again.
        if let last = lastExitTeardownAt, Date().timeIntervalSince(last) < 30 { return }
        lastExitTeardownAt = Date()
        _ = deactivateActiveProfileSynchronously()
        guard let credential = operatorCredentialName else { return }
        setPendingPersonalSignOut(true)
        guard let credsPath = resolvedCredsPath() else { return }
        let outcome = CredsdBackend(runner: SystemCommandRunner(), credsPath: credsPath)
            .signOut(credential: credential, timeout: PersonalTeardown.exitCap)
        if outcome.isSignedOut { setPendingPersonalSignOut(false) }
    }

    /// Retries a sign-out that was started but never confirmed. A reachable daemon with no Personal
    /// session needs nothing more; an unreachable daemon says nothing about the session, so it retries.
    func retryPendingPersonalSignOut() {
        guard config.pendingPersonalSignOut else { return }
        if daemonReachable, operatorStatus == .noSession {
            clearPendingPersonalSignOut()
        } else {
            signOutPersonalInBackground(reason: .retry)
        }
    }

    func clearPendingPersonalSignOut() {
        personalSignOutFailureNotified = false
        setPendingPersonalSignOut(false)
    }

    private func setPendingPersonalSignOut(_ pending: Bool) {
        guard config.pendingPersonalSignOut != pending else { return }
        config.pendingPersonalSignOut = pending
        do {
            try AppConfigStore.save(config)
        } catch {
            Diagnostics.shared.event(.config, "teardown.flag.save.error", "\(error)", level: .error)
        }
    }
}
