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

    func testVersionIsTrimmedOutputOrNilWhenCredsCannotAnswer() {
        let creds = writeExecutableScript(named: "creds")
        func version(_ result: CommandResult) -> String? {
            let runner = RecordingCommandRunner()
            runner.stub(argumentsContain: ["--version"], result: result)
            return CredsdBackend(runner: runner, credsPath: creds).version()
        }
        XCTAssertEqual(version(.success("creds 0.4.0\n")), "creds 0.4.0")
        XCTAssertNil(version(CommandResult(standardOutput: "creds 0.4.0", standardError: "boom", exitCode: 1)))
        XCTAssertNil(version(.success("  \n")))
        XCTAssertNil(CredsdBackend(runner: RecordingCommandRunner(), credsPath: "/no/such/creds").version())
        let timingOut = RecordingCommandRunner()
        timingOut.stubThrow(argumentsContain: ["--version"])
        XCTAssertNil(CredsdBackend(runner: timingOut, credsPath: creds).version())
    }
}
