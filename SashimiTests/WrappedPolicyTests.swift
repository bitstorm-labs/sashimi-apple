import XCTest
@testable import Sashimi

final class WrappedPolicyTests: XCTestCase {
    private func decode(_ json: String) throws -> Wrapped {
        try JSONDecoder().decode(Wrapped.self, from: Data(json.utf8))
    }

    private func suite() -> UserDefaults {
        let name = "wrapped-policy-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name) ?? .standard
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testFullYearPlaysAllEightCardsInOrder() throws {
        let wrapped = try decode(WrappedFixtures.fullJSON)
        XCTAssertEqual(WrappedPolicy.cards(for: wrapped),
                       [.intro, .time, .count, .showOfYear, .topShows, .movieOfYear, .habits, .summary])
    }

    func testClosedWindowPlaysOnlyIntroAndSummary() throws {
        XCTAssertEqual(WrappedPolicy.cards(for: try decode(WrappedFixtures.closedJSON)), [.intro, .summary])
    }

    func testNoMoviesDropsTheMovieCard() throws {
        let json = WrappedFixtures.fullJSON.replacingOccurrences(
            of: #""movieOfYear":{"id":null,"name":"The King's Speech","plays":11}"#, with: #""movieOfYear":null"#)
        let cards = WrappedPolicy.cards(for: try decode(json))
        XCTAssertFalse(cards.contains(.movieOfYear))
        XCTAssertTrue(cards.contains(.showOfYear))
    }

    func testNoShowsMakesTheMovieThePosterCard() throws {
        let wrapped = try decode(WrappedFixtures.noShowsJSON)
        XCTAssertEqual(WrappedPolicy.cards(for: wrapped), [.intro, .time, .count, .movieOfYear, .habits, .summary])
        XCTAssertEqual(WrappedPolicy.posterCard(for: wrapped), .movieOfYear)
        XCTAssertEqual(WrappedPolicy.posterCard(for: try decode(WrappedFixtures.fullJSON)), .showOfYear)
        XCTAssertNil(WrappedPolicy.posterCard(for: try decode(WrappedFixtures.closedJSON)))
    }

    func testUnmatchedShowOfTheYearDoesNotBlockAMatchedMovie() throws {
        let json = WrappedFixtures.fullJSON
            .replacingOccurrences(of: #""showOfYear":{"id":"s1""#, with: #""showOfYear":{"id":null"#)
            .replacingOccurrences(of: #""movieOfYear":{"id":null"#, with: #""movieOfYear":{"id":"m1""#)
        XCTAssertEqual(WrappedPolicy.posterCard(for: try decode(json)), .movieOfYear)
    }

    func testNoPosterCardWhenNeitherTitleIsMatched() throws {
        let json = WrappedFixtures.fullJSON.replacingOccurrences(of: #""showOfYear":{"id":"s1""#, with: #""showOfYear":{"id":"""#)
        XCTAssertNil(WrappedPolicy.posterCard(for: try decode(json)), "an empty id is unmatched; the movie has none either")
    }

    func testOneShowSkipsTheTopShowsList() throws {
        let json = WrappedFixtures.fullJSON.replacingOccurrences(
            of: #"\"topShows\":\[[^\]]*\]"#, with: #""topShows":[{"id":"s1","name":"Doctor Who","seconds":252000}]"#,
            options: .regularExpression)
        let wrapped = try decode(json)
        XCTAssertEqual(wrapped.topShows.count, 1)
        XCTAssertFalse(WrappedPolicy.cards(for: wrapped).contains(.topShows))
    }

    func testHabitsNeedSomeHabitData() throws {
        let json = WrappedFixtures.fullJSON
            .replacingOccurrences(of: #""viewerType":"night_owl""#, with: #""viewerType":null"#)
            .replacingOccurrences(of: #""peakHour":22"#, with: #""peakHour":null"#)
            .replacingOccurrences(of: #""biggestDay":{"date":"2026-08-09","seconds":25200}"#, with: #""biggestDay":null"#)
            .replacingOccurrences(of: #""longestStreakDays":23"#, with: #""longestStreakDays":1"#)
        let wrapped = try decode(json)
        XCTAssertNil(wrapped.viewer)
        XCTAssertFalse(WrappedPolicy.cards(for: wrapped).contains(.habits))
        XCTAssertFalse(WrappedPolicy.showsStreak(wrapped))
        XCTAssertTrue(WrappedPolicy.showsStreak(try decode(WrappedFixtures.fullJSON)))
    }

    func testEntryShowsOnlyWhenOpenAndEligible() throws {
        let full = try decode(WrappedFixtures.fullJSON)
        XCTAssertTrue(WrappedPolicy.showsEntry(full))
        XCTAssertFalse(WrappedPolicy.showsEntry(nil))
        let closedEligible = try decode(WrappedFixtures.fullJSON.replacingOccurrences(of: #""open":true"#, with: #""open":false"#))
        XCTAssertFalse(WrappedPolicy.showsEntry(closedEligible))
        let openIneligible = try decode(WrappedFixtures.fullJSON.replacingOccurrences(of: #""eligible":true"#, with: #""eligible":false"#))
        XCTAssertFalse(WrappedPolicy.showsEntry(openIneligible))
        XCTAssertFalse(WrappedPolicy.showsEntry(try decode(WrappedFixtures.closedJSON)))
    }

    /// The row's cards: this year first, then the earlier years as sent.
    func testRowYearsAreThisYearThenThePastYears() throws {
        XCTAssertEqual(WrappedPolicy.rowYears(for: try decode(WrappedFixtures.withPastYearsJSON)), [2026, 2025, 2024])
        XCTAssertEqual(WrappedPolicy.rowYears(for: try decode(WrappedFixtures.fullJSON)), [2026])
    }

    /// A server slip (this year listed again, or a repeat) never doubles a card.
    func testRowYearsNeverRepeatAYear() throws {
        let json = WrappedFixtures.fullJSON.replacingOccurrences(
            of: #""longestStreakDays":23}"#, with: #""longestStreakDays":23,"pastYears":[2026,2025,2025]}"#)
        XCTAssertEqual(WrappedPolicy.rowYears(for: try decode(json)), [2026, 2025])
    }

    func testHidingTheHomeRowIsPerYear() throws {
        let defaults = suite()
        let full = try decode(WrappedFixtures.fullJSON)
        let dismissals = WrappedDismissals(defaults: defaults)
        XCTAssertTrue(WrappedPolicy.showsHomeRow(full, dismissals: dismissals))
        dismissals.dismiss(year: 2026)
        XCTAssertEqual(WrappedDismissals.key(year: 2026), "wrappedDismissed.2026")
        XCTAssertFalse(WrappedPolicy.showsHomeRow(full, dismissals: dismissals))
        XCTAssertFalse(WrappedPolicy.showsHomeRow(full, dismissals: WrappedDismissals(defaults: defaults)))
        let next = try decode(WrappedFixtures.fullJSON.replacingOccurrences(of: #""year":2026"#, with: #""year":2027"#))
        XCTAssertTrue(WrappedPolicy.showsHomeRow(next, dismissals: dismissals))
        XCTAssertFalse(WrappedPolicy.showsHomeRow(nil, dismissals: dismissals))
    }

    func testPosterCardFallsBackToItsFixedColour() throws {
        let full = try decode(WrappedFixtures.fullJSON)
        XCTAssertEqual(WrappedThemeColors.theme(for: .showOfYear, wrapped: full, poster: nil), .navy)
        let noShows = try decode(WrappedFixtures.noShowsJSON)
        XCTAssertEqual(WrappedThemeColors.theme(for: .movieOfYear, wrapped: noShows, poster: nil), .pink)
        let poster = WrappedPosterPalette.forPoster(average: (0.2, 0.5, 0.9))
        XCTAssertEqual(WrappedThemeColors.theme(for: .showOfYear, wrapped: full, poster: poster), poster)
        XCTAssertEqual(WrappedThemeColors.theme(for: .movieOfYear, wrapped: full, poster: poster), .pink)
        XCTAssertEqual(WrappedThemeColors.theme(for: .intro, wrapped: full, poster: poster), .purple)
        XCTAssertEqual(WrappedThemeColors.theme(for: .summary, wrapped: full, poster: nil), .purple)
        XCTAssertEqual(WrappedThemeColors.theme(for: .topShows, wrapped: full, poster: nil), .charcoal)
    }

    func testPosterPaletteDarkensABrightPoster() {
        let palette = WrappedPosterPalette.forPoster(average: (1, 1, 0.8))
        XCTAssertLessThanOrEqual(palette.background.brightness, 0.32)
        XCTAssertEqual(palette.text.brightness, 0.97, accuracy: 0.0001)
    }

    func testPosterPaletteKeepsAGreyPosterGrey() {
        let palette = WrappedPosterPalette.forPoster(average: (0.5, 0.5, 0.5))
        XCTAssertEqual(palette.background.saturation, 0, accuracy: 0.0001)
        XCTAssertEqual(palette.text.saturation, 0, accuracy: 0.0001)
        XCTAssertEqual(palette.secondary.saturation, 0, accuracy: 0.0001)
    }

    func testPosterPaletteScalesBrightnessDownAndFloorsIt() {
        XCTAssertEqual(WrappedPosterPalette.forPoster(average: (0.31, 0.31, 0.31)).background.brightness,
                       0.14, accuracy: 0.0001)
        XCTAssertEqual(WrappedPosterPalette.forPoster(average: (0.02, 0.02, 0.02)).background.brightness,
                       0.14, accuracy: 0.0001)
        XCTAssertEqual(WrappedPosterPalette.forPoster(average: (0.6, 0.6, 0.6)).background.brightness,
                       0.27, accuracy: 0.0001)
    }

    func testPosterPaletteCapsAVividPostersSaturation() {
        let palette = WrappedPosterPalette.forPoster(average: (1, 0, 0))
        XCTAssertEqual(palette.background.saturation, 0.75, accuracy: 0.0001)
        XCTAssertEqual(palette.text.saturation, 0.10, accuracy: 0.0001)
        XCTAssertEqual(palette.secondary.saturation, 0.30, accuracy: 0.0001)
        XCTAssertEqual(palette.secondary.brightness, 0.88, accuracy: 0.0001)
    }

    func testHexDecodesToHSB() {
        let navy = WrappedHSB(hex: 0x042C53)
        XCTAssertEqual(navy.brightness, 83.0 / 255.0, accuracy: 0.001)
        XCTAssertEqual(navy.hue, 209.6 / 360.0, accuracy: 0.01)
    }
}
