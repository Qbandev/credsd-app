import XCTest
import Foundation

/// Shared test file helpers: a temp directory and an executable script writer, both cleaned up via
/// `addTeardownBlock`. Replaces the per-file `executableStub` / `writeExecutable` / `writeFakeCreds`
/// copies so there is one place that makes a throwaway executable for process/backend tests.
extension XCTestCase {
    /// A fresh 0700 temp directory, removed at test teardown.
    func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    /// Writes an executable `#!/bin/sh` script with `body` as its content (an empty body is a valid
    /// no-op script), in a fresh temp dir, and returns its path. Removed at teardown.
    @discardableResult
    func writeExecutableScript(_ body: String = "", named name: String = "tool") -> String {
        let path = makeTempDir().appendingPathComponent(name)
        try? Data(("#!/bin/sh\n" + body).utf8).write(to: path)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.path)
        return path.path
    }
}
