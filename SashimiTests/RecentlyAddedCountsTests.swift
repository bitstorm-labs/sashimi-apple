import XCTest
@testable import Sashimi

/// The "N new" badges of a Recently Added TV row (#994): one request for
/// every series in the row on a Jellyfin server, not one per series, now
/// that the row reloads with Home.
@MainActor
final class RecentlyAddedCountsTests: XCTestCase {
    private let user = "me"

    override func setUp() {
        super.setUp()
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
    }

    override func tearDown() {
        JellyfinClient.testURLProtocolClasses = []
        super.tearDown()
    }

    private func series(_ id: String, unplayed: Int) -> String {
        "{\"Id\":\"\(id)\",\"Name\":\"\(id)\",\"Type\":\"Series\",\"UserData\":{\"UnplayedItemCount\":\(unplayed)}}"
    }

    private func decode(_ json: String) throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data(json.utf8))
    }

    func testOneRequestForEverySeriesInTheRow() async throws {
        let rowItems = [
            try decode(#"{"Id":"e1","Name":"Pilot","Type":"Episode","SeriesId":"s1"}"#),
            try decode(#"{"Id":"s2","Name":"Show 2","Type":"Series"}"#),
            try decode(#"{"Id":"e3","Name":"Finale","Type":"Episode","SeriesId":"s3"}"#)
        ]
        let all = [series("s1", unplayed: 2), series("s2", unplayed: 0), series("s3", unplayed: 5)]
        JellyfinRouteStub.routes["GET /Users/\(user)/Items"] = (200, "{\"Items\":[\(all.joined(separator: ","))],\"TotalRecordCount\":3}")
        // Served too, so the per-series path would still get the counts right:
        // only the request count tells the two apart.
        JellyfinRouteStub.routes["GET /Users/\(user)/Items/s1"] = (200, all[0])
        JellyfinRouteStub.routes["GET /Users/\(user)/Items/s2"] = (200, all[1])
        JellyfinRouteStub.routes["GET /Users/\(user)/Items/s3"] = (200, all[2])
        let client = JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://stub.local")), accessToken: "token", userId: user)

        let counts = await RecentlyAddedCounts.unplayedCounts(for: rowItems, client: client)

        XCTAssertEqual(counts, ["s1": 2, "s3": 5])
        let requests = JellyfinRouteStub.recorded.filter { $0.method == "GET" && $0.path.hasPrefix("/Users/\(user)/Items") }
        XCTAssertEqual(requests.count, 1, "one batched request, not one per series")
        XCTAssertEqual(Set(requests.first?.query["Ids"]?.split(separator: ",").map(String.init) ?? []), ["s1", "s2", "s3"])
    }

    /// Other servers (Plex) have no batch call: one per series, as before.
    func testAServerWithoutABatchCallStillGetsTheCounts() async throws {
        let fake = FakeMediaServerClient()
        let show = try decode(#"{"Id":"s1","Name":"Show","Type":"Series","UserData":{"UnplayedItemCount":3}}"#)
        await fake.configure { $0.items = ["s1": show] }
        let episode = try decode(#"{"Id":"e1","Name":"Pilot","Type":"Episode","SeriesId":"s1"}"#)

        let counts = await RecentlyAddedCounts.unplayedCounts(for: [episode], client: fake)

        XCTAssertEqual(counts, ["s1": 3])
    }
}
