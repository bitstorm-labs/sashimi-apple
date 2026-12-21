import XCTest
@testable import Sashimi

/// The hero's slide timer decisions (#1062 review): a stale timer's tick is
/// ignored, any move to another slide gets a full interval, and time with the
/// app in the background does not count as time on screen.
final class HeroAutoAdvanceTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 5_000)

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    private func scheduled(_ command: HeroAutoAdvance.Command,
                           file: StaticString = #filePath, line: UInt = #line) -> (TimeInterval, Int)? {
        guard case let .schedule(firstTickIn, generation) = command else {
            XCTFail("expected a timer, got \(command)", file: file, line: line)
            return nil
        }
        return (firstTickIn, generation)
    }

    private func onScreen() -> (HeroAutoAdvance, Int) {
        var advance = HeroAutoAdvance(slideDuration: 6)
        let generation = scheduled(advance.appeared(at: at(0), isActive: true, canRun: true))?.1 ?? -1
        return (advance, generation)
    }

    func testATickFromTheCurrentTimerAdvances() {
        let setup = onScreen()
        var advance = setup.0
        let generation = setup.1

        XCTAssertTrue(advance.tick(generation: generation, at: at(6)))
    }

    /// The hero left (a detail page opened) after the timer had queued a
    /// tick: that tick must not move the hero behind the detail page.
    func testATickFromAStoppedTimerIsIgnored() {
        let setup = onScreen()
        var advance = setup.0
        let generation = setup.1
        _ = advance.disappeared(at: at(3))

        XCTAssertFalse(advance.tick(generation: generation, at: at(6)))
    }

    /// A restart replaced the timer: the old one's late tick does nothing,
    /// the new one's does.
    func testATickFromAReplacedTimerIsIgnored() {
        let setup = onScreen()
        var advance = setup.0
        let old = setup.1
        let new = scheduled(advance.restarted(at: at(2), canRun: true))?.1 ?? -1

        XCTAssertFalse(advance.tick(generation: old, at: at(6)))
        XCTAssertTrue(advance.tick(generation: new, at: at(8)))
    }

    /// A swipe 4 s into a slide: the new slide gets the full 6 s, not the 2 s
    /// the old one had left.
    func testASwipeGivesTheNewSlideAFullInterval() {
        var advance = onScreen().0

        let firstTick = scheduled(advance.restarted(at: at(4), canRun: true))?.0

        XCTAssertEqual(firstTick ?? -1, 6, accuracy: 0.001)
    }

    /// 2 s on screen, a minute in the background: the slide has 4 s left
    /// when the app comes back, not 0 (the minute does not count) and not 6.
    func testTimeInTheBackgroundDoesNotCount() {
        var advance = onScreen().0
        XCTAssertEqual(advance.sceneChanged(isActive: false, at: at(2), canRun: true), .stop)

        let firstTick = scheduled(advance.sceneChanged(isActive: true, at: at(62), canRun: true))?.0

        XCTAssertEqual(firstTick ?? -1, 4, accuracy: 0.001)
    }

    /// The app coming back while the hero is off screen (a detail page is
    /// up) starts no timer.
    func testReturningToTheAppWithTheHeroOffScreenStartsNothing() {
        var advance = onScreen().0
        _ = advance.disappeared(at: at(1))
        _ = advance.sceneChanged(isActive: false, at: at(2), canRun: true)

        XCTAssertEqual(advance.sceneChanged(isActive: true, at: at(3), canRun: true), .stop)
        XCTAssertFalse(advance.isRunning)
    }

    func testComingBackOnScreenResumesTheSlide() {
        var advance = onScreen().0
        _ = advance.disappeared(at: at(5))

        let firstTick = scheduled(advance.appeared(at: at(40), isActive: true, canRun: true))?.0

        XCTAssertEqual(firstTick ?? -1, 1, accuracy: 0.001)
    }

    func testNothingRunsWhenAutoAdvanceIsNotAllowed() {
        var advance = HeroAutoAdvance(slideDuration: 6)

        XCTAssertEqual(advance.appeared(at: at(0), isActive: true, canRun: false), .stop)
        XCTAssertFalse(advance.isRunning)
    }
}
