import Foundation

/// The Agent policy (creds boundary) flow, Core and testable. The app loads a JSON policy
/// file, checks it locally, previews it, then runs `creds boundary set --credential <agent>
/// --policy file://<temp>`; it never runs `creds get` and never logs the policy body or its path.
///
/// creds v0.4.0 facts this respects:
///  - the policy is one IAM policy document, at most 2,048 bytes once compacted;
///  - a first boundary needs no approval (it only removes permissions); replace/remove are gated;
///  - creds tries the policy with AWS before storing it, using a live session.
/// Refs:
///  https://github.com/aws/credential-daemon/blob/v0.4.0/docs/reference/commands.md#creds-boundary-set
///  https://github.com/aws/credential-daemon/blob/v0.4.0/docs/presence.md
public enum AgentPolicy {
    /// creds' compacted-policy size limit.
    public static let maxBytes = 2048

    /// The read-only IAM verb prefixes. An allowed action whose verb is none of these (or that is a
    /// wildcard) "may allow changes" — advice only, shown amber. Order is irrelevant; prefix match.
    public static let readOnlyVerbs = ["Get", "List", "Describe", "BatchGet", "View",
                                       "Search", "Lookup", "Query", "Scan", "Select", "Head", "Check"]

    public enum ValidationError: Error, Equatable, CustomStringConvertible {
        case notUTF8
        case invalidJSON
        case notObject
        case missingVersion
        case emptyStatement
        case tooLarge(bytes: Int)

        public var description: String {
            switch self {
            case .notUTF8, .invalidJSON: return UIText.PolicyFlow.invalidJSON
            case .notObject, .missingVersion, .emptyStatement: return UIText.PolicyFlow.missingStatement
            case .tooLarge(let bytes): return UIText.PolicyFlow.tooBig(bytes: bytes)
            }
        }
    }

    /// A checked policy: the exact compacted bytes that will be written and run, their size, and the
    /// allow/deny actions for the preview and the read-only heuristic.
    public struct Checked: Sendable, Equatable {
        public let compacted: Data
        public let byteCount: Int
        public let allowActions: [String]
        public let denyActions: [String]
        /// true when an `Allow` statement uses `NotAction` or `NotResource`. A negated set
        /// grants everything it does NOT list, which the plain read-only verb check cannot reason
        /// about, so such a policy is always flagged "may allow changes" (advisory, amber).
        public let allowUsesNegation: Bool

        public init(compacted: Data, byteCount: Int, allowActions: [String], denyActions: [String],
                    allowUsesNegation: Bool = false) {
            self.compacted = compacted
            self.byteCount = byteCount
            self.allowActions = allowActions
            self.denyActions = denyActions
            self.allowUsesNegation = allowUsesNegation
        }

        public var mayAllowChanges: Bool {
            allowUsesNegation || AgentPolicy.mayAllowChanges(allowActions: allowActions)
        }
    }

    /// Local check (pure): valid UTF-8 JSON, a single object with a non-empty `Version` and a
    /// non-empty `Statement`, compacting to `maxBytes` or fewer. Returns the compacted bytes so what
    /// is previewed is byte-for-byte what is written and run.
    public static func check(_ data: Data) -> Result<Checked, ValidationError> {
        guard String(data: data, encoding: .utf8) != nil else { return .failure(.notUTF8) }
        let object: Any
        do { object = try JSONSerialization.jsonObject(with: data) } catch { return .failure(.invalidJSON) }
        guard let json = object as? [String: Any] else { return .failure(.notObject) }
        guard let version = json["Version"] as? String, !version.isEmpty else { return .failure(.missingVersion) }

        let statements = normalizedStatements(json["Statement"])
        guard !statements.isEmpty else { return .failure(.emptyStatement) }

        let serialized: Data
        do { serialized = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]) }
        catch { return .failure(.invalidJSON) }
        // JSONSerialization escapes every "/" as "\/": valid JSON, but not how an IAM policy is
        // written or run, and it inflates the size the policy is checked against. Undo just
        // the slash escaping so the size check and the returned compacted bytes match the real policy.
        let compacted = unescapingForwardSlashes(serialized)
        guard compacted.count <= maxBytes else { return .failure(.tooLarge(bytes: compacted.count)) }

        var allow: [String] = []
        var deny: [String] = []
        var allowUsesNegation = false
        for statement in statements {
            let effect = (statement["Effect"] as? String) ?? ""
            let actions = normalizedActions(statement["Action"])
            if effect == "Deny" {
                deny.append(contentsOf: actions)
            } else if effect == "Allow" {
                allow.append(contentsOf: actions)
                // an Allow that grants by exclusion (NotAction / NotResource) permits
                // everything it does not name, so it can never be assumed read-only.
                if !normalizedActions(statement["NotAction"]).isEmpty
                    || !normalizedActions(statement["NotResource"]).isEmpty {
                    allowUsesNegation = true
                }
            }
        }
        return .success(Checked(compacted: compacted, byteCount: compacted.count,
                                allowActions: allow, denyActions: deny, allowUsesNegation: allowUsesNegation))
    }

    /// Undoes only JSONSerialization's `/` -> `\/` escaping, scanning escape sequences so an escaped
    /// backslash (`\\`) is copied whole and never split — the one correct way to drop slash escapes
    /// without corrupting any other content. Returns the input unchanged if it is not UTF-8.
    static func unescapingForwardSlashes(_ data: Data) -> Data {
        let bytes = Array(data)
        let backslash = UInt8(ascii: "\\")
        let slash = UInt8(ascii: "/")
        var out = [UInt8]()
        out.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == backslash, index + 1 < bytes.count {
                let next = bytes[index + 1]
                if next == slash {
                    out.append(slash)
                } else {
                    // Copy any other escape (\\, \", \n, ...) whole so \\ is never split apart.
                    out.append(byte)
                    out.append(next)
                }
                index += 2
                continue
            }
            out.append(byte)
            index += 1
        }
        return Data(out)
    }

    /// Whether any ALLOWED action may permit a change — a wildcard (`*` or `service:*`) or a verb
    /// outside `readOnlyVerbs`. Deny actions never make a policy "allow changes". Advice only.
    public static func mayAllowChanges(allowActions: [String]) -> Bool {
        for action in allowActions {
            if action == "*" { return true }
            if action.hasSuffix(":*") { return true }
            let verb: Substring
            if let colon = action.firstIndex(of: ":") { verb = action[action.index(after: colon)...] } else { verb = Substring(action) }
            let isReadOnly = readOnlyVerbs.contains { verb.hasPrefix($0) }
            if !isReadOnly { return true }
        }
        return false
    }

    private static func normalizedStatements(_ value: Any?) -> [[String: Any]] {
        if let array = value as? [[String: Any]] { return array }
        if let single = value as? [String: Any] { return [single] }
        return []
    }

    private static func normalizedActions(_ value: Any?) -> [String] {
        if let array = value as? [String] { return array }
        if let single = value as? String { return [single] }
        return []
    }
}

/// Writes checked policy bytes to a short-lived private temp file so `creds boundary set --policy
/// file://<path>` runs exactly the previewed bytes. The directory is created 0700 and the file 0600
/// with `O_CREAT|O_EXCL|O_NOFOLLOW` (fresh, never following a symlink). The path is never logged.
public enum PolicyTempFile {
    /// Runs `body` with a temp file holding `data`, then always removes the file and its directory.
    public static func withTempFile<T>(_ data: Data, _ body: (URL) throws -> T) throws -> T {
        let url = try create(data)
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
        return try body(url)
    }

    /// Creates the temp file and returns its URL. Exposed for tests (mode/O_EXCL assertions); callers
    /// should prefer `withTempFile` so cleanup is guaranteed.
    public static func create(_ data: Data) throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("credsd-app-policy-\(UUID().uuidString)", isDirectory: true)
        try FileSafety.ensurePrivateDirectory(dir)
        let fileURL = dir.appendingPathComponent("policy.json")
        do {
            let fd = open(fileURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw FileSafety.FileError.chmodFailed("could not create policy temp file (errno \(errno))") }
            defer { close(fd) }
            var offset = 0
            try data.withUnsafeBytes { raw in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
                while offset < data.count {
                    let written = write(fd, base.advanced(by: offset), data.count - offset)
                    if written <= 0 { throw FileSafety.FileError.chmodFailed("write to policy temp file failed (errno \(errno))") }
                    offset += written
                }
            }
        } catch {
            // the caller gets no URL to clean up, so a failed write removes the directory it made
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
        return fileURL
    }
}

/// The outcome of a `creds boundary set` / `unset`, parsed from its stdout/stderr and exit code.
///
/// NOTE: creds v0.4.0 documents the gated-approval behaviour (presence key or `sudo creds request
/// approve <ID>`) but the exact stdout wording is not pinned in the docs, so this parser recognises a
/// small set of markers and is covered by fixtures; the observed format is reported, not guessed in
/// code paths that would mishandle an unknown shape (an unrecognised non-zero exit is `.failed`).
public enum CredsBoundaryOutcome: Sendable, Equatable {
    case saved
    case pendingApproval(requestID: String)
    case rejectedByAWS(reason: String)
    case failed(reason: String)

    /// A public reason enum for logging (never carries the policy body, path or AWS detail text).
    public enum Reason: String, Sendable { case saved, pendingApproval = "pending_approval", rejected, failed }
    public var reason: Reason {
        switch self {
        case .saved: return .saved
        case .pendingApproval: return .pendingApproval
        case .rejectedByAWS: return .rejected
        case .failed: return .failed
        }
    }
}

public enum CredsBoundaryParser {
    /// A request id as it appears after "approve" in `sudo creds request approve <ID>`, or after
    /// "request id:". Ids are a run of letters, digits and dashes (e.g. `req-1a2b3c`); to avoid
    /// capturing an ordinary word, the id must contain a digit or a dash (checked after matching).
    private static let requestID = try! NSRegularExpression(
        pattern: #"(?:approve|request\s*id)[:\s]+([A-Za-z0-9][A-Za-z0-9-]{3,})"#,
        options: [.caseInsensitive])

    public static func parse(stdout: String, stderr: String, exitCode: Int32) -> CredsBoundaryOutcome {
        let combined = stdout + "\n" + stderr
        let lower = combined.lowercased()

        if let id = firstMatch(requestID, in: combined),
           id.contains(where: { $0 == "-" || $0.isNumber }),
           lower.contains("approv") || lower.contains("pending") || lower.contains("request") {
            return .pendingApproval(requestID: id)
        }
        if lower.contains("reject") || lower.contains("malformedpolicy") || lower.contains("invalid policy")
            || lower.contains("not authorized") || lower.contains("accessdenied") {
            return .rejectedByAWS(reason: AccountMasker.maskTwelveDigitIDs(in: firstNonEmptyLine(stderr, stdout)))
        }
        if exitCode == 0 { return .saved }
        return .failed(reason: AccountMasker.maskTwelveDigitIDs(in: firstNonEmptyLine(stderr, stdout)))
    }

    private static func firstMatch(_ regex: NSRegularExpression, in text: String) -> String? {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range), match.numberOfRanges > 1,
              let r = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }

    private static func firstNonEmptyLine(_ primary: String, _ fallback: String) -> String {
        let line = (primary + "\n" + fallback)
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        return line ?? "creds reported no detail."
    }
}
