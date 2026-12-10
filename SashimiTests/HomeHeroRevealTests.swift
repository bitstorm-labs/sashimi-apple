import XCTest
@testable import Sashimi

/// The Wrapped banner sits in the hero's bottom band without moving the rows
/// (a row pushed past the screen's foot made the focus engine scroll every
/// row up over the hero's text) and without overlapping that text.
final class HomeHeroRevealTests: XCTestCase {
    private let heroHeight: CGFloat = 506

    func testWithoutTheBannerTheRowsOverlapTheHerosFadedEdgeAsBefore() {
        let reveal = HomeHeroReveal(heroHeight: heroHeight, bannerHeight: nil)
        XCTAssertEqual(reveal.spacerHeight, heroHeight - 48)
        XCTAssertEqual(reveal.heroTextClearance, 0)
    }

    func testTheBannerLeavesTheFirstRowWhereItWas() {
        let without = HomeHeroReveal(heroHeight: heroHeight, bannerHeight: nil)
        let with = HomeHeroReveal(heroHeight: heroHeight, bannerHeight: 112)
        XCTAssertEqual(with.firstRowTop, without.firstRowTop)
    }

    func testTheHerosTextEndsAboveTheBanner() {
        for banner in [CGFloat(90), 112, 160] {
            let reveal = HomeHeroReveal(heroHeight: heroHeight, bannerHeight: banner)
            // The hero keeps its bottom 10% clear, plus the clearance.
            let textBottom = heroHeight - heroHeight * 0.1 - reveal.heroTextClearance
            XCTAssertLessThan(textBottom, reveal.bannerTop, "banner \(banner)")
            XCTAssertEqual(reveal.bannerTop + banner, heroHeight - 48, accuracy: 0.001)
        }
    }
}
