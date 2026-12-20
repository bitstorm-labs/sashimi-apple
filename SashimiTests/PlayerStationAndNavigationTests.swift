import XCTest
@testable import Sashimi

/// Flipping to a station from the guide, the banner's dismissal, and the
/// wait Up Next makes for the episode lookup.
@MainActor
final class PlayerStationAndNavigationTests: XCTestCase {
    override func setUp() {
        super.setUp()
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
    }

    override func tearDown() {
        JellyfinClient.testURLProtocolClasses = []
        super.tearDown()
    }

    // MARK: - Stations

    private func stationViewModel() throws -> PlayerViewModel {
        let client = JellyfinClient(
            serverURL: try XCTUnwrap(URL(string: "http://stub.local")), accessToken: "token", userId: "u1"
        )
        let vm = PlayerViewModel(client: client, reporter: StationQuietReporter())
        vm.stations = try JSONDecoder().decode([VirtualChannel].self, from: Data(#"""
            [{"Id":"aaaaaaaa-0000","Name":"One","TimeZoneId":"UTC","DaypartCount":1},
             {"Id":"chan2","Name":"Two","TimeZoneId":"UTC","DaypartCount":1}]
            """#.utf8))
        return vm
    }

    private func watching(_ vm: PlayerViewModel) {
        vm.channelContext = ChannelPlaybackContext(
            channelID: "aaaaaaaa0000", startPositionSeconds: 0,
            endsAt: Date().addingTimeInterval(600), nextItemID: "old-next"
        )
    }

    private let nowPlaying = #"""
        {"ItemId":"new-item","StartPositionSeconds":12,"StartUtc":"2026-01-01T00:00:00Z",
         "EndUtc":"2026-01-01T01:00:00Z","NextItemId":"new-next"}
        """#

    func testTuningFromTheGuideDoesNothingWhenNoStationIsPlaying() async throws {
        let vm = try stationViewModel()

        await vm.tuneStation(id: "chan2")

        XCTAssertNil(vm.channelContext)
        XCTAssertTrue(JellyfinRouteStub.recorded.isEmpty, "a guide pick with no station playing asked the server")
    }

    func testTuningAnUnknownStationAsksNothing() async throws {
        let vm = try stationViewModel()
        watching(vm)

        await vm.tuneStation(id: "no-such-station")

        XCTAssertEqual(vm.channelContext?.channelID, "aaaaaaaa0000")
        XCTAssertTrue(JellyfinRouteStub.requests("GET", "/VirtualChannels/no-such-station/NowPlaying").isEmpty)
    }

    /// An off-air station (no now-playing answer) is not joined: the viewer
    /// stays on the station they were watching.
    func testTuningAnOffAirStationLeavesThePlayingStationAlone() async throws {
        let vm = try stationViewModel()
        watching(vm)
        JellyfinRouteStub.routes["GET /VirtualChannels/chan2/NowPlaying"] = (404, "")

        await vm.tuneStation(id: "chan2")

        XCTAssertEqual(vm.channelContext?.nextItemID, "old-next")
        XCTAssertNil(vm.stationBanner)
    }

    /// Done while the guide is asked: the answer must not retune a player
    /// that has been left (it would load a stream behind a closed screen).
    func testDoneWhileTheStationIsLookedUpTunesNothing() async throws {
        let vm = try stationViewModel()
        watching(vm)
        JellyfinRouteStub.routes["GET /VirtualChannels/chan2/NowPlaying"] = (200, nowPlaying)
        JellyfinRouteStub.routes["GET /Users/u1/Items/new-item"] = (
            200, #"{"Id":"new-item","Name":"n","Type":"Movie","RunTimeTicks":72000000000}"#
        )
        JellyfinRouteStub.delays["GET /VirtualChannels/chan2/NowPlaying"] = 0.3

        let tune = Task { await vm.tuneStation(id: "chan2") }
        // Stop only once the lookup is really in flight (the stub records a
        // request as it starts, then holds the answer), not after a guess.
        let deadline = Date().addingTimeInterval(5)
        while JellyfinRouteStub.requests("GET", "/VirtualChannels/chan2/NowPlaying").isEmpty, Date() < deadline {
            await Task.yield()
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertFalse(JellyfinRouteStub.requests("GET", "/VirtualChannels/chan2/NowPlaying").isEmpty)
        vm.beginStop(reason: .userStop)
        await tune.value

        XCTAssertNotEqual(vm.channelContext?.nextItemID, "new-next", "the stopped player was retuned")
        XCTAssertNil(vm.stationBanner)
        XCTAssertTrue(
            JellyfinRouteStub.recorded.allSatisfy { !$0.path.hasSuffix("/PlaybackInfo") },
            "a stream was asked for after Done"
        )
    }

    private func banner() -> PlayerViewModel.StationBanner {
        PlayerViewModel.StationBanner(
            channelName: "One", channelDescription: nil, title: "t", detail: nil, isNew: false,
            startsAt: nil, endsAt: nil, nextTitle: nil, nextStartsAt: nil
        )
    }

    func testDismissingTheBannerNowClearsWhateverIsUp() throws {
        let vm = try stationViewModel()
        vm.stationBanner = banner()

        vm.dismissStationBannerNow()

        XCTAssertNil(vm.stationBanner)
    }

    /// The timed dismissal belongs to one banner: a newer banner (a channel
    /// change inside the old one's window) must not be cleared by it.
    func testATimedDismissalOnlyClearsItsOwnBanner() throws {
        let vm = try stationViewModel()
        let old = banner()
        vm.stationBanner = banner()

        vm.dismissStationBanner(old.id)
        XCTAssertNotNil(vm.stationBanner)

        if let current = vm.stationBanner {
            vm.dismissStationBanner(current.id)
        }
        XCTAssertNil(vm.stationBanner)
    }

    // MARK: - waitForEpisodeNavigation

    private func episodes() throws -> [BaseItemDto] {
        try (1...3).map { index in
            try JSONDecoder().decode(BaseItemDto.self, from: Data("""
                {"Id":"episode-\(index)","Name":"Episode \(index)","Type":"Episode",
                 "SeasonId":"season","IndexNumber":\(index)}
                """.utf8))
        }
    }

    private func navigationViewModel(
        items: [BaseItemDto], delay: Duration = .zero, client: CountingNavigationClient? = nil
    ) -> PlayerViewModel {
        let nav = client ?? CountingNavigationClient(items: items, delay: delay)
        return PlayerViewModel(
            client: FakeMediaServerClient(kind: .jellyfin), navigationClient: nav, reporter: StationQuietReporter()
        )
    }

    /// Up Next asks while the lookup started at load is still running: it must
    /// wait for that answer, not decide on `.loading` (no next episode).
    func testWaitingForARunningLookupReturnsItsAnswer() async throws {
        let items = try episodes()
        let vm = navigationViewModel(items: items, delay: .milliseconds(150))
        vm.currentItem = items[1]
        vm.startNavigationLookup(for: items[1])
        XCTAssertEqual(vm.transitionState.lookupStatus, .loading)

        await vm.waitForEpisodeNavigation(for: items[1])

        XCTAssertEqual(vm.transitionState.lookupStatus, .available)
        XCTAssertEqual(vm.transitionState.nextEpisode?.id, "episode-3")
        XCTAssertEqual(vm.transitionState.previousEpisode?.id, "episode-1")
    }

    /// No lookup was started (idle): waiting starts it rather than answering
    /// with nothing.
    func testWaitingWithNoLookupStartedRunsOne() async throws {
        let items = try episodes()
        let vm = navigationViewModel(items: items)
        vm.currentItem = items[1]
        XCTAssertEqual(vm.transitionState.lookupStatus, .idle)

        await vm.waitForEpisodeNavigation(for: items[1])

        XCTAssertEqual(vm.transitionState.lookupStatus, .available)
        XCTAssertEqual(vm.transitionState.nextEpisode?.id, "episode-3")
    }

    /// The viewer moved on to another episode: a wait for the old one must not
    /// look anything up or touch the new one's state.
    func testWaitingForAnItemNoLongerPlayingDoesNothing() async throws {
        let items = try episodes()
        let counting = CountingNavigationClient(items: items, delay: .zero)
        let vm = navigationViewModel(items: items, client: counting)
        vm.currentItem = items[2]

        await vm.waitForEpisodeNavigation(for: items[1])

        let calls = await counting.calls
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(vm.transitionState.lookupStatus, .idle)
    }
}

private actor CountingNavigationClient: PlayerEpisodeNavigationClient {
    let items: [BaseItemDto]
    let delay: Duration
    private(set) var calls = 0

    init(items: [BaseItemDto], delay: Duration) {
        self.items = items
        self.delay = delay
    }

    func getPlayerItems(parentId: String, includeTypes: [ItemType], sortBy: String, limit: Int) async throws -> ItemsResponse {
        calls += 1
        if delay > .zero { try await Task.sleep(for: delay) }
        return ItemsResponse(items: items, totalRecordCount: items.count)
    }
}

@MainActor
private final class StationQuietReporter: PlayerPlaybackReporting {
    func reset() {}
    func prepareStopped(itemID: String, positionTicks: Int64, playSessionID: String?) {}
    func start(itemID: String, positionTicks: Int64, playSessionID: String?, playMethod: String) async {}
    func progress(itemID: String, positionTicks: Int64, isPaused: Bool, playSessionID: String?) async {}
    func stopped(itemID: String, positionTicks: Int64, playSessionID: String?) async {}
    func completed(itemID: String, positionTicks: Int64, playSessionID: String?) async {}
}
