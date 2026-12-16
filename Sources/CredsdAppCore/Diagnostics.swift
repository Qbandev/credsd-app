import Foundation
#if canImport(os)
import os
#endif

/// The logging subsystem, equal to the app bundle id. Placeholder prefix (`com.example.*`); change
/// it together with `packaging/Info.plist` CFBundleIdentifier when you adopt your own domain. The
/// macOS app passes `Bundle.main.bundleIdentifier` so Unified Logging groups under the real id.
public let credsdAppBundleIdentifier = "io.github.qbandev.credsd-app"

/// The Unified Logging categories (one per subsystem area). Enum-like, so safe to log `.public`.
public enum LogCategory: String, Sendable, CaseIterable {
    case gate, roleRefresh, sso, creds, config, app
}

/// Unified Logging levels. `notice` is the default **persisted** type: Apple keeps `notice` (and
/// above) in the on-disk store so it survives after the fact, while `debug`/`info` may be memory-only
/// unless a profile is installed — which is why nothing showed up in `log show` before.
/// Ref: https://developer.apple.com/documentation/os/oslogtype
public enum LogLevel: String, Sendable {
    case debug, info, notice, error
}

/// A log field whose value is safe to record **publicly** (visible in Unified Logging without a
/// configuration profile). Only these typed shapes are allowed — enum values, counts, exit codes,
/// durations, binary paths and short (8-char) shas — so a call site cannot accidentally publish a
/// secret. Everything else dynamic goes through `detail`, which is always private and redacted.
public struct LogField: Sendable, Equatable {
    public let rendered: String
    private init(_ rendered: String) { self.rendered = rendered }

    public static func count(_ key: String, _ value: Int) -> LogField { LogField("\(key)=\(value)") }
    public static func exitCode(_ value: Int32) -> LogField { LogField("exit=\(value)") }
    public static func durationMs(_ value: Int) -> LogField { LogField("ms=\(value)") }
    public static func flag(_ key: String, _ value: Bool) -> LogField { LogField("\(key)=\(value)") }
    /// A binary/file path (the allowlist treats paths as public).
    public static func path(_ key: String, _ value: String) -> LogField { LogField("\(key)=\(value)") }
    /// The first 8 characters of a content hash.
    public static func sha8(_ key: String, _ value: String) -> LogField { LogField("\(key)=\(String(value.prefix(8)))") }
    /// A string-raw enum value (e.g. a tier, a source label, a rejection reason). Enforced to be an
    /// enum at the type level so free-form (possibly sensitive) strings cannot slip in.
    public static func enumValue<E: RawRepresentable>(_ key: String, _ value: E) -> LogField where E.RawValue == String {
        LogField("\(key)=\(value.rawValue)")
    }
    /// A fixed, code-controlled token or field name from a known vocabulary (e.g. the names of the
    /// settings fields that changed). Only compile-time constants belong here, never user input.
    public static func token(_ key: String, _ value: String) -> LogField { LogField("\(key)=\(value)") }
}

/// THE single redaction function every log line passes through, so nothing sensitive can reach
/// Unified Logging or the optional file. It masks 12-digit account ids, removes AWS access-key ids,
/// Bearer values, named secret fields (accessToken / SecretAccessKey / SessionToken / Token /
/// secret / password / authorization) and any base64-like run of 20+ characters. Call sites must
/// still never hand it an SSO token, credential JSON, `creds get` stdout, or the contents of
/// `~/.aws/config` or `config.json`; redaction is the backstop, not the policy.
public enum LogRedaction {
    private static func regex(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression {
        // Patterns are literals compiled once; force-unwrap is safe and surfaces a typo immediately.
        try! NSRegularExpression(pattern: pattern, options: options)
    }

    private static let fieldValue = regex(
        #"(?i)(access[_-]?token|secret[_-]?access[_-]?key|session[_-]?token|bearer[_-]?token|"?token"?|secret|password|authorization)("?\s*[:=]\s*"?)([^"\s,}]+)"#
    )
    private static let bearer = regex(#"(?i)\bBearer\s+\S+"#)
    private static let awsKey = regex(#"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#)
    // Any http(s) URL → `<url>`. A start URL leaks the org (and sometimes more) and must never reach
    // a log; only its host is ever shown, and only through `startURLHost`. Applied before base64ish,
    // which would otherwise eat only part of the URL.
    private static let url = regex(#"(?i)\bhttps?://[^\s]+"#)
    // backstop: a bare IAM Identity Center portal host (`org.awsapps.com`) leaks the org even
    // without a scheme, so it is masked to `<host>` after full URLs are collapsed above.
    private static let ssoPortalHost = regex(#"(?i)\b[a-z0-9][a-z0-9.-]*\.awsapps\.com\b"#)
    // An AWS SSO device/user code (`ABCD-EFGH`) → `<code>`. Never log a device code.
    private static let deviceCode = regex(#"\b[A-Z0-9]{4}-[A-Z0-9]{4}\b"#)
    // base64-like backstop. `/` is excluded so filesystem paths (which we DO log) are not eaten; a
    // real token split on `/` still leaves 20+ char runs that get redacted.
    private static let base64ish = regex(#"[A-Za-z0-9+_=-]{20,}"#)

    public static func redact(_ text: String) -> String {
        var result = text
        result = replace(url, in: result, template: "<url>")
        result = replace(ssoPortalHost, in: result, template: "<host>")
        result = replace(deviceCode, in: result, template: "<code>")
        result = replace(fieldValue, in: result, template: "$1$2<redacted>")
        result = replace(bearer, in: result, template: "Bearer <redacted>")
        result = replace(awsKey, in: result, template: "<redacted-key>")
        result = replace(base64ish, in: result, template: "<redacted>")
        return AccountMasker.maskTwelveDigitIDs(in: result)
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, template: String) -> String {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }

    /// The host of a start URL, with everything else dropped (the rule keeps only the host).
    public static func startURLHost(_ urlString: String) -> String {
        URL(string: urlString)?.host ?? "unknown-host"
    }
}

/// Lightweight, zero-dependency tracing. Mirrors every event to Apple Unified Logging (os.Logger)
/// and, when the user opts in, to a rotating file under `~/Library/Logs/credsd-app`. Every line goes
/// through `LogRedaction.redact`. The `event` argument is an enum-like constant (logged `.public`);
/// `detail` is dynamic and logged `.private`.
/// Ref: https://developer.apple.com/documentation/os/logger
public final class Diagnostics: @unchecked Sendable {
    public static let shared = Diagnostics()

    private let lock = NSLock()
    private var subsystem: String = credsdAppBundleIdentifier
    private var fileSink: DiagnosticFileSink?

    public init() {}

    /// Sets the subsystem (the app passes its real bundle id) and turns the file sink on or off.
    public func configure(subsystem: String? = nil, fileLoggingEnabled: Bool, directory: URL? = nil) {
        lock.lock(); defer { lock.unlock() }
        if let subsystem { self.subsystem = subsystem }
        if fileLoggingEnabled {
            let dir = directory ?? Diagnostics.defaultLogDirectory()
            fileSink = (try? DiagnosticFileSink(directory: dir))
        } else {
            fileSink = nil
        }
    }

    /// Free-text form: `event` is a public constant; `detail` is dynamic, private and redacted. Kept
    /// so the existing call sites compile unchanged; it delegates to the typed-fields form.
    public func event(_ category: LogCategory, _ event: String, _ detail: String? = nil, level: LogLevel = .info) {
        self.event(category, event, fields: [], detail: detail, level: level)
    }

    /// Typed form: `event` plus the allowlisted public `fields` are logged `.public` (so they are
    /// visible in `log show` without a profile); `detail` is dynamic, logged `.private`, and redacted.
    public func event(_ category: LogCategory, _ event: String, fields: [LogField], detail: String? = nil, level: LogLevel = .info) {
        let publicPart = AccountMasker.maskTwelveDigitIDs(in: ([event] + fields.map(\.rendered)).joined(separator: " "))
        let safeDetail = detail.map(LogRedaction.redact)
        #if canImport(os)
        emitOSLog(level: level, category: category, publicPart: publicPart, detail: safeDetail ?? "")
        #endif
        lock.lock()
        let sink = fileSink
        lock.unlock()
        guard let sink else { return }
        let composed = safeDetail.map { "\(publicPart) \($0)" } ?? publicPart
        sink.write(level: level, category: category, message: LogRedaction.redact(composed))
    }

    #if canImport(os)
    private func emitOSLog(level: LogLevel, category: LogCategory, publicPart: String, detail: String) {
        let logger = Logger(subsystem: subsystem, category: category.rawValue)
        switch level {
        case .debug: logger.debug("\(publicPart, privacy: .public) \(detail, privacy: .private)")
        case .info: logger.info("\(publicPart, privacy: .public) \(detail, privacy: .private)")
        case .notice: logger.notice("\(publicPart, privacy: .public) \(detail, privacy: .private)")
        case .error: logger.error("\(publicPart, privacy: .public) \(detail, privacy: .private)")
        }
    }
    #endif

    /// `~/Library/Logs/credsd-app` on macOS; a neutral per-user path elsewhere (Linux CI).
    ///
    /// a non-empty, **absolute** `CREDSDAPP_LOG_DIR` overrides the location. macOS Foundation
    /// resolves the home directory from the user database, not `$HOME`, so an isolated test run
    /// (scripts/install-check.sh) cannot otherwise point logging at a throwaway directory. The
    /// override only names the directory; the file is still created 0600 with
    /// `O_CREAT|O_EXCL|O_NOFOLLOW` under the same private-directory guard, so it never follows a
    /// symlink or weakens the file's permissions. A **relative** value is ignored (it would resolve
    /// against an unpredictable working directory), with a log line, and the default location is used.
    public static func defaultLogDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let override = environment["CREDSDAPP_LOG_DIR"], !override.isEmpty {
            if override.hasPrefix("/") {
                return URL(fileURLWithPath: override, isDirectory: true)
            }
            // Not calling Diagnostics.shared.event here: configure() holds its lock while resolving
            // this directory, and the shared logger's lock is not reentrant. Log straight to os.
            #if canImport(os)
            Logger(subsystem: credsdAppBundleIdentifier, category: LogCategory.config.rawValue)
                .error("CREDSDAPP_LOG_DIR must be an absolute path; ignoring the relative value and using the default log directory.")
            #endif
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        #if os(macOS)
        return home.appendingPathComponent("Library/Logs/credsd-app")
        #else
        return home.appendingPathComponent(".local/state/credsd-app/logs")
        #endif
    }
}

/// A rotating, append-only log file. Created 0600 with `O_CREAT|O_EXCL|O_NOFOLLOW` and reopened for
/// append with `O_NOFOLLOW`, so it never follows a symlink. Rotates at 1 MB keeping 3 files total.
public final class DiagnosticFileSink: @unchecked Sendable {
    private let lock = NSLock()
    private let fileURL: URL
    private let maxBytes: Int
    /// Total number of files kept, including the live one.
    private let keep: Int

    public init(directory: URL, fileName: String = "credsd-app.log", maxBytes: Int = 1_000_000, keep: Int = 3) throws {
        try FileSafety.ensurePrivateDirectory(directory)
        self.fileURL = directory.appendingPathComponent(fileName)
        self.maxBytes = maxBytes
        self.keep = max(1, keep)
    }

    public func write(level: LogLevel, category: LogCategory, message: String) {
        lock.lock(); defer { lock.unlock() }
        rotateIfNeeded()
        let line = "\(DiagnosticFileSink.timestamp()) \(level.rawValue.uppercased()) \(category.rawValue) \(message)\n"
        append(Data(line.utf8))
    }

    private func currentSize() -> Int {
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        return (attrs?[.size] as? Int) ?? 0
    }

    private func rotateIfNeeded() {
        guard FileManager.default.fileExists(atPath: fileURL.path), currentSize() >= maxBytes else { return }
        let fm = FileManager.default
        // Drop the oldest archive, shift the rest up, then the live file becomes `.1`.
        let oldest = archiveURL(keep - 1)
        try? fm.removeItem(at: oldest)
        if keep >= 2 {
            for index in stride(from: keep - 2, through: 1, by: -1) {
                try? fm.moveItem(at: archiveURL(index), to: archiveURL(index + 1))
            }
            try? fm.moveItem(at: fileURL, to: archiveURL(1))
        } else {
            try? fm.removeItem(at: fileURL)
        }
    }

    private func archiveURL(_ index: Int) -> URL {
        fileURL.deletingLastPathComponent().appendingPathComponent("\(fileURL.lastPathComponent).\(index)")
    }

    /// Appends, creating the file 0600 with O_CREAT|O_EXCL|O_NOFOLLOW and never following a symlink.
    private func append(_ data: Data) {
        var fd = open(fileURL.path, O_WRONLY | O_APPEND | O_NOFOLLOW)
        if fd < 0 && errno == ENOENT {
            fd = open(fileURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        }
        guard fd >= 0 else { return }
        defer { close(fd) }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = Foundation.write(fd, base + written, raw.count - written)
                if n <= 0 { break }
                written += n
            }
        }
    }

    private static func timestamp() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: Date())
    }
}
