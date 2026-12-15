import XCTest
@testable import CredsdAppCore

final class WindowActivationTests: XCTestCase {
    // the Dock icon shows while any app window is open, and hides when none are.
    func testShouldShowInDockWhenAnyWindowOpen() {
        XCTAssertFalse(WindowActivation.shouldShowInDock(openWindowCount: 0))
        XCTAssertTrue(WindowActivation.shouldShowInDock(openWindowCount: 1))
        XCTAssertTrue(WindowActivation.shouldShowInDock(openWindowCount: 3))
    }

    // reopen order: setup wizard, then an open review window, otherwise the main window; the
    // menu-bar panel is only the fallback when the main window cannot be opened.
    func testReopenPrefersSetupThenReviewThenMainWindow() {
        XCTAssertEqual(WindowActivation.reopenTarget(setupWindowOpen: true, reviewWindowOpen: true, mainWindowShown: true), .setupWindow)
        XCTAssertEqual(WindowActivation.reopenTarget(setupWindowOpen: false, reviewWindowOpen: true, mainWindowShown: true), .reviewWindow)
        XCTAssertEqual(WindowActivation.reopenTarget(setupWindowOpen: false, reviewWindowOpen: false, mainWindowShown: true), .mainWindow)
        XCTAssertEqual(WindowActivation.reopenTarget(setupWindowOpen: false, reviewWindowOpen: false, mainWindowShown: false), .panel)
    }
}
