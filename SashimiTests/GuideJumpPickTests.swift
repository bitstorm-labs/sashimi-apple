import XCTest
@testable import Sashimi

/// #996: the guide's picked chip is known by kind and moment, not by
/// comparing its localized label to "Now".
final class GuideJumpPickTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Denver") ?? .current
        return calendar
    }

    private func chips(at now: Date) -> [GuideJump] {
        GuideJump.chips(now: now, calendar: calendar)
    }

    private let morning = Date(timeIntervalSince1970: 1_800_000_000)

    func testNothingPickedMeansNow() throws {
        let all = chips(at: morning)
        XCTAssertEqual(all.filter { GuideJump.isPicked($0, picked: nil) }.map(\.kind), [.now])
    }

    func testAPickedDayIsTheOnlyOneHighlighted() throws {
        let all = chips(at: morning)
        let thursday = try XCTUnwrap(all.last)
        XCTAssertEqual(all.filter { GuideJump.isPicked($0, picked: thursday) }.map(\.target), [thursday.target])
    }

    /// The chips are rebuilt every minute; Now's moment moves with the clock
    /// and must stay picked.
    func testNowStaysPickedAsTheClockMoves() throws {
        let picked = try XCTUnwrap(chips(at: morning).first)
        let later = try XCTUnwrap(chips(at: morning.addingTimeInterval(60)).first)
        XCTAssertTrue(GuideJump.isPicked(later, picked: picked))
    }
}
