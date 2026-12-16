import XCTest
@testable import CredsdAppCore

final class ToolVersionsTests: XCTestCase {
    func testParsesAwsCliVersionLine() throws {
        let version = try XCTUnwrap(AwsCliVersion.parse("aws-cli/2.43.7 Python/3.13.1 Darwin/25.3.0 source/arm64"))
        XCTAssertEqual(version.major, 2)
        XCTAssertEqual(version.minor, 43)
        XCTAssertEqual(version.patch, 7)
        XCTAssertNil(AwsCliVersion.parse("creds 0.3.0"))
        XCTAssertNil(AwsCliVersion.parse(""))
    }

    func testMinimumIsAwsCliTwoNine() {
        XCTAssertTrue(AwsCliVersion.isSupported("aws-cli/2.9.0 Python/3.9.11 Darwin/22.1.0 exe/x86_64"))
        XCTAssertTrue(AwsCliVersion.isSupported("aws-cli/2.43.7 Python/3.13.1 Darwin/25.3.0 source/arm64"))
        XCTAssertTrue(AwsCliVersion.isSupported("aws-cli/2.10.0 Python/3.9.11 Linux/6.1 exe/x86_64"))
        XCTAssertFalse(AwsCliVersion.isSupported("aws-cli/2.8.13 Python/3.9.11 Darwin/22.1.0 exe/x86_64"))
        XCTAssertFalse(AwsCliVersion.isSupported("aws-cli/1.36.0 Python/3.12.0 Darwin/24.0.0 botocore/1.35.0"))
        XCTAssertFalse(AwsCliVersion.isSupported("not a version"))
    }

    func testShortVersionDropsPythonAndOs() {
        XCTAssertEqual(AwsCliVersion.shortVersion("aws-cli/2.8.13 Python/3.9.11 Darwin/22.1.0"), "aws-cli/2.8.13")
    }

    func testReadUsesStdoutThenStderrAndNilOnFailure() {
        let runner = RecordingCommandRunner()
        runner.stub(argumentsContain: ["--version"],
                    result: CommandResult(standardOutput: "aws-cli/2.43.7 Python/3.13.1\n", standardError: "", exitCode: 0))
        XCTAssertEqual(AwsCliVersion.read(awsPath: "/opt/homebrew/bin/aws", runner: runner), "aws-cli/2.43.7 Python/3.13.1")
        XCTAssertEqual(runner.invocations.first?.arguments, ["--version"])

        let old = RecordingCommandRunner()
        old.stub(argumentsContain: ["--version"],
                 result: CommandResult(standardOutput: "", standardError: "aws-cli/1.16.0 Python/2.7\n", exitCode: 0))
        XCTAssertEqual(AwsCliVersion.read(awsPath: "/usr/local/bin/aws", runner: old), "aws-cli/1.16.0 Python/2.7")

        let failing = RecordingCommandRunner()
        failing.stub(argumentsContain: ["--version"], result: CommandResult(standardOutput: "", standardError: "boom", exitCode: 1))
        XCTAssertNil(AwsCliVersion.read(awsPath: "/usr/local/bin/aws", runner: failing))
    }

    func testIssueIsNilForSupportedOrUnknownVersions() {
        XCTAssertNil(ToolVersionIssue.creds("creds 0.3.0"))
        XCTAssertNil(ToolVersionIssue.creds(nil))
        XCTAssertNil(ToolVersionIssue.aws("aws-cli/2.43.7 Python/3.13.1"))
        XCTAssertNil(ToolVersionIssue.aws(nil))
    }

    func testIssueSaysWhatIsReportedAndNeeded() {
        XCTAssertEqual(ToolVersionIssue.creds("creds 0.4.0"), "reports creds 0.4.0, needs credsd 0.3.x (pre-release)")
        XCTAssertEqual(ToolVersionIssue.aws("aws-cli/2.8.13 Python/3.9.11 Darwin/22.1.0"),
                       "reports aws-cli/2.8.13, needs AWS CLI v2.9.0 or later")
    }

    func testWizardToolsStepBlocksOnAnUnsupportedVersion() {
        var state = SetupWizardState(credsFound: true, awsFound: true)
        XCTAssertTrue(state.toolsReady, "unknown versions do not block")
        state.credsVersionOutput = "creds 0.3.0"
        state.awsVersionOutput = "aws-cli/2.43.7 Python/3.13.1"
        XCTAssertTrue(state.toolsReady)
        state.awsVersionOutput = "aws-cli/2.8.13 Python/3.9.11"
        XCTAssertFalse(state.toolsReady)
        XCTAssertNotNil(state.awsVersionIssue)
        XCTAssertFalse(state.canAdvance)
        state.awsVersionOutput = "aws-cli/2.43.7 Python/3.13.1"
        state.credsVersionOutput = "creds 0.2.9"
        XCTAssertFalse(state.toolsReady)
        XCTAssertNotNil(state.credsVersionIssue)
    }

    func testWizardDoesNotReportAVersionForAMissingTool() {
        let state = SetupWizardState(credsFound: false, awsFound: false,
                                     credsVersionOutput: "creds 0.2.9", awsVersionOutput: "aws-cli/1.0.0")
        XCTAssertNil(state.credsVersionIssue)
        XCTAssertNil(state.awsVersionIssue)
        XCTAssertFalse(state.toolsReady)
    }

    private let healthy = DaemonHealth(credsInstalled: true, credsPath: "/usr/local/bin/creds",
                                       daemonReachable: true, details: "ok")

    func testPreflightChecksTheAwsCliVersionOnlyWhenRead() {
        let none = Preflight.run(config: AppConfig(), health: healthy, credsVersionOutput: "creds 0.3.0")
        XCTAssertFalse(none.items.contains { $0.title == "AWS CLI version supported" })

        let good = Preflight.run(config: AppConfig(), health: healthy, credsVersionOutput: "creds 0.3.0",
                                 awsVersionOutput: "aws-cli/2.43.7 Python/3.13.1")
        XCTAssertEqual(good.items.first { $0.title == "AWS CLI version supported" }?.passed, true)

        let old = Preflight.run(config: AppConfig(), health: healthy, credsVersionOutput: "creds 0.3.0",
                                awsVersionOutput: "aws-cli/2.8.13 Python/3.9.11")
        let item = old.items.first { $0.title == "AWS CLI version supported" }
        XCTAssertEqual(item?.passed, false)
        XCTAssertTrue(item?.detail.contains("AWS CLI v2.9.0 or later") ?? false)
        XCTAssertTrue(old.daemonReady, "an old AWS CLI never counts as a daemon problem")
        XCTAssertFalse(old.allPassed)
    }

    func testVersionBanners() {
        let creds = ErrorBanner.make(for: .credsVersionUnsupported)
        XCTAssertFalse(creds.blocksUpdateOnly)
        XCTAssertTrue(creds.detail?.contains("0.3.x") ?? false)
        let aws = ErrorBanner.make(for: .awsVersionUnsupported)
        XCTAssertTrue(aws.blocksUpdateOnly)
        XCTAssertTrue(aws.detail?.contains("2.9.0") ?? false)
    }

    func testCachedReadRetriesAFailedProbeAndCachesAnAnswer() throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("aws-probe-\(UUID().uuidString)").path
        XCTAssertTrue(FileManager.default.createFile(atPath: path, contents: Data("stub".utf8)))
        defer { try? FileManager.default.removeItem(atPath: path) }

        let failing = RecordingCommandRunner()
        failing.stub(argumentsContain: ["--version"], result: CommandResult(standardOutput: "", standardError: "", exitCode: 1))
        XCTAssertNil(AwsCliVersion.cachedRead(awsPath: path, runner: failing))

        let answering = RecordingCommandRunner()
        answering.stub(argumentsContain: ["--version"],
                       result: CommandResult(standardOutput: "aws-cli/2.8.13 Python/3.9.11", standardError: "", exitCode: 0))
        XCTAssertEqual(AwsCliVersion.cachedRead(awsPath: path, runner: answering), "aws-cli/2.8.13 Python/3.9.11",
                       "a failed probe is not cached, so the next refresh asks again")
        XCTAssertEqual(answering.invocations.count, 1)

        let unused = RecordingCommandRunner()
        XCTAssertEqual(AwsCliVersion.cachedRead(awsPath: path, runner: unused), "aws-cli/2.8.13 Python/3.9.11")
        XCTAssertTrue(unused.invocations.isEmpty, "an answer is cached while the binary is unchanged")
    }
}
