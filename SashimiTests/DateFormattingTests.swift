import XCTest
@testable import Sashimi

/// #996: Jellyfin sends air and premiere dates as midnight UTC. Drawn in the
/// device's zone they read a day early everywhere west of UTC.
final class DateFormattingTests: XCTestCase {
    private var savedZone = TimeZone.current

    override func setUp() {
        super.setUp()
        savedZone = NSTimeZone.default
        // West of UTC, as most viewers are: midnight UTC is still the day before.
        NSTimeZone.default = TimeZone(identifier: "America/Denver") ?? .current
    }

    override func tearDown() {
        NSTimeZone.default = savedZone
        super.tearDown()
    }

    /// The shape Jellyfin sends: seven fractional digits, midnight UTC.
    private let aired = "2024-03-15T00:00:00.0000000Z"

    func testLongDateShowsTheAiredDayNotTheDayBefore() throws {
        let text = try XCTUnwrap(DateFormatting.formatLongDate(aired))
        XCTAssertTrue(text.contains("15"), text)
        XCTAssertFalse(text.contains("14"), text)
        XCTAssertTrue(text.contains("2024"), text)
    }

    func testMediumDateShowsTheAiredDayNotTheDayBefore() throws {
        let text = try XCTUnwrap(DateFormatting.formatMediumDate(aired))
        XCTAssertTrue(text.contains("15"), text)
        XCTAssertFalse(text.contains("14"), text)
    }

    func testHeroDateShowsTheAiredDayNotTheDayBefore() throws {
        let text = try XCTUnwrap(DateFormatting.formatDate("2024-03-15T00:00:00Z"))
        XCTAssertTrue(text.contains("15"), text)
        XCTAssertFalse(text.contains("14"), text)
    }

    /// East of UTC was already right; it must stay right.
    func testEastOfUTCStillShowsTheAiredDay() throws {
        NSTimeZone.default = TimeZone(identifier: "Asia/Tokyo") ?? .current
        let text = try XCTUnwrap(DateFormatting.formatLongDate(aired))
        XCTAssertTrue(text.contains("15"), text)
    }

    /// Parsing keeps the real instant: channel and dashboard times use it.
    func testParseDateKeepsTheInstant() throws {
        let date = try XCTUnwrap(DateFormatting.parseDate(aired))
        XCTAssertEqual(date.timeIntervalSince1970, 1_710_460_800)
    }

    func testUnparseableDatesAreNil() {
        XCTAssertNil(DateFormatting.formatLongDate("not a date"))
        XCTAssertNil(DateFormatting.formatMediumDate(nil))
    }
}
