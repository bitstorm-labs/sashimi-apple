import XCTest
@testable import Sashimi

final class WrappedFormatTests: XCTestCase {
    private let en = Locale(identifier: "en_US")

    func testHoursAndDays() {
        XCTAssertEqual(WrappedFormat.hours(2_840_400, locale: en), "789 hours")
        XCTAssertEqual(WrappedFormat.daysLine(2_840_400), "That's 33 days of watching")
        XCTAssertEqual(WrappedFormat.hours(3600, locale: en), "1 hour")
        XCTAssertEqual(WrappedFormat.hours(2700, locale: en), "45 minutes")
        XCTAssertEqual(WrappedFormat.daysLine(86_400), "That's 1 day of watching")
        XCTAssertNil(WrappedFormat.daysLine(80_000))
    }

    func testCounts() {
        XCTAssertEqual(WrappedFormat.counts(episodes: 2237, movies: 20, locale: en), "2,237 episodes, plus 20 movies")
        XCTAssertEqual(WrappedFormat.counts(episodes: 1, movies: 1, locale: en), "1 episode, plus 1 movie")
        XCTAssertEqual(WrappedFormat.counts(episodes: 5, movies: 0, locale: en), "5 episodes")
        XCTAssertEqual(WrappedFormat.counts(episodes: 0, movies: 20, locale: en), "20 movies")
    }

    func testShowAndMovieLines() {
        XCTAssertEqual(WrappedFormat.showDetail(seconds: 252_000, episodes: 214), "70 h · 214 episodes")
        XCTAssertEqual(WrappedFormat.showDetail(seconds: 2400, episodes: 1), "40 min · 1 episode")
        XCTAssertEqual(WrappedFormat.plays(11), "Watched 11 times")
        XCTAssertEqual(WrappedFormat.plays(1), "Watched once")
        XCTAssertEqual(WrappedFormat.shortHours(252_000), "70 h")
        XCTAssertEqual(WrappedFormat.shortHours(2400), "40 min")
    }

    func testDatesHoursAndTitles() {
        XCTAssertEqual(WrappedFormat.since("2026-01-26", locale: en), "Since Jan 26")
        XCTAssertNil(WrappedFormat.since("not a date"))
        XCTAssertEqual(WrappedFormat.hourOfDay(22, locale: en), "10 PM")
        XCTAssertEqual(WrappedFormat.hourOfDay(22, locale: Locale(identifier: "en_GB")), "22:00")
        XCTAssertEqual(WrappedFormat.biggestDay(WrappedDay(date: "2026-08-09", seconds: 25_200), locale: en), "Aug 9 · 7 h")
        XCTAssertNil(WrappedFormat.biggestDay(WrappedDay(date: "junk", seconds: 25_200)))
        XCTAssertEqual(WrappedFormat.streak(23), "23 days")
        XCTAssertEqual(WrappedFormat.introTitle(year: 2026), "Your 2026, wrapped")
        XCTAssertEqual(WrappedFormat.entryTitle(year: 2026), "Your 2026 Wrapped")
    }

    /// Home's Wrapped card, worded as on Roku and Android.
    func testHomeCardCopy() {
        XCTAssertEqual(WrappedFormat.homeCardTitle(year: 2026), "Your 2026, wrapped")
        XCTAssertEqual(WrappedFormat.homeCardTitle(year: 2027), "Your 2027, wrapped")
        XCTAssertEqual(WrappedFormat.homeCardCaption, "See your year on Sashimi")
    }
}
