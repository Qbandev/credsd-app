import XCTest
@testable import CredsdAppCore

private enum TestTier: String { case agent, personal }

final class DiagnosticsTests: XCTestCase {
    // One redaction/masking table (merges the three AccountMaskerTests and this redaction test).
    // Each fake secret/account id must not survive; a short number and ordinary text are kept.
    func testRedactionAndMaskingTable() {
        // AccountMasker.maskTwelveDigitIDs: only 12-digit runs become <acct>.
        XCTAssertEqual(AccountMasker.maskTwelveDigitIDs(in: "account 123456789012 and 987654321098"), "account <acct> and <acct>")
        XCTAssertEqual(AccountMasker.maskTwelveDigitIDs(in: "port 8080 and id 12345678901"), "port 8080 and id 12345678901")
        // AccountMasker.sanitizeCredsOutput: drops INFO log lines and masks ids.
        let sanitized = AccountMasker.sanitizeCredsOutput("2026-12-09 INFO starting up\nagent 123456789012 active")
        XCTAssertFalse(sanitized.contains("INFO"))
        XCTAssertTrue(sanitized.contains("<acct>"))

        // LogRedaction.redact: fake secrets/tokens/ids never survive.
        let samples: [(String, [String])] = [
            (#"{"accessToken":"eyJ0eXAiOiJKV1QiLCJhbGciOiJIUzI1NiJ9abcdEFGHijkl","expiresAt":"2030"}"#, ["eyJ0eXAiOiJKV1Qi"]), // gitleaks:allow
            (#"{"AccessKeyId":"AKIAIOSFODNN7EXAMPLE","SecretAccessKey":"wJalrXUtnFEMIK7MDENGbPxRfiCYEXAMPLEKEY","SessionToken":"FQoGZXIvYXdzEJr//////////wEaDExAMPLEtoken1234567890"}"#, ["AKIAIOSFODNN7EXAMPLE", "wJalrXUtnFEMIK7MDENGbPxRfiCYEXAMPLEKEY", "FQoGZXIvYXdzEJr"]),
            ("Authorization: Bearer ya29.A0ARrdaM-verylongbearertokenvalue1234567890", ["ya29.A0ARrdaM-verylongbearertokenvalue1234567890"]),
            ("account 123456789012 role Admin", ["123456789012"]),
            ("x-amz-sso_bearer_token = aGVsbG9Xb3JsZFRoaXNJc0FMb25nVG9rZW5WYWx1ZQ==", ["aGVsbG9Xb3JsZFRoaXNJc0FMb25nVG9rZW5WYWx1ZQ=="]), // gitleaks:allow
        ]
        for (sample, forbidden) in samples {
            let redacted = LogRedaction.redact(sample)
            for secret in forbidden {
                XCTAssertFalse(redacted.contains(secret), "secret survived redaction: \(redacted)")
            }
        }
    }

    // a non-empty CREDSDAPP_LOG_DIR overrides the log directory (so an isolated install-check
    // can point logging at a throwaway path); an empty or missing value uses the default location.
    func testLogDirectoryHonoursEnvironmentOverride() {
        XCTAssertEqual(Diagnostics.defaultLogDirectory(environment: ["CREDSDAPP_LOG_DIR": "/tmp/credsd-logs"]).path,
                       "/tmp/credsd-logs")
        let defaultPath = Diagnostics.defaultLogDirectory(environment: [:]).path
        XCTAssertEqual(Diagnostics.defaultLogDirectory(environment: ["CREDSDAPP_LOG_DIR": ""]).path, defaultPath,
                       "an empty override falls back to the default location")
        XCTAssertEqual(Diagnostics.defaultLogDirectory(environment: ["CREDSDAPP_LOG_DIR": "relative/logs"]).path, defaultPath,
                       "a relative override is ignored and falls back to the default location")
        XCTAssertTrue(defaultPath.hasSuffix("credsd-app/logs") || defaultPath.hasSuffix("Logs/credsd-app"))
    }

    func testRedactionKeepsPathsAndStartURLHostOnly() {
        // A file path we DO log must remain readable.
        let path = "/Users/me/Library/Application Support/credsd-app/config.json"
        XCTAssertEqual(LogRedaction.redact(path), path)
        XCTAssertEqual(LogRedaction.startURLHost("https://example.awsapps.com/start"), "example.awsapps.com")
    }

    func testFileSinkCreatesPrivateFileAndWritesRedactedLine() throws {
        let dir = makeTempDir()
        let sink = try DiagnosticFileSink(directory: dir)
        sink.write(level: .info, category: .creds, message: LogRedaction.redact("token aGVsbG9Xb3JsZFRoaXNJc0FMb25nVG9rZW4= account 123456789012"))
        let file = dir.appendingPathComponent("credsd-app.log")
        let contents = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(contents.contains("INFO creds"))
        XCTAssertFalse(contents.contains("aGVsbG9Xb3JsZFRoaXNJc0FMb25nVG9rZW4="))
        XCTAssertFalse(contents.contains("123456789012"))
        let mode = (try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(mode, 0o600, "the log file must be created private (0600)")
    }

    // redaction also removes http(s) URLs (a start URL leaks the org) and AWS SSO device/user
    // codes, alongside the existing 12-digit account masking.
    func testRedactionRemovesUrlsAndDeviceCodes() {
        let url = LogRedaction.redact("visit https://my-org.awsapps.com/start#/ to continue")
        XCTAssertFalse(url.contains("my-org.awsapps.com"), "a URL must not survive: \(url)")
        XCTAssertTrue(url.contains("<url>"))
        XCTAssertEqual(LogRedaction.redact("enter code ABCD-EFGH now"), "enter code <code> now")
        // The start-URL host helper still returns the host only (used deliberately, never the path).
        XCTAssertEqual(LogRedaction.startURLHost("https://my-org.awsapps.com/start"), "my-org.awsapps.com")
    }

    // a bare IAM Identity Center portal host (no scheme) must not survive redaction either,
    // so a log line can never carry the org name even if a host string reaches it.
    func testRedactionMasksBarePortalHost() {
        let redacted = LogRedaction.redact("session acme host my-org.awsapps.com done")
        XCTAssertFalse(redacted.contains("my-org.awsapps.com"), "a bare portal host must be masked: \(redacted)")
        XCTAssertTrue(redacted.contains("<host>"))
    }

    // the typed public fields render as expected; nothing but the allowlisted shapes is possible.
    func testLogFieldRendersAllowlistedValues() {
        XCTAssertEqual(LogField.count("accounts", 3).rendered, "accounts=3")
        XCTAssertEqual(LogField.exitCode(2).rendered, "exit=2")
        XCTAssertEqual(LogField.durationMs(1500).rendered, "ms=1500")
        XCTAssertEqual(LogField.flag("saveLog", true).rendered, "saveLog=true")
        XCTAssertEqual(LogField.path("aws", "/opt/homebrew/bin/aws").rendered, "aws=/opt/homebrew/bin/aws")
        XCTAssertEqual(LogField.sha8("cfg", "0123456789abcdef").rendered, "cfg=01234567")
        XCTAssertEqual(LogField.enumValue("tier", TestTier.agent).rendered, "tier=agent")
    }

    // a `notice` event with typed fields writes the public part verbatim to the opt-in file log,
    // while the dynamic detail is redacted (a start URL and a key never reach the file).
    func testNoticeEventWritesPublicFieldsAndRedactsDetail() throws {
        let dir = makeTempDir()
        let diagnostics = Diagnostics()
        diagnostics.configure(subsystem: "test", fileLoggingEnabled: true, directory: dir)
        diagnostics.event(.roleRefresh, "refresh.result",
                          fields: [.count("accounts", 3), .count("roles", 7), .enumValue("tier", TestTier.agent)],
                          detail: "portal https://my-org.awsapps.com/start key AKIAIOSFODNN7EXAMPLE",
                          level: .notice)
        let contents = try String(contentsOf: dir.appendingPathComponent("credsd-app.log"), encoding: .utf8)
        XCTAssertTrue(contents.contains("NOTICE roleRefresh"), "notice level must reach the file: \(contents)")
        XCTAssertTrue(contents.contains("refresh.result accounts=3 roles=7 tier=agent"))
        XCTAssertFalse(contents.contains("my-org.awsapps.com"), "the start URL must be redacted")
        XCTAssertFalse(contents.contains("AKIAIOSFODNN7EXAMPLE"), "the key must be redacted")
    }

    // turning the opt-in file log on through configure() creates the file and writes to it; off
    // again stops writing. Proven through a temp directory (no real ~/Library/Logs touched).
    func testConfigureTogglesTheOptInFileLog() throws {
        let dir = makeTempDir()
        let diagnostics = Diagnostics()
        diagnostics.configure(subsystem: "test", fileLoggingEnabled: true, directory: dir)
        diagnostics.event(.app, "start", fields: [.token("version", "1.2.3")], level: .notice)
        let file = dir.appendingPathComponent("credsd-app.log")
        let afterOn = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(afterOn.contains("start version=1.2.3"))
        diagnostics.configure(subsystem: "test", fileLoggingEnabled: false, directory: dir)
        diagnostics.event(.app, "second", level: .notice)
        let afterOff = try String(contentsOf: file, encoding: .utf8)
        XCTAssertEqual(afterOn, afterOff, "no new line is written once file logging is turned off")
    }

    func testFileSinkRotatesAtLimitKeepingThreeFiles() throws {
        let dir = makeTempDir()
        let sink = try DiagnosticFileSink(directory: dir, maxBytes: 200, keep: 3)
        for i in 0..<400 { sink.write(level: .info, category: .app, message: "line number \(i) padding padding") }
        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("credsd-app.log").path))
        XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("credsd-app.log.1").path))
        XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("credsd-app.log.2").path))
        XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent("credsd-app.log.3").path), "only 3 files are kept")
    }
}
