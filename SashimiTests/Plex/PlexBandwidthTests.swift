import XCTest
@testable import Sashimi

/// Plex's Auto bandwidth probe: a timed ranged read of a real library file,
/// since Plex has no BitrateTest route.
@MainActor
final class PlexBandwidthTests: XCTestCase {
    private let suite = "PlexBandwidthTests-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite) ?? .standard
    private let base = "https://plex.example:32400"
    private let token = "server-token"
    private let partKey = "/library/parts/80171/1700000000/file.mkv"

    override func setUp() {
        super.setUp()
        JellyfinRouteStub.reset()
        PlexHTTP.testURLProtocolClasses = [JellyfinRouteStub.self]
    }

    override func tearDown() {
        PlexHTTP.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func makeClient(store: BandwidthMeasurementStore) throws -> PlexClient {
        PlexClient(
            serverID: "server-1", baseURL: try XCTUnwrap(URL(string: base)), token: token,
            accountUUID: "account-uuid", machineIdentifier: "machine-1", defaults: defaults, bandwidthStore: store
        )
    }

    private func route(_ key: String, fixture: String) throws {
        JellyfinRouteStub.routes[key] = (200, try XCTUnwrap(String(bytes: PlexFixture.load(fixture), encoding: .utf8)))
    }

    private func items(_ json: String) throws -> [PlexMetadata] {
        let container = try JSONDecoder().decode(PlexResponse<PlexMediaContainer>.self, from: Data(json.utf8))
        return container.mediaContainer.metadata ?? []
    }

    // MARK: - Pure parts

    func testProbeListsMovieSectionsAndShowSectionsEpisodes() throws {
        let sections = try JSONDecoder().decode(
            PlexResponse<PlexMediaContainer>.self, from: PlexFixture.load("sections")
        ).mediaContainer.directories ?? []
        let listings = PlexClient.probeListings(sections: sections)
        XCTAssertEqual(listings.map(\.path), ["/library/sections/1/all", "/library/sections/2/all", "/library/sections/5/all"])
        XCTAssertEqual(listings.map(\.type), ["1", "4", "4"], "movies, then episodes (type 4), never whole shows")
    }

    func testProbePartIsTheFirstFileBigEnoughToTime() throws {
        let listing = try items("""
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"1","Media":[{"Part":[{"id":1,"key":"/library/parts/1/0/file.mkv","size":900000}]}]},
          {"ratingKey":"2","Media":[{"Part":[{"id":2,"size":40000000}]}]},
          {"ratingKey":"3","Media":[{"Part":[{"id":3,"key":"/library/parts/3/0/file.mkv","size":"16000000"}]}]},
          {"ratingKey":"4","Media":[{"Part":[{"id":4,"key":"/library/parts/4/0/file.mkv","size":90000000}]}]}
        ]}}
        """)
        // Too small, then no key, then exactly the minimum (sizes may come as strings).
        XCTAssertEqual(
            PlexClient.probePart(in: listing), PlexClient.ProbePart(key: "/library/parts/3/0/file.mkv", size: 16_000_000)
        )
        XCTAssertNil(PlexClient.probePart(in: Array(listing.prefix(2))))
        XCTAssertNil(PlexClient.probePart(in: []))
    }

    func testRangeAsksForTheJellyfinProbesUpperBound() {
        XCTAssertEqual(PlexClient.probeRange(partSize: 21_000_000_000), "bytes=0-49999999")
        XCTAssertEqual(PlexClient.probeRange(partSize: 20_000_000), "bytes=0-19999999", "all of a smaller file")
    }

    // MARK: - The read

    func testProbeTimesARangedReadOfALibraryFile() async throws {
        try route("GET /library/sections", fixture: "sections")
        try route("GET /library/sections/1/all", fixture: "section-movies-all")
        JellyfinRouteStub.routes["GET \(partKey)"] = (206, String(repeating: "0", count: 2_000_000))
        let store = BandwidthMeasurementStore(defaults: defaults)
        let client = try makeClient(store: store)

        await client.startBandwidthMeasurement()
        await client.waitForAnyBandwidthMeasurement(upTo: .seconds(10))

        let listing = try XCTUnwrap(JellyfinRouteStub.requests("GET", "/library/sections/1/all").first)
        XCTAssertEqual(listing.query["type"], "1")
        XCTAssertEqual(listing.headers["X-Plex-Container-Start"], "0")
        XCTAssertEqual(listing.headers["X-Plex-Container-Size"], "20")
        let read = try XCTUnwrap(JellyfinRouteStub.requests("GET", partKey).first)
        XCTAssertEqual(read.headers["Range"], "bytes=0-49999999")
        XCTAssertEqual(read.headers["X-Plex-Token"], token)
        XCTAssertFalse(read.url.contains("X-Plex-Token"), "the token stays out of the URL")
        // Reading a file is not playing it: no decision, timeline or scrobble.
        XCTAssertTrue(JellyfinRouteStub.recorded.allSatisfy { !$0.path.contains("transcode") && !$0.path.hasPrefix("/:/") })

        let status = await client.bandwidthStatus
        XCTAssertNotNil(status.measuredBitrate, "the timed read is the measurement")
        XCTAssertEqual(status.capSource, "measured")
    }

    func testAServerWithNoFileToReadStaysUnmeasured() async throws {
        try route("GET /library/sections", fixture: "sections")
        let store = BandwidthMeasurementStore(defaults: defaults)
        let client = try makeClient(store: store)
        await client.startBandwidthMeasurement()
        // The first attempt fails; the round then waits to retry.
        try await Task.sleep(for: .milliseconds(500))
        store.cancelAllProbes()
        let status = await client.bandwidthStatus
        XCTAssertNil(status.measuredBitrate)
        XCTAssertTrue(JellyfinRouteStub.recorded.allSatisfy { !$0.path.hasPrefix("/library/parts/") })
    }

    func testNeverProbedStartsOneProbeOnly() async throws {
        let store = BandwidthMeasurementStore(defaults: defaults)
        let client = try makeClient(store: store)
        await client.startBandwidthMeasurementIfDue()
        let first = store.probe(for: URL(string: base))
        XCTAssertNotNil(first)
        await client.startBandwidthMeasurementIfDue()
        XCTAssertTrue(store.probe(for: URL(string: base)) == first, "a round that already ran is not repeated")
        store.cancelAllProbes()
    }
}
