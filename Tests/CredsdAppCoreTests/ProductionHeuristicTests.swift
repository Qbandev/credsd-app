import XCTest
@testable import CredsdAppCore

/// the first-seen production default. A new account whose name contains "prod" or "prd" starts
/// marked production; everything else does not. The heuristic is case-insensitive and only ever
/// seeds the default — `isProduction` itself still reads the explicit list.
final class ProductionHeuristicTests: XCTestCase {
    func testLooksLikeProductionMatchesProdAndPrd() {
        for name in ["Acme Production", "production", "PRODUCTION", "acme-prod-eu", "acme-prd", "PRD-core"] {
            XCTAssertTrue(ProductionNameHeuristic.looksLikeProduction(accountName: name), "\(name) should match")
        }
    }

    func testLooksLikeProductionRejectsNonProduction() {
        for name in ["dev", "staging", "sandbox", "Acme Test", "preview", ""] {
            XCTAssertFalse(ProductionNameHeuristic.looksLikeProduction(accountName: name), "\(name) should not match")
        }
    }

    func testIsProductionStillReadsExplicitListOnly() {
        // The accessor does no name matching: a prod-looking name is NOT production until its id is
        // seeded into productionAccountIDs (which the app does on first discovery).
        let integration = Integration(displayName: "d", startURL: "s", ssoRegion: "r", defaultRegion: "r",
                                      productionAccountIDs: ["111"], accountNames: ["111": "dev", "222": "prod"])
        XCTAssertTrue(integration.isProduction(accountID: "111"))
        XCTAssertFalse(integration.isProduction(accountID: "222"))
    }
}
