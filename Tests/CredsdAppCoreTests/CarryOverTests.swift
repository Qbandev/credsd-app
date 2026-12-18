import XCTest
@testable import CredsdAppCore

/// carry-overs that are Core-testable: rename collisions against every section outside the block.
final class CarryOverTests: XCTestCase {

    // A rename onto a name already used by another profile is a collision with the exact message.
    func testRenameOntoAnotherProfileNameIsRejected() {
        let others: Set<String> = ["hand-written-one"]
        let errors = ProfileOverrideValidation.validate(profileName: "hand-written-one", region: "", otherProfileNames: others)
        XCTAssertEqual(errors, [.duplicateName])
        XCTAssertEqual(ProfileOverrideValidation.FieldError.duplicateName.description, UIText.Errors.nameAlreadyUsedInConfig)
    }
}
