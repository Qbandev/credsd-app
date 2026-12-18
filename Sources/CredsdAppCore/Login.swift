import Foundation

/// Parses what `creds login` prints to stderr during an `aws-idc-sso` sign-in. credsd 0.4.x has two
/// flows. The default one prints "Open this URL in a browser to complete login:" and the URL, and
/// opens nothing (`loginURL`); the app opens it itself, once, when `openableLoginURL` accepts it.
/// A credential bootstrapped with `--remote` uses the device-code flow:
/// `creds` itself opens the verification page WITHOUT the code, so credsd-app must surface the code
/// it prints: `Enter this code when prompted: XXXX-XXXX` (`userCode`). Neither is ever logged.
/// credsd-app does not pass `--no-browser`.
/// Ref: https://github.com/aws/credential-daemon (`StdinBootstrapHandler`, crates/credsd/src/main.rs)
public enum DeviceCodePrompt {
    private static let codeRegex = try! NSRegularExpression(pattern: #"Enter this code when prompted:\s*([A-Z0-9-]{4,12})"#)

    /// The user code in a device-code line, e.g. "Enter this code when prompted: ABCD-1234" →
    /// "ABCD-1234". nil for any other line.
    public static func userCode(in line: String) -> String? {
        let range = NSRange(line.startIndex..., in: line)
        guard let match = codeRegex.firstMatch(in: line, range: range),
              let codeRange = Range(match.range(at: 1), in: line) else { return nil }
        return String(line[codeRange])
    }

    /// The host of the first `https` URL in a line (the verification page), if one is printed.
    public static func verificationHost(in line: String) -> String? {
        guard let urlRange = line.range(of: #"https://[^\s]+"#, options: .regularExpression) else { return nil }
        return URL(string: String(line[urlRange]))?.host
    }

    /// Replaces the user code in captured text with `<code>`, so a surfaced error never leaks it.
    public static func redactCode(in text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return codeRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "Enter this code when prompted: <code>")
    }

    /// The default (non-`--remote`) sign-in prints
    /// "Open this URL in a browser to complete login:" and then the sign-in URL on the following
    /// line (upstream `StdinBootstrapHandler::authorize_url`). Returns the first https URL at or after
    /// that marker, for the panel to show as selectable text with a Copy button. credsd-app never
    /// passes it to another process: upstream prints it instead of opening it because an opener's
    /// argv is readable by other local users. The app opens it through `NSWorkspace` (LaunchServices),
    /// which hands it to the browser without an argv; see `openableLoginURL`.
    public static func loginURL(inOutput output: String) -> String? {
        let lines = output.components(separatedBy: "\n")
        guard let marker = lines.firstIndex(where: {
            $0.contains("Open this URL in a browser to complete login:")
        }) else { return nil }
        for line in lines[marker...] {
            if let range = line.range(of: #"https://\S+"#, options: .regularExpression) {
                return String(line[range])
            }
        }
        return nil
    }

    /// The sign-in URL as something the app may open on its own: `https`, a host under an AWS
    /// partition domain (the OIDC authorize endpoint, e.g. `oidc.us-east-1.amazonaws.com`), and no
    /// user info or port. Anything else is only shown with Copy.
    public static func openableLoginURL(_ text: String) -> URL? {
        guard let url = URL(string: text), url.scheme == "https",
              url.user == nil, url.password == nil, url.port == nil,
              let host = url.host?.lowercased(),
              // `url.host` percent-decodes, so a host like `evil.com%2f.amazonaws.com` would pass the
              // suffix test below; a real hostname is only letters, digits, dots and hyphens
              host.range(of: #"^[a-z0-9.-]+$"#, options: .regularExpression) != nil else { return nil }
        return [".amazonaws.com", ".amazonaws.com.cn"].contains { host.hasSuffix($0) } ? url : nil
    }

    /// Redacts the sign-in URL in captured text, so a logged or surfaced copy never
    /// records it. The panel obtains the URL for display via `loginURL(inOutput:)` from the live
    /// stream instead of from the logged, redacted copy.
    public static func redactLoginURL(in text: String) -> String {
        guard let url = loginURL(inOutput: text) else { return text }
        return text.replacingOccurrences(of: url, with: "<login-url>")
    }
}

/// Runs `creds login --credential <name>`, streaming stderr line by line so the panel can show the
/// device code the moment credsd prints it, with a 300 s timeout (matching the credsd device-flow
/// poll window) and a `cancel()` that terminates the child. The device code is never logged; the
/// result's stderr has it redacted. This is the one place credsd-app runs `creds login`.
/// `creds login` is not gated by credsd — Touch ID is credsd-app's own click guard, applied before
/// this runs.
public final class CredsLogin: @unchecked Sendable {
    private let credsPath: String
    private let credential: String
    private let timeout: TimeInterval
    private let process = Process()
    private let lock = NSLock()
    private var timedOut = false
    private var didComplete = false

    public init(credsPath: String, credential: String, timeout: TimeInterval = 300) {
        self.credsPath = credsPath
        self.credential = credential
        self.timeout = timeout
    }

    /// Streams `creds login` stderr line by line, finishing as soon as the child exits or the
    /// timeout fires. The completion fires exactly once: on exit (child finished, timed out, or
    /// cancelled), or directly if the child could not be launched. `process.run()` is invoked on the
    /// CALLER's thread (the app and tests call this on the main thread): on Linux a child spawned
    /// from a GCD worker is never reaped after `terminate()`. Nothing here blocks the caller.
    ///
    /// Completion is driven by two paths so the spinner can never hang: the process
    /// `terminationHandler` (prompt on macOS via `NOTE_EXIT`) and, on Linux where Foundation treats
    /// the child as running until the stderr pipe reaches EOF, a short poll of the child's state in
    /// `/proc`. A `creds login` child that leaves a grandchild holding the stderr write end open
    /// therefore still completes at once, instead of waiting for the stream to close.
    public func run(
        onLine: @escaping @Sendable (String) -> Void,
        completion: @escaping @Sendable (Result<CommandResult, Error>) -> Void
    ) {
        process.executableURL = URL(fileURLWithPath: credsPath)
        process.arguments = ["login", "--credential", credential]
        process.environment = SystemCommandRunner.minimalEnvironment()

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let collector = LineCollector(onLine: onLine)
        // Detach each handler on EOF (empty data): otherwise the source busy-loops on the closed
        // pipe and starves the queue that reaps the child.
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            collector.append(String(decoding: data, as: UTF8.self))
        }
        // Drain stdout so a chatty child never blocks on a full pipe; its bytes are discarded.
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            if handle.availableData.isEmpty { handle.readabilityHandler = nil }
        }

        let timeout = self.timeout
        // The single, once-guarded finish. `exitCode` is nil when the timeout forces completion
        // before the child's status is known; otherwise it is the child's exit status.
        let deliver: @Sendable (Int32?) -> Void = { [weak self] exitCode in
            guard let self, self.beginComplete() else { return }
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            // Drain only the bytes already buffered, without blocking on the stream to close.
            let remaining = CredsLogin.drainWithoutBlocking(stderrPipe.fileHandleForReading)
            if !remaining.isEmpty { collector.append(remaining) }
            let code = exitCode ?? -1
            Diagnostics.shared.event(.creds, "creds.login.end", fields: [.exitCode(code)], level: code == 0 ? .notice : .error)
            if self.consumeTimedOut() {
                completion(.failure(CommandRunnerError.timedOut(timeout)))
            } else {
                completion(.success(CommandResult(
                    standardOutput: "",
                    standardError: DeviceCodePrompt.redactLoginURL(in: DeviceCodePrompt.redactCode(in: collector.text)),
                    exitCode: code)))
            }
        }

        process.terminationHandler = { proc in deliver(proc.terminationStatus) }

        if timeout > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self else { return }
                self.markTimedOut()
                self.process.terminate()
                // Guarantee completion even if termination detection lags: report the timeout now.
                deliver(nil)
            }
        }

        Diagnostics.shared.event(.creds, "creds.login.start", "credential=\(credential)", level: .notice)
        do {
            try process.run()
        } catch {
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            if beginComplete() { completion(.failure(error)) }
            return
        }

        #if canImport(Glibc)
        // Linux: Foundation keeps the child "running" until the stderr pipe closes, so a grandchild
        // holding that pipe open would delay terminationHandler indefinitely. Poll the child's /proc
        // state; once it has exited, give Foundation a brief grace to reap it and deliver the real
        // exit code, and only force completion if the pipe is genuinely stuck open.
        let pid = process.processIdentifier
        DispatchQueue.global().async { [weak self] in
            while let self, !self.isComplete() {
                if CredsLogin.childHasExited(pid) {
                    let deadline = Date().addingTimeInterval(0.5)
                    while Date() < deadline {
                        if self.isComplete() { return }
                        Thread.sleep(forTimeInterval: 0.05)
                    }
                    deliver(nil)
                    return
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
        #endif
    }

    /// Terminates the child (the panel's Cancel button). The completion fires from the finish path.
    public func cancel() { process.terminate() }

    private func markTimedOut() { lock.lock(); timedOut = true; lock.unlock() }
    private func consumeTimedOut() -> Bool { lock.lock(); defer { lock.unlock() }; return timedOut }
    /// Returns true exactly once, to the first caller; later callers get false. Serialises the
    /// terminationHandler, the timeout, the Linux poll and a launch failure onto one completion.
    private func beginComplete() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if didComplete { return false }
        didComplete = true
        return true
    }
    private func isComplete() -> Bool { lock.lock(); defer { lock.unlock() }; return didComplete }

    #if canImport(Glibc)
    /// Whether `pid` has exited (its `/proc/<pid>/stat` state is `Z`, a zombie, or the entry is gone
    /// because it was already reaped). Used only on Linux, where `Process.isRunning` stays true
    /// until the child's output pipes close.
    private static func childHasExited(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        guard let data = FileManager.default.contents(atPath: "/proc/\(pid)/stat"),
              let stat = String(data: data, encoding: .utf8),
              let close = stat.lastIndex(of: ")") else { return true }
        var index = stat.index(after: close)
        while index < stat.endIndex, stat[index] == " " { index = stat.index(after: index) }
        return index < stat.endIndex && stat[index] == "Z"
    }
    #endif

    /// Reads whatever bytes are already buffered on `handle` and returns immediately — never waiting
    /// for the write end to close. The descriptor is switched to non-blocking so a `read` with no
    /// data pending returns `EAGAIN` (reported as -1) instead of blocking; EOF returns 0. Called
    /// after the child has exited, so no more bytes can be produced by the child itself.
    private static func drainWithoutBlocking(_ handle: FileHandle) -> String {
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        if flags != -1 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
        var collected = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count > 0 { collected.append(buffer, count: count) } else { break }
        }
        return String(decoding: collected, as: UTF8.self)
    }

    /// Splits streamed bytes into whole lines, delivering each to `onLine`, and keeps a redacted
    /// copy of everything for the final result. Thread-safe: the readability handler runs on a
    /// background queue.
    private final class LineCollector: @unchecked Sendable {
        private let onLine: @Sendable (String) -> Void
        private let lock = NSLock()
        private var buffer = ""
        private var all = ""

        init(onLine: @escaping @Sendable (String) -> Void) { self.onLine = onLine }

        func append(_ chunk: String) {
            lock.lock()
            all += chunk
            buffer += chunk
            var parts = buffer.components(separatedBy: "\n")
            buffer = parts.removeLast()
            lock.unlock()
            for line in parts { onLine(line) }
        }

        var text: String { lock.lock(); defer { lock.unlock() }; return all }
    }
}
