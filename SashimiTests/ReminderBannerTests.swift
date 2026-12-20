import XCTest
@testable import Sashimi

final class ReminderBannerTests: XCTestCase {
    private func bundle(_ language: String) throws -> Bundle {
        let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"), language)
        return try XCTUnwrap(Bundle(path: path))
    }

    /// The banner text was a ternary of literals, which SwiftUI shows verbatim:
    /// every language saw English.
    func testTheBannerTextFollowsTheLanguage() throws {
        let spanish = try bundle("es")
        XCTAssertEqual(ReminderBanner.statusText(minutes: 5, channelName: "Cine", bundle: spanish), "Empieza en 5 min en Cine")
        XCTAssertEqual(ReminderBanner.statusText(minutes: 0, channelName: "Cine", bundle: spanish), "En emisión ahora en Cine")
    }
}

final class EpisodeNumberLabelTests: XCTestCase {
    /// A missing number used to be shown as S1 / E0.
    func testMissingNumbersAreLeftOut() {
        XCTAssertEqual(EpisodeNumberLabel.text(season: 2, episode: 5), "S2:E5")
        XCTAssertEqual(EpisodeNumberLabel.text(season: 0, episode: 1), "S0:E1")
        XCTAssertEqual(EpisodeNumberLabel.text(season: nil, episode: 5), "E5")
        XCTAssertNil(EpisodeNumberLabel.text(season: 2, episode: nil))
        XCTAssertNil(EpisodeNumberLabel.text(season: nil, episode: nil))
    }
}
