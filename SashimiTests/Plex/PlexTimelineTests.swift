import XCTest
@testable import Sashimi

/// Chapters and scrubbing pictures of a Plex title (#1213). The JSON is what
/// Plex 1.43 answered for two made-up videos, one with chapters and pictures
/// and one with neither.
@MainActor
final class PlexTimelineTests: XCTestCase {
    private let base = "https://plex.example:32400"
    private let suite = "PlexTimelineTests-\(UUID().uuidString)"

    private static let withBoth = #"""
    {"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"1","type":"movie","title":"Lighthouse","duration":180023,
     "chapterSource":"media","Chapter":[
      {"id":4,"filter":"thumb=4","tag":"Harbour","index":1,"startTimeOffset":0,"endTimeOffset":40500},
      {"id":5,"filter":"thumb=5","tag":"A Light in the Fog","index":2,"startTimeOffset":40500,"endTimeOffset":100000},
      {"id":6,"filter":"thumb=6","index":3,"startTimeOffset":100000,"endTimeOffset":180000}],
     "Media":[{"id":1,"duration":180023,"width":1280,"height":536,"container":"mkv","Part":[
      {"id":7,"key":"/library/parts/7/1798219657/file.mkv","duration":180023,"container":"mkv","indexes":"sd"}]}]}]}}
    """#
    private static let withNeither = #"""
    {"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"2","type":"movie","title":"Plain","duration":180023,
     "Media":[{"id":2,"duration":180023,"width":1280,"height":536,"container":"mkv","Part":[
      {"id":8,"key":"/library/parts/8/1798219660/file.mkv","duration":180023,"container":"mkv"}]}]}]}}
    """#

    override func setUp() {
        super.setUp()
        JellyfinRouteStub.reset()
        PlexHTTP.testURLProtocolClasses = [JellyfinRouteStub.self]
        JellyfinRouteStub.routes["GET /library/metadata/1"] = (200, Self.withBoth)
        JellyfinRouteStub.routes["GET /library/metadata/2"] = (200, Self.withNeither)
    }

    override func tearDown() {
        PlexHTTP.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
        UserDefaults().removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func makeClient() throws -> PlexClient {
        PlexClient(
            serverID: "server-1", baseURL: try XCTUnwrap(URL(string: base)), token: "server-token",
            accountUUID: "account", machineIdentifier: "machine", defaults: try XCTUnwrap(UserDefaults(suiteName: suite))
        )
    }

    // MARK: Chapters

    /// Plex leaves them out unless it is asked for them.
    func testChaptersAreAskedForAndRead() async throws {
        let item = try await makeClient().getItem(itemId: "1")
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/library/metadata/1").first?.query["includeChapters"], "1")
        XCTAssertEqual(item.playerChapters, [
            EngineChapter(title: "Harbour", startSeconds: 0),
            EngineChapter(title: "A Light in the Fog", startSeconds: 40.5),
            EngineChapter(title: nil, startSeconds: 100)
        ])
    }

    // MARK: Pictures

    /// One every ten seconds, in the video's shape, under the part's id.
    func testAPartWithPicturesOffersThem() async throws {
        let item = try await makeClient().getItem(itemId: "1")
        let info = try XCTUnwrap(TrickplayChoice.info(for: item, mediaSourceId: "7"))
        XCTAssertEqual(info, TrickplayInfo(
            width: 320, height: 134, tileWidth: 1, tileHeight: 1, thumbnailCount: 19, interval: 10_000
        ))
        XCTAssertEqual(TrickplayTile.locate(seconds: 0, info: info)?.sheetIndex, 0)
        XCTAssertEqual(TrickplayTile.locate(seconds: 95, info: info)?.sheetIndex, 9)
        XCTAssertEqual(TrickplayTile.locate(seconds: 180.023, info: info)?.sheetIndex, 18, "to the very end")
    }

    func testATitleWithNeitherOffersNothing() async throws {
        let item = try await makeClient().getItem(itemId: "2")
        XCTAssertNil(item.chapters)
        XCTAssertNil(item.trickplay)
    }

    /// The moment in milliseconds; the token in the header, never the address.
    func testAPictureIsAskedForByItsMoment() async throws {
        let answer = try await makeClient().trickplayTileRequest(itemId: "1", mediaSourceId: "7", width: 320, sheetIndex: 9)
        let request = try XCTUnwrap(answer)
        XCTAssertEqual(request.url?.absoluteString, base + "/library/parts/7/indexes/sd/90000")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "server-token")
    }

    func testNoPictureWithoutAPart() async throws {
        let answer = try await makeClient().trickplayTileRequest(itemId: "1", mediaSourceId: "../x", width: 320, sheetIndex: 0)
        XCTAssertNil(answer)
    }
}
