import XCTest
@testable import CredsdAppCore

/// the bundled read-only Agent policy template must be a valid, read-only policy and be
/// byte-for-byte the shipped `examples/agent-boundary-readonly.example.json`, so the template the app
/// writes and the one the README documents never drift.
final class PolicyTemplateTests: XCTestCase {
    private var exampleFileURL: URL {
        // This test file is Tests/CredsdAppCoreTests/PolicyTemplateTests.swift; the example is at the
        // repo root under examples/.
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("examples/agent-boundary-readonly.example.json")
    }

    func testTemplateIsByteEqualToShippedExample() throws {
        let onDisk = try Data(contentsOf: exampleFileURL)
        XCTAssertEqual(AgentPolicy.readOnlyTemplateData, onDisk,
                       "the embedded template drifted from examples/agent-boundary-readonly.example.json")
    }

    func testTemplateChecksValidAndWithinTheSizeLimit() throws {
        switch AgentPolicy.check(Data(AgentPolicy.readOnlyTemplateJSON.utf8)) {
        case .success(let checked):
            XCTAssertLessThanOrEqual(checked.byteCount, AgentPolicy.maxBytes)
            XCTAssertFalse(checked.allowActions.isEmpty, "the template allows the read-only actions")
            XCTAssertFalse(checked.denyActions.isEmpty, "the template denies the sensitive read actions")
            // The conservative verb heuristic flags this template (it allows logs:StartQuery /
            // StopQuery / FilterLogEvents, whose verbs are not in the read-only list), so the UI shows
            // the advisory "may allow changes" note for it. That is expected, not a template error.
            XCTAssertTrue(checked.mayAllowChanges)
        case .failure(let error):
            XCTFail("the bundled template should be valid, got \(error)")
        }
    }
}
