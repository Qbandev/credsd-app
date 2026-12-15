import XCTest
@testable import CredsdAppCore

/// The strict INI safety net that stops credsd-app from writing a `~/.aws/config` the AWS CLI can't
/// parse — including the exact block a bare `credential_process` command line produced in the field.
final class AWSConfigValidatorTests: XCTestCase {
    func testAcceptsAWellFormedConfig() {
        let config = """
        [default]
        region = eu-west-1
        output = json

        [profile work]
        credential_process = /usr/local/bin/creds get --credential op --account 111 --role Admin --format credential-process
        region = us-east-1

        [sso-session acme]
        sso_start_url = https://example.test/start
        sso_region = eu-west-1
        """
        XCTAssertTrue(AWSConfigValidator.isValid(config))
    }

    func testAcceptsManagedActiveDefaultBlock() throws {
        // The activated block credsd-app writes must always parse.
        let block = try ActiveDefault.activatedBlock(
            profileName: "work", credentialProcessValue: "/usr/local/bin/creds get --credential op --account 123456789012 --role Admin --format credential-process",
            region: "us-east-1", output: "json")
        XCTAssertTrue(AWSConfigValidator.isValid(block))
    }

    func testAcceptsIndentedNestedValues() {
        // AWS nested settings use indentation; a trimmed key = value still passes.
        let config = """
        [profile big]
        s3 =
            max_concurrent_requests = 20
        """
        XCTAssertTrue(AWSConfigValidator.isValid(config))
    }

    func testRejectsTheExactBrokenActiveDefaultBlockFromTheField() {
        // The block credsd-app wrote on the user's Mac: a bare command line inside [default] with no
        // `credential_process = ` key. Python configparser fails on it; so must we.
        let broken = """
        # >>> credsd-app managed block (active-default) >>> DO NOT EDIT INSIDE
        # credsd-app owns [default]. Active profile set by clicking a row in credsd-app.
        # active: dev-admin
        [default]
        /Applications/Credsd.app/Contents/Resources/creds get --credential operator --account 111 --role PowerUserAccess --format credential-process
        region = us-east-1
        output = json
        # <<< credsd-app managed block (active-default) <<<
        """
        guard case .failure(let error) = AWSConfigValidator.validate(broken) else {
            return XCTFail("the broken block must be rejected")
        }
        guard case .notKeyValue = error else { return XCTFail("expected notKeyValue, got \(error)") }
    }

    func testRejectsDuplicateDefault() {
        let config = "[default]\nregion = eu-west-1\n\n[default]\nregion = us-east-1\n"
        guard case .failure(.duplicateSection("default")) = AWSConfigValidator.validate(config) else {
            return XCTFail("two [default] sections must be rejected")
        }
    }

    func testRejectsDuplicateProfileSection() {
        let config = "[profile a]\nregion = eu-west-1\n\n[profile a]\nregion = us-east-1\n"
        guard case .failure(.duplicateSection("profile a")) = AWSConfigValidator.validate(config) else {
            return XCTFail("a duplicate [profile a] must be rejected")
        }
    }

    func testRejectsKeyValueBeforeAnySection() {
        let config = "region = eu-west-1\n[default]\noutput = json\n"
        guard case .failure(.lineOutsideSection) = AWSConfigValidator.validate(config) else {
            return XCTFail("a line before any section must be rejected")
        }
    }

    func testRejectsBareKeyWithoutEquals() {
        let config = "[default]\nregion\n"
        guard case .failure(.notKeyValue) = AWSConfigValidator.validate(config) else {
            return XCTFail("a line with no '=' must be rejected")
        }
    }

    func testEmptyConfigIsValid() {
        XCTAssertTrue(AWSConfigValidator.isValid(""))
        XCTAssertTrue(AWSConfigValidator.isValid("\n\n# just a comment\n"))
    }

    // reject duplicate keys within a section (configparser/botocore DuplicateOptionError).
    func testRejectsDuplicateKeyInSection() {
        let config = "[default]\nregion = eu-west-1\nregion = us-east-1\n"
        guard case .failure(.duplicateKey(let section, let key, _)) = AWSConfigValidator.validate(config) else {
            return XCTFail("a repeated key in a section must be rejected")
        }
        XCTAssertEqual(section, "default")
        XCTAssertEqual(key, "region")
    }

    // a duplicate key is detected case-insensitively, matching configparser option names.
    func testRejectsDuplicateKeyCaseInsensitively() {
        let config = "[default]\nRegion = eu-west-1\nregion = us-east-1\n"
        guard case .failure(.duplicateKey) = AWSConfigValidator.validate(config) else {
            return XCTFail("Region and region are the same option")
        }
    }

    // a line opening with '[' but without a closing ']' is a malformed header, not a key line.
    func testRejectsMalformedSectionHeaderMissingBracket() {
        let config = "[default\nregion = eu-west-1\n"
        guard case .failure(.malformedSectionHeader) = AWSConfigValidator.validate(config) else {
            return XCTFail("a header with no closing bracket must be rejected")
        }
    }

    // an empty header [] is malformed.
    func testRejectsEmptySectionHeader() {
        let config = "[]\nregion = eu-west-1\n"
        guard case .failure(.malformedSectionHeader) = AWSConfigValidator.validate(config) else {
            return XCTFail("an empty [] header must be rejected")
        }
    }

    // the AWS CLI accepts 'key: value' as well as 'key = value'.
    func testAcceptsColonDelimitedKeyValue() {
        let config = "[default]\nregion: eu-west-1\noutput: json\n"
        XCTAssertTrue(AWSConfigValidator.isValid(config))
    }

    // an indented pure-value continuation line (no delimiter of its own) is accepted.
    func testAcceptsIndentedValueContinuation() {
        let config = """
        [profile multi]
        region = eu-west-1
            still-part-of-the-previous-value
        """
        XCTAssertTrue(AWSConfigValidator.isValid(config))
    }

    // an indented line BEFORE any key in the section is still parsed as a key line (lenient),
    // but a non-key indented first line is rejected.
    func testRejectsNonKeyIndentedLineWithNoPrecedingKey() {
        let config = "[profile x]\n    not-a-key-line\n"
        guard case .failure(.notKeyValue) = AWSConfigValidator.validate(config) else {
            return XCTFail("an indented non-key line with no preceding key must be rejected")
        }
    }

    // an INDENTED line that looks like a section header is a continuation of the previous value,
    // not a new section — matching botocore, which only treats a column-0 `[...]` as a header.
    func testIndentedBracketLineIsContinuationNotSection() {
        let config = """
        [profile x]
        region = eu-west-1
            [not-a-section]
        """
        XCTAssertTrue(AWSConfigValidator.isValid(config),
                      "an indented [..] after a key is a continued value, not a second section")
    }

    // the shared INILine splitter underlies the validator; a key with internal whitespace is not
    // a key line, so it is rejected.
    func testRejectsKeyWithInternalWhitespace() {
        let config = "[default]\nmy key = value\n"
        guard case .failure(.notKeyValue) = AWSConfigValidator.validate(config) else {
            return XCTFail("a key containing whitespace must be rejected")
        }
    }
}
