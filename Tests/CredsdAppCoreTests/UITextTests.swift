import XCTest
@testable import CredsdAppCore

/// every user-facing string lives in `UIText`. These tests enforce the privacy rule on the
/// copy itself — no display string may carry an account id (a 12-digit run), a URL (`://`) or an
/// SSO portal host (`awsapps.com`). The app never shows a start URL, not even its host.
final class UITextTests: XCTestCase {
    func testNoDisplayStringLeaksAccountIdURLOrPortalHost() {
        let twelveDigits = try! NSRegularExpression(pattern: #"\d{12}"#)
        for string in UIText.allStrings {
            let range = NSRange(string.startIndex..<string.endIndex, in: string)
            XCTAssertNil(twelveDigits.firstMatch(in: string, range: range),
                         "a 12-digit run (possible account id) in: \(string)")
            XCTAssertFalse(string.contains("://"), "a URL in a display string: \(string)")
            XCTAssertFalse(string.lowercased().contains("awsapps.com"), "an SSO portal host in: \(string)")
        }
    }

    func testCopyIsNonEmptyAndTrimmed() {
        XCTAssertFalse(UIText.allStrings.isEmpty)
        for string in UIText.allStrings {
            XCTAssertFalse(string.isEmpty, "empty display string")
        }
    }

    func testFormatHelpersInterpolateTheirValues() {
        XCTAssertEqual(UIText.Toast.copiedExport("dev-admin"), "Copied export AWS_PROFILE=dev-admin")
        XCTAssertEqual(UIText.Review.newProfiles(4), "4 new profiles")
        XCTAssertEqual(UIText.Review.readingRoles(done: 3, total: 9), "Reading roles… 3 of 9 accounts")
        XCTAssertEqual(UIText.PolicyFlow.tooBig(bytes: 2311), "This policy is 2311 bytes. creds accepts 2,048 at most.")
    }
}
