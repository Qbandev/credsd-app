import Foundation

/// A blocking or informational error the panel shows as a banner at the top while keeping the list
/// visible. `actionTitle` is the single button the banner offers, if any.
public enum PanelErrorKind: Sendable, Equatable {
    case daemonNotRunning
    case credsNotInstalled
    /// creds answered with a version this app does not support (it targets credsd 0.3.x).
    case credsVersionUnsupported
    /// Blocks only "Update account list"; daily Copy/Sign in still work.
    case awsNotFound
    /// The AWS CLI is older than 2.9.0 (or v1). Blocks only "Update account list".
    case awsVersionUnsupported
    case couldNotLoadSettings
    case identityMismatch(name: String)
}

public struct ErrorBanner: Sendable, Equatable {
    public let title: String
    public let detail: String?
    public let actionTitle: String?
    /// True when the error blocks only the account-list update, not daily sign-in/copy.
    public let blocksUpdateOnly: Bool

    public static func make(for kind: PanelErrorKind) -> ErrorBanner {
        switch kind {
        case .daemonNotRunning:
            return ErrorBanner(title: UIText.Errors.daemonNotRunning, detail: UIText.Errors.daemonNotRunningFix,
                               actionTitle: UIText.Errors.tryAgain, blocksUpdateOnly: false)
        case .credsNotInstalled:
            return ErrorBanner(title: UIText.Errors.credsNotInstalled, detail: UIText.Errors.credsNotInstalledFix,
                               actionTitle: UIText.Errors.howToInstall, blocksUpdateOnly: false)
        case .credsVersionUnsupported:
            return ErrorBanner(title: UIText.Errors.credsVersionUnsupported, detail: UIText.Errors.credsVersionUnsupportedFix,
                               actionTitle: UIText.Errors.tryAgain, blocksUpdateOnly: false)
        case .awsVersionUnsupported:
            return ErrorBanner(title: UIText.Errors.awsVersionUnsupported, detail: UIText.Errors.awsVersionUnsupportedFix,
                               actionTitle: UIText.Errors.tryAgain, blocksUpdateOnly: true)
        case .awsNotFound:
            return ErrorBanner(title: UIText.Errors.awsNotFound, detail: UIText.Errors.awsNotFoundFix,
                               actionTitle: UIText.Errors.showDetails, blocksUpdateOnly: true)
        case .couldNotLoadSettings:
            return ErrorBanner(title: UIText.Errors.couldNotLoadSettings, detail: nil,
                               actionTitle: nil, blocksUpdateOnly: false)
        case .identityMismatch(let name):
            return ErrorBanner(title: UIText.Errors.identityMismatch(name: name), detail: nil,
                               actionTitle: UIText.Errors.tryAgain, blocksUpdateOnly: false)
        }
    }
}

/// The panel's overall presentation, derived purely from inputs (panel spec). It decides the
/// first-run vs empty vs list mode, the search summary line, and the error banner, so the macOS view
/// stays a thin renderer and every state is unit-tested.
///
/// `isFirstRun` is true ONLY when there is no integration. A daemon that is down or creds that
/// is missing shows a banner over the existing list — it never re-runs the wizard over a configured
/// integration.
public struct PanelState: Sendable, Equatable {
    public let hasIntegration: Bool
    public let totalProfiles: Int
    public let query: String
    /// How many profile ROWS match while searching (one per existing tier), i.e. the number of rows
    /// the list shows. Only meaningful when `isSearching`.
    public let matchCount: Int
    /// How many accounts those matching rows fall under. Only meaningful when `isSearching`.
    public let matchAccountCount: Int
    public let errorKind: PanelErrorKind?

    public init(hasIntegration: Bool, totalProfiles: Int, query: String = "",
                matchCount: Int = 0, matchAccountCount: Int = 0, errorKind: PanelErrorKind? = nil) {
        self.hasIntegration = hasIntegration
        self.totalProfiles = totalProfiles
        self.query = query
        self.matchCount = matchCount
        self.matchAccountCount = matchAccountCount
        self.errorKind = errorKind
    }

    public var isFirstRun: Bool { !hasIntegration }
    public var isEmpty: Bool { hasIntegration && totalProfiles == 0 }
    public var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }
    public var showsSearchField: Bool { hasIntegration && totalProfiles > 0 }

    /// The `<n> profiles in <m> accounts` / `No matches` line, or nil when not searching.
    public var searchSummary: String? {
        guard isSearching else { return nil }
        return matchCount == 0
            ? UIText.Search.noMatches
            : UIText.Search.summary(profiles: matchCount, accounts: matchAccountCount)
    }

    public var banner: ErrorBanner? { errorKind.map(ErrorBanner.make) }
}
