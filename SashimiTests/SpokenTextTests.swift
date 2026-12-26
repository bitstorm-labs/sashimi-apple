import SwiftUI
import UIKit
import XCTest
#if os(tvOS)
@testable import Sashimi
#else
@testable import SashimiMobile
#endif

/// What VoiceOver says for a card (#943).
@MainActor
final class SpokenTextTests: XCTestCase {
    private func item(_ json: String) throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data(json.utf8))
    }

    func testAPosterSaysItsNameFirstThenItsBadges() throws {
        let film = try item(#"""
        {"Id":"m1","Name":"Heat","Type":"Movie","ProductionYear":2026,"RunTimeTicks":1000,
         "UserData":{"PlaybackPositionTicks":500,"Played":true,"IsFavorite":true}}
        """#)
        XCTAssertEqual(
            SpokenText.poster(film, title: "Heat", isPlayed: true, newCount: 3, isNew: true, quality: "4K", rating: 8.24),
            "Heat, Movie, from 2026, NEW, 3 new, 50% watched, watched, favorite, 4K, TMDB rating 8.2"
        )
        XCTAssertEqual(SpokenText.poster(film, title: "Heat", isPlayed: false, newCount: 0), "Heat, Movie, from 2026, 50% watched, favorite")
    }

    func testAnEpisodeIsSaidInWords() throws {
        let episode = try item(#"""
        {"Id":"e1","Name":"Rain","Type":"Episode","SeriesName":"Weather","ParentIndexNumber":2,"IndexNumber":4,
         "RunTimeTicks":60000000000,"UserData":{"PlaybackPositionTicks":21000000000,"Played":false}}
        """#)
        XCTAssertEqual(SpokenText.continueWatching(episode, title: "Weather", isYouTube: false),
                       "Weather, Season 2, Episode 4, Rain, 1 hour, 5 minutes left, 35% watched")
        XCTAssertEqual(SpokenText.continueWatching(episode, title: "Weather", isYouTube: true),
                       "Weather, Rain, YouTube, 1 hour, 5 minutes left, 35% watched")
        XCTAssertEqual(SpokenText.episode(try item(#"{"Id":"e2","Name":"Special","Type":"Episode"}"#)), "Special",
                       "no number, no invented one")
    }

    func testATitleOnAPersonsPage() throws {
        let show = try item(#"{"Id":"s1","Name":"Harbour","Type":"Series","ProductionYear":2024,"OfficialRating":"TV-14"}"#)
        XCTAssertEqual(SpokenText.filmography(show, rating: 7.8, quality: nil, servers: ["Den", "Attic"]),
                       "Harbour, 2024, Show, TV-14, TMDB rating 7.8, Den, Attic")
    }

    func testAnEpisodeCardSaysWhatItsMarksShow() throws {
        let episode = try item(#"{"Id":"e","Name":"Rain","Type":"Episode","IndexNumber":4,"PremiereDate":"2024-11-08T00:00:00.0000000Z","UserData":{"Played":true}}"#)
        XCTAssertEqual(
            SpokenText.episodeCard(episode, isYouTube: false, isCurrent: true, showsDate: true, isDownloaded: true, isWaitingToSync: true),
            "Episode 4, Rain, November 8, 2024, watched, Downloaded, Progress will sync when online, current episode"
        )
        XCTAssertEqual(SpokenText.episodeCard(episode, isYouTube: true, isCurrent: false), "Rain, watched")
    }

    func testATitleOnSeveralServersSaysSo() {
        XCTAssertEqual(ServerAvailabilityBadge.spoken(for: 2), "Available on 2 servers")
        XCTAssertEqual(ServerAvailabilityBadge.spoken(for: 1), "")
    }

    func testAddSaysWhichTitle() {
        XCTAssertEqual(WatchlistV2Text.spokenAdd("Heat", isAdded: false), "Add, Heat")
        XCTAssertEqual(WatchlistV2Text.spokenAdd("Heat", isAdded: true), "Added, Heat")
    }

    func testTimeLeft() {
        XCTAssertEqual(SpokenText.timeLeft(600_000_000), "1 minute left")
        XCTAssertEqual(SpokenText.timeLeft(300_000_000), "less than a minute left")
        XCTAssertNil(SpokenText.timeLeft(0))
        XCTAssertNil(SpokenText.timeLeft(-600_000_000))
    }

    func testMessagesStayLongerWithVoiceOver() {
        XCTAssertEqual(Announcement.visibleFor(.seconds(5), voiceOver: false), .seconds(5))
        XCTAssertEqual(Announcement.visibleFor(.seconds(5), voiceOver: true), .seconds(15))
        XCTAssertEqual(Announcement.visibleFor(.seconds(20), voiceOver: true), .seconds(20))
    }

    func testWhiteTextOnABadgeIsReadable() {
        for (name, color) in [("3 new", BadgeColors.newCount), ("NEW", BadgeColors.new), ("4K", BadgeColors.fourK(for: .jellyfin))] {
            let ratio = 1.05 / (Self.luminance(color) + 0.05)
            XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(name): \(ratio)")
        }
    }

    private static func luminance(_ color: Color) -> Double {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        func linear(_ channel: CGFloat) -> Double {
            channel <= 0.03928 ? Double(channel) / 12.92 : pow((Double(channel) + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
}
