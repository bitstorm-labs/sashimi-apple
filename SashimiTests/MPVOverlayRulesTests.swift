import XCTest
@testable import Sashimi

/// Skip Intro/Credits, Up Next and stations on the mpv screen: when the pill
/// shows and may take focus, and that each goes through the engine. Focus
/// moving on a real remote needs a device.
@MainActor
final class MPVOverlayRulesTests: XCTestCase {
    private var savedAutoPlay = true
    private var savedAutoSkip = false

    override func setUp() async throws {
        savedAutoPlay = PlaybackSettings.shared.autoPlayNextEpisode
        savedAutoSkip = PlaybackSettings.shared.autoSkipIntro
    }

    override func tearDown() async throws {
        PlaybackSettings.shared.autoPlayNextEpisode = savedAutoPlay
        PlaybackSettings.shared.autoSkipIntro = savedAutoSkip
    }

    // MARK: - Rules

    func testSkipPillShowsOverHiddenOrBarButNotOverMenusOrStations() {
        XCTAssertTrue(MPVOverlayRules.showsSkipPill(showingSkipButton: true, level: .hidden, isStation: false))
        XCTAssertFalse(MPVOverlayRules.showsSkipPill(showingSkipButton: true, level: .topRow(open: .audio), isStation: false))
        XCTAssertFalse(MPVOverlayRules.showsSkipPill(showingSkipButton: true, level: .hidden, isStation: true))
        XCTAssertTrue(MPVOverlayRules.showsSkipPill(showingSkipButton: true, level: .bar, isStation: false))
        XCTAssertFalse(MPVOverlayRules.showsSkipPill(showingSkipButton: true, level: .scrubbing(headSeconds: 5), isStation: false))
        XCTAssertFalse(MPVOverlayRules.showsSkipPill(showingSkipButton: true, level: .topRow(open: nil), isStation: false))
        XCTAssertFalse(MPVOverlayRules.showsSkipPill(showingSkipButton: false, level: .hidden, isStation: false))
    }

    func testSkipPillTakesFocusOnlyWhileHiddenOrBar() {
        XCTAssertTrue(MPVOverlayRules.skipPillTakesFocus(level: .hidden))
        XCTAssertTrue(MPVOverlayRules.skipPillTakesFocus(level: .bar))
        XCTAssertFalse(MPVOverlayRules.skipPillTakesFocus(level: .scrubbing(headSeconds: 0)))
        XCTAssertFalse(MPVOverlayRules.skipPillTakesFocus(level: .topRow(open: nil)))
        XCTAssertFalse(MPVOverlayRules.skipPillTakesFocus(level: .topRow(open: .speed)))
    }

    // MARK: - Through the view model

    func testSkipOnMPVSeeksTheEngine() async {
        PlaybackSettings.shared.autoSkipIntro = false
        let vm = PlayerViewModel(client: JellyfinClient(), reporter: ChannelPlaybackReporter())
        let engine = FakePlaybackEngine(kind: .mpv)
        vm.engine = engine
        engine.emit { $0.duration = 1400 }
        vm.segments = [MediaSegmentDto(id: "intro", type: .intro, startSeconds: 10, endSeconds: 70)]
        vm.setupSegmentTracking()
        engine.emit { $0.time = 15 }
        await Task.yield()
        XCTAssertTrue(vm.showingSkipButton)

        vm.skipCurrentSegment()

        XCTAssertEqual(engine.seeks, [70])
        XCTAssertFalse(vm.showingSkipButton)
        vm.cleanupSegmentTracking()
    }

    func testStationPauseUsesTheEngine() {
        let vm = PlayerViewModel(client: JellyfinClient(), reporter: ChannelPlaybackReporter())
        let engine = FakePlaybackEngine(kind: .mpv)
        vm.engine = engine
        vm.channelContext = ChannelPlaybackContext(
            channelID: "channel", startPositionSeconds: 0, endsAt: Date().addingTimeInterval(3600), nextItemID: nil)
        engine.emit { $0.isPlaying = true }

        vm.toggleStationPause()

        XCTAssertEqual(engine.pauseCount, 1)
        XCTAssertNotNil(vm.stationPausedAt)
    }

    func testUpNextAfterEngineEnd() async {
        PlaybackSettings.shared.autoPlayNextEpisode = false
        let episodes = [Self.episode("e1", 1), Self.episode("e2", 2)]
        let vm = PlayerViewModel(
            client: JellyfinClient(),
            navigationClient: OverlayNavigationClient(itemsByParent: ["season-1": episodes]),
            reporter: ChannelPlaybackReporter(),
            transitionLoader: OverlayRecordingLoader()
        )
        vm.currentItem = episodes[0]
        await vm.refreshEpisodeNavigation()
        let engine = FakePlaybackEngine(kind: .mpv)
        vm.startEngine(
            engine,
            url: URL(string: "https://example.invalid/e1")!,
            headers: [:],
            generation: PlayerViewModel.PlaybackGeneration(itemID: "e1", attempt: vm.playbackAttempt)
        )
        engine.emit { $0.time = 599; $0.duration = 600; $0.isPlaying = true }

        engine.emit { $0.didEnd = true; $0.time = 600 }
        for _ in 0..<200 where vm.episodeUpNext == nil {
            try? await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(vm.episodeUpNext?.episode?.id, "e2")
        XCTAssertEqual(vm.episodeUpNext?.countdown, .off)
    }

    // MARK: - On the host

    private func host(_ vm: PlayerViewModel, dismissals: @escaping () -> Void = {}) -> MPVPlayerViewController {
        let host = MPVPlayerViewController(viewModel: vm, onDismiss: dismissals, idleDelay: .seconds(60))
        host.loadViewIfNeeded()
        return host
    }

    /// The pill shows over the hidden screen and the bar, takes focus there,
    /// and leaves (giving focus back) when the top row opens.
    func testHostShowsThePillAndHandsFocusBack() throws {
        let vm = PlayerViewModel(client: JellyfinClient(), reporter: ChannelPlaybackReporter())
        let engine = FakePlaybackEngine(kind: .mpv)
        engine.emit { $0.time = 15; $0.duration = 1400 }
        vm.engine = engine
        let host = host(vm)
        XCTAssertFalse(host.skipPillShows)

        vm.currentSegment = MediaSegmentDto(id: "intro", type: .intro, startSeconds: 10, endSeconds: 70)
        vm.showingSkipButton = true
        host.refreshOverlays()
        XCTAssertTrue(host.skipPillShows)
        XCTAssertTrue(host.skipPillOwnsFocus)
        XCTAssertFalse(host.barAnchor.focusAllowed, "Only the pill is focusable while it shows")

        // Stands in for a press that reached the controls before the pill
        // took focus (with the pill focused, select is the button's).
        host.send(.select)
        XCTAssertEqual(host.controlsLevel, .bar)
        XCTAssertTrue(host.skipPillShows)
        host.send(.up)
        XCTAssertFalse(host.skipPillShows)
        XCTAssertFalse(host.skipPillOwnsFocus)
        // The pill gave focus up; the bar takes it again once focus has
        // settled on a tab (`barTakesFocus`), which needs real focus.
        XCTAssertFalse(host.barAnchor.focusAllowed)

        host.send(.menu)
        XCTAssertTrue(host.skipPillShows)
        let skip = try XCTUnwrap(host.skipVC)
        skip.onSkip?()
        host.refreshOverlays()
        XCTAssertEqual(engine.seeks, [70])
        XCTAssertFalse(host.skipPillShows)
        XCTAssertTrue(host.barAnchor.focusAllowed)
    }

    /// A channel owns the arrows: they neither seek nor bring up the bar,
    /// and Menu leaves once even when the station handler sees it too.
    func testHostOnAStationLeavesArrowsToTheStation() {
        let vm = PlayerViewModel(client: JellyfinClient(), reporter: ChannelPlaybackReporter())
        let engine = FakePlaybackEngine(kind: .mpv)
        engine.emit { $0.time = 100; $0.duration = 1800; $0.isPlaying = true }
        vm.engine = engine
        vm.channelContext = ChannelPlaybackContext(
            channelID: "channel", startPositionSeconds: 0, endsAt: Date().addingTimeInterval(3600), nextItemID: nil)
        var dismissals = 0
        let host = host(vm) { dismissals += 1 }

        XCTAssertTrue(host.canStepStation())
        host.send(.right)
        host.send(.select)
        host.send(.up)
        XCTAssertEqual(engine.seeks, [])
        XCTAssertEqual(host.controlsLevel, .hidden)

        host.onStationPlayPause()
        XCTAssertEqual(engine.pauseCount, 1)

        host.onStationExit()
        host.send(.menu)
        XCTAssertEqual(dismissals, 1)
    }

    /// With the bar up the pill rides above the bar's title, progress and
    /// times (mockup 1); with the bar down it is back in today's spot.
    func testPillClearsTheBarAndReturnsWhenItHides() throws {
        let vm = PlayerViewModel(client: JellyfinClient(), reporter: ChannelPlaybackReporter())
        let engine = FakePlaybackEngine(kind: .mpv)
        engine.emit { $0.time = 15; $0.duration = 1400 }
        vm.engine = engine
        let host = MPVPlayerViewController(viewModel: vm, onDismiss: {}, idleDelay: .seconds(60))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        vm.currentSegment = MediaSegmentDto(id: "intro", type: .intro, startSeconds: 10, endSeconds: 70)
        vm.showingSkipButton = true
        host.refreshOverlays()
        let skip = try XCTUnwrap(host.skipVC)
        func pillBottom() -> CGFloat {
            skip.view.layoutIfNeeded()
            return skip.button.convert(skip.button.bounds, to: host.view).maxY
        }
        let safeBottom = host.view.safeAreaLayoutGuide.layoutFrame.maxY
        XCTAssertEqual(pillBottom(), safeBottom - 80, accuracy: 0.5, "Today's spot")

        host.send(.select)
        XCTAssertEqual(host.controlsLevel, .bar)
        XCTAssertLessThanOrEqual(pillBottom(), host.barContentTop - 24 + 0.5, "Above the bar's content")
        XCTAssertLessThan(host.barContentTop, safeBottom - 60)

        host.send(.menu)
        XCTAssertEqual(host.controlsLevel, .hidden)
        XCTAssertEqual(pillBottom(), safeBottom - 80, accuracy: 0.5, "Back in today's spot")
    }

    /// Tuning a station while the bar is up puts it away: the next arrow is
    /// the station's, not a skip on the live channel.
    func testStationTunedWithTheBarUpHidesIt() {
        let vm = PlayerViewModel(client: JellyfinClient(), reporter: ChannelPlaybackReporter())
        let engine = FakePlaybackEngine(kind: .mpv)
        engine.emit { $0.time = 100; $0.duration = 1800; $0.isPlaying = true }
        vm.engine = engine
        let host = host(vm)
        host.send(.select)
        XCTAssertEqual(host.controlsLevel, .bar)

        vm.channelContext = ChannelPlaybackContext(
            channelID: "channel", startPositionSeconds: 0, endsAt: Date().addingTimeInterval(3600), nextItemID: nil)
        host.refresh()

        XCTAssertEqual(host.controlsLevel, .hidden)
        XCTAssertEqual(host.transport.level, .hidden)
        host.send(.right)
        XCTAssertEqual(engine.seeks, [])
    }

    // MARK: - Fixtures

    private static func episode(_ id: String, _ number: Int) -> BaseItemDto {
        BaseItemDto(
            id: id, name: id, type: .episode,
            seriesName: "Series", seriesId: "series", seasonId: "season-1", parentId: "season-1",
            indexNumber: number, parentIndexNumber: 1, overview: nil, runTimeTicks: 6_000_000_000,
            userData: nil, imageTags: nil, backdropImageTags: nil, parentBackdropImageTags: nil,
            primaryImageAspectRatio: nil, mediaType: nil, libraryName: "Shows", productionYear: 2026,
            communityRating: nil, officialRating: nil, genres: nil, taglines: nil, people: nil,
            criticRating: nil, premiereDate: nil, chapters: nil, path: nil, remoteTrailers: nil,
            localTrailerCount: nil, mediaStreams: nil
        )
    }
}

private actor OverlayNavigationClient: PlayerEpisodeNavigationClient {
    let itemsByParent: [String: [BaseItemDto]]

    init(itemsByParent: [String: [BaseItemDto]]) {
        self.itemsByParent = itemsByParent
    }

    func getPlayerItems(parentId: String, includeTypes: [ItemType], sortBy: String, limit: Int) async throws -> ItemsResponse {
        let items = itemsByParent[parentId] ?? []
        return ItemsResponse(items: items, totalRecordCount: items.count)
    }
}

private final class OverlayRecordingLoader: PlayerTransitionLoader {
    func load(item: BaseItemDto, startFromBeginning: Bool) async {}
}
