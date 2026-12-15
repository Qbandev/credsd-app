import XCTest

/// `scripts/install-check.sh` is the single source of truth for the install commands, and
/// the README Install section must show the same command lines. This test fails if the two diverge,
/// so the documented install steps can never drift from the script CI actually runs.
final class InstallDocsParityTests: XCTestCase {
    private func repoRoot() -> URL {
        // #filePath is Tests/CredsdAppCoreTests/InstallDocsParityTests.swift; the repo root is three up.
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// Command lines the script declares as the documented install commands (comment lines between
    /// its `README-INSTALL-COMMANDS` markers, with the leading `#` and indentation stripped).
    private func scriptCommands() throws -> [String] {
        let text = try String(contentsOf: repoRoot().appendingPathComponent("scripts/install-check.sh"), encoding: .utf8)
        return linesBetween(text, begin: "README-INSTALL-COMMANDS:BEGIN", end: "README-INSTALL-COMMANDS:END")
            .map { $0.drop { $0 == "#" || $0 == " " || $0 == "\t" } }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Command lines shown inside fenced `bash` blocks between the README's `README-INSTALL-COMMANDS`
    /// markers (prose and headings are ignored; only the actual commands count).
    private func readmeCommands() throws -> [String] {
        let text = try String(contentsOf: repoRoot().appendingPathComponent("README.md"), encoding: .utf8)
        var inFence = false
        var commands: [String] = []
        for raw in linesBetween(text, begin: "README-INSTALL-COMMANDS:BEGIN", end: "README-INSTALL-COMMANDS:END") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { inFence.toggle(); continue }
            if inFence && !line.isEmpty { commands.append(line) }
        }
        return commands
    }

    private func linesBetween(_ text: String, begin: String, end: String) -> [String] {
        var collecting = false
        var result: [String] = []
        for line in text.components(separatedBy: "\n") {
            if line.contains(begin) { collecting = true; continue }
            if line.contains(end) { break }
            if collecting { result.append(line) }
        }
        return result
    }

    func testReadmeInstallCommandsMatchTheScript() throws {
        let script = try scriptCommands()
        let readme = try readmeCommands()
        XCTAssertFalse(script.isEmpty, "the script declares no install commands between its markers")
        XCTAssertEqual(readme, script,
                       "README Install commands drifted from scripts/install-check.sh. README=\(readme) script=\(script)")
    }
}
