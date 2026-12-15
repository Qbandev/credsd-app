import XCTest
@testable import CredsdAppCore

/// the Agent policy flow's Core pieces — JSON validation, the read-only verb heuristic, the
/// private temp-file writer, and the creds boundary output parser.
final class AgentPolicyTests: XCTestCase {

    private func json(_ string: String) -> Data { Data(string.utf8) }

    func testValidReadOnlyPolicyChecksOut() {
        let data = json(#"{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":["ec2:DescribeInstances","s3:ListBucket"],"Resource":"*"}]}"#)
        guard case .success(let checked) = AgentPolicy.check(data) else { return XCTFail("expected success") }
        XCTAssertEqual(checked.allowActions, ["ec2:DescribeInstances", "s3:ListBucket"])
        XCTAssertFalse(checked.mayAllowChanges)
        XCTAssertLessThanOrEqual(checked.byteCount, AgentPolicy.maxBytes)
    }

    func testInvalidJSONAndMissingStatement() {
        XCTAssertEqual(AgentPolicy.check(json("not json")).failureError, .invalidJSON)
        XCTAssertEqual(AgentPolicy.check(json(#"{"Version":"2012-10-17"}"#)).failureError, .emptyStatement)
        XCTAssertEqual(AgentPolicy.check(json(#"{"Statement":[{"Effect":"Allow","Action":["s3:ListBucket"]}]}"#)).failureError, .missingVersion)
    }

    func testTooLargeReportsItsByteCount() {
        // Pad a resource string until the compacted policy exceeds 2048 bytes.
        let padding = String(repeating: "a", count: 2100)
        let data = json(#"{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":["s3:ListBucket"],"Resource":"arn:aws:s3:::\#(padding)"}]}"#)
        guard case .failure(.tooLarge(let bytes)) = AgentPolicy.check(data) else { return XCTFail("expected tooLarge") }
        XCTAssertGreaterThan(bytes, AgentPolicy.maxBytes)
    }

    // JSONSerialization escapes "/" as "\/"; the compacted policy must carry no such escapes,
    // so its size is counted (and it is written) the way an IAM policy really reads.
    func testCompactedPolicyDoesNotEscapeForwardSlashes() {
        let data = json(#"{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":["s3:GetObject"],"Resource":"arn:aws:s3:::bucket/path/to/object"}]}"#)
        guard case .success(let checked) = AgentPolicy.check(data) else { return XCTFail("expected success") }
        let text = String(decoding: checked.compacted, as: UTF8.self)
        XCTAssertFalse(text.contains(#"\/"#), "the compacted policy must not escape forward slashes")
        XCTAssertTrue(text.contains("bucket/path/to/object"), "slashes appear unescaped")
        XCTAssertEqual(checked.byteCount, checked.compacted.count, "the counted size is the unescaped size")
    }

    // unescaping drops only the slash escape; an escaped backslash (\\) is copied whole.
    func testUnescapingForwardSlashesDropsSlashEscapeOnly() {
        XCTAssertEqual(String(decoding: AgentPolicy.unescapingForwardSlashes(Data(#"a\/b"#.utf8)), as: UTF8.self), "a/b")
        XCTAssertEqual(String(decoding: AgentPolicy.unescapingForwardSlashes(Data(#"\\\/"#.utf8)), as: UTF8.self), #"\\/"#,
                       "an escaped backslash before a slash escape must survive intact")
    }

    func testVerbHeuristicFlagsWritesAndWildcards() {
        XCTAssertTrue(AgentPolicy.mayAllowChanges(allowActions: ["*"]))
        XCTAssertTrue(AgentPolicy.mayAllowChanges(allowActions: ["s3:*"]))
        XCTAssertTrue(AgentPolicy.mayAllowChanges(allowActions: ["s3:PutObject"]))
        XCTAssertFalse(AgentPolicy.mayAllowChanges(allowActions: ["s3:GetObject", "ec2:DescribeInstances", "dynamodb:Query"]))
        XCTAssertFalse(AgentPolicy.mayAllowChanges(allowActions: ["s3:Get*"]))
    }

    // a statement that grants by exclusion (NotAction / NotResource) must be flagged as
    // possibly allowing changes, because the verb heuristic cannot reason about the negated set.
    func testAllowWithNotActionOrNotResourceFlagsChanges() {
        let notAction = json(#"{"Version":"2012-10-17","Statement":[{"Effect":"Allow","NotAction":["iam:*"],"Resource":"*"}]}"#)
        guard case .success(let checkedNotAction) = AgentPolicy.check(notAction) else { return XCTFail("expected success") }
        XCTAssertTrue(checkedNotAction.allowUsesNegation)
        XCTAssertTrue(checkedNotAction.mayAllowChanges, "NotAction allows everything not listed")

        let notResource = json(#"{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":["s3:GetObject"],"NotResource":["arn:aws:s3:::secret/*"]}]}"#)
        guard case .success(let checkedNotResource) = AgentPolicy.check(notResource) else { return XCTFail("expected success") }
        XCTAssertTrue(checkedNotResource.mayAllowChanges, "NotResource broadens scope beyond the verb check")

        // A Deny-by-exclusion statement does not make the policy "allow changes".
        let denyNotAction = json(#"{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":["s3:GetObject"],"Resource":"*"},{"Effect":"Deny","NotAction":["s3:GetObject"],"Resource":"*"}]}"#)
        guard case .success(let checkedDeny) = AgentPolicy.check(denyNotAction) else { return XCTFail("expected success") }
        XCTAssertFalse(checkedDeny.mayAllowChanges, "a Deny NotAction tightens, it does not loosen")
    }

    func testTempFileIsPrivateExclusiveAndCleansUp() throws {
        let data = json(#"{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":["s3:ListBucket"],"Resource":"*"}]}"#)
        var capturedPath = ""
        try PolicyTempFile.withTempFile(data) { url in
            capturedPath = url.path
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o600)
            XCTAssertEqual(try Data(contentsOf: url), data, "the file holds exactly the checked bytes")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: capturedPath), "temp file is removed after use")
    }

    // MARK: creds output parsing (fixtures; observed format reported)

    func testParsesSavedPendingAndRejected() {
        XCTAssertEqual(CredsBoundaryParser.parse(stdout: "Boundary set.", stderr: "", exitCode: 0), .saved)

        let pending = CredsBoundaryParser.parse(
            stdout: "Approval required. Run: sudo creds request approve req-1a2b3c4d", stderr: "", exitCode: 0)
        XCTAssertEqual(pending, .pendingApproval(requestID: "req-1a2b3c4d"))

        let rejected = CredsBoundaryParser.parse(
            stdout: "", stderr: "AWS rejected the policy: MalformedPolicyDocument", exitCode: 1)
        guard case .rejectedByAWS = rejected else { return XCTFail("expected rejectedByAWS") }

        guard case .failed = CredsBoundaryParser.parse(stdout: "", stderr: "daemon error", exitCode: 2) else {
            return XCTFail("expected failed")
        }
    }

    func testRejectedReasonMasksAccountIds() {
        let rejected = CredsBoundaryParser.parse(stdout: "", stderr: "not authorized for arn:aws:iam::123456789012:role/x", exitCode: 1)
        guard case .rejectedByAWS(let reason) = rejected else { return XCTFail("expected rejectedByAWS") }
        XCTAssertNil(reason.range(of: #"\d{12}"#, options: .regularExpression), "account id must be masked")
    }
}

private extension Result where Failure == AgentPolicy.ValidationError {
    var failureError: AgentPolicy.ValidationError? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
