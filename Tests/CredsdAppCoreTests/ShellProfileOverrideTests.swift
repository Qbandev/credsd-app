import XCTest
@testable import CredsdAppCore

/// detecting the shell/environment variables that override the active `[default]` for new
/// terminals, the generic warning text, and the multi-variable login-shell probe.
final class ShellProfileOverrideTests: XCTestCase {
    private let defaultConfig = "/home/u/.aws/config"

    // MARK: Detection

    func testDetectsAwsProfileWithItsValue() {
        let finding = ShellProfileOverride.detect(in: ["AWS_PROFILE": "agent"], defaultConfigPath: defaultConfig)
        XCTAssertEqual(finding?.variable, .awsProfile)
        XCTAssertEqual(finding?.displayValue, "agent")
    }

    func testDetectsAwsDefaultProfile() {
        let finding = ShellProfileOverride.detect(in: ["AWS_DEFAULT_PROFILE": "prod"], defaultConfigPath: defaultConfig)
        XCTAssertEqual(finding?.variable, .awsDefaultProfile)
        XCTAssertEqual(finding?.displayValue, "prod")
    }

    func testSecretVariablesAreReportedWithoutTheirValue() {
        let key = ShellProfileOverride.detect(in: ["AWS_ACCESS_KEY_ID": "AKIAEXAMPLE"], defaultConfigPath: defaultConfig)
        XCTAssertEqual(key?.variable, .awsAccessKeyID)
        XCTAssertNil(key?.displayValue, "a key value must never be returned")
        let token = ShellProfileOverride.detect(in: ["AWS_SESSION_TOKEN": "FwoGZXIv..."], defaultConfigPath: defaultConfig)
        XCTAssertEqual(token?.variable, .awsSessionToken)
        XCTAssertNil(token?.displayValue)
    }

    func testAwsConfigFilePointingAtDefaultIsNotAnOverride() {
        XCTAssertNil(ShellProfileOverride.detect(in: ["AWS_CONFIG_FILE": defaultConfig], defaultConfigPath: defaultConfig))
    }

    func testAwsConfigFilePointingElsewhereIsAnOverride() {
        let finding = ShellProfileOverride.detect(in: ["AWS_CONFIG_FILE": "/home/u/other/config"], defaultConfigPath: defaultConfig)
        XCTAssertEqual(finding?.variable, .awsConfigFile)
        XCTAssertEqual(finding?.displayValue, "/home/u/other/config")
    }

    func testEmptyOrAbsentVariablesDoNotOverride() {
        XCTAssertNil(ShellProfileOverride.detect(in: [:], defaultConfigPath: defaultConfig))
        XCTAssertNil(ShellProfileOverride.detect(in: ["AWS_PROFILE": ""], defaultConfigPath: defaultConfig))
        XCTAssertNil(ShellProfileOverride.detect(in: ["AWS_PROFILE": "   "], defaultConfigPath: defaultConfig))
    }

    func testPrecedenceReportsProfileBeforeCredentialsWhenSeveralAreSet() {
        let finding = ShellProfileOverride.detect(
            in: ["AWS_PROFILE": "agent", "AWS_ACCESS_KEY_ID": "AKIA", "AWS_CONFIG_FILE": "/other"],
            defaultConfigPath: defaultConfig)
        XCTAssertEqual(finding?.variable, .awsProfile, "AWS_PROFILE is reported first when several are set")
    }

    // MARK: Message

    func testWarningNamesVariableAndValueButNeverAKey() {
        let profile = ShellProfileOverride.warning(for: .init(variable: .awsProfile, displayValue: "agent"))
        XCTAssertTrue(profile.contains("AWS_PROFILE=agent"))
        XCTAssertTrue(profile.contains("shell startup files"))

        let key = ShellProfileOverride.warning(for: .init(variable: .awsAccessKeyID, displayValue: nil))
        XCTAssertTrue(key.contains("AWS_ACCESS_KEY_ID"))
        XCTAssertFalse(key.contains("="), "a key warning must not print a value after '='")

        let configFile = ShellProfileOverride.warning(for: .init(variable: .awsConfigFile, displayValue: "/other/config"))
        XCTAssertTrue(configFile.contains("AWS_CONFIG_FILE=/other/config"))
        XCTAssertTrue(configFile.contains("another config file"))
    }

    // MARK: Probe (login shell, several shells)

    func testShellCommandNeverReadsSecretValues() {
        // non-secret variables expand their value; secret variables expand only to the literal
        // `set`, so a key/token/signed URI is never read into the probe output.
        let posix = ShellProfileOverrideProbe.shellCommand(isFish: false)
        XCTAssertTrue(posix.contains("\"$AWS_PROFILE\""), "reads the AWS_PROFILE value")
        XCTAssertTrue(posix.contains("\"$AWS_SHARED_CREDENTIALS_FILE\""), "reads the shared-credentials path")
        XCTAssertTrue(posix.contains("${AWS_ACCESS_KEY_ID:+set}"), "AWS_ACCESS_KEY_ID presence only")
        XCTAssertTrue(posix.contains("${AWS_SESSION_TOKEN:+set}"), "AWS_SESSION_TOKEN presence only")
        XCTAssertFalse(posix.contains("\"$AWS_ACCESS_KEY_ID\""), "must never expand a key value")
        XCTAssertFalse(posix.contains("\"$AWS_SESSION_TOKEN\""), "must never expand a token value")

        let fish = ShellProfileOverrideProbe.shellCommand(isFish: true)
        XCTAssertTrue(fish.contains("set -q AWS_ACCESS_KEY_ID"), "fish tests presence, never reads the key")
        XCTAssertFalse(fish.contains("\"$AWS_ACCESS_KEY_ID\""), "fish must never expand a key value")
    }

    func testFishDetectionByShellPath() {
        XCTAssertTrue(ShellProfileOverrideProbe.isFishShell("/opt/homebrew/bin/fish"))
        XCTAssertFalse(ShellProfileOverrideProbe.isFishShell("/bin/zsh"))
    }

    func testProbeParsesMarkedOutputAndDetects() {
        func output(profile: String) -> String {
            ShellProfileOverride.Variable.allCases.map { variable -> String in
                let mark = ShellProfileOverrideProbe.marker(for: variable)
                let value = variable == .awsProfile ? profile : ""
                return mark + value + mark
            }.joined()
        }
        for shell in ["/bin/zsh", "/bin/bash", "/usr/bin/fish"] {
            let runner = RecordingCommandRunner()
            runner.stub(when: { $0.executable == shell }, result: CommandResult(
                standardOutput: output(profile: "agent"), standardError: "", exitCode: 0))
            let environment = ShellProfileOverrideProbe.readEnvironment(shell: shell, runner: runner)
            let finding = environment.flatMap { ShellProfileOverride.detect(in: $0, defaultConfigPath: defaultConfig) }
            XCTAssertEqual(finding?.variable, .awsProfile, "shell \(shell)")
            XCTAssertEqual(finding?.displayValue, "agent", "shell \(shell)")
            XCTAssertTrue(runner.didRun(argumentsContain: ["-l", "-i", "-c"]), "login interactive shell for \(shell)")
        }
    }

    func testProbeReturnsNilWhenNothingIsSet() {
        let runner = RecordingCommandRunner()
        let empty = ShellProfileOverride.Variable.allCases
            .map { ShellProfileOverrideProbe.marker(for: $0) + ShellProfileOverrideProbe.marker(for: $0) }
            .joined()
        runner.defaultResult = CommandResult(standardOutput: empty, standardError: "", exitCode: 0)
        let environment = ShellProfileOverrideProbe.readEnvironment(runner: runner)
        XCTAssertNil(environment.flatMap { ShellProfileOverride.detect(in: $0, defaultConfigPath: defaultConfig) })
    }

    func testProbeReturnsNilWhenTheShellFails() {
        let runner = RecordingCommandRunner()
        runner.defaultResult = CommandResult(standardOutput: "", standardError: "boom", exitCode: 1)
        XCTAssertNil(ShellProfileOverrideProbe.readEnvironment(runner: runner))
    }
}
