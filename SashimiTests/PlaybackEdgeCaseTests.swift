import XCTest
@testable import Sashimi

/// #998: playback edge cases outside the player view model — subtitle loads
/// that are overtaken, commentary tracks, the Plex bandwidth probe on small
/// libraries, a hero trailer that fails to load, and Next Up's special swaps.
///
/// Driven through API that existed before the fix, so the file compiles
/// against the old code and each test fails there on its assertion.
@MainActor
final class PlaybackEdgeCaseTests: XCTestCase {
    private let suite = "PlaybackEdgeCaseTests-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite) ?? .standard

    override func setUp() {
        super.setUp()
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        PlexHTTP.testURLProtocolClasses = [JellyfinRouteStub.self]
    }

    override func tearDown() {
        JellyfinClient.testURLProtocolClasses = []
        PlexHTTP.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    // MARK: - Subtitles

    /// A slow load for the previous track, answering after the newer pick
    /// has loaded, must not replace the newer track's cues.
    func testAnOvertakenSubtitleLoadLeavesTheNewerCues() async throws {
        JellyfinRouteStub.routes["GET /old.vtt"] = (200, vtt("Old track"))
        JellyfinRouteStub.delays["GET /old.vtt"] = 0.5
        JellyfinRouteStub.routes["GET /new.vtt"] = (200, vtt("New track"))
        let manager = SubtitleManager()
        let session = stubbedSession()
        manager.urlSession = { session }

        let oldRequest = try request("/old.vtt")
        let old = Task { await manager.loadSubtitles(request: oldRequest, itemId: "i", subtitleIndex: 1) }
        try await waitForRequest("/old.vtt")
        let loadedNew = await manager.loadSubtitles(request: try request("/new.vtt"), itemId: "i", subtitleIndex: 2)
        _ = await old.value

        XCTAssertTrue(loadedNew)
        XCTAssertEqual(manager.cues.map(\.text), ["New track"])
        XCTAssertFalse(manager.isLoading)
    }

    /// Clearing (the player torn down or rebuilt) while a load is in flight:
    /// the load's cues must not come back afterwards.
    func testClearingDuringALoadKeepsTheCuesClear() async throws {
        JellyfinRouteStub.routes["GET /slow.vtt"] = (200, vtt("Stale"))
        JellyfinRouteStub.delays["GET /slow.vtt"] = 0.3
        let manager = SubtitleManager()
        let session = stubbedSession()
        manager.urlSession = { session }

        let slowRequest = try request("/slow.vtt")
        let load = Task { await manager.loadSubtitles(request: slowRequest, itemId: "i", subtitleIndex: 1) }
        try await waitForRequest("/slow.vtt")
        manager.clear()
        _ = await load.value

        XCTAssertTrue(manager.cues.isEmpty)
        XCTAssertFalse(manager.isLoading)
    }

    // MARK: - Commentary

    /// A file listing its commentary first, with no default flag on the main
    /// mix, starts on the main mix; commentary is still taken when it is the
    /// only stream in the language.
    func testTheLanguagePreferenceSkipsCommentary() throws {
        let streams = try JSONDecoder().decode([MediaStream].self, from: Data("""
            [{"Type":"Audio","Index":1,"Language":"eng","Title":"Director's Commentary"},
             {"Type":"Audio","Index":2,"Language":"eng","Title":"English 5.1"},
             {"Type":"Audio","Index":3,"Language":"fra","DisplayTitle":"French - Descriptive Audio"}]
            """.utf8))
        XCTAssertEqual(PlaybackSelection.audioStreamIndex(in: streams, session: nil, preferredLanguage: "en"), 2)
        XCTAssertEqual(PlaybackSelection.audioStreamIndex(in: streams, session: nil, preferredLanguage: "fr"), 3)
    }

    // MARK: - Plex bandwidth probe

    /// A library with no file of 16 MB still gets a measurement: the probe
    /// reads the largest file it found rather than nothing at all.
    func testAPlexLibraryOfSmallFilesIsStillMeasured() async throws {
        JellyfinRouteStub.routes["GET /library/sections"] = (200, try XCTUnwrap(
            String(bytes: PlexFixture.load("sections"), encoding: .utf8)
        ))
        let small = "/library/parts/9/1/clip.mkv"
        JellyfinRouteStub.routes["GET /library/sections/1/all"] = (200, """
            {"MediaContainer":{"Metadata":[
              {"ratingKey":"9","Media":[{"Part":[{"id":9,"key":"\(small)","size":5000000}]}]}
            ]}}
            """)
        JellyfinRouteStub.routes["GET \(small)"] = (206, String(repeating: "0", count: 2_000_000))
        let store = BandwidthMeasurementStore(defaults: defaults)
        let client = PlexClient(
            serverID: "server-1", baseURL: try XCTUnwrap(URL(string: "https://plex-small.example:32400")), token: "t",
            accountUUID: "account", machineIdentifier: "machine", defaults: defaults, bandwidthStore: store
        )

        await client.startBandwidthMeasurement()
        await client.waitForAnyBandwidthMeasurement(upTo: .seconds(10))
        store.cancelAllProbes()

        XCTAssertFalse(JellyfinRouteStub.requests("GET", small).isEmpty, "no file was read, so Auto stayed unmeasured")
    }

    // MARK: - Hero trailer

    /// A trailer whose item fails to load fires neither end notification: it
    /// must still let go of its player and end its server session.
    func testAHeroTrailerThatFailsToLoadIsReleased() async throws {
        var stopped: [String] = []
        let controller = HeroTrailerController(timings: HeroTrailerTimings(startDelay: 0, crossFade: 0))
        controller.resolver = { _ in HeroTrailerSource(id: "t1", seconds: 120) }
        controller.streamBuilder = { _ in
            HeroTrailerStream(url: URL(fileURLWithPath: "/nonexistent/sashimi-998-trailer.mp4"), playSessionId: "ps-998")
        }
        controller.encodingStopper = { stopped.append($0) }
        controller.themeIsPlaying = { false }
        controller.themeIsEnding = { false }
        controller.isEligible = { _ in true }
        let movie = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"m998","Name":"M","Type":"Movie"}"#.utf8))

        controller.screenAppeared(owner: UUID(), item: movie, serverID: nil)
        await controller.waitForStartForTest()
        XCTAssertNotNil(controller.player)

        let deadline = ContinuousClock.now + .seconds(5)
        while controller.player != nil || stopped.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(controller.player, "a failed trailer kept its player")
        XCTAssertEqual(stopped, ["ps-998"], "a failed trailer kept its server session")
    }

    // MARK: - Next Up

    /// Never-started shows each have their special swapped for the first
    /// regular episode. The swaps run side by side, not one after another.
    func testNextUpSwapsSpecialsSideBySide() async throws {
        let series = ["s1", "s2", "s3", "s4"]
        let specials = series.map {
            "{\"Id\":\"special-\($0)\",\"Name\":\"S\",\"Type\":\"Episode\",\"SeriesId\":\"\($0)\",\"ParentIndexNumber\":0,\"IndexNumber\":1}"
        }
        JellyfinRouteStub.routes["GET /Shows/NextUp"] = (200, "{\"Items\":[\(specials.joined(separator: ","))],\"TotalRecordCount\":4}")
        for id in series {
            JellyfinRouteStub.routes["GET /Shows/\(id)/Seasons"] = (200, "{\"Items\":[],\"TotalRecordCount\":0}")
            JellyfinRouteStub.delays["GET /Shows/\(id)/Seasons"] = 0.6
        }
        JellyfinRouteStub.routes["GET /Users/u1/Items"] = (200, """
            {"Items":[{"Id":"regular","Name":"R","Type":"Episode","SeriesId":"s1","ParentIndexNumber":1,"IndexNumber":1}],
             "TotalRecordCount":1}
            """)
        let client = JellyfinClient(
            serverURL: try XCTUnwrap(URL(string: "https://nextup-998.example")), accessToken: "token", userId: "u1"
        )

        let start = ContinuousClock.now
        let items = try await client.getNextUp()
        let elapsed = ContinuousClock.now - start

        XCTAssertEqual(items.map(\.id), ["regular", "regular", "regular", "regular"])
        // One after another is at least 4 × 0.6 s.
        XCTAssertLessThan(elapsed, .milliseconds(1800), "the special swaps ran one after another")
    }

    // MARK: - Helpers

    private func vtt(_ text: String) -> String {
        "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\n\(text)\n"
    }

    private func request(_ path: String) throws -> URLRequest {
        URLRequest(url: try XCTUnwrap(URL(string: "https://subtitles-998.example\(path)")))
    }

    private func stubbedSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [JellyfinRouteStub.self]
        return URLSession(configuration: config)
    }

    private func waitForRequest(_ path: String) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while JellyfinRouteStub.requests("GET", path).isEmpty {
            guard ContinuousClock.now < deadline else { return XCTFail("\(path) was never requested") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}
