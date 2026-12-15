import Foundation

/// a SemVer-ish version used to compare the running build with the latest GitHub release.
/// Parsing tolerates a leading "v" and trailing build metadata ("+..."); precedence follows SemVer
/// §11 so a prerelease (e.g. `1.2.0-rc.1`) ranks below the same release without a prerelease.
public struct SemanticVersion: Equatable, Comparable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    /// The prerelease identifiers (the part after "-"), or empty for a normal release.
    public let prereleaseIdentifiers: [String]

    public init(major: Int, minor: Int, patch: Int, prereleaseIdentifiers: [String] = []) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prereleaseIdentifiers = prereleaseIdentifiers
    }

    /// Parses "1.2.3", "v1.2.3", "1.2.3-rc.1", "1.2.3+build". Returns nil unless the core is three
    /// integers, so a garbled or unversioned string leaves the caller quiet.
    public static func parse(_ raw: String) -> SemanticVersion? {
        var text = raw.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        if let plus = text.firstIndex(of: "+") { text = String(text[..<plus]) }
        var prerelease: [String] = []
        if let dash = text.firstIndex(of: "-") {
            let pre = String(text[text.index(after: dash)...])
            text = String(text[..<dash])
            prerelease = pre.isEmpty ? [] : pre.split(separator: ".").map(String.init)
        }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let major = Int(parts[0]), let minor = Int(parts[1]), let patch = Int(parts[2]) else {
            return nil
        }
        return SemanticVersion(major: major, minor: minor, patch: patch, prereleaseIdentifiers: prerelease)
    }

    public var description: String {
        let core = "\(major).\(minor).\(patch)"
        return prereleaseIdentifiers.isEmpty ? core : core + "-" + prereleaseIdentifiers.joined(separator: ".")
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        // Equal core: a version WITH a prerelease is lower than one without (SemVer §11.3).
        switch (lhs.prereleaseIdentifiers.isEmpty, rhs.prereleaseIdentifiers.isEmpty) {
        case (true, true): return false
        case (true, false): return false
        case (false, true): return true
        case (false, false): return comparePrerelease(lhs.prereleaseIdentifiers, rhs.prereleaseIdentifiers)
        }
    }

    /// SemVer §11.4 prerelease precedence: compare identifiers left to right; numeric < alphanumeric,
    /// numerics compare numerically, others ASCII; a larger set of identifiers wins when all prior
    /// ones are equal.
    private static func comparePrerelease(_ a: [String], _ b: [String]) -> Bool {
        for (left, right) in zip(a, b) where left != right {
            switch (Int(left), Int(right)) {
            case let (l?, r?): return l < r
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return left < right
            }
        }
        return a.count < b.count
    }
}

/// The latest release the GitHub `/releases/latest` endpoint reports. it carries only the parsed
/// version and the tag NAME — never a URL from the API response, which the app must not open.
public struct LatestRelease: Equatable, Sendable {
    public let version: SemanticVersion
    public let tagName: String

    public init(version: SemanticVersion, tagName: String) {
        self.version = version
        self.tagName = tagName
    }
}

/// the pure update-check logic. Core does no networking — the app fetches
/// `/releases/latest`, and everything that decides whether (and what) to show lives here and is
/// unit-tested. The app never downloads or installs anything; it only opens the release page.
public enum UpdateCheck {
    /// A repository reference "owner/name" where each part is a safe GitHub identifier.
    static let repoPattern = #"\A[A-Za-z0-9._-]+/[A-Za-z0-9._-]+\z"#
    /// A release tag: an optional leading "v" then a SemVer-ish version of safe characters only, so it
    /// can never add extra path segments or an authority to the release-page URL.
    static let tagPattern = #"\Av?[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?\z"#

    private static func matches(_ value: String, _ pattern: String) -> Bool {
        value.range(of: pattern, options: .regularExpression) != nil
    }

    /// The GitHub REST URL for the latest published release of `repo` ("owner/name"). Nil when `repo`
    /// is not a safe "owner/name", so a malformed repo constant can never build a request URL.
    public static func latestReleaseAPIURL(repo: String) -> URL? {
        guard matches(repo, repoPattern) else { return nil }
        return URL(string: "https://api.github.com/repos/\(repo)/releases/latest")
    }

    /// the release page URL, built ONLY from the fixed template
    /// `https://github.com/<owner>/<repo>/releases/tag/<tag>` with a validated `repo` and `tag`. The
    /// app opens this, NEVER a URL taken from the API response. Nil (so the caller stays quiet) when
    /// either is not of the safe shape.
    public static func releasePageURL(repo: String, tag: String) -> URL? {
        guard matches(repo, repoPattern), matches(tag, tagPattern) else { return nil }
        return URL(string: "https://github.com/\(repo)/releases/tag/\(tag)")
    }

    /// Parses the `/releases/latest` JSON. A draft or prerelease (the endpoint excludes them anyway),
    /// a missing field, or an unparseable tag yields nil so the caller stays quiet. The response's
    /// `html_url` is deliberately ignored — the app builds the release URL itself.
    public static func parseLatestRelease(_ data: Data) -> LatestRelease? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (object["draft"] as? Bool) != true,
              (object["prerelease"] as? Bool) != true,
              let tag = object["tag_name"] as? String,
              let version = SemanticVersion.parse(tag) else {
            return nil
        }
        return LatestRelease(version: version, tagName: tag)
    }

    public enum Result: Equatable, Sendable {
        /// The running build is the latest, or newer (a local build ahead of any release).
        case upToDate
        case updateAvailable(version: String, url: URL)
        /// The running build's version could not be parsed (e.g. an unstamped dev build), so no claim
        /// is made either way and nothing is shown.
        case unknown
    }

    /// Whether `latest` (from `repo`) is newer than the running `currentVersion`. When it is, the
    /// release-page URL is built from the fixed template with the validated tag; if that URL
    /// cannot be safely built, the result is `.unknown` so nothing is shown.
    public static func evaluate(currentVersion: String, latest: LatestRelease, repo: String) -> Result {
        guard let current = SemanticVersion.parse(currentVersion) else { return .unknown }
        guard current < latest.version else { return .upToDate }
        guard let url = releasePageURL(repo: repo, tag: latest.tagName) else { return .unknown }
        return .updateAvailable(version: latest.version.description, url: url)
    }
}
