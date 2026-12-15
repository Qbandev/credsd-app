import XCTest
@testable import CredsdAppCore

/// The real process runner (used for every `creds` call) and the executable locator. These assert
/// behaviour that matters for security and correctness: output/exit capture, the timeout that stops
/// a hung child, and the configured-path-then-search resolution.
final class CommandRunnerTests: XCTestCase {
    // One run that exercises argv, stdout, stderr and a non-zero exit code together.
    func testRunCapturesStdoutStderrAndExitCode() throws {
        let tool = writeExecutableScript("printf '%s' \"$1\"; echo err 1>&2; exit 7\n")
        let result = try SystemCommandRunner().run(CommandSpec(executable: tool, arguments: ["hello"]))
        XCTAssertEqual(result.standardOutput, "hello", "stdout carries the passed argument")
        XCTAssertEqual(result.standardError, "err\n")
        XCTAssertEqual(result.exitCode, 7)
        XCTAssertFalse(result.succeeded)
    }

    // A hung child is stopped exactly at the timeout. `exec` so SIGTERM reaches the sleeper.
    func testRunTimesOutAndStopsChild() throws {
        let tool = writeExecutableScript("exec sleep 5\n")
        XCTAssertThrowsError(try SystemCommandRunner(postExitDrainTimeout: 0.3)
            .run(CommandSpec(executable: tool, arguments: [], timeout: 0.5))) {
            XCTAssertEqual($0 as? CommandRunnerError, .timedOut(0.5))
        }
    }

    // the child exits immediately but leaves a backgrounded grandchild holding stdout open.
    // The run must NOT block for the grandchild's whole lifetime (30s). On macOS the child's exit is
    // detected at once (kevent) and the buffered output is returned after the bounded drain; on Linux
    // swift-corelibs ties exit detection to stdout EOF, so the 3s command timeout is the bound and the
    // call throws .timedOut. Either way it returns quickly — the point is it never hangs for 30s.
    func testRunDoesNotHangWhenGrandchildHoldsStdoutOpen() {
        let tool = writeExecutableScript("echo HELLO; sleep 30 &\n")
        let start = Date()
        let result = try? SystemCommandRunner(postExitDrainTimeout: 0.3)
            .run(CommandSpec(executable: tool, arguments: [], timeout: 0.5))
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 4, "must not block on the grandchild's open pipe for its full lifetime")
        if let result { XCTAssertTrue(result.standardOutput.contains("HELLO"), "buffered output is returned") }
    }

    // minimalEnvironment forwards only the allow-listed keys from its source: PATH passes through,
    // credsd overrides and AWS secrets never do.
    func testMinimalEnvironmentIsRestricted() {
        let env = SystemCommandRunner.minimalEnvironment(from: [
            "PATH": "/custom/bin",
            "CREDSD_DATA_DIR": "/x",
            "CREDSD_SOCKET": "/y",
            "AWS_SECRET_ACCESS_KEY": "shh",
        ])
        XCTAssertEqual(env["PATH"], "/custom/bin", "PATH is forwarded from the source")
        XCTAssertNil(env["CREDSD_DATA_DIR"], "credsd overrides must not reach the child")
        XCTAssertNil(env["CREDSD_SOCKET"], "credsd overrides must not reach the child")
        XCTAssertNil(env["AWS_SECRET_ACCESS_KEY"], "AWS secrets must not reach the child")
    }
}
