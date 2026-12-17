import XCTest
@testable import CredsdAppCore

/// The boundary status indicator (digest read from `creds boundary show` STDOUT; the live/pinned
/// mapping), the device-code tracker, and `creds login` streaming/timeout/cancel via a real fake
/// script. The device code is never allowed to survive into logged text.
final class BoundaryAndLoginTests: XCTestCase {
    private func backend(_ result: CommandResult) -> CredsdBackend {
        let runner = RecordingCommandRunner()
        runner.stub(argumentsContain: ["boundary", "show"], result: result)
        return CredsdBackend(runner: runner, credsPath: writeExecutableScript(named: "creds"))
    }

    // The real v0.3.0 strings as fixtures. Only a stdout `Boundary for '<name>' sha256:<hex>` on
    // exit 0 yields a digest; a no-boundary message, a stderr-only digest, a digest for a different
    // credential, or a nonzero exit all yield nil.
    func testBoundaryDigestTable() {
        let present = "Boundary for 'agent'  sha256:deadbeef12345678"
        let none = "'agent' has no boundary. Sessions carry every permission of its role."
        let cases: [(String, CommandResult, String?)] = [
            ("present", .success(present), "deadbeef12345678"),
            ("no boundary", .success(none), nil),
            ("stderr only", CommandResult(standardOutput: "", standardError: present, exitCode: 0), nil),
            ("other credential", .success("Boundary for 'other'  sha256:deadbeef12345678"), nil),
            ("nonzero exit", CommandResult(standardOutput: present, standardError: "", exitCode: 1), nil),
        ]
        for (label, result, expected) in cases {
            XCTAssertEqual(backend(result).boundaryDigest(credential: "agent"), expected, "case \(label)")
        }
    }

    // the readout distinguishes a present boundary, a confirmed absence (exit 0 + the exact
    // no-boundary line), and unknown (a non-zero exit or any other output).
    func testBoundaryReadoutTable() {
        let present = "Boundary for 'agent'  sha256:deadbeef12345678"
        let none = "'agent' has no boundary. Sessions carry every permission of its role."
        let cases: [(String, CommandResult, CredsdBackend.BoundaryReadout)] = [
            ("present", .success(present), .present("deadbeef12345678")),
            ("absent", .success(none), .absent),
            ("nonzero exit", CommandResult(standardOutput: present, standardError: "", exitCode: 1), .unknown),
            ("unexpected stdout", .success("huh?"), .unknown),
            ("other credential", .success("Boundary for 'other'  sha256:deadbeef12345678"), .unknown),
        ]
        for (label, result, expected) in cases {
            XCTAssertEqual(backend(result).boundaryReadout(credential: "agent"), expected, "case \(label)")
        }
    }

    // unknown maps to a grey indicator, absent to amber, present to confirmed/changed.
    func testBoundaryIndicatorReadoutStatus() {
        XCTAssertEqual(BoundaryIndicator.status(readout: .unknown, pinned: nil, daemonReachable: true), .unknown)
        XCTAssertEqual(BoundaryIndicator.status(readout: .absent, pinned: nil, daemonReachable: true), .noBoundary)
        XCTAssertEqual(BoundaryIndicator.status(readout: .present("a"), pinned: nil, daemonReachable: true), .confirmed)
        XCTAssertEqual(BoundaryIndicator.status(readout: .present("a"), pinned: "a", daemonReachable: true), .confirmed)
        XCTAssertEqual(BoundaryIndicator.status(readout: .present("a"), pinned: "b", daemonReachable: true), .changed)
        XCTAssertEqual(BoundaryIndicator.status(readout: .unknown, pinned: nil, daemonReachable: false), .notApplicable)
    }

    // BoundaryIndicator maps live/pinned digests to the status and the re-pin decision.
    func testBoundaryIndicatorTable() {
        // status(liveDigest, pinned, daemonReachable) -> expected
        XCTAssertEqual(BoundaryIndicator.status(liveDigest: nil, pinned: nil, daemonReachable: true), .noBoundary)
        XCTAssertEqual(BoundaryIndicator.status(liveDigest: nil, pinned: nil, daemonReachable: false), .notApplicable)
        XCTAssertEqual(BoundaryIndicator.status(liveDigest: "a", pinned: nil, daemonReachable: true), .confirmed)
        XCTAssertEqual(BoundaryIndicator.status(liveDigest: "a", pinned: "a", daemonReachable: true), .confirmed)
        XCTAssertEqual(BoundaryIndicator.status(liveDigest: "a", pinned: "b", daemonReachable: true), .changed)
        XCTAssertEqual(BoundaryIndicator.status(liveDigest: "a", pinned: "b", daemonReachable: false), .notApplicable)

        // shouldPin(liveDigest, pinned, acceptedChange)
        XCTAssertTrue(BoundaryIndicator.shouldPin(liveDigest: "a", pinned: nil, acceptedChange: false), "first pin is automatic")
        XCTAssertFalse(BoundaryIndicator.shouldPin(liveDigest: "a", pinned: "a", acceptedChange: false), "same digest: no re-pin")
        XCTAssertFalse(BoundaryIndicator.shouldPin(liveDigest: "a", pinned: "b", acceptedChange: false), "a change is NOT auto-pinned")
        XCTAssertTrue(BoundaryIndicator.shouldPin(liveDigest: "a", pinned: "b", acceptedChange: true), "re-pin only after the gate accepts the change")
        XCTAssertFalse(BoundaryIndicator.shouldPin(liveDigest: nil, pinned: "b", acceptedChange: true), "nothing to pin when there is no live digest")
    }

    // The device-code parser and the tracker: the host arrives BEFORE the code and is kept.
    func testDeviceCodeParsingAndTracker() {
        XCTAssertEqual(DeviceCodePrompt.userCode(in: "Enter this code when prompted: ABCD-1234"), "ABCD-1234")
        XCTAssertNil(DeviceCodePrompt.userCode(in: "Opening your browser…"))
        XCTAssertEqual(DeviceCodePrompt.verificationHost(in: "visit: https://device.sso.us-east-1.amazonaws.com/ now"),
                       "device.sso.us-east-1.amazonaws.com")

        var tracker = DeviceCodeTracker()
        XCTAssertNil(tracker.consume("If the browser doesn't open, visit: https://device.sso.us-east-1.amazonaws.com/"),
                     "a host before any code does not yet produce a display")
        let display = tracker.consume("Enter this code when prompted: ABCD-EFGH")
        XCTAssertEqual(display?.code, "ABCD-EFGH")
        XCTAssertEqual(display?.verificationHost, "device.sso.us-east-1.amazonaws.com", "the earlier host is carried through")
    }

    func testRedactCodeHidesTheCode() {
        let redacted = DeviceCodePrompt.redactCode(in: "Enter this code when prompted: ABCD-1234\nnext line")
        XCTAssertFalse(redacted.contains("ABCD-1234"), "the device code must never survive into logged text")
        XCTAssertTrue(redacted.contains("<code>"))
        XCTAssertTrue(redacted.contains("next line"))
    }

    // an aws-login sign-in prints "Open this URL in a browser to complete login:" then the
    // URL on the next line. The parser returns that first https URL (for a copy button); the
    // redaction strips it from any logged copy; unrelated output yields nil and is left untouched.
    func testLoginURLParsingAndRedaction() {
        let output = """
        Opening login for credential ops
        Open this URL in a browser to complete login:
        https://example.awsapps.com/start/#/device?user_code=ABCD-1234
        waiting for authorization…
        """
        XCTAssertEqual(DeviceCodePrompt.loginURL(inOutput: output),
                       "https://example.awsapps.com/start/#/device?user_code=ABCD-1234")
        let redacted = DeviceCodePrompt.redactLoginURL(in: output)
        XCTAssertFalse(redacted.contains("https://example.awsapps.com"), "the login URL must not survive into logged text")
        XCTAssertTrue(redacted.contains("<login-url>"))
        XCTAssertTrue(redacted.contains("waiting for authorization"))

        // No marker → nil, and redaction leaves the text unchanged.
        let other = "Enter this code when prompted: ABCD-1234\nvisit https://device.sso.example/"
        XCTAssertNil(DeviceCodePrompt.loginURL(inOutput: other))
        XCTAssertEqual(DeviceCodePrompt.redactLoginURL(in: other), other)
    }

    // credsd 0.4.x: the default sign-in prints a URL and no code (nothing is opened); a `--remote`
    // sign-in prints a device code and no sign-in URL marker. The app shows whichever one it gets.
    func testDefaultAndRemoteSignInsAreToldApart() {
        let defaultFlow = "\nOpen this URL in a browser to complete login:\nhttps://example.awsapps.com/authorize?x=1\n"
        var tracker = DeviceCodeTracker()
        for line in defaultFlow.components(separatedBy: "\n") { tracker.consume(line) }
        XCTAssertNil(tracker.display, "the default flow prints no code")
        XCTAssertEqual(DeviceCodePrompt.loginURL(inOutput: defaultFlow), "https://example.awsapps.com/authorize?x=1")

        let remoteFlow = """

        Opening browser for SSO authentication...
        If the browser doesn't open, visit: https://device.sso.us-east-1.amazonaws.com/
        Enter this code when prompted: ABCD-1234

        """
        var remoteTracker = DeviceCodeTracker()
        for line in remoteFlow.components(separatedBy: "\n") { remoteTracker.consume(line) }
        XCTAssertEqual(remoteTracker.display?.code, "ABCD-1234")
        XCTAssertNil(DeviceCodePrompt.loginURL(inOutput: remoteFlow), "the device-code flow has no sign-in URL to copy")
    }

    // The app opens the printed sign-in URL itself, so it must be an https AWS partition host with
    // no user info or port; anything else is shown with Copy only.
    func testOnlyAnAwsHttpsSignInUrlIsOpenedByTheApp() {
        let real = "https://oidc.us-east-1.amazonaws.com/authorize?response_type=code&state=abc&scope=sso%3Aaccount%3Aaccess"
        XCTAssertEqual(DeviceCodePrompt.openableLoginURL(real)?.absoluteString, real)
        XCTAssertNotNil(DeviceCodePrompt.openableLoginURL("https://oidc.cn-north-1.amazonaws.com.cn/authorize?x=1"))
        for refused in [
            "http://oidc.us-east-1.amazonaws.com/authorize",            // not https
            "https://oidc.us-east-1.amazonaws.com.evil.example/a",      // suffix lookalike
            "https://evil.example/oidc.amazonaws.com",                  // AWS name only in the path
            "https://amazonaws.com/authorize",                          // the bare domain, no subdomain
            "https://user@oidc.us-east-1.amazonaws.com/authorize",      // user info
            "https://oidc.us-east-1.amazonaws.com:8443/authorize",      // explicit port
            "https://evil.example%2f.amazonaws.com/authorize",          // percent-encoded host
            "https://oidc.us-east-1.amazonaws.com./authorize",          // trailing dot
            "file:///etc/hosts", "not a url", "",
        ] {
            XCTAssertNil(DeviceCodePrompt.openableLoginURL(refused), refused)
        }
    }

    // Streaming: the script prints the real two-line order to stderr and exits 0. The tracker sees
    // the code and the host; the RESULT text has <code>, never the code (never logged).
    func testCredsLoginStreamsDeviceCodeAndRedactsResult() throws {
        let path = writeExecutableScript("""
        echo "If the browser doesn't open, visit: https://device.sso.us-east-1.amazonaws.com/" >&2
        echo "Enter this code when prompted: ABCD-EFGH" >&2
        exit 0
        """, named: "creds")

        let lines = LineBox()
        let done = expectation(description: "login completes")
        let finalResult = ResultBox()
        let login = CredsLogin(credsPath: path, credential: "agent")
        login.run(onLine: { lines.append($0) }, completion: { result in finalResult.set(result); done.fulfill() })
        wait(for: [done], timeout: 5)

        var tracker = DeviceCodeTracker()
        for line in lines.all { tracker.consume(line) }
        XCTAssertEqual(tracker.display?.code, "ABCD-EFGH")
        XCTAssertEqual(tracker.display?.verificationHost, "device.sso.us-east-1.amazonaws.com")

        guard case .success(let commandResult) = finalResult.value else { return XCTFail("expected success") }
        XCTAssertFalse(commandResult.standardError.contains("ABCD-EFGH"), "the code must be redacted from the result")
        XCTAssertTrue(commandResult.standardError.contains("<code>"))
    }

    // the terminationHandler drains the stderr the child left buffered, so the final error
    // line reaches the result even if the streaming handler had not yet read it.
    func testCredsLoginDrainsFinalStderr() throws {
        let path = writeExecutableScript("echo boom >&2\nexit 3\n", named: "creds")
        let done = expectation(description: "login completes")
        let finalResult = ResultBox()
        let login = CredsLogin(credsPath: path, credential: "agent")
        login.run(onLine: { _ in }, completion: { result in finalResult.set(result); done.fulfill() })
        wait(for: [done], timeout: 5)
        guard case .success(let commandResult) = finalResult.value else { return XCTFail("expected success result") }
        XCTAssertEqual(commandResult.exitCode, 3)
        XCTAssertTrue(commandResult.standardError.contains("boom"), "the final stderr line must reach the result")
    }

    // the child exits 0 but leaves a grandchild (`sleep 30 &`) holding the stderr write end
    // open. The completion must still arrive promptly after the child exits — the reader drains the
    // buffered bytes without waiting for the stream to close, so the spinner cannot hang.
    func testCredsLoginCompletesWhenChildLeavesStderrOpen() throws {
        let path = writeExecutableScript("""
        sleep 30 &
        echo "Enter this code when prompted: ABCD-EFGH" >&2
        exit 0
        """, named: "creds")
        let done = expectation(description: "login completes despite an open stderr")
        let finalResult = ResultBox()
        let login = CredsLogin(credsPath: path, credential: "agent", timeout: 30)
        login.run(onLine: { _ in }, completion: { result in finalResult.set(result); done.fulfill() })
        // The child exits at once; with a blocking reader this would wait ~30 s for the grandchild.
        // The exit code is unknowable here (the pipe never closes, so the status is never reaped);
        // what matters is that completion arrives promptly and the code is never leaked.
        wait(for: [done], timeout: 5)
        guard case .success(let commandResult) = finalResult.value else { return XCTFail("expected success") }
        XCTAssertFalse(commandResult.standardError.contains("ABCD-EFGH"), "the code must be redacted")
    }

    // A slow child exceeds a 1 s timeout → .timedOut. `exec` so SIGTERM reaches the sleeper
    // directly (a real `creds login` is a single binary that responds to SIGTERM).
    func testCredsLoginTimesOut() throws {
        let path = writeExecutableScript("exec sleep 5\n", named: "creds")
        let done = expectation(description: "timeout")
        let finalResult = ResultBox()
        let login = CredsLogin(credsPath: path, credential: "agent", timeout: 1)
        login.run(onLine: { _ in }, completion: { result in finalResult.set(result); done.fulfill() })
        wait(for: [done], timeout: 4)
        guard case .failure(let error) = finalResult.value, case CommandRunnerError.timedOut = error else {
            return XCTFail("expected a timeout failure")
        }
    }

    // cancel() while the child sleeps → completion ALWAYS arrives within 2 s: a failure, or a success
    // with a non-zero exit (the child was terminated, never a clean exit 0).
    func testCredsLoginCancelTerminatesChild() throws {
        let path = writeExecutableScript("exec sleep 5\n", named: "creds")
        let done = expectation(description: "cancelled")
        let finalResult = ResultBox()
        let login = CredsLogin(credsPath: path, credential: "agent", timeout: 30)
        login.run(onLine: { _ in }, completion: { result in finalResult.set(result); done.fulfill() })
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { login.cancel() }
        // Generous ceiling (the expectation returns as soon as the completion fires, ~0.3 s): a
        // terminate+reap can briefly exceed 2 s under heavy parallel test load.
        wait(for: [done], timeout: 5)
        switch finalResult.value {
        case .failure:
            break
        case .success(let commandResult):
            XCTAssertNotEqual(commandResult.exitCode, 0, "a cancelled login never exits cleanly")
        case .none:
            XCTFail("the completion must fire after cancel")
        }
    }
}

/// A tiny thread-safe collector for the lines streamed on a background queue.
private final class LineBox: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.lock(); lines.append(line); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
}

/// A thread-safe holder for the completion result delivered on CredsLogin's background queue.
private final class ResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<CommandResult, Error>?
    func set(_ value: Result<CommandResult, Error>) { lock.lock(); result = value; lock.unlock() }
    var value: Result<CommandResult, Error>? { lock.lock(); defer { lock.unlock() }; return result }
}
