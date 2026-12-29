import XCTest
@testable import Sashimi

/// Model-level fixes from the services audit (#1004).
@MainActor
final class ServiceModelFixesTests: XCTestCase {
    private func item(_ json: String) throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data(json.utf8))
    }

    // MARK: ItemType

    func testServerTypesThatCannotPlayAreNotPlayable() throws {
        for raw in ["Playlist", "MusicAlbum", "Person", "Genre"] {
            let type = try JSONDecoder().decode(ItemType.self, from: Data("\"\(raw)\"".utf8))
            XCTAssertNotEqual(type, .unknown, raw)
            XCTAssertFalse(type.isPlayableMediaType, "\(raw) must not reach PlaybackInfo (a 500)")
            XCTAssertEqual(type.rawValue, raw, "re-encodes as the server's name, not \"unknown\"")
        }
    }

    func testTypesWithMediaSourcesOfTheirOwnStayPlayable() throws {
        for raw in ["Audio", "Trailer", "TvChannel", "SomethingNew"] {
            let type = try JSONDecoder().decode(ItemType.self, from: Data("\"\(raw)\"".utf8))
            XCTAssertTrue(type.isPlayableMediaType, raw)
        }
    }

    func testAPlaylistIsRefusedBeforePlaybackInfo() async throws {
        let client = JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://stub.local")), accessToken: "t", userId: "u")
        do {
            _ = try await client.getPlaybackInfo(itemId: "p1", itemType: .playlist, engine: .avFoundation)
            XCTFail("a Playlist must be refused locally")
        } catch JellyfinError.nonPlayableItem(let type) {
            XCTAssertEqual(type, .playlist)
        }
    }

    // MARK: BaseItemDto equality

    func testItemsDifferWhenTheirWatchStateDoes() throws {
        let unwatched = try item(#"{"Id":"a","Name":"A","Type":"Movie","UserData":{"Played":false,"PlaybackPositionTicks":0}}"#)
        let watched = try item(#"{"Id":"a","Name":"A","Type":"Movie","UserData":{"Played":true,"PlaybackPositionTicks":0}}"#)
        let halfway = try item(#"{"Id":"a","Name":"A","Type":"Movie","UserData":{"Played":false,"PlaybackPositionTicks":500}}"#)
        let same = try item(#"{"Id":"a","Name":"A","Type":"Movie","UserData":{"Played":false,"PlaybackPositionTicks":0}}"#)

        XCTAssertNotEqual(unwatched, watched)
        XCTAssertNotEqual(unwatched, halfway)
        XCTAssertEqual(unwatched, same)
        XCTAssertEqual(unwatched.hashValue, watched.hashValue, "hashing stays on the id")
    }

    func testDifferentIdsAreNeverEqual() throws {
        XCTAssertNotEqual(try item(#"{"Id":"a","Name":"A","Type":"Movie"}"#), try item(#"{"Id":"b","Name":"A","Type":"Movie"}"#))
    }

    func testAHeroSlideNoticesTheItemBeingWatched() throws {
        let before = HeroSlide.library(try item(#"{"Id":"a","Name":"A","Type":"Movie","UserData":{"Played":false}}"#))
        let after = HeroSlide.library(try item(#"{"Id":"a","Name":"A","Type":"Movie","UserData":{"Played":true}}"#))
        XCTAssertNotEqual(before, after)
    }

    // MARK: Title key

    func testTitlesOfOnlySymbolsKeepDistinctKeys() throws {
        let first = try item(#"{"Id":"a","Name":"!!!","Type":"Movie"}"#)
        let second = try item(#"{"Id":"b","Name":"???","Type":"Movie"}"#)
        XCTAssertNotEqual(ServerMediaResultGrouping.titleKey(for: first), ServerMediaResultGrouping.titleKey(for: second))
    }

    func testOrdinaryTitleKeysStillIgnorePunctuationAndCase() throws {
        let first = try item(#"{"Id":"a","Name":"Amélie!","Type":"Movie","ProductionYear":2001}"#)
        let second = try item(#"{"Id":"b","Name":"amelie","Type":"Movie","ProductionYear":2001}"#)
        XCTAssertEqual(ServerMediaResultGrouping.titleKey(for: first), ServerMediaResultGrouping.titleKey(for: second))
    }

    // MARK: Seerr dates

    func testSeerrDatesParseEveryShapeRepeatedly() throws {
        for _ in 0..<3 {
            XCTAssertEqual(SeerrDates.parse("2026-11-06T12:00:00.500Z")?.timeIntervalSince1970 ?? 0, 1_793_966_400.5, accuracy: 0.001)
            XCTAssertEqual(try XCTUnwrap(SeerrDates.parse("2026-11-06T12:00:00Z")).timeIntervalSince1970, 1_793_966_400, accuracy: 0.001)
            XCTAssertEqual(try XCTUnwrap(SeerrDates.parse("2026-11-06")).timeIntervalSince1970, 1_793_923_200, accuracy: 0.001)
        }
        XCTAssertNil(SeerrDates.parse("soon"))
    }
}
