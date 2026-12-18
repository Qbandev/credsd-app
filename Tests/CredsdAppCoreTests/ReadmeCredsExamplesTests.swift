import XCTest

/// The `creds bootstrap … aws-idc-sso …` examples in the docs must keep each flag on the correct
/// side of the `aws-idc-sso` provider subcommand (upstream `crates/credsd/src/main.rs` at tag
/// v0.4.0: `--credential` is a bootstrap flag and must precede the provider subcommand; `--tag` and
/// `--boundary-policy` are global (accepted before or after it), and the docs put them before it;
/// `--start-url`, `--sso-region`, `--identity-type` and `--allow-role` belong to the subcommand
/// and follow it). This guards against the order regressing in the docs. The example
/// lives in `docs/agent-boundary.md` (moved out of the README in the docs/ split).
final class ReadmeCredsExamplesTests: XCTestCase {
    /// Whether each flag must appear AFTER the `aws-idc-sso` token (true) or BEFORE it (false).
    private static let flagMustFollowProvider: [(flag: String, after: Bool)] = [
        ("--credential", false),
        ("--tag", false),
        ("--boundary-policy", false),
        ("--start-url", true),
        ("--sso-region", true),
        ("--identity-type", true),
        ("--allow-role", true),
    ]

    func testBootstrapFlagOrderMatchesUpstream() throws {
        let doc = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/agent-boundary.md")
        let text = try String(contentsOf: doc, encoding: .utf8)

        let bootstrapLines = text.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.contains("creds bootstrap") && $0.contains("aws-idc-sso") }
        XCTAssertFalse(bootstrapLines.isEmpty, "expected at least one `creds bootstrap … aws-idc-sso` example in docs/agent-boundary.md")

        for line in bootstrapLines {
            let tokens = line.split(separator: " ").map(String.init)
            guard let providerIndex = tokens.firstIndex(of: "aws-idc-sso") else {
                XCTFail("no aws-idc-sso token in: \(line)"); continue
            }
            for rule in Self.flagMustFollowProvider {
                guard let flagIndex = tokens.firstIndex(of: rule.flag) else { continue }
                if rule.after {
                    XCTAssertGreaterThan(flagIndex, providerIndex,
                        "\(rule.flag) must come AFTER `aws-idc-sso` in: \(line)")
                } else {
                    XCTAssertLessThan(flagIndex, providerIndex,
                        "\(rule.flag) must come BEFORE `aws-idc-sso` in: \(line)")
                }
            }
        }
    }
}
