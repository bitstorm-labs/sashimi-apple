import XCTest
@testable import Sashimi

/// The story clock: about 6 s per card, never past the summary, and never more
/// than one card per tick, so coming back from the background skips nothing.
final class WrappedStoryClockTests: XCTestCase {
    func testSixSecondsMovesToTheNextCard() {
        var clock = WrappedStoryClock(cardCount: 8)
        clock.tick(6)
        XCTAssertEqual(clock.index, 1)
        XCTAssertEqual(clock.progress, 0)
    }

    func testPartialTickFillsTheCurrentCard() {
        var clock = WrappedStoryClock(cardCount: 8)
        clock.tick(3)
        XCTAssertEqual(clock.index, 0)
        XCTAssertEqual(clock.progress, 0.5, accuracy: 0.0001)
    }

    func testTheSummaryStaysPut() {
        var clock = WrappedStoryClock(cardCount: 8)
        for _ in 0..<7 { clock.next() }
        XCTAssertEqual(clock.index, 7)
        XCTAssertTrue(clock.isOnLastCard)
        clock.tick(60)
        XCTAssertEqual(clock.index, 7)
        XCTAssertEqual(clock.progress, 1)
        clock.next()
        XCTAssertEqual(clock.index, 7)
    }

    func testPausedClockDoesNotMove() {
        var clock = WrappedStoryClock(cardCount: 8)
        clock.tick(3)
        clock.isPaused = true
        let before = clock
        clock.tick(10)
        XCTAssertEqual(clock, before)
    }

    func testLongTickAdvancesOneCardOnly() {
        var clock = WrappedStoryClock(cardCount: 8)
        clock.tick(30)
        XCTAssertEqual(clock.index, 1)
        XCTAssertEqual(clock.progress, 0)
    }

    func testNegativeTickIsIgnored() {
        var clock = WrappedStoryClock(cardCount: 8)
        clock.tick(3)
        clock.tick(-10)
        XCTAssertEqual(clock.progress, 0.5, accuracy: 0.0001)
    }

    func testPreviousAtTheStartRestartsTheCard() {
        var clock = WrappedStoryClock(cardCount: 8)
        clock.tick(3)
        clock.previous()
        XCTAssertEqual(clock.index, 0)
        XCTAssertEqual(clock.progress, 0)
    }

    func testPreviousGoesBackACard() {
        var clock = WrappedStoryClock(cardCount: 8)
        clock.next()
        clock.next()
        clock.tick(3)
        clock.previous()
        XCTAssertEqual(clock.index, 1)
        XCTAssertEqual(clock.progress, 0)
    }

    func testFillValues() {
        var clock = WrappedStoryClock(cardCount: 8)
        clock.next()
        clock.next()
        clock.tick(3)
        XCTAssertEqual(clock.index, 2)
        XCTAssertEqual(clock.fill(for: 1), 1)
        XCTAssertEqual(clock.fill(for: 2), 0.5, accuracy: 0.0001)
        XCTAssertEqual(clock.fill(for: 3), 0)
    }

    func testOneCardStoryIsAlreadyOnItsLastCard() {
        var clock = WrappedStoryClock(cardCount: 1)
        XCTAssertTrue(clock.isOnLastCard)
        clock.tick(60)
        XCTAssertEqual(clock.index, 0)
        XCTAssertEqual(clock.progress, 1)
    }
}
