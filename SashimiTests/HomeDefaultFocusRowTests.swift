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

/// 2026-12-10, real Apple TV: with launch focus on Continue Watching under the
/// Wrapped row, the engine scrolled the rows up over the hero's text. While
/// Wrapped shows it takes default focus; hidden, the first real row has it.
final class HomeDefaultFocusWithWrappedTests: XCTestCase {
    private let rows: [HomeRowConfig] = [.builtIn(.hero), .builtIn(.continueWatching)]

    func testTheWrappedCardTakesDefaultFocusWhileItShows() {
        XCTAssertNil(HomeDefaultFocusRow.id(in: rows, wrappedShows: true) { _ in true })
    }

    func testTheFirstRowTakesItBackOnceWrappedIsHidden() {
        XCTAssertEqual(HomeDefaultFocusRow.id(in: rows, wrappedShows: false) { _ in true }, rows[1].id)
    }
}

/// Rows partway over the hero dim it straight away, so they never sit on
/// undimmed hero text (the hide-Wrapped and launch screenshots, 2026-12-10).
final class HomeHeroFadeTests: XCTestCase {
    func testAtTheTopTheHeroIsUndimmed() {
        XCTAssertEqual(HomeHeroFade.opacity(scrolledBy: 0, topRowIsPastHero: false), 0)
    }

    func testAPartialScrollStartsDimming() {
        XCTAssertGreaterThan(HomeHeroFade.opacity(scrolledBy: 40, topRowIsPastHero: false), 0.2)
    }

    func testARowsWorthOfScrollIsFullyDark() {
        XCTAssertEqual(HomeHeroFade.opacity(scrolledBy: 220, topRowIsPastHero: false), 1)
        XCTAssertEqual(HomeHeroFade.opacity(scrolledBy: 0, topRowIsPastHero: true), 1)
    }
}
