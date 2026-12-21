import XCTest
@testable import Sashimi

/// The hero's slide timer resumes after a detail page pops instead of giving
/// the slide on screen a fresh interval, which kept it up for as long as 12 s
/// (#1062).
final class HeroSlideClockTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000)
    private let duration: TimeInterval = 6

    func testAFreshSlideGetsTheFullInterval() {
        var clock = HeroSlideClock()

        XCTAssertEqual(clock.resume(at: start, slideDuration: duration), 6, accuracy: 0.001)
    }

    func testComingBackResumesWhereTheSlideLeftOff() {
        var clock = HeroSlideClock()
        _ = clock.resume(at: start, slideDuration: duration)
        clock.pause(at: start.addingTimeInterval(4))

        // A minute on a detail page does not count as time shown.
        let remaining = clock.resume(at: start.addingTimeInterval(64), slideDuration: duration)

        XCTAssertEqual(remaining, 2, accuracy: 0.001, "the slide got a fresh interval on coming back")
    }

    func testTimeShownAcrossSeveralVisitsAddsUp() {
        var clock = HeroSlideClock()
        _ = clock.resume(at: start, slideDuration: duration)
        clock.pause(at: start.addingTimeInterval(2))
        _ = clock.resume(at: start.addingTimeInterval(10), slideDuration: duration)
        clock.pause(at: start.addingTimeInterval(13))

        XCTAssertEqual(clock.resume(at: start.addingTimeInterval(30), slideDuration: duration), 1, accuracy: 0.001)
    }

    func testAnOverdueSlideAdvancesStraightAway() {
        var clock = HeroSlideClock()
        _ = clock.resume(at: start, slideDuration: duration)
        clock.pause(at: start.addingTimeInterval(9))

        XCTAssertEqual(clock.resume(at: start.addingTimeInterval(20), slideDuration: duration), 0)
    }

    func testANewSlideStartsItsOwnInterval() {
        var clock = HeroSlideClock()
        _ = clock.resume(at: start, slideDuration: duration)
        clock.slideStarted(at: start.addingTimeInterval(6))
        clock.pause(at: start.addingTimeInterval(7))

        XCTAssertEqual(clock.resume(at: start.addingTimeInterval(50), slideDuration: duration), 5, accuracy: 0.001)
    }

    func testASecondAppearWithoutADisappearKeepsTheTimeShown() {
        var clock = HeroSlideClock()
        _ = clock.resume(at: start, slideDuration: duration)

        XCTAssertEqual(clock.resume(at: start.addingTimeInterval(3), slideDuration: duration), 3, accuracy: 0.001)
    }
}
