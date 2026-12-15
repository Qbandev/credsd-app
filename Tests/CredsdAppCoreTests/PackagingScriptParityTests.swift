import XCTest

/// there is exactly one way to zip the app and write its checksum — `scripts/package-app.sh`.
/// The CI workflow, the release workflow and install-check must all package through it, and none may
/// run `ditto -c` or `shasum -a 256` directly, so the archive name, layout and checksum can never
/// drift between the paths that build release artifacts. This source scan is the standing guard.
final class PackagingScriptParityTests: XCTestCase {
    private func repoFile(_ relativePath: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    func testReleaseArtifactPackagingGoesThroughPackageAppScript() throws {
        for path in [".github/workflows/ci.yml", ".github/workflows/release.yml", "scripts/install-check.sh"] {
            let text = try repoFile(path)
            XCTAssertTrue(text.contains("scripts/package-app.sh"),
                          "\(path) must package the app through scripts/package-app.sh")
            XCTAssertFalse(text.contains("ditto -c"),
                           "\(path) must not run `ditto -c` directly; use scripts/package-app.sh")
            XCTAssertFalse(text.contains("shasum -a 256"),
                           "\(path) must not run `shasum -a 256` directly; use scripts/package-app.sh")
        }
    }
}
