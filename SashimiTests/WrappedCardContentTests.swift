import XCTest
@testable import Sashimi

/// What the cards show when data is missing, and the debug fixture.
final class WrappedCardContentTests: XCTestCase {
    private let en = Locale(identifier: "en_US")

    private func decode(_ json: String) throws -> Wrapped {
        try JSONDecoder().decode(Wrapped.self, from: Data(json.utf8))
    }

    func testHabitLinesForTheOwnersYear() throws {
        XCTAssertEqual(WrappedCardText.habitLines(for: try decode(WrappedFixtures.fullJSON), locale: en),
                       ["Most often at 10 PM", "Biggest day: Aug 9 · 7 h", "Longest streak: 23 days"])
    }

    func testHabitLinesOmitMissingDataAndAOneDayStreak() throws {
        let json = WrappedFixtures.fullJSON
            .replacingOccurrences(of: #""peakHour":22"#, with: #""peakHour":null"#)
            .replacingOccurrences(of: #""longestStreakDays":23"#, with: #""longestStreakDays":1"#)
        XCTAssertEqual(WrappedCardText.habitLines(for: try decode(json), locale: en), ["Biggest day: Aug 9 · 7 h"])
    }

    func testSummaryTilesForTheOwnersYear() throws {
        let tiles = WrappedCardText.summaryTiles(for: try decode(WrappedFixtures.fullJSON), locale: en)
        XCTAssertEqual(tiles.map(\.title), ["Hours", "Episodes", "Movies", "Show of the year", "Top genre", "Viewer type"])
        XCTAssertEqual(tiles.map(\.value), ["789", "2,237", "20", "Doctor Who", "Drama", "Night owl"])
    }

    func testSummaryOmitsTilesWithoutData() throws {
        XCTAssertEqual(WrappedCardText.summaryTiles(for: try decode(WrappedFixtures.closedJSON)), [])
        let noShows = WrappedCardText.summaryTiles(for: try decode(WrappedFixtures.noShowsJSON), locale: en)
        XCTAssertEqual(noShows.map(\.title), ["Hours", "Movies", "Top genre", "Viewer type"])
    }

    func testTileThemeIsStablePerName() {
        // The scalar sum of "Taskmaster" is 1055; 1055 % 7 == 5, the sixth tile colour.
        XCTAssertEqual(WrappedPosterView.tileTheme(for: "Taskmaster"), .pink)
        XCTAssertEqual(WrappedPosterView.tileTheme(for: "Taskmaster"), WrappedPosterView.tileTheme(for: "Taskmaster"))
    }

    func testDemoFixturesPlayTheirCards() throws {
        let full = try XCTUnwrap(WrappedDemo.wrapped("full"))
        XCTAssertEqual(WrappedPolicy.cards(for: full).count, 8)
        XCTAssertEqual(WrappedPolicy.rowYears(for: full), [2026, 2025, 2024], "the demo Home row shows earlier years")
        let noShows = try XCTUnwrap(WrappedDemo.wrapped("noshows"))
        XCTAssertEqual(WrappedPolicy.posterCard(for: noShows), .movieOfYear)
        let small = try XCTUnwrap(WrappedDemo.wrapped("small"))
        XCTAssertEqual(WrappedPolicy.cards(for: small), [.intro, .time, .count, .showOfYear, .summary])
        XCTAssertNil(WrappedDemo.wrapped("nope"))
    }

    func testDemoPostersCoverEveryMatchedDemoTitle() throws {
        let posters = WrappedDemo.posters()
        for name in ["full", "noshows", "small"] {
            let wrapped = try XCTUnwrap(WrappedDemo.wrapped(name))
            let ids = ([wrapped.showOfYear?.id, wrapped.movieOfYear?.id] + wrapped.topShows.map(\.id)).compactMap { $0 }
            for id in ids {
                XCTAssertTrue(id.hasPrefix("demo-"))
                XCTAssertNotNil(posters[id], id)
            }
        }
        XCTAssertNotNil(WrappedPosterLoader.averageColour(of: try XCTUnwrap(posters["demo-m1"])))
    }
}
