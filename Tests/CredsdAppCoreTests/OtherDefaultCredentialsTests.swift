import XCTest
@testable import CredsdAppCore

/// the deactivation message must not claim "no AWS access" when another default-credential
/// source remains.
final class OtherDefaultCredentialsTests: XCTestCase {
    func testNoSourcesMeansTrulyNoAccess() {
        let sources = OtherDefaultCredentials.detect(credentialsFileText: "", shellEnvironment: [:])
        XCTAssertTrue(sources.isEmpty)
        XCTAssertTrue(OtherDefaultCredentials.deactivationMessage(sources: sources).contains("no default AWS access"))
    }

    func testDetectsRealDefaultSectionInCredentialsFile() {
        let credentials = """
        [default]
        aws_access_key_id = AKIAEXAMPLE
        aws_secret_access_key = secret

        [work]
        aws_access_key_id = AKIAOTHER
        """
        let sources = OtherDefaultCredentials.detect(credentialsFileText: credentials, shellEnvironment: [:])
        XCTAssertEqual(sources, [.credentialsFileDefault])
        let message = OtherDefaultCredentials.deactivationMessage(sources: sources)
        XCTAssertFalse(message.contains("no default AWS access"), "must not claim no access when a default exists")
        XCTAssertTrue(message.contains("credentials file"))
    }

    func testCommentedDefaultIsNotASection() {
        XCTAssertTrue(OtherDefaultCredentials.detect(credentialsFileText: "# [default]\n", shellEnvironment: [:]).isEmpty)
    }

    func testDetectsEnvironmentContainerAndWebIdentitySources() {
        let env = [
            "AWS_ACCESS_KEY_ID": "set",
            "AWS_CONTAINER_CREDENTIALS_FULL_URI": "set",
            "AWS_WEB_IDENTITY_TOKEN_FILE": "/var/run/secrets/token",
        ]
        let sources = OtherDefaultCredentials.detect(credentialsFileText: "", shellEnvironment: env)
        XCTAssertEqual(sources, [.environmentKeys, .containerCredentials, .webIdentity])
    }

    func testEmptyEnvironmentValuesDoNotCount() {
        let env = ["AWS_ACCESS_KEY_ID": "", "AWS_WEB_IDENTITY_TOKEN_FILE": "   "]
        XCTAssertTrue(OtherDefaultCredentials.detect(credentialsFileText: "", shellEnvironment: env).isEmpty)
    }

    // AWS_PROFILE / AWS_DEFAULT_PROFILE point a new terminal at a named profile, so they count
    // as a remaining default-credential source and the message must name them.
    func testDetectsProfileOverrideFromAwsProfile() {
        let sources = OtherDefaultCredentials.detect(credentialsFileText: "", shellEnvironment: ["AWS_PROFILE": "work"])
        XCTAssertEqual(sources, [.profileOverride])
        XCTAssertTrue(OtherDefaultCredentials.deactivationMessage(sources: sources).contains("AWS_PROFILE"))
    }

    func testDetectsProfileOverrideFromAwsDefaultProfile() {
        let sources = OtherDefaultCredentials.detect(credentialsFileText: "", shellEnvironment: ["AWS_DEFAULT_PROFILE": "work"])
        XCTAssertEqual(sources, [.profileOverride])
    }

    // when the shell probe did not succeed, the note must not claim "no AWS access".
    func testShellUnknownMessageDoesNotClaimNoAccess() {
        let message = OtherDefaultCredentials.deactivationMessageShellUnknown()
        XCTAssertFalse(message.contains("no default AWS access"))
        XCTAssertTrue(message.contains("couldn't check your shell"))
    }
}
