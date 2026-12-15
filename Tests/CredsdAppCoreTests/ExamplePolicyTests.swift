import XCTest

/// the shipped example boundary is the reviewed Agent boundary v2.2 — a
/// read-only allow-list of metadata reads plus an explicit Deny for the data and secret reads that a
/// broad Allow would otherwise reach. Assert it is a valid IAM identity policy, service-prefixed,
/// under 2048 chars minified, has no account ids, carries the v2.2 denies, and — by a small IAM glob
/// matcher — that every never-served read is unreachable (explicitly denied, or matched by no Allow).
final class ExamplePolicyTests: XCTestCase {
    private func exampleURL() -> URL {
        // #filePath is Tests/CredsdAppCoreTests/ExamplePolicyTests.swift; the repo root is three up.
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("examples/agent-boundary-readonly.example.json")
    }

    /// An IAM action-pattern matcher: `*` matches any run, `?` matches one character, matching is
    /// case-insensitive (as IAM action matching is). Anchored to the whole action string.
    private func iamGlobMatches(pattern: String, action: String) -> Bool {
        var regex = "^"
        for ch in pattern {
            switch ch {
            case "*": regex += ".*"
            case "?": regex += "."
            default: regex += NSRegularExpression.escapedPattern(for: String(ch))
            }
        }
        regex += "$"
        return action.range(of: regex, options: [.regularExpression, .caseInsensitive]) != nil
    }

    func testExampleBoundaryIsValidReadOnlyIdentityPolicy() throws {
        let data = try Data(contentsOf: exampleURL())
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["Version"] as? String, "2012-10-17")

        let statements = try XCTUnwrap(json["Statement"] as? [[String: Any]])
        XCTAssertFalse(statements.isEmpty)
        let servicePrefixed = try NSRegularExpression(pattern: #"^[a-z0-9-]+:[A-Za-z0-9*?]+$"#)
        var allowActions: [String] = []
        var denyActions = Set<String>()
        for statement in statements {
            let effect = statement["Effect"] as? String
            XCTAssertTrue(effect == "Allow" || effect == "Deny", "bad Effect: \(String(describing: effect))")
            XCTAssertNotNil(statement["Resource"], "a statement is missing Resource")
            let actions = try XCTUnwrap(statement["Action"] as? [String], "a statement is missing Action")
            XCTAssertFalse(actions.isEmpty)
            for action in actions {
                let range = NSRange(action.startIndex..., in: action)
                XCTAssertNotNil(servicePrefixed.firstMatch(in: action, range: range),
                                "action without a service prefix: \(action)")
                if effect == "Deny" { denyActions.insert(action) } else { allowActions.append(action) }
            }
        }

        // v2.2: the three shared-secret denies and the deliberate kms:Decrypt deny are present.
        for action in ["cloudfront:ListDistributions*", "elasticloadbalancing:DescribeRules",
                       "ec2:DescribeVerifiedAccessTrustProviders", "kms:Decrypt"] {
            XCTAssertTrue(denyActions.contains(action), "missing v2.2 deny: \(action)")
        }

        // Reachability: a never-served read is safe only if it is explicitly denied, OR no Allow
        // pattern matches it at all (an implicit deny). A read that an Allow reaches and no Deny
        // covers would leak, so it must fail. Dropped v2.1 denies are fine precisely because no Allow
        // pattern can reach them.
        let neverServed = [
            "s3:GetObject", "secretsmanager:GetSecretValue", "ssm:GetParameter", "ssm:GetParameters",
            "kms:Decrypt", "lambda:GetFunction", "lambda:InvokeFunction", "dynamodb:Scan",
            "dynamodb:Query", "dynamodb:GetItem", "sts:AssumeRole", "sts:GetSessionToken",
            "ec2:GetPasswordData", "ecs:DescribeTaskDefinition", "cloudformation:GetTemplate",
            "ecr:GetAuthorizationToken", "sqs:ReceiveMessage", "cloudfront:ListDistributions",
            "elasticloadbalancing:DescribeRules",
        ]
        for action in neverServed {
            let denied = denyActions.contains { iamGlobMatches(pattern: $0, action: action) }
            let allowed = allowActions.contains { iamGlobMatches(pattern: $0, action: action) }
            XCTAssertTrue(denied || !allowed,
                          "never-served read '\(action)' is reachable: an Allow matches it and no Deny covers it")
        }

        // Under 2048 chars minified.
        let minified = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        XCTAssertLessThan(minified.count, 2048, "minified policy must stay under 2048 chars")

        // No 12-digit account ids anywhere in the example.
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertNil(text.range(of: #"\b[0-9]{12}\b"#, options: .regularExpression), "no literal account id in the example")
    }
}
