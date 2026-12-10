import XCTest
@testable import Sashimi

/// Home's default focus is the first row on screen, never the Wrapped row
/// pinned above the rows (and never the hero, which is a backdrop, not a row).
final class HomeDefaultFocusRowTests: XCTestCase {
    func testTheFirstRowOnScreenIsTheDefault() {
        let rows: [HomeRowConfig] = [
            .builtIn(.hero),
            .builtIn(.continueWatching),
            .library(id: "films", name: "Films"),
        ]
        XCTAssertEqual(HomeDefaultFocusRow.id(in: rows) { _ in true }, rows[1].id)
    }

    func testAnEmptyOrHiddenRowIsSkipped() {
        let rows: [HomeRowConfig] = [
            .builtIn(.continueWatching),
            .library(id: "shows", name: "Shows", visible: false),
            .library(id: "films", name: "Films"),
        ]
        // Nothing to continue: that row draws nothing, so it can't take focus.
        let onScreen: (HomeRowConfig) -> Bool = { $0.type != .continueWatching }
        XCTAssertEqual(HomeDefaultFocusRow.id(in: rows, isOnScreen: onScreen), rows[2].id)
    }

    func testNoRowOnScreenHasNoDefault() {
        XCTAssertNil(HomeDefaultFocusRow.id(in: [.builtIn(.hero), .builtIn(.channels)]) { _ in false })
    }
}
