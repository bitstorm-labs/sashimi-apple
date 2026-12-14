import XCTest
@testable import Sashimi

/// The Plex DTOs decode the recorded fixtures, ignore keys they don't know,
/// and carry what the translator needs (markers, streams, servers).
final class PlexModelsDecodingTests: XCTestCase {
    private let decoder = JSONDecoder()

    private func metadata(_ fixture: String) throws -> PlexMetadata {
        let response = try decoder.decode(PlexResponse<PlexMediaContainer>.self, from: PlexFixture.load(fixture))
        return try XCTUnwrap(response.mediaContainer.metadata?.first)
    }

    func testResourcesDecodeOwnedAndSharedServers() throws {
        let resources = try decoder.decode([PlexResource].self, from: PlexFixture.load("resources"))
        let servers = resources.filter { $0.provides?.split(separator: ",").contains("server") == true }
        XCTAssertEqual(servers.count, 2)
        let owned = try XCTUnwrap(servers.first { $0.owned == true })
        let shared = try XCTUnwrap(servers.first { $0.owned == false })
        XCTAssertNil(owned.sourceTitle)
        XCTAssertEqual(shared.sourceTitle, "friend")
        XCTAssertEqual(owned.name, "Home")
        XCTAssertEqual(owned.accessToken, "REDACTED")
        for server in [owned, shared] {
            let connections = try XCTUnwrap(server.connections)
            XCTAssertTrue(connections.contains { $0.local == true && $0.relay == false }, "local")
            XCTAssertTrue(connections.contains { $0.local == false && $0.relay == false && $0.connectionProtocol == "https" },
                          "remote https")
            XCTAssertTrue(connections.contains { $0.relay == true }, "relay")
            XCTAssertTrue(connections.allSatisfy { $0.uri?.host?.hasSuffix("plex.example") == true })
        }
    }

    func testMovieMetadataDecodesMarkersAndStreams() throws {
        let movie = try metadata("metadata-movie")
        XCTAssertEqual(movie.type, "movie")
        XCTAssertNotNil(movie.ratingKey)
        XCTAssertEqual(movie.markers?.compactMap(\.type), ["intro", "credits"])
        let part = try XCTUnwrap(movie.media?.first?.parts?.first)
        XCTAssertNotNil(part.id)
        let streams = try XCTUnwrap(part.streams)
        XCTAssertGreaterThanOrEqual(streams.count, 6)
        XCTAssertGreaterThanOrEqual(streams.filter { $0.streamType == 2 }.count, 2)
        let subtitles = streams.filter { $0.streamType == 3 }
        XCTAssertTrue(subtitles.contains { $0.codec == "srt" && $0.key != nil }, "external SRT")
        XCTAssertTrue(subtitles.contains { $0.codec == "srt" && $0.key == nil }, "embedded SRT")
        XCTAssertTrue(subtitles.contains { $0.codec == "pgs" }, "PGS")
        let video = try XCTUnwrap(streams.first { $0.streamType == 1 })
        XCTAssertEqual(video.colorTrc, "smpte2084")
        XCTAssertNil(video.doviPresent)
        XCTAssertFalse(movie.guids?.isEmpty ?? true)
        XCTAssertFalse(movie.roles?.isEmpty ?? true)
    }

    func testEpisodeDecodesDolbyVisionProfile8() throws {
        let episode = try metadata("metadata-episode-dv")
        XCTAssertEqual(episode.type, "episode")
        XCTAssertNotNil(episode.grandparentRatingKey)
        XCTAssertNotNil(episode.parentRatingKey)
        let video = try XCTUnwrap(episode.media?.first?.parts?.first?.streams?.first { $0.streamType == 1 })
        XCTAssertEqual(video.doviPresent, true)
        XCTAssertEqual(video.doviProfile, 8)
        XCTAssertEqual(video.doviBLCompatID, 1)
    }

    func testDecodingIgnoresUnknownKeys() throws {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: PlexFixture.load("metadata-movie")) as? [String: Any])
        var container = try XCTUnwrap(json["MediaContainer"] as? [String: Any])
        var items = try XCTUnwrap(container["Metadata"] as? [[String: Any]])
        items[0]["newKey"] = 1
        container["Metadata"] = items
        container["newKey"] = ["nested": true]
        json["MediaContainer"] = container
        let data = try JSONSerialization.data(withJSONObject: json)
        let response = try decoder.decode(PlexResponse<PlexMediaContainer>.self, from: data)
        XCTAssertEqual(response.mediaContainer.metadata?.first?.type, "movie")
    }

    /// Plex sends some ids as numbers in one endpoint and strings in another
    /// (both appear in the recorded hubs); a wrongly typed field is nil, not a
    /// failed response.
    func testIdsDecodeFromNumbersOrStringsAndBadTypesBecomeNil() throws {
        let json = Data("""
        {"MediaContainer": {"size": "1", "Metadata": [
          {"ratingKey": 12, "grandparentRatingKey": "7", "librarySectionID": "3", "year": "1999",
           "rating": 8, "title": ["not", "a", "string"],
           "Media": [{"Part": [{"id": "5", "Stream": [{"id": 9, "default": 1, "forced": "0"}]}]}]}
        ]}}
        """.utf8)
        let container = try decoder.decode(PlexResponse<PlexMediaContainer>.self, from: json).mediaContainer
        XCTAssertEqual(container.size, 1)
        let item = try XCTUnwrap(container.metadata?.first)
        XCTAssertEqual(item.ratingKey, "12")
        XCTAssertEqual(item.grandparentRatingKey, "7")
        XCTAssertEqual(item.librarySectionID, 3)
        XCTAssertEqual(item.year, 1999)
        XCTAssertEqual(item.rating, 8)
        XCTAssertNil(item.title)
        let part = try XCTUnwrap(item.media?.first?.parts?.first)
        XCTAssertEqual(part.id, 5)
        XCTAssertEqual(part.streams?.first?.isDefault, true)
        XCTAssertEqual(part.streams?.first?.forced, false)
    }

    func testEveryFixtureDecodes() throws {
        let containers = ["sections", "section-movies-all", "metadata-movie", "metadata-episode-dv", "metadata-show",
                          "children-seasons", "children-episodes", "ondeck", "hub-continue-watching",
                          "recently-added", "hubs-search", "extras", "identity"]
        for name in containers {
            XCTAssertNoThrow(try decoder.decode(PlexResponse<PlexMediaContainer>.self, from: PlexFixture.load(name)),
                             name)
        }
        let sections = try decoder.decode(PlexResponse<PlexMediaContainer>.self, from: PlexFixture.load("sections"))
        XCTAssertEqual(sections.mediaContainer.directories?.compactMap(\.type).contains("movie"), true)
        let search = try decoder.decode(PlexResponse<PlexMediaContainer>.self, from: PlexFixture.load("hubs-search"))
        XCTAssertTrue(search.mediaContainer.hubs?.contains { $0.hubIdentifier == "movie" } == true)
        let identity = try decoder.decode(PlexResponse<PlexMediaContainer>.self, from: PlexFixture.load("identity"))
        XCTAssertNotNil(identity.mediaContainer.machineIdentifier)
        let user = try decoder.decode(PlexUser.self, from: PlexFixture.load("user"))
        XCTAssertEqual(user.username, "owner")
        XCTAssertNotNil(user.uuid)
    }

    func testDecisionsDecode() throws {
        let direct = try decoder.decode(PlexResponse<PlexDecision>.self, from: PlexFixture.load("decision-directplay"))
        XCTAssertEqual(direct.mediaContainer.generalDecisionCode, 1000)
        XCTAssertEqual(direct.mediaContainer.metadata?.first?.media?.first?.parts?.first?.decision, "directplay")
        let transcode = try decoder.decode(PlexResponse<PlexDecision>.self, from: PlexFixture.load("decision-transcode"))
        XCTAssertEqual(transcode.mediaContainer.metadata?.first?.media?.first?.parts?.first?.decision, "transcode")
        let refused = try decoder.decode(PlexResponse<PlexDecision>.self,
                                         from: PlexFixture.load("decision-remote-refused"))
        XCTAssertEqual(refused.mediaContainer.generalDecisionCode, 2000)
        XCTAssertFalse(refused.mediaContainer.generalDecisionText?.isEmpty ?? true)
    }
}
