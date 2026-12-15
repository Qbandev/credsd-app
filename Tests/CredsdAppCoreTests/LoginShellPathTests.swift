import XCTest
@testable import CredsdAppCore

/// the login-shell PATH is resolved with a timeout, cached once per launch, and falls back
/// to the safe default PATH on timeout or error. (It is also resolved off the main actor; that is a
/// call-site property, exercised here only through the non-blocking read `cachedOrDefault`.)
final class LoginShellPathTests: XCTestCase {
    func testDirectoriesParsesPathElseFallsBackToSafeDefault() {
        let table: [(name: String, configure: (RecordingCommandRunner) -> Void, expected: [String])] = [
            ("parses a colon-separated PATH", { r in
                r.stub(argumentsContain: ["-lc"], result: .success("/opt/bin:/usr/bin::/usr/local/bin"))
            }, ["/opt/bin", "/usr/bin", "/usr/local/bin"]),
            ("non-zero exit → safe default", { r in r.defaultResult = .failure("boom") }, LoginShellPATH.safeDefault),
            ("timeout/throw → safe default", { r in r.stubThrow(argumentsContain: ["-lc"]) }, LoginShellPATH.safeDefault),
            ("empty output → safe default", { r in r.stub(argumentsContain: ["-lc"], result: .success("")) }, LoginShellPATH.safeDefault),
        ]
        for c in table {
            let runner = RecordingCommandRunner()
            c.configure(runner)
            XCTAssertEqual(LoginShellPATH.directories(runner: runner), c.expected, c.name)
        }
    }

    func testDirectoriesCarriesATimeout() {
        let runner = RecordingCommandRunner()
        _ = LoginShellPATH.directories(timeout: 5, runner: runner)
        XCTAssertEqual(runner.invocations.first?.timeout, 5, "the shell PATH lookup must carry a timeout so it cannot hang")
    }

    func testPrimeCachesOncePerLaunch() {
        // prime() caches process-globally. After the first resolve, a second call — even with a
        // runner that would throw — returns the first value, proving it is cached once per launch.
        let first = RecordingCommandRunner()
        first.stub(argumentsContain: ["-lc"], result: .success("/x/bin"))
        let primed = LoginShellPATH.prime(runner: first)
        XCTAssertEqual(primed, ["/x/bin"])

        let throwing = RecordingCommandRunner()
        throwing.stubThrow(argumentsContain: ["-lc"])
        XCTAssertEqual(LoginShellPATH.prime(runner: throwing), primed, "prime resolves at most once per launch")
        XCTAssertEqual(LoginShellPATH.cachedOrDefault(), primed, "cachedOrDefault returns the primed value")
    }
}
