import XCTest
@testable import CredsdAppCore

/// carry-overs that are Core-testable: the doctor admin-group filter and rename collisions
/// against every section outside the block.
final class CarryOverTests: XCTestCase {

    // Root is never a co-admin; the current user is excluded too.
    func testAdminGroupExcludesRootAndCurrentUser() {
        XCTAssertEqual(AdminGroup.otherMembers(["root", "admin-one", "admin-two"], currentUser: "admin-one"), ["admin-two"])
        XCTAssertEqual(AdminGroup.otherMembers(["root"], currentUser: "admin-one"), [])
        XCTAssertEqual(AdminGroup.otherMembers(["root", "admin-one"], currentUser: "admin-one"), [])
    }

    // A rename onto a name already used by another profile is a collision with the exact message.
    func testRenameOntoAnotherProfileNameIsRejected() {
        let others: Set<String> = ["hand-written-one"]
        let errors = ProfileOverrideValidation.validate(profileName: "hand-written-one", region: "", otherProfileNames: others)
        XCTAssertEqual(errors, [.duplicateName])
        XCTAssertEqual(ProfileOverrideValidation.FieldError.duplicateName.description, UIText.Errors.nameAlreadyUsedInConfig)
    }
}
