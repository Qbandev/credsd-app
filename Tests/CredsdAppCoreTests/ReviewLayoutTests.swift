import XCTest
@testable import CredsdAppCore

/// The review window takes its height from its content, so a long discovery must never make the
/// window taller than the screen and push the Cancel and Add buttons out of reach.
final class ReviewLayoutTests: XCTestCase {
    func testShortListShowsEveryRowWithoutScrolling() {
        XCTAssertEqual(ReviewLayout.tableHeight(rows: 3, visibleScreenHeight: 900),
                       3 * ReviewLayout.tableRowHeight)
    }

    func testLongListIsCappedSoTheButtonsStayOnScreen() {
        let screen = 900.0
        let height = ReviewLayout.tableHeight(rows: 75, visibleScreenHeight: screen)
        XCTAssertLessThan(height, 75 * ReviewLayout.tableRowHeight)
        XCTAssertLessThanOrEqual(height + ReviewLayout.reservedHeight, screen)
    }

    func testTallScreenStillUsesTheFixedMaximum() {
        XCTAssertEqual(ReviewLayout.tableHeight(rows: 500, visibleScreenHeight: 3000),
                       ReviewLayout.maxTableHeight)
    }

    func testTinyScreenKeepsAFewRowsVisible() {
        XCTAssertEqual(ReviewLayout.tableHeight(rows: 75, visibleScreenHeight: 400),
                       ReviewLayout.minTableHeight)
    }

    func testNoScreenUsesTheFixedMaximum() {
        XCTAssertEqual(ReviewLayout.tableCap(visibleScreenHeight: nil), ReviewLayout.maxTableHeight)
        XCTAssertEqual(ReviewLayout.tableCap(visibleScreenHeight: 0), ReviewLayout.maxTableHeight)
    }

    func testExpandedSectionsShrinkTheTable() {
        let closed = ReviewLayout.tableHeight(rows: 75, visibleScreenHeight: 900)
        let open = ReviewLayout.tableHeight(rows: 75, visibleScreenHeight: 900,
                                            openSectionsHeight: ReviewLayout.diffHeight)
        XCTAssertLessThan(open, closed)
        XCTAssertGreaterThanOrEqual(open, ReviewLayout.minTableHeight)
    }

    func testSectionListIsCapped() {
        XCTAssertEqual(ReviewLayout.sectionListHeight(rows: 2), 2 * ReviewLayout.sectionRowHeight)
        XCTAssertEqual(ReviewLayout.sectionListHeight(rows: 107), ReviewLayout.maxSectionListHeight)
        XCTAssertEqual(ReviewLayout.sectionListHeight(rows: -1), 0)
    }
}
