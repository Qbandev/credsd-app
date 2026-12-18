import Foundation
import CredsdAppCore

/// queries the latest GitHub release and reports whether a newer credsd-app is available. It
/// reads ONLY `/releases/latest`, never downloads or installs anything, and fails quietly — offline,
/// rate-limited, or any error leaves the state unchanged with no scary banner. The version compare
/// and the release parse live in Core (`UpdateCheck`) and are unit-tested; this is only the glue.
@MainActor
final class UpdateChecker: ObservableObject {
    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case updateAvailable(version: String, url: URL)
        case failed
    }

    /// The repository whose releases drive the update check. the app NEVER opens a URL from the
    /// API response — it builds the release-page URL itself from this fixed repo and the validated tag.
    static let repository = "Qbandev/credsd-app"

    @Published private(set) var state: State = .idle

    /// Reading the bundle info dictionary is safe off the main actor, so the launch check can call it.
    nonisolated static func bundleVersion() -> String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "unknown"
    }

    /// The manual check (Settings): shows every outcome, including "up to date" and a failure. The
    /// quiet launch check calls `checkOnce` directly instead.
    func check() {
        guard state != .checking else { return }
        state = .checking
        Task { [weak self] in
            let outcome = await UpdateChecker.checkOnce(currentVersion: UpdateChecker.bundleVersion())
            self?.apply(outcome: outcome)
        }
    }

    private func apply(outcome: UpdateCheck.Result?) {
        switch outcome {
        case .updateAvailable(let version, let url):
            state = .updateAvailable(version: version, url: url)
        case .upToDate:
            state = .upToDate
        case .unknown, .none:
            state = .failed
        }
    }

    /// One network round-trip, with no UI state. Returns nil on any failure (offline, non-200 such as
    /// a 403 rate limit, or unparseable payload) so every caller can stay silent.
    static func checkOnce(currentVersion: String, session: URLSession = .shared) async -> UpdateCheck.Result? {
        guard let url = UpdateCheck.latestReleaseAPIURL(repo: repository) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let latest = UpdateCheck.parseLatestRelease(data) else { return nil }
            return UpdateCheck.evaluate(currentVersion: currentVersion, latest: latest, repo: repository)
        } catch {
            return nil
        }
    }
}
