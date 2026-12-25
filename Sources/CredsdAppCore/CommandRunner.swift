import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// The outcome of running an external command. Output is sanitized for account ids by callers.
public struct CommandResult: Sendable, Equatable {
    public let standardOutput: String
    public let standardError: String
    public let exitCode: Int32

    public init(standardOutput: String, standardError: String, exitCode: Int32) {
        self.standardOutput = standardOutput
        self.standardError = standardError
        self.exitCode = exitCode
    }

    public var succeeded: Bool { exitCode == 0 }

    /// Combined output with account ids masked, suitable for logs.
    public var sanitizedCombined: String {
        AccountMasker.sanitizeCredsOutput(standardOutput + "\n" + standardError)
    }
}

public struct CommandSpec: Sendable, Equatable {
    public let executable: String
    public let arguments: [String]
    /// A per-command timeout in seconds; nil uses the runner default. 0 disables the timeout.
    public let timeout: TimeInterval?
    /// When true, the child runs like a freshly opened terminal: every `AWS_*` variable this app
    /// inherited is dropped and stdin is `/dev/null`. Used only by the effective-terminal-profile
    /// probe, so our own `AWS_PROFILE` cannot leak into what we report the user's shell sees.
    public let scrubAwsEnvironment: Bool

    public init(
        executable: String,
        arguments: [String],
        timeout: TimeInterval? = nil,
        scrubAwsEnvironment: Bool = false
    ) {
        self.executable = executable
        self.arguments = arguments
        self.timeout = timeout
        self.scrubAwsEnvironment = scrubAwsEnvironment
    }
}

/// Abstraction over process execution so logic can be tested with an in-memory fake.
public protocol CommandRunner: Sendable {
    func run(_ spec: CommandSpec) throws -> CommandResult
}

public enum CommandRunnerError: Error, Equatable, CustomStringConvertible {
    case timedOut(TimeInterval)
    public var description: String {
        switch self {
        case .timedOut(let seconds): return "The command did not finish within \(Int(seconds))s and was stopped."
        }
    }
}

/// Runs commands with Foundation.Process. Never passes secrets on argv. Both pipes are drained
/// concurrently (so a large stderr cannot deadlock), a minimal environment is passed, and a
/// default timeout stops a hung child (e.g. `creds login` waiting on a browser).
public struct SystemCommandRunner: CommandRunner {
    /// Used when a spec sets no timeout of its own.
    private let defaultTimeout: TimeInterval = 300

    /// After the child exits, how long to wait for the pipe drains to finish before signalling the
    /// cancel pipe and joining both drain threads. `run(_:)` then closes all descriptors strictly
    /// after `group.wait()`, so no descriptor is ever closed while a drain thread could still read
    /// from it — eliminating the FD-reuse race when a login-shell `rc` file leaves a long-lived
    /// background job holding the pipe open. An unbounded wait here would hang the caller forever.
    private let postExitDrainTimeout: TimeInterval

    public init(postExitDrainTimeout: TimeInterval = 2) {
        self.postExitDrainTimeout = postExitDrainTimeout
    }

    public func run(_ spec: CommandSpec) throws -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: spec.executable)
        process.arguments = spec.arguments
        process.environment = Self.minimalEnvironment(scrubAws: spec.scrubAwsEnvironment)
        if spec.scrubAwsEnvironment {
            process.standardInput = FileHandle.nullDevice
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let outData = DataCollector()
        let errData = DataCollector()
        let group = DispatchGroup()
        var launched = false

        // One cancel pipe per `run`. Both drain threads `poll` on [pipeReadFD, cancelReadFD] and
        // never read from cancelReadFD, so a single byte written by signalCancel wakes both
        // threads at once. FD_CLOEXEC keeps child/grandchildren from inheriting them.
        var cancelFDs: [Int32] = [-1, -1]
        guard pipe(&cancelFDs) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let cancelReadFD = cancelFDs[0]
        let cancelWriteFD = cancelFDs[1]
        _ = fcntl(cancelReadFD, F_SETFD, FD_CLOEXEC)
        _ = fcntl(cancelWriteFD, F_SETFD, FD_CLOEXEC)

        defer {
            // Signal cancellation and wait for both drain threads to join *before* closing any
            // descriptor — this strict ordering prevents FD reuse underneath an active poll/read.
            // Pipe FileHandles are closed via FileHandle.close() (never raw close(2)) so
            // FileHandle.deinit cannot double-close behind our back.
            Self.signalCancel(cancelWriteFD)
            group.wait()
            close(cancelReadFD)
            close(cancelWriteFD)
            try? stdoutPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForReading.close()
            if !launched {
                // process.run() threw before consuming the write ends; close them here so they
                // don't leak on background threads without an active autoreleasepool.
                try? stdoutPipe.fileHandleForWriting.close()
                try? stderrPipe.fileHandleForWriting.close()
            }
        }

        func drain(_ handle: FileHandle, into collector: DataCollector) {
            group.enter()
            let fd = handle.fileDescriptor
            DispatchQueue.global().async {
                defer { group.leave() }
                Self.drainPipe(fd: fd, cancelFD: cancelReadFD, into: collector)
            }
        }

        func finishDraining() {
            if group.wait(timeout: .now() + postExitDrainTimeout) == .timedOut {
                Self.signalCancel(cancelWriteFD)
                group.wait()
            }
        }

        // wait on the child via its terminationHandler and a semaphore instead of a 50 ms
        // busy-poll, so a finished command returns immediately and a hung one is stopped exactly at
        // the timeout.
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        launched = true
        drain(stdoutPipe.fileHandleForReading, into: outData)
        drain(stderrPipe.fileHandleForReading, into: errData)

        let timeout = spec.timeout ?? defaultTimeout
        if timeout > 0 {
            if exited.wait(timeout: .now() + timeout) == .timedOut {
                process.terminate()
                finishDraining()
                throw CommandRunnerError.timedOut(timeout)
            }
        } else {
            exited.wait()
        }
        process.waitUntilExit()
        // The child has exited; wait for the drain threads to finish or cancel and join them so
        // outData and errData are final. No descriptor is closed until after group.wait().
        finishDraining()
        return CommandResult(
            standardOutput: String(decoding: outData.value, as: UTF8.self),
            standardError: String(decoding: errData.value, as: UTF8.self),
            exitCode: process.terminationStatus
        )
    }

    /// A thread-safe accumulator for one pipe's bytes, so the two concurrent drains never race.
    /// `internal` so tests can instantiate it directly.
    final class DataCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func append(_ chunk: Data) { lock.lock(); data.append(chunk); lock.unlock() }
        var value: Data { lock.lock(); defer { lock.unlock() }; return data }
    }

    /// A minimal environment: PATH, HOME, USER and the AWS config locations, nothing else inherited.
    /// `source` is injectable so the filtering is testable without the process's real environment.
    static func minimalEnvironment(
        from source: [String: String] = ProcessInfo.processInfo.environment,
        scrubAws: Bool = false
    ) -> [String: String] {
        var env: [String: String] = [:]
        // pass only PATH, identity, locale and the AWS config locations. credsd's own data-dir
        // and socket overrides are deliberately NOT forwarded to the `creds` child (least
        // privilege); credsd resolves them from its own install.
        var keys = ["PATH", "HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "AWS_CONFIG_FILE", "AWS_PROFILE", "AWS_REGION", "SHELL"]
        // The probe must see what a brand-new terminal sees, so none of our inherited AWS_*
        // values may reach the child shell — only its own rc files may set them.
        if scrubAws { keys.removeAll { $0.hasPrefix("AWS_") } }
        for key in keys {
            if let value = source[key] { env[key] = value }
        }
        if env["PATH"] == nil { env["PATH"] = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin" }
        return env
    }

    /// Drains `fd` in non-blocking mode into `collector` until EOF (`read` == 0) or `cancelFD`
    /// becomes readable. Never closes `fd` or `cancelFD`; the caller joins all drain tasks before
    /// closing any descriptor so `fd` can never be reused underneath an active `poll`/`read`.
    static func drainPipe(fd: Int32, cancelFD: Int32, into collector: DataCollector) {
        let flags = fcntl(fd, F_GETFL)
        guard flags != -1, fcntl(fd, F_SETFL, flags | O_NONBLOCK) != -1 else { return }
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            var fds = [
                pollfd(fd: fd, events: Int16(POLLIN), revents: 0),
                pollfd(fd: cancelFD, events: Int16(POLLIN), revents: 0),
            ]
            let ready = poll(&fds, nfds_t(fds.count), -1)
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            // Check the cancel pipe first so a grandchild flooding stdout/stderr cannot starve
            // shutdown. Perform at most one non-blocking read if data is already buffered so short
            // outputs are still captured even with a near-zero drain timeout, then exit.
            if fds[1].revents != 0 {
                if (fds[0].revents & Int16(POLLIN)) != 0 {
                    let bytesRead = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                    if bytesRead > 0 { collector.append(Data(buffer[0..<bytesRead])) }
                }
                break
            }
            if (fds[0].revents & Int16(POLLNVAL)) != 0 {
                break
            }
            if fds[0].revents != 0 {
                let bytesRead = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                if bytesRead > 0 {
                    collector.append(Data(buffer[0..<bytesRead]))
                } else if bytesRead == 0 {
                    break // EOF: all write ends closed and pipe buffer is empty
                } else if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK {
                    continue
                } else {
                    break
                }
            }
        }
    }

    /// Wakes every `drainPipe` polling on the paired `cancelReadFD`. Drain threads never consume
    /// from `cancelReadFD`, so one byte keeps `POLLIN` asserted for both stdout and stderr drains.
    static func signalCancel(_ cancelWriteFD: Int32) {
        var byte: UInt8 = 1
        while write(cancelWriteFD, &byte, 1) < 0 && errno == EINTR {}
    }
}

/// Why a candidate executable path was not accepted — one typed reason per failure, so `doctor` and
/// the panel can print the exact cause for every candidate. The associated directory/path lets
/// the message name the offending location.
public enum PathRejection: Sendable, Equatable {
    case missing
    case notExecutable
    case fileWritable
    case fileOwner
    case directoryOwner(String)
    case directoryWorldWritable(String)
    case directoryGroupWritableNotAdmin(String)

    /// A short human reason for `doctor`/the panel to print after "rejected: ".
    public var reason: String {
        switch self {
        case .missing: return "not found (missing file or dangling symlink)"
        case .notExecutable: return "not an executable file"
        case .fileWritable: return "the file is group- or world-writable"
        case .fileOwner: return "the file is owned by neither you nor root (or its ownership is unreadable)"
        case .directoryOwner(let dir): return "directory \(dir) is owned by neither you nor root"
        case .directoryWorldWritable(let dir): return "world-writable directory \(dir)"
        case .directoryGroupWritableNotAdmin(let dir): return "directory \(dir) is group-writable but not root-owned with group admin"
        }
    }
}

/// The outcome of vetting one candidate path: the resolved target to run, or the reason it failed.
public enum PathAcceptance: Sendable, Equatable {
    case accepted(resolvedPath: String)
    case rejected(PathRejection)

    public var resolvedPath: String? { if case .accepted(let p) = self { return p }; return nil }
    public var rejection: PathRejection? { if case .rejected(let r) = self { return r }; return nil }
}

/// Resolves an executable path, honoring a configured override then common install locations.
public enum ExecutableLocator {
    /// Where a `creds` candidate came from, each a location upstream credsd v0.4.0 documents for the
    /// `creds` client (plus the user's own override and the login-shell PATH).
    /// Ref: https://github.com/aws/credential-daemon tag v0.4.0 — `docs/install.md`
    /// ("macOS user-scoped install" table), `docs/getting-started.md` (Path A/B), and
    /// `packaging/dist-scripts/postinstall` (the `/usr/local/bin` vs `~/.local/bin` symlinks).
    public enum CredsSource: String, Sendable, Equatable, CaseIterable {
        /// The user's configured `creds` path (`credsBinaryPath` in config.json).
        case userSetting
        /// A directory on the PATH a login shell exposes (covers a Homebrew install, a manual
        /// `~/bin`, etc., without hard-coding any). credsd ships no Homebrew formula at v0.4.0.
        case loginShellPATH
        /// Per-user ("Me only") pkg symlink: `~/.local/bin/creds` → the per-user bundle's client.
        case perUserPkgBin
        /// All-users pkg symlink, and the macOS from-source install (`sudo install … /usr/local/bin`).
        case systemPkgBin
        /// The client inside the per-user app bundle: `~/Applications/Credsd.app/Contents/Resources`.
        case perUserAppBundle
        /// The client inside the all-users app bundle: `/Applications/Credsd.app/Contents/Resources`.
        case systemAppBundle

        /// A short human label for `doctor` to print.
        public var label: String {
            switch self {
            case .userSetting: return "configured path (credsBinaryPath in config.json)"
            case .loginShellPATH: return "login-shell PATH"
            case .perUserPkgBin: return "per-user pkg symlink (~/.local/bin)"
            case .systemPkgBin: return "system pkg symlink or from-source (/usr/local/bin)"
            case .perUserAppBundle: return "per-user app bundle (~/Applications/Credsd.app)"
            case .systemAppBundle: return "system app bundle (/Applications/Credsd.app)"
            }
        }
    }

    /// One place `creds` might be, with whether it is safe to run — so `doctor` can list every
    /// location checked, not only the one that was picked. `path` is the location looked at (the
    /// symlink, for a pkg install); `resolvedPath` is the vetted final target that is actually run.
    public struct CredsCandidate: Sendable, Equatable {
        public let source: CredsSource
        public let path: String
        public let resolvedPath: String?
        /// Why this candidate was not accepted, so `doctor` and the panel can print the exact
        /// reason; nil when the candidate is acceptable.
        public let rejection: PathRejection?
        public var acceptable: Bool { resolvedPath != nil }

        public init(source: CredsSource, path: String, resolvedPath: String?, rejection: PathRejection? = nil) {
            self.source = source
            self.path = path
            self.resolvedPath = resolvedPath
            self.rejection = rejection
        }
    }

    /// The full result of looking for `creds`: every candidate location considered, in order, and
    /// the index of the first acceptable one (the one that is used).
    public struct CredsLookup: Sendable, Equatable {
        public let candidates: [CredsCandidate]
        public let pickedIndex: Int?
        public var picked: CredsCandidate? { pickedIndex.map { candidates[$0] } }
        /// The resolved target to run — the final symlink target, not the link (closes the
        /// symlink-swap TOCTOU). nil when no safe `creds` was found anywhere (callers fail closed).
        public var path: String? { picked?.resolvedPath }
    }

    /// look for `creds` in every location upstream credsd v0.4.0 documents for the
    /// client, in priority order — the user's configured path, then the login-shell PATH, then the
    /// per-user pkg symlink `~/.local/bin`, the all-users / from-source `/usr/local/bin`, and finally
    /// the client inside `Credsd.app/Contents/Resources` in `~/Applications` then `/Applications`.
    /// Only a regular, executable file owned by the current user or root, and not group- or
    /// world-writable, is accepted, so a tampered binary in a writable directory is never run. The
    /// first acceptable candidate wins; the whole ordered list (with acceptability) is returned so
    /// `doctor` can show what was checked.
    /// Not searched: a Homebrew prefix (`/opt/homebrew/bin`, Intel `/usr/local/bin`) is not a path
    /// upstream documents at v0.4.0 (there is no formula or cask), but a login shell that has
    /// Homebrew on PATH still surfaces it via `loginShellPATH`.
    public static func lookupCreds(
        configuredPath: String?,
        loginShellPATH: [String],
        home: String,
        inspector: CredsFileInspector = SystemFileInspector(),
        adminGID: UInt32 = adminGroupGID
    ) -> CredsLookup {
        var entries: [(CredsSource, String)] = []
        // a configured `creds` path must be absolute; a relative one is rejected (it would
        // resolve against the working directory) rather than vetted. Absolute ones still go through
        // the full target + directory-chain checks below.
        if let configuredPath, configuredPath.hasPrefix("/") { entries.append((.userSetting, configuredPath)) }
        // Drop relative PATH entries: a creds resolved from a relative directory depends on the
        // current working directory and is never trustworthy.
        entries += loginShellPATH.filter { $0.hasPrefix("/") }.map { (.loginShellPATH, $0 + "/creds") }
        entries.append((.perUserPkgBin, home + "/.local/bin/creds"))
        entries.append((.systemPkgBin, "/usr/local/bin/creds"))
        entries.append((.perUserAppBundle, home + "/Applications/Credsd.app/Contents/Resources/creds"))
        entries.append((.systemAppBundle, "/Applications/Credsd.app/Contents/Resources/creds"))
        let candidates = entries.map { entry -> CredsCandidate in
            let outcome = evaluate(entry.1, inspector: inspector, adminGID: adminGID)
            return CredsCandidate(source: entry.0, path: entry.1, resolvedPath: outcome.resolvedPath, rejection: outcome.rejection)
        }
        return CredsLookup(candidates: candidates, pickedIndex: candidates.firstIndex { $0.acceptable })
    }

    /// Convenience wrapper returning only the picked path (nil when none is acceptable).
    public static func locateCreds(
        configuredPath: String?,
        loginShellPATH: [String],
        home: String,
        inspector: CredsFileInspector = SystemFileInspector(),
        adminGID: UInt32 = adminGroupGID
    ) -> String? {
        lookupCreds(configuredPath: configuredPath, loginShellPATH: loginShellPATH, home: home, inspector: inspector, adminGID: adminGID).path
    }

    /// macOS's `admin` group gid. A root-owned directory may be group-writable only by this group
    /// (upstream `crates/credsd-daemon/src/install.rs` `ancestor_trusted`, which resolves the gid of
    /// the `admin` group and accepts a group-writable ancestor only when it is a root-owned directory
    /// whose group is that gid). resolve it with `getgrnam("admin")` as upstream's
    /// `trusted_group_gid` does, falling back to 80 (its macOS default) only if the lookup fails —
    /// e.g. on a Linux CI host that has no `admin` group.
    public static let adminGroupGID: UInt32 = resolveAdminGroupGID()

    static func resolveAdminGroupGID() -> UInt32 {
        guard let group = getgrnam("admin") else { return 80 }
        return group.pointee.gr_gid
    }

    /// The resolved target path to run as the `creds` executable if `path` is safe, else
    /// nil — mirroring upstream's own install checks (`install.rs` `ancestor_trusted`,
    /// `docs/install.md`). Symlinks are followed to the final target (the upstream per-user pkg
    /// installs `creds` as a symlink into the bundle); that resolved target must be a regular,
    /// executable file owned by the current user or root and not group- or world-writable; and every
    /// ancestor directory up to `/` must be owned by the user or root and not writable by another
    /// user. A group-writable ancestor is the one exception, and only when it is a root-owned
    /// directory whose group is `admin` — e.g. `/usr/local` or `/Applications`; any other
    /// group-writable directory is unsafe. Returning — and running — the resolved target, not the
    /// link, closes the symlink-swap TOCTOU.
    public static func acceptableExecutablePath(
        _ path: String,
        inspector: CredsFileInspector = SystemFileInspector(),
        adminGID: UInt32 = adminGroupGID,
        uid: UInt32 = getuid()
    ) -> String? {
        evaluate(path, inspector: inspector, adminGID: adminGID, uid: uid).resolvedPath
    }

    /// Vets one candidate against the `creds` rule (see `acceptableExecutablePath`).
    static func evaluate(
        _ path: String,
        inspector: CredsFileInspector,
        adminGID: UInt32,
        uid: UInt32 = getuid()
    ) -> PathAcceptance {
        guard let resolved = inspector.resolvedPath(path) else { return .rejected(.missing) }
        guard inspector.isRegularExecutable(resolved) else { return .rejected(.notExecutable) }
        guard let file = inspector.metadata(resolved) else { return .rejected(.fileOwner) }
        guard file.owner == uid || file.owner == 0 else { return .rejected(.fileOwner) }
        guard file.permissions & 0o022 == 0 else { return .rejected(.fileWritable) }

        for directory in ancestorDirectories(of: resolved) {
            guard let meta = inspector.metadata(directory) else { return .rejected(.directoryOwner(directory)) }
            guard meta.owner == uid || meta.owner == 0 else { return .rejected(.directoryOwner(directory)) }
            if meta.permissions & 0o002 != 0 { return .rejected(.directoryWorldWritable(directory)) }
            if meta.permissions & 0o020 != 0 {
                // Group-writable. The one exception is a root-owned directory whose group is
                // admin (upstream `install.rs` `ancestor_trusted`).
                if meta.owner == 0, meta.group == adminGID { continue }
                return .rejected(.directoryGroupWritableNotAdmin(directory))
            }
        }

        return .accepted(resolvedPath: resolved)
    }

    /// The ancestor directories of `path`, from its immediate parent up to and including `/`.
    static func ancestorDirectories(of path: String) -> [String] {
        var result: [String] = []
        var current = (path as NSString).deletingLastPathComponent
        while !current.isEmpty {
            result.append(current)
            if current == "/" { break }
            let parent = (current as NSString).deletingLastPathComponent
            if parent == current { break }
            current = parent
        }
        return result
    }
}

/// The minimal filesystem queries `ExecutableLocator` needs to vet a `creds` binary — a seam so a
/// deterministic in-memory fake can cover every location (including `/usr/local/bin` and
/// `/Applications`, and a file owned by another user) in tests without touching the disk.
public protocol CredsFileInspector: Sendable {
    /// The path with symlinks resolved, or nil if it does not exist (a dangling symlink is nil).
    func resolvedPath(_ path: String) -> String?
    /// Whether the (already resolved) path is a regular, executable file.
    func isRegularExecutable(_ path: String) -> Bool
    /// The owner uid, group gid and posix permission bits of the (already resolved) path, or nil if
    /// any of them is unavailable (treated as unsafe).
    func metadata(_ path: String) -> (owner: UInt32, group: UInt32, permissions: Int)?
}

/// `CredsFileInspector` backed by the real filesystem via `FileManager`.
public struct SystemFileInspector: CredsFileInspector {
    public init() {}

    public func resolvedPath(_ path: String) -> String? {
        // `fileExists` follows symlinks, so a dangling link reads as missing; then resolve the link.
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        return (path as NSString).resolvingSymlinksInPath
    }

    public func isRegularExecutable(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue,
              FileManager.default.isExecutableFile(atPath: path),
              let type = (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType
        else { return false }
        return type == .typeRegular
    }

    public func metadata(_ path: String) -> (owner: UInt32, group: UInt32, permissions: Int)? {
        // Unreadable owner, group or permission bits are treated as unsafe (nil): a binary whose
        // ownership or mode we cannot read must never be accepted by default.
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let owner = (attributes[.ownerAccountID] as? NSNumber)?.uint32Value,
              let group = (attributes[.groupOwnerAccountID] as? NSNumber)?.uint32Value,
              let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue else { return nil }
        return (owner, group, permissions)
    }
}

/// The PATH a login shell exposes, so a GUI app (which inherits a minimal PATH) can still find tools
/// the user installed with Homebrew etc. Resolving it spawns `$SHELL -l`, so it is done once per
/// launch, off the main actor, with a timeout — never on the main thread.
public enum LoginShellPATH {
    /// The PATH used until the login-shell PATH is resolved, and the fallback on timeout or error.
    public static let safeDefault = ["/usr/local/bin", "/opt/homebrew/bin", "/usr/bin", "/bin"]

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: [String]?

    /// Non-blocking read: the resolved login-shell PATH once `prime()` has populated it, otherwise
    /// the safe default. Never spawns a shell on the calling thread, so it is safe on the main actor
    /// — a click that beats priming simply uses the safe default rather than blocking.
    public static func cachedOrDefault() -> [String] {
        lock.lock(); defer { lock.unlock() }
        return cached ?? safeDefault
    }

    /// Resolve the login-shell PATH once per launch and cache it. Spawns `$SHELL -l`, so NEVER call
    /// it on the main actor — a launch-time background task primes it. Falls back to the
    /// safe default on timeout or error. Idempotent.
    @discardableResult
    public static func prime(
        timeout: TimeInterval = 5,
        shell: String = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh",
        runner: CommandRunner = SystemCommandRunner()
    ) -> [String] {
        lock.lock()
        if let cached { lock.unlock(); return cached }
        lock.unlock()
        let value = directories(timeout: timeout, shell: shell, runner: runner)
        lock.lock(); defer { lock.unlock() }
        if cached == nil { cached = value }
        return cached ?? value
    }

    /// Runs `$SHELL -lc 'printf %s "$PATH"'` with a timeout, returning the safe default on any
    /// failure (timeout, non-zero exit, or empty output). Tests inject a fake runner.
    static func directories(
        timeout: TimeInterval = 5,
        shell: String = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh",
        runner: CommandRunner = SystemCommandRunner()
    ) -> [String] {
        guard let result = try? runner.run(
            CommandSpec(executable: shell, arguments: ["-lc", "printf %s \"$PATH\""], timeout: timeout)),
            result.succeeded
        else { return safeDefault }
        let directories = result.standardOutput.split(separator: ":").map(String.init).filter { !$0.isEmpty }
        return directories.isEmpty ? safeDefault : directories
    }
}
