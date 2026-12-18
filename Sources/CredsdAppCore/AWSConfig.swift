import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// A single AWS profile parsed from ~/.aws/config, described only by non-secret metadata.
public struct AWSProfile: Codable, Sendable, Equatable, Identifiable {
    public var id: String { name }
    public let name: String
    /// The credsd credential referenced by `creds get --credential <name>`.
    public let credentialName: String?
    /// The raw account id is kept only for backend calls; it is masked in every log and UI surface.
    public let accountID: String?
    public let roleName: String?
    /// The `region = …` the profile declares in ~/.aws/config, or nil when it declares none. Shown
    /// on each role row; never guessed.
    public let region: String?

    public init(
        name: String,
        credentialName: String?,
        accountID: String?,
        roleName: String?,
        region: String? = nil
    ) {
        self.name = name
        self.credentialName = credentialName
        self.accountID = accountID
        self.roleName = roleName
        self.region = region
    }
}

/// The ONE INI section-header parser. Every scan of `~/.aws/config` headers goes through
/// here, so the rules for what counts as a `[section]` live in a single place: a trailing `\r`
/// (CRLF files) is trimmed, a trailing `# comment` after the `]` is dropped, and the inner text has
/// its internal whitespace collapsed so `[profile  foo]` (two spaces) and `[profile foo]` compare equal.
public enum INIHeader {
    /// The normalised section name of a header line, or nil if the line is not a `[section]` header.
    public static func sectionName(from rawLine: String) -> String? {
        var line = rawLine
        if line.hasSuffix("\r") { line.removeLast() }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        // configparser's section regex `\[(?P<header>.+)\]` is greedy, so the header runs to the LAST
        // `]` on the line, not the first. Real section names never contain `]`, so this matches the
        // common case and only differs on pathological headers.
        guard trimmed.hasPrefix("["), let close = trimmed.lastIndex(of: "]") else { return nil }
        let inner = trimmed[trimmed.index(after: trimmed.startIndex)..<close].trimmingCharacters(in: .whitespaces)
        return inner.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
    }
}

/// The ONE `key = value` / `key : value` splitter for `~/.aws/config` lines. configparser (and the
/// AWS CLI's botocore parser) accept either delimiter, so every key/value scan goes through here
/// rather than hand-splitting on `=` in each caller. The delimiter is whichever of `=` or `:`
/// appears first; the key is trimmed, lowercased, and must be non-empty with no internal whitespace;
/// the value is the trimmed remainder. Returns nil for a comment, a `[section]`, or any line without
/// a usable `key<delimiter>value` shape.
public enum INILine {
    public static func keyValue(_ rawLine: String) -> (key: String, value: String)? {
        var line = rawLine
        if line.hasSuffix("\r") { line.removeLast() }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let delimiter = trimmed.firstIndex(where: { $0 == "=" || $0 == ":" }) else { return nil }
        let key = trimmed[..<delimiter].trimmingCharacters(in: .whitespaces)
        if key.isEmpty || key.contains(where: { $0 == " " || $0 == "\t" }) { return nil }
        let value = trimmed[trimmed.index(after: delimiter)...].trimmingCharacters(in: .whitespaces)
        return (key.lowercased(), value)
    }
}

/// Parses AWS shared config files (~/.aws/config). It reads only non-secret metadata from
/// `credential_process = creds get ...` lines.
public enum AWSConfigParser {
    public static func parse(_ text: String) -> [AWSProfile] {
        var profiles: [AWSProfile] = []
        var currentName: String?
        var credentialProcess: String?
        var region: String?

        func flush() {
            guard let name = currentName else { return }
            let parsed = parseCredentialProcess(credentialProcess)
            profiles.append(
                AWSProfile(
                    name: name,
                    credentialName: parsed.credential,
                    accountID: parsed.accountID,
                    roleName: parsed.role,
                    region: region
                )
            )
        }

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if let section = INIHeader.sectionName(from: String(rawLine)) {
                flush()
                currentName = profileName(fromSection: section)
                credentialProcess = nil
                region = nil
                continue
            }
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if currentName == nil { continue }
            if let value = value(of: "credential_process", in: line) { credentialProcess = value; continue }
            if let value = value(of: "region", in: line) { region = value; continue }
        }
        flush()
        return profiles
    }

    /// The exact `credential_process` VALUE (the verbatim text after `=`, trimmed) declared by the
    /// `[profile name]` (or `[default]`) section in `text`, or nil when that profile is absent or
    /// declares no `credential_process`. Click-to-activate copies this into the managed `[default]`
    /// instead of rebuilding the command, so the active default always matches the profile the user
    /// clicked — same creds binary path, same arguments — rather than a path the app guessed.
    public static func credentialProcessValue(forProfile name: String, in text: String) -> String? {
        var current: String?
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let raw = String(rawLine)
            if let section = INIHeader.sectionName(from: raw) {
                current = profileName(fromSection: section)
                continue
            }
            guard current == name else { continue }
            if let found = value(of: "credential_process", in: raw.trimmingCharacters(in: .whitespaces)) {
                return found
            }
        }
        return nil
    }

    /// The profile name a normalised section header refers to: `default` as-is, `profile foo` → `foo`,
    /// and any other section (e.g. `sso-session foo`) kept verbatim.
    static func profileName(fromSection section: String) -> String {
        if section == "default" { return "default" }
        if section.hasPrefix("profile ") {
            return String(section.dropFirst("profile ".count)).trimmingCharacters(in: .whitespaces)
        }
        return section
    }

    private static func value(of key: String, in line: String) -> String? {
        guard let parsed = INILine.keyValue(line), parsed.key == key else { return nil }
        return parsed.value
    }

    struct CredentialProcessFields {
        var credential: String?
        var accountID: String?
        var role: String?
    }

    static func parseCredentialProcess(_ command: String?) -> CredentialProcessFields {
        guard let command, command.contains("creds get") else { return CredentialProcessFields() }
        let tokens = command.split(separator: " ").map(String.init)
        var fields = CredentialProcessFields()
        var index = 0
        while index < tokens.count {
            switch tokens[index] {
            case "--credential": fields.credential = tokens[safe: index + 1]; index += 2
            case "--account", "--account-id": fields.accountID = tokens[safe: index + 1]; index += 2
            case "--role", "--role-name": fields.role = tokens[safe: index + 1]; index += 2
            default: index += 1
            }
        }
        return fields
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// Loads AWS profiles and resolves the active profile. Writes are guarded: ~/.aws/credentials is
/// never written, and any ~/.aws/config change goes through `safeWrite` (backup + diff + atomic).
public enum AWSConfigFile {
    public static func configURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let override = environment["AWS_CONFIG_FILE"], !override.isEmpty {
            return URL(fileURLWithPath: AppConfigStore.expandTilde(override))
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".aws/config")
    }

    /// The shared credentials file (`~/.aws/credentials` by default), honoring
    /// `AWS_SHARED_CREDENTIALS_FILE` exactly as the AWS CLI does — the twin of `configURL`. The
    /// own-default check must read this through the same resolver the writer uses, so a user
    /// who points AWS_SHARED_CREDENTIALS_FILE elsewhere is still detected as having their own default.
    public static func credentialsURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let override = environment["AWS_SHARED_CREDENTIALS_FILE"], !override.isEmpty {
            return URL(fileURLWithPath: AppConfigStore.expandTilde(override))
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".aws/credentials")
    }

    public enum ReadError: Error, Equatable, CustomStringConvertible {
        case notUTF8
        public var description: String {
            "~/.aws/config is not valid UTF-8; credsd-app will not rewrite it."
        }
    }

    /// decodes config bytes strictly as UTF-8, throwing rather than lossily replacing invalid
    /// bytes. credsd-app merges and rewrites ~/.aws/config, so a lossy decode would silently corrupt a
    /// non-UTF-8 file on write; refusing up front leaves it byte-identical.
    public static func decodeText(_ data: Data) throws -> String {
        guard let text = String(data: data, encoding: .utf8) else { throw ReadError.notUTF8 }
        return text
    }

    public enum WriteError: Error, Equatable, CustomStringConvertible {
        case refusedCredentialsFile
        case changedSincePreview
        case refusedSymlink
        case invalidConfig(String)

        public var description: String {
            switch self {
            case .refusedCredentialsFile:
                return "Refused: credsd-app never writes ~/.aws/credentials."
            case .changedSincePreview:
                return "~/.aws/config changed since the preview was built. Nothing was written; run Update account list again."
            case .refusedSymlink:
                return "Refused: the config path is a symbolic link. credsd-app will not write through a symlink."
            case .invalidConfig(let detail):
                return "Refused: the new ~/.aws/config would not parse, so nothing was written. \(detail)"
            }
        }
    }

    public struct SafeWriteOutcome: Sendable, Equatable {
        public let backupPath: String?
        public let diff: String
    }

    /// How the one validating writer checks the new text. There is no "skip validation" mode — the
    /// writer always validates — only a choice of HOW strict to be.
    public enum WriteValidation: Sendable, Equatable {
        /// Require the entire new file to parse. The default for every normal write.
        case wholeFile
        /// Require only that the write introduces no NEW parse error: accept the new text when it
        /// parses, OR when `previous` already failed to parse. Used for deactivation and launch
        /// self-repair, which rewrite only credsd-app's managed block, so a user's pre-existing error
        /// elsewhere in the file can never block emptying `[default]`.
        case notWorseThan(previous: String)
    }

    /// The file's bytes, or empty when it does not exist. Any other read error throws, so a config
    /// that exists but cannot be read is never mistaken for an empty one and overwritten.
    public static func readIfPresent(_ url: URL) throws -> Data {
        do {
            return try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return Data()
        }
    }

    /// Hashes the EXACT bytes supplied, so a preview hashes the same bytes it merged rather
    /// than re-reading the file and risking a hash of different bytes.
    public static func contentHash(of data: Data) -> String {
        #if canImport(CryptoKit)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #else
        return "\(data.count):\(data.hashValue)"
        #endif
    }

    /// Writes new config text after backing up the existing file with a timestamp suffix.
    /// Refuses any path ending in `/credentials`. If `expectedHash` is given and the file changed
    /// since it was computed, the write is refused (TOCTOU guard). Returns the backup path and diff.
    @discardableResult
    public static func safeWrite(
        newContents: String,
        to url: URL,
        expectedHash: String? = nil,
        validation: WriteValidation = .wholeFile,
        now: Date = Date()
    ) throws -> SafeWriteOutcome {
        // Refuse when the target FILE itself is a symbolic link (a symlink-redirect attack on the
        // write), before resolving. An intermediate directory symlink is still followed.
        if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
            throw WriteError.refusedSymlink
        }
        let target = AppConfigStore.resolvingSymlink(url)
        if target.lastPathComponent == "credentials" {
            throw WriteError.refusedCredentialsFile
        }
        // The path checks come first (never write the credentials file, never follow a symlink);
        // then the one validating writer validates the new text with the strict INI validator, so a
        // block the AWS CLI can't parse is refused, not written.
        if case .failure(let error) = AWSConfigValidator.validate(newContents) {
            let previousAlreadyInvalid: Bool
            switch validation {
            case .wholeFile:
                previousAlreadyInvalid = false
            case .notWorseThan(let previous):
                // Only tolerate the new error when the previous text was ALSO invalid, so a write
                // that merely rewrites the managed block is never blocked by the user's pre-existing
                // error elsewhere — but a write that newly breaks a previously valid file is refused.
                previousAlreadyInvalid = !AWSConfigValidator.isValid(previous)
            }
            if !previousAlreadyInvalid {
                throw WriteError.invalidConfig(error.description)
            }
        }
        // one read of the current bytes: an unreadable file throws here instead of passing the hash
        // check as "empty" and being replaced.
        let current = try readIfPresent(target)
        let currentHash = contentHash(of: current)
        if let expectedHash, currentHash != expectedHash {
            throw WriteError.changedSincePreview
        }
        var backupPath: String?
        if FileManager.default.fileExists(atPath: target.path) {
            backupPath = try backUpOncePerDay(target, now: now)
        }
        let diff = ConfigDiff.unified(old: String(decoding: current, as: UTF8.self), new: newContents,
                                      label: target.lastPathComponent)
        let beforeSha8 = String(currentHash.prefix(8))
        let newData = Data(newContents.utf8)
        try FileSafety.writeAtomicPrivate(newData, to: target)
        let afterSha8 = String(contentHash(of: newData).prefix(8))
        // Log the path and sha8 before/after — never the file contents (hard logging rule).
        Diagnostics.shared.event(.config, "config.write",
                                 fields: [.path("path", target.path), .sha8("before", beforeSha8), .sha8("after", afterSha8)],
                                 level: .notice)
        return SafeWriteOutcome(backupPath: backupPath, diff: diff)
    }

    /// How many dated backups of a file to keep. Older `<name>.bak-YYYYMMDD` files are pruned so the
    /// per-day backups cannot grow without bound.
    static let backupsToKeep = 7

    /// Keep ONE rolling backup per file per day, `<name>.bak-YYYYMMDD`. The first write of the day
    /// preserves the pre-change file; later writes that day do not clobber that day's anchor. After
    /// making today's backup, prune to the newest `backupsToKeep` dated backups so they do not
    /// accumulate forever. Returns the backup path (just created or already present for today).
    @discardableResult
    public static func backUpOncePerDay(_ target: URL, now: Date = Date()) throws -> String {
        let fileManager = FileManager.default
        let directory = target.deletingLastPathComponent()
        let backup = directory.appendingPathComponent("\(target.lastPathComponent).bak-\(dayStamp(now))")
        if !fileManager.fileExists(atPath: backup.path) {
            try fileManager.copyItem(at: target, to: backup)
        }
        pruneOldBackups(of: target, in: directory, keeping: backupsToKeep)
        return backup.path
    }

    /// Deletes the oldest dated backups of `target`, keeping the newest `keep`. Backups sort by their
    /// `YYYYMMDD` suffix, which is lexicographically ordered the same as chronologically.
    private static func pruneOldBackups(of target: URL, in directory: URL, keeping keep: Int) {
        let fileManager = FileManager.default
        let prefix = "\(target.lastPathComponent).bak-"
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return }
        let backups = names.filter { $0.hasPrefix(prefix) }.sorted()
        guard backups.count > keep else { return }
        for stale in backups.dropLast(keep) {
            try? fileManager.removeItem(at: directory.appendingPathComponent(stale))
        }
    }

    static func dayStamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd"
        return formatter.string(from: date)
    }
}

/// Hardened local file writes: create the temp file with private permissions, keep the original
/// mode when replacing an existing file, and fail on a chmod error instead of swallowing it.
public enum FileSafety {
    public enum FileError: Error, Equatable, CustomStringConvertible {
        case chmodFailed(String)
        case notRegularFile(String)
        case notOwnedByCurrentUser(String)
        case groupOrWorldWritable(String)
        case writableParentDirectory(String)

        public var description: String {
            switch self {
            case .chmodFailed(let d): return d
            case .notRegularFile(let n): return "\(n) is not a regular file; refusing to load it."
            case .notOwnedByCurrentUser(let n): return "\(n) is not owned by you; refusing to load it."
            case .groupOrWorldWritable(let n): return "\(n) is group- or world-writable; fix its permissions (chmod 600) before credsd-app will load it."
            case .writableParentDirectory(let n): return "the folder holding \(n) is group- or world-writable; fix it (chmod 700) before credsd-app will load it."
            }
        }
    }

    /// Creates a directory (and parents) with mode 0700 so credsd-app state is not world-readable.
    public static func ensurePrivateDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    /// Writes `data` to `url` atomically. the temp file is created 0600 AT CREATION with
    /// `O_CREAT|O_EXCL|O_NOFOLLOW` (a fresh file, never following a symlink), so its bytes are never
    /// briefly world-readable. An existing destination's mode is preserved; otherwise 0600 is kept.
    /// The temp file is fsync'd before the rename, so a crash leaves either the old file or the new
    /// one, never an empty one. (On macOS fsync does not flush the drive's own cache, so this is not
    /// a guarantee against power loss.) A failed write, chmod, flush or close throws
    /// and leaves the destination untouched.
    public static func writeAtomicPrivate(_ data: Data, to url: URL) throws {
        let fileManager = FileManager.default
        let existingMode = (try? fileManager.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? nil
        let mode = mode_t(existingMode ?? 0o600)
        let temp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).tmp-\(UUID().uuidString)")

        let descriptor = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else {
            throw FileError.chmodFailed("could not create temp for \(url.lastPathComponent) (errno \(errno))")
        }
        var writeErrno: Int32 = 0
        if !data.isEmpty {
            data.withUnsafeBytes { raw in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
                var offset = 0
                while offset < data.count {
                    let written = write(descriptor, base.advanced(by: offset), data.count - offset)
                    if written <= 0 { writeErrno = errno; break }
                    offset += written
                }
            }
        }
        if writeErrno == 0, mode != 0o600, fchmod(descriptor, mode) != 0 { writeErrno = errno }
        if writeErrno == 0, fsync(descriptor) != 0 { writeErrno = errno }
        if close(descriptor) != 0, writeErrno == 0 { writeErrno = errno }
        if writeErrno != 0 {
            try? fileManager.removeItem(at: temp)
            throw FileError.chmodFailed("write to temp for \(url.lastPathComponent) failed (errno \(writeErrno))")
        }
        // POSIX rename atomically replaces the destination on the same filesystem, and behaves
        // identically on Linux and macOS (unlike FileManager.replaceItemAt on Linux).
        if rename(temp.path, url.path) != 0 {
            let code = errno
            try? fileManager.removeItem(at: temp)
            throw FileError.chmodFailed("rename to \(url.lastPathComponent) failed (errno \(code))")
        }
    }

    /// refuse to load a sensitive file unless it is a regular file, owned by the current user,
    /// has no group/other write bits, and sits in a directory that is not group- or world-writable.
    /// A missing file is allowed (first run); the caller treats that as "no config yet".
    public static func assertSafeToLoad(_ url: URL) throws {
        let fileManager = FileManager.default
        let name = url.lastPathComponent
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return }

        func posix(_ path: String) throws -> (mode: Int, uid: Int, isRegular: Bool, isDir: Bool) {
            let attributes = try fileManager.attributesOfItem(atPath: path)
            let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
            let uid = (attributes[.ownerAccountID] as? NSNumber)?.intValue ?? -1
            let type = attributes[.type] as? FileAttributeType
            return (mode, uid, type == .typeRegular, type == .typeDirectory)
        }

        let file = try posix(url.path)
        guard file.isRegular else { throw FileError.notRegularFile(name) }
        if file.uid != Int(getuid()) { throw FileError.notOwnedByCurrentUser(name) }
        if file.mode & 0o022 != 0 { throw FileError.groupOrWorldWritable(name) }

        let parent = url.deletingLastPathComponent()
        if let dir = try? posix(parent.path), dir.isDir, dir.mode & 0o022 != 0 {
            throw FileError.writableParentDirectory(name)
        }
    }
}
