import XCTest
@testable import CredsdAppCore

final class PanelWindowFitTests: XCTestCase {
    private let tall = PanelWindowFit.Rect(x: 100, y: 200, width: 380, height: 700)

    func testShrinksToContentAndKeepsTheTopEdge() throws {
        let fitted = try XCTUnwrap(PanelWindowFit.fittedFrame(current: tall, currentContentHeight: 700, contentHeight: 350))
        XCTAssertEqual(fitted.height, 350)
        XCTAssertEqual(fitted.y + fitted.height, tall.y + tall.height, "the top edge stays under the menu bar")
        XCTAssertEqual(fitted.x, tall.x)
        XCTAssertEqual(fitted.width, tall.width)
    }

    func testGrowsDownwardWhenContentIsTaller() throws {
        let short = PanelWindowFit.Rect(x: 0, y: 500, width: 380, height: 300)
        let fitted = try XCTUnwrap(PanelWindowFit.fittedFrame(current: short, currentContentHeight: 300, contentHeight: 450))
        XCTAssertEqual(fitted.height, 450)
        XCTAssertEqual(fitted.y, 350)
    }

    func testKeepsWindowChromeOnTopOfTheContentHeight() throws {
        let fitted = try XCTUnwrap(PanelWindowFit.fittedFrame(current: tall, currentContentHeight: 690, contentHeight: 300))
        XCTAssertEqual(fitted.height, 310)
    }

    func testNoChangeWithinTolerance() {
        XCTAssertNil(PanelWindowFit.fittedFrame(current: tall, currentContentHeight: 700, contentHeight: 700.5))
    }

    func testIgnoresUnusableMeasurements() {
        XCTAssertNil(PanelWindowFit.fittedFrame(current: tall, currentContentHeight: 700, contentHeight: 0))
        XCTAssertNil(PanelWindowFit.fittedFrame(current: tall, currentContentHeight: 700, contentHeight: .nan))
        XCTAssertNil(PanelWindowFit.fittedFrame(current: tall, currentContentHeight: 700, contentHeight: .infinity))
    }
}
