import Foundation

/// Reads existing `[sso-session <name>]` blocks from ~/.aws/config so first run can prefill the start
/// URL and SSO region from a session the user already has, instead of asking for values the
/// file already contains. Read-only: it never writes and ignores credential_process/secret lines.
public enum SsoSessionReader {
    public struct Session: Sendable, Equatable, Identifiable {
        public var id: String { name }
        public let name: String
        public let startURL: String?
        public let ssoRegion: String?
        public init(name: String, startURL: String?, ssoRegion: String?) {
            self.name = name
            self.startURL = startURL
            self.ssoRegion = ssoRegion
        }
    }

    /// Every `[sso-session …]` block in the config text, with the start URL and region it declares.
    public static func sessions(in text: String) -> [Session] {
        var result: [Session] = []
        var currentName: String?
        var startURL: String?
        var ssoRegion: String?

        func flush() {
            guard let name = currentName else { return }
            result.append(Session(name: name, startURL: startURL, ssoRegion: ssoRegion))
        }

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if let section = INIHeader.sectionName(from: String(rawLine)) {
                flush()
                if section.hasPrefix("sso-session ") {
                    currentName = String(section.dropFirst("sso-session ".count)).trimmingCharacters(in: .whitespaces)
                } else {
                    currentName = nil
                }
                startURL = nil
                ssoRegion = nil
                continue
            }
            guard currentName != nil else { continue }
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if let value = iniValue(of: "sso_start_url", in: line) { startURL = value }
            else if let value = iniValue(of: "sso_region", in: line) { ssoRegion = value }
        }
        flush()
        return result
    }

    /// The first session that declares both a valid start URL and a valid region — the best candidate
    /// to prefill the first-run integration from. nil when none qualifies.
    public static func firstUsable(in text: String) -> Session? {
        sessions(in: text).first { session in
            guard let startURL = session.startURL, let region = session.ssoRegion else { return false }
            return IntegrationValidation.isValidStartURL(startURL) && IntegrationValidation.isValidRegion(region)
        }
    }

    private static func iniValue(of key: String, in line: String) -> String? {
        guard line.hasPrefix(key) else { return nil }
        let remainder = line.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
        guard remainder.hasPrefix("=") else { return nil }
        return String(remainder.dropFirst()).trimmingCharacters(in: .whitespaces)
    }
}

/// Writes a managed `[sso-session <name>]` block into ~/.aws/config so first run can create the
/// sso-session Refresh roles needs without hand-editing the file. Every value is validated and the write is
/// atomic with a backup and a TOCTOU guard; only credsd-app's own markers are touched.
public enum SsoSessionCoordinator {
    public enum SessionError: Error, Equatable, CustomStringConvertible {
        case invalidSessionName
        case invalidStartURL
        case invalidRegion

        public var description: String {
            switch self {
            case .invalidSessionName: return "The sso-session name has unexpected characters."
            case .invalidStartURL: return "The start URL is not a valid AWS IAM Identity Center URL."
            case .invalidRegion: return "The SSO region is not a valid AWS region."
            }
        }
    }

    @discardableResult
    public static func ensureSession(
        sessionName: String,
        startURL: String,
        ssoRegion: String,
        configURL: URL,
        now: Date = Date()
    ) throws -> AWSConfigFile.SafeWriteOutcome {
        guard ConfigValueValidator.isValidProfileName(sessionName) else { throw SessionError.invalidSessionName }
        guard IntegrationValidation.isValidStartURL(startURL) else { throw SessionError.invalidStartURL }
        guard IntegrationValidation.isValidRegion(ssoRegion) else { throw SessionError.invalidRegion }
        // Read the bytes ONCE, then hash and decode those same bytes, so the TOCTOU hash matches the
        // text actually merged.
        let existingData = (try? Data(contentsOf: configURL)) ?? Data()
        let existing = try AWSConfigFile.decodeText(existingData)
        let hash = AWSConfigFile.contentHash(of: existingData)
        let block = ManagedConfigBlock.renderSsoSession(sessionName: sessionName, startURL: startURL, ssoRegion: ssoRegion)
        try ManagedConfigBlock.assertNoSectionConflict(newBlock: block, existingConfig: existing)
        let merged = try ManagedConfigBlock.merge(
            existingConfig: existing,
            newBlock: block,
            integrationID: ManagedConfigBlock.ssoSessionBlockID(sessionName: sessionName)
        )
        return try AWSConfigFile.safeWrite(newContents: merged, to: configURL, expectedHash: hash, now: now)
    }
}
