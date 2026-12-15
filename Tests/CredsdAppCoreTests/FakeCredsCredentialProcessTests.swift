import XCTest
@testable import CredsdAppCore

/// Proves end to end with a REAL fake `creds` script (no mock framework): the Refresh-roles-rendered
/// `credential_process` line, when actually executed, produces the AWS SDK process-provider format
/// (`"Version": 1` with a `SessionToken`), and the raw ECS form that creds emits without
/// `--format credential-process` is rejected by the same rule the SDK applies.
final class FakeCredsCredentialProcessTests: XCTestCase {
    /// A tiny `creds` stand-in: with `--format credential-process` in argv it prints the SDK
    /// process format; otherwise it prints the raw ECS shape (the v0.3.0 default). Fake values only.
    private func writeFakeCreds() -> String {
        writeExecutableScript("""
        for a in "$@"; do
          if [ "$a" = "credential-process" ]; then
            printf '%s' '{"Version":1,"AccessKeyId":"FAKEAKID","SecretAccessKey":"FAKESECRET","SessionToken":"FAKETOKEN","Expiration":"2030-01-01T00:00:00Z"}'
            exit 0
          fi
        done
        printf '%s' '{"AccessKeyId":"FAKEAKID","SecretAccessKey":"FAKESECRET","Token":"FAKETOKEN","Expiration":"2030-01-01T00:00:00Z"}'
        """, named: "creds")
    }

    /// Mirrors the AWS rule for a `credential_process` payload: Version must be 1 and a SessionToken
    /// must be present (https://docs.aws.amazon.com/sdkref/latest/guide/feature-process-credentials.html).
    private func isValidProcessCredential(_ object: [String: Any]) -> Bool {
        (object["Version"] as? Int) == 1 && (object["SessionToken"] as? String) != nil
    }

    private func runAndDecode(_ command: String) throws -> [String: Any] {
        let tokens = command.split(separator: " ").map(String.init)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tokens[0])
        process.arguments = Array(tokens.dropFirst())
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func credentialProcessValue(in text: String) -> String? {
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("credential_process = ") {
                return String(trimmed.dropFirst("credential_process = ".count))
            }
        }
        return nil
    }

    func testRoleRefreshRenderedLineProducesVersion1Credentials() throws {
        let fakePath = writeFakeCreds()
        let integration = Integration(
            displayName: "Org", startURL: "https://example.awsapps.com/start",
            ssoRegion: "us-east-1", defaultRegion: "us-east-1",
            operatorTier: CredentialTierConfig(credentialName: "operator")
        )
        let accounts = [DiscoveredAccount(accountID: "123456789012", accountName: "Alpha", roles: ["Admin"])]
        let rendered = ManagedConfigBlock.render(accounts: accounts, integration: integration, credsGetPath: fakePath)
        guard let line = credentialProcessValue(in: rendered.text) else {
            return XCTFail("no credential_process line was rendered")
        }
        XCTAssertTrue(line.hasSuffix("--format credential-process"), "the rendered line must request the process format")

        let object = try runAndDecode(line)
        XCTAssertTrue(isValidProcessCredential(object), "the executed line must yield Version 1 process credentials")
        XCTAssertEqual(object["Version"] as? Int, 1)
        XCTAssertNotNil(object["AccessKeyId"])
        XCTAssertNotNil(object["SecretAccessKey"])
        XCTAssertNotNil(object["SessionToken"])
        XCTAssertNotNil(object["Expiration"])
        XCTAssertNil(object["Token"], "the SDK process format uses SessionToken, never Token")
    }

    func testRawFormIsRejectedWhenFormatFlagMissing() throws {
        let fakePath = writeFakeCreds()
        // The raw branch (no --format) is exactly what we must NOT write; prove it fails the rule.
        let raw = "\(fakePath) get --credential operator --account 123456789012 --role Admin"
        let object = try runAndDecode(raw)
        XCTAssertFalse(isValidProcessCredential(object), "the raw ECS form must be rejected (no Version 1)")
        XCTAssertNotNil(object["Token"], "the raw form uses Token, which the SDK does not accept")
    }
}
