import XCTest
@testable import Sashimi

/// #996: Home reloads the SashimiTV row just after the soonest programme on
/// it ends. A card whose end time is already past must not make it reload
/// every second.
final class ChannelRefreshScheduleTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testWakesJustAfterTheSoonestProgrammeEnds() {
        let wait = ChannelRefreshSchedule.wait(
            untilSoonestOf: [now.addingTimeInterval(600), now.addingTimeInterval(120)], now: now
        )
        XCTAssertEqual(wait, 121, accuracy: 0.001)
    }

    func testNothingEndingWaitsTheCeiling() {
        XCTAssertEqual(ChannelRefreshSchedule.wait(untilSoonestOf: [], now: now), ChannelRefreshSchedule.ceiling)
        XCTAssertEqual(
            ChannelRefreshSchedule.wait(untilSoonestOf: [now.addingTimeInterval(3600)], now: now),
            ChannelRefreshSchedule.ceiling
        )
    }

    /// A stale card (its programme ended, the server has not moved it on)
    /// used to schedule a reload every second for as long as Home was open.
    func testAPastEndTimeDoesNotReloadEverySecond() {
        let wait = ChannelRefreshSchedule.wait(untilSoonestOf: [now.addingTimeInterval(-90)], now: now)
        XCTAssertGreaterThanOrEqual(wait, 15)
    }

    /// A stale card is asked about again soon (the server may roll over any
    /// moment), but not every second.
    func testAStaleCardIsRetriedAfterTheFloor() {
        let wait = ChannelRefreshSchedule.wait(
            untilSoonestOf: [now.addingTimeInterval(-90), now.addingTimeInterval(200)], now: now
        )
        XCTAssertEqual(wait, 15, accuracy: 0.001)
    }

    func testABoundaryMomentsAwayStillWaitsTheFloor() {
        let wait = ChannelRefreshSchedule.wait(untilSoonestOf: [now.addingTimeInterval(2)], now: now)
        XCTAssertEqual(wait, 15, accuracy: 0.001)
    }
}
