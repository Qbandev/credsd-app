import XCTest
@testable import CredsdAppCore

/// `CredsdBackend.boundarySet/Unset` must run the documented creds commands, pass the policy
/// as a `file://` path (never the body), and map the CLI result to a `CredsBoundaryOutcome`.
final class BoundaryBackendTests: XCTestCase {
    private func backend(_ runner: RecordingCommandRunner) -> CredsdBackend {
        CredsdBackend(runner: runner, credsPath: "/usr/bin/creds")
    }

    func testBoundarySetRunsCommandWithFilePathAndReportsSaved() throws {
        let runner = RecordingCommandRunner()
        runner.stub(argumentsContain: ["boundary", "set"], result: .success(""))
        let url = URL(fileURLWithPath: "/tmp/credsd-app-policy/policy.json")

        let outcome = try backend(runner).boundarySet(credential: "agent-ro", policyFileURL: url)

        XCTAssertEqual(outcome, .saved)
        XCTAssertTrue(runner.didRun(argumentsContain: ["boundary", "set", "--credential", "agent-ro", "--policy"]))
        let spec = runner.invocations.first { RecordingCommandRunner.contains($0.arguments, ["boundary", "set"]) }
        XCTAssertEqual(spec?.arguments.last, "file:///tmp/credsd-app-policy/policy.json",
                       "the policy is passed as a file:// path, never inline")
    }

    func testBoundarySetReportsRejectedByAWS() throws {
        let runner = RecordingCommandRunner()
        runner.stub(argumentsContain: ["boundary", "set"], result: .failure("AccessDenied: not authorized to set boundary"))
        let outcome = try backend(runner).boundarySet(credential: "agent-ro",
                                                       policyFileURL: URL(fileURLWithPath: "/tmp/p.json"))
        guard case .rejectedByAWS = outcome else { return XCTFail("expected rejectedByAWS, got \(outcome)") }
    }

    func testBoundaryUnsetRunsCommandAndReportsSaved() throws {
        let runner = RecordingCommandRunner()
        runner.stub(argumentsContain: ["boundary", "unset"], result: .success(""))
        let outcome = try backend(runner).boundaryUnset(credential: "agent-ro")
        XCTAssertEqual(outcome, .saved)
        XCTAssertTrue(runner.didRun(argumentsContain: ["boundary", "unset", "--credential", "agent-ro"]))
    }
}
