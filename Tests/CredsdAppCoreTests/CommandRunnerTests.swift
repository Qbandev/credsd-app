import XCTest
@testable import CredsdAppCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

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

    // Deterministic FD-reuse regression: a cancelled drain thread must never read from a
    // descriptor number that has been reused for a different file (e.g. the credsd socket).
    func testCancelledDrainNeverReadsFromReusedDescriptor() {
        final class StopFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var stopped = false
            var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
            func stop() { lock.lock(); stopped = true; lock.unlock() }
        }

        var sawReadFDReuse = false
        for _ in 0..<10 {
            // Create a source pipe (the "pipe" the drain would read from) and a cancel pipe.
            let sourcePipe = Pipe()
            var cancelFDs: [Int32] = [-1, -1]
            XCTAssertEqual(pipe(&cancelFDs), 0)
            let cancelReadFD = cancelFDs[0]
            let cancelWriteFD = cancelFDs[1]

            let collector = SystemCommandRunner.DataCollector()
            let sourceReadFD = sourcePipe.fileHandleForReading.fileDescriptor
            let sourceWriteFD = sourcePipe.fileHandleForWriting.fileDescriptor
            let stop = StopFlag()

            // Writer thread: keep writing chunks to the source pipe's write end until stopped.
            let writeGroup = DispatchGroup()
            DispatchQueue.global().async(group: writeGroup) {
                var i: UInt8 = 0
                while !stop.isStopped {
                    let ok = write(sourceWriteFD, &i, 1)
                    if ok < 0 { break }
                    i = UInt8(truncatingIfNeeded: i &+ 1)
                    usleep(1000)
                }
            }

            // Drain thread: run SystemCommandRunner.drainPipe on the source pipe's read fd.
            let drainGroup = DispatchGroup()
            DispatchQueue.global().async(group: drainGroup) {
                SystemCommandRunner.drainPipe(fd: sourceReadFD, cancelFD: cancelReadFD, into: collector)
            }

            // Signal cancellation and wait for both threads: drain first, then stop the writer.
            usleep(1000)
            SystemCommandRunner.signalCancel(cancelWriteFD)
            drainGroup.wait()

            // Close the Pipe handles and cancel pipe strictly after the drain thread has joined.
            // Closing via FileHandle avoids a later double close of a reused fd.
            stop.stop()
            writeGroup.wait()
            try? sourcePipe.fileHandleForWriting.close()
            try? sourcePipe.fileHandleForReading.close()
            close(cancelReadFD)
            close(cancelWriteFD)

            // Immediately allocate a new pipe; its read fd may reuse a freed descriptor number.
            var victim: [Int32] = [-1, -1]
            XCTAssertEqual(pipe(&victim), 0)
            let victimWriteFD = victim[1]
            let victimReadFD = victim[0]
            if victimReadFD == sourceReadFD || victimReadFD == cancelReadFD {
                sawReadFDReuse = true
            }

            // Write a JSON-RPC-like sentinel into victim[1], then confirm victim[0] yields it intact
            // with nothing consumed by the cancelled drain.
            let sentinel = Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}".utf8)
            let writtenCount = sentinel.withUnsafeBytes {
                write(victimWriteFD, $0.baseAddress, $0.count)
            }
            XCTAssertEqual(writtenCount, sentinel.count)
            usleep(1000)
            let flags = fcntl(victimReadFD, F_GETFL)
            _ = fcntl(victimReadFD, F_SETFL, flags | O_NONBLOCK)
            var buffer = [UInt8](repeating: 0, count: 65536)
            var bytesRead = 0
            buffer.withUnsafeMutableBytes { bytesRead = read(victimReadFD, $0.baseAddress, $0.count) }
            XCTAssertEqual(bytesRead, sentinel.count)
            XCTAssertEqual(Data(buffer[0..<bytesRead]), sentinel)

            // Clean up the victim pipe.
            close(victimReadFD)
            close(victimWriteFD)
        }
        XCTAssertTrue(sawReadFDReuse, "victim pipe must reuse a freed read descriptor at least once")
    }

    // End-to-end: a grandchild holding both stdout and stderr open must not steal from the next
    // descriptor opened after the run returns.
    func testGrandchildHoldingPipesOpenDoesNotStealFromNextDescriptor() {
        // Script: prints READY to stdout and ERR_READY to stderr, spawns a background grandchild
        // that holds both open and trickles bytes, then exits.
        let dir = makeTempDir()
        let pidFile = dir.appendingPathComponent("grandchild.pid").path
        let tool = writeExecutableScript(
            "echo READY; echo ERR_READY 1>&2; " +
            "(i=0; while [ $i -lt 200 ]; do printf x || exit 0; printf y >&2 || exit 0; sleep 0.01; i=$((i+1)); done) & echo $! > \"\(pidFile)\"\n")
        // Run with a short postExitDrainTimeout; the grandchild is still alive when run returns
        // on macOS. Teardown kills any leftover grandchild.
        addTeardownBlock {
            if let pidText = try? String(contentsOfFile: pidFile),
               let pid = Int(pidText.trimmingCharacters(in: .whitespacesAndNewlines)) {
                kill(pid_t(pid), SIGKILL)
            }
        }
        let result = try? SystemCommandRunner(postExitDrainTimeout: 0.05)
            .run(CommandSpec(executable: tool, arguments: [], timeout: 0.2))
        if let result {
            XCTAssertTrue(result.standardOutput.hasPrefix("READY"), "stdout carries READY")
            XCTAssertTrue(result.standardError.hasPrefix("ERR_READY"), "stderr carries ERR_READY")
        }
        // Immediately after run returns (while the grandchild is still alive), open a victim pipe.
        var victim: [Int32] = [-1, -1]
        XCTAssertEqual(pipe(&victim), 0)
        let sentinel = Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}".utf8)
        let written = sentinel.withUnsafeBytes { write(victim[1], $0.baseAddress, $0.count) }
        XCTAssertEqual(written, sentinel.count)
        usleep(30000)
        let flags = fcntl(victim[0], F_GETFL)
        _ = fcntl(victim[0], F_SETFL, flags | O_NONBLOCK)
        var buffer = [UInt8](repeating: 0, count: 65536)
        var bytesRead = 0
        buffer.withUnsafeMutableBytes { bytesRead = read(victim[0], $0.baseAddress, $0.count) }
        XCTAssertEqual(bytesRead, sentinel.count)
        XCTAssertEqual(Data(buffer[0..<bytesRead]), sentinel)
        close(victim[0])
        close(victim[1])
    }

    // >64 KiB on both stdout and stderr concurrently: poll + non-blocking read must capture
    // every byte without deadlock or drops.
    func testRunLargeConcurrentStdoutAndStderrCapturesAllBytes() throws {
        let tool = writeExecutableScript(
            "head -c 200000 /dev/zero | tr '\\0' A & head -c 200000 /dev/zero | tr '\\0' B >&2 & wait\n")
        let result = try SystemCommandRunner().run(CommandSpec(executable: tool, arguments: []))
        XCTAssertEqual(result.standardOutput.count, 200_000)
        XCTAssertEqual(result.standardError.count, 200_000)
        XCTAssertEqual(result.exitCode, 0)
    }

    // Neither the cancel-pipe descriptors nor the Pipe handles may leak on the normal, timed-out,
    // and failed (missing executable) paths.
    func testRunDoesNotLeakFileDescriptorsAcrossNormalTimeoutAndFailedRuns() {
        func openFDCount() -> Int {
            var count = 0
            for fd in Int32(0)..<Int32(256) {
                if fcntl(fd, F_GETFD) != -1 { count += 1 }
            }
            return count
        }

        // Warm-up run so one-time Foundation/libdispatch lazy init descriptors are already open.
        let warm = writeExecutableScript("echo ok\n")
        _ = try? SystemCommandRunner().run(CommandSpec(executable: warm, arguments: []))

        let baseline = openFDCount()

        // 1. Normal command.
        let normal = writeExecutableScript("echo ok\n")
        _ = try? SystemCommandRunner().run(CommandSpec(executable: normal, arguments: []))

        // 2. Timed-out command.
        let sleeper = writeExecutableScript("exec sleep 5\n")
        _ = try? SystemCommandRunner(postExitDrainTimeout: 0.05)
            .run(CommandSpec(executable: sleeper, arguments: [], timeout: 0.1))

        // 3. Missing executable.
        _ = try? SystemCommandRunner().run(CommandSpec(executable: "/nonexistent/credsd-app-missing-bin", arguments: []))

        XCTAssertEqual(openFDCount(), baseline, "no descriptor leaks on any exit path")
    }
}
