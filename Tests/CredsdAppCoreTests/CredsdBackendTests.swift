import XCTest
@testable import CredsdAppCore

/// The daemon backend: one `creds list --format json` call yields both the sessions and the health,
/// a non-JSON result reports the daemon unreachable with the first stderr line (never a canned
/// version string), and the backend never runs `creds get`.
final class CredsdBackendTests: XCTestCase {
    func testSnapshotParsesSessionsAndReportsReachable() throws {
        let runner = RecordingCommandRunner()
        runner.stub(argumentsContain: ["list", "--format", "json"],
                    result: .success(#"[{"name":"agent","kind":"session_credentials","status":"active","tags":{}}]"#))
        let backend = CredsdBackend(runner: runner, credsPath: writeExecutableScript(named: "creds"))
        let snapshot = try backend.snapshot()
        XCTAssertEqual(snapshot.sessions.map(\.name), ["agent"])
        XCTAssertTrue(snapshot.sessions[0].isSignedIn)
        XCTAssertTrue(snapshot.health.daemonReachable)
        XCTAssertTrue(snapshot.health.credsInstalled)

        // Folded from the logout test: the backend's calls (list + a logout) never invoke `creds get`.
        _ = try backend.logout(credential: "agent")
        XCTAssertFalse(runner.didRun(argumentsContain: ["get"]), "the backend must never invoke `creds get`")
    }

    func testSnapshotReportsUnreachableWithFirstStderrLineWhenNoJSON() throws {
        let runner = RecordingCommandRunner()
        runner.stub(argumentsContain: ["list"], result: CommandResult(
            standardOutput: "", standardError: "cannot connect to daemon socket\nmore detail", exitCode: 1))
        let snapshot = try CredsdBackend(runner: runner, credsPath: writeExecutableScript(named: "creds")).snapshot()
        XCTAssertTrue(snapshot.sessions.isEmpty)
        XCTAssertFalse(snapshot.health.daemonReachable)
        XCTAssertTrue(snapshot.health.details.contains("cannot connect to daemon socket"))
        XCTAssertFalse(snapshot.health.details.contains("more detail"), "only the first stderr line is shown")
    }

    func testSnapshotReportsNotInstalledWhenCredsPathMissing() throws {
        let snapshot = try CredsdBackend(runner: RecordingCommandRunner(), credsPath: "/no/such/creds").snapshot()
        XCTAssertFalse(snapshot.health.credsInstalled)
        XCTAssertFalse(snapshot.health.daemonReachable)
    }

    // MARK: creds logout result classification
    // `creds` exits 1 for EVERY error. Only the "warning: signed out of <name> here" line marks the
    // exit 1 that still deleted the local session (SSO did not end the session), so everything else
    // with exit 1 must be a failure, never "signed out".

    func testClassifyExitZeroIsSignedOut() {
        let result = CommandResult(standardOutput: "signed out of operator; run `creds login --credential operator` to sign in again",
                                   standardError: "", exitCode: 0)
        XCTAssertEqual(LogoutOutcome.classify(result, credential: "operator"), .signedOut)
        XCTAssertTrue(LogoutOutcome.signedOut.isSignedOut)
    }

    func testClassifyExit1WithWarningPrefixIsLocalOnly() {
        let warning = "warning: signed out of operator here, but SSO did not end the session, which may still be live."
        let outcome = LogoutOutcome.classify(CommandResult(standardOutput: "", standardError: warning + "\n", exitCode: 1),
                                             credential: "operator")
        XCTAssertEqual(outcome, .signedOutLocalOnly(warning))
        XCTAssertTrue(outcome.isSignedOut)
    }

    func testClassifyOtherExit1IsFailure() {
        let errors = [
            "error: cannot connect to daemon socket",
            "error: credential not found",
            "error: another operation held this user's write lock for longer than 10s, so 'operator' was not signed out; nothing was deleted, retry",
        ]
        for stderr in errors {
            let outcome = LogoutOutcome.classify(CommandResult(standardOutput: "", standardError: stderr, exitCode: 1),
                                                 credential: "operator")
            XCTAssertEqual(outcome, .failed(stderr))
            XCTAssertFalse(outcome.isSignedOut, "exit 1 with \"\(stderr)\" must not count as signed out")
        }
    }

    func testClassifyWarningNamingAnotherCredentialIsFailure() {
        let stderr = "warning: signed out of agent here, but SSO did not end the session"
        let outcome = LogoutOutcome.classify(CommandResult(standardOutput: "", standardError: stderr, exitCode: 1),
                                             credential: "operator")
        XCTAssertFalse(outcome.isSignedOut)
    }

    func testClassifyUsageErrorExit2IsFailure() {
        let outcome = LogoutOutcome.classify(CommandResult(standardOutput: "", standardError: "usage: creds logout", exitCode: 2),
                                             credential: "operator")
        XCTAssertFalse(outcome.isSignedOut)
    }

    func testSignOutRunnerErrorIsFailure() {
        let runner = RecordingCommandRunner()
        runner.stubThrow(argumentsContain: ["logout"])
        let outcome = CredsdBackend(runner: runner, credsPath: "/usr/local/bin/creds").signOut(credential: "operator")
        guard case .failed = outcome else { return XCTFail("a timeout or launch error must be a failure, got \(outcome)") }
    }

    func testSignOutPassesTimeoutAndCredential() {
        let runner = RecordingCommandRunner()
        let outcome = CredsdBackend(runner: runner, credsPath: "/usr/local/bin/creds").signOut(credential: "operator", timeout: 5)
        XCTAssertEqual(outcome, .signedOut)
        XCTAssertEqual(runner.invocations.last?.arguments, ["logout", "--credential", "operator"])
        XCTAssertEqual(runner.invocations.last?.timeout, 5)
    }
}
