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

    func testResultsAreaAndPinnedButtonsFitTheScreen() {
        for screen in [600.0, 768.0, 900.0, 1400.0] {
            let area = ReviewLayout.scrollAreaMaxHeight(visibleScreenHeight: screen)
            XCTAssertLessThanOrEqual(area + ReviewLayout.pinnedChromeHeight, screen,
                                     "the buttons stay on a \(Int(screen))pt display")
        }
    }

    func testEverySectionOpenStillScrollsInsideTheArea() {
        // the case from review: a long list, three capped section lists and the diff open on a 768pt
        // display. The fixed content is taller than the area, so the area scrolls and keeps its cap.
        let screen = 768.0
        let open = 3 * ReviewLayout.maxSectionListHeight + ReviewLayout.diffHeight
        let table = ReviewLayout.tableHeight(rows: 75, visibleScreenHeight: screen, openSectionsHeight: open)
        let content = table + open + ReviewLayout.reservedHeight
        let area = ReviewLayout.scrollAreaMaxHeight(visibleScreenHeight: screen)
        XCTAssertGreaterThan(content, area)
        XCTAssertEqual(area, screen - ReviewLayout.pinnedChromeHeight)
    }

    func testResultsAreaHasAFloorAndAFixedMaximumWithoutAScreen() {
        XCTAssertEqual(ReviewLayout.scrollAreaMaxHeight(visibleScreenHeight: 200), ReviewLayout.minScrollAreaHeight)
        XCTAssertEqual(ReviewLayout.scrollAreaMaxHeight(visibleScreenHeight: nil), ReviewLayout.maxScrollAreaHeight)
        XCTAssertEqual(ReviewLayout.scrollAreaMaxHeight(visibleScreenHeight: 0), ReviewLayout.maxScrollAreaHeight)
    }
}
