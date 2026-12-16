import XCTest
@testable import Sashimi

/// The mpv host's effects: what each remote input does to the engine, through
/// the view model. Focus, swipes and the touch surface's feel need a device.
@MainActor
final class MPVPlayerViewControllerTests: XCTestCase {
    private var engine: FakePlaybackEngine!
    private var vm: PlayerViewModel!
    private var dismissals = 0

    override func setUp() async throws {
        engine = FakePlaybackEngine(kind: .mpv)
        engine.emit { $0.time = 100; $0.duration = 3600; $0.isPlaying = true }
        vm = PlayerViewModel(client: JellyfinClient(), reporter: ChannelPlaybackReporter())
        vm.engine = engine
        dismissals = 0
    }

    private func host(idle: Duration = .seconds(60)) -> MPVPlayerViewController {
        MPVPlayerViewController(viewModel: vm, onDismiss: { [weak self] in self?.dismissals += 1 }, idleDelay: idle)
    }

    func testArrowsSkipTenSeconds() {
        let host = host()
        host.send(.right)
        host.send(.left)
        XCTAssertEqual(engine.seeks, [110, 90])
    }

    func testSkipClampsToTheTitle() {
        let host = host()
        engine.emit { $0.time = 3595 }
        host.send(.right)
        engine.emit { $0.time = 4 }
        host.send(.left)
        XCTAssertEqual(engine.seeks, [3600, 0])
    }

    /// mpv reports no time while it seeks; a second press builds on the first.
    func testQuickSkipsAccumulateWhileSeeking() {
        let host = host()
        host.send(.right)
        engine.emit { $0.time = nil; $0.isSeeking = true }
        host.send(.right)
        XCTAssertEqual(engine.seeks, [110, 120])
    }

    func testSkipWithUnknownDurationOnlyClampsAtZero() {
        engine.emit { $0.duration = nil }
        let host = host()
        host.send(.right)
        XCTAssertEqual(engine.seeks, [110])
    }

    func testSelectShowsBarThenTogglesPlayback() {
        let host = host()
        host.send(.select)
        XCTAssertEqual(host.controlsLevel, .bar)
        XCTAssertEqual(engine.pauseCount, 0)
        host.send(.select)
        XCTAssertEqual(engine.pauseCount, 1)
        engine.emit { $0.isPlaying = false }
        host.send(.playPause)
        XCTAssertEqual(engine.playCount, 1)
    }

    func testScrubCommitSeeksToTheHead() {
        let host = host()
        host.send(.select)
        host.send(.pan(fraction: 0.5))   // 10% of 3600 per full width: +180
        XCTAssertEqual(host.controlsLevel, .scrubbing(headSeconds: 280))
        host.send(.select)
        XCTAssertEqual(engine.seeks, [280])
        XCTAssertEqual(host.controlsLevel, .bar)
    }

    func testMenuStepsBackThenExitsOnce() {
        let host = host()
        host.send(.select)
        host.send(.pan(fraction: 0.2))
        host.send(.menu)
        XCTAssertEqual(dismissals, 0)
        host.send(.menu)
        XCTAssertEqual(dismissals, 0)
        host.send(.menu)
        XCTAssertEqual(dismissals, 1)
        XCTAssertEqual(engine.seeks, [])
    }

    func testIdleHidesTheBar() async {
        let host = host(idle: .milliseconds(50))
        host.send(.select)
        XCTAssertEqual(host.controlsLevel, .bar)
        for _ in 0..<100 where host.controlsLevel != .hidden {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(host.controlsLevel, .hidden)
    }

    func testInputRestartsTheIdleTimer() async {
        // 2 s in all outlasts the 1.5 s idle, so only the restart keeps the
        // bar up; each 1 s sleep has 0.5 s of slack either way.
        let host = host(idle: .milliseconds(1500))
        host.send(.select)
        try? await Task.sleep(for: .seconds(1))
        host.send(.right)
        try? await Task.sleep(for: .seconds(1))
        XCTAssertEqual(host.controlsLevel, .bar)
    }

    /// An old skip's target must not outlive the seek it started: once the
    /// engine reports a time again, later skips build on the real position.
    func testLandedSeekForgetsItsTarget() {
        let host = host()
        host.send(.right)
        engine.emit { $0.time = 2500 }
        host.refresh()
        engine.emit { $0.time = nil; $0.isSeeking = true }
        host.send(.right)
        XCTAssertEqual(engine.seeks, [110, 2510])
    }

    /// While mpv seeks, the view model's clock is the pre-seek time; the bar
    /// (and a scrub started now) stays on the target instead of snapping back.
    func testBarHoldsTheSeekTargetWhileSeeking() {
        let host = host()
        host.send(.select)
        host.send(.right)
        engine.emit { $0.time = nil; $0.isSeeking = true }
        host.refresh()
        XCTAssertEqual(host.transport.position, 110)
        host.send(.pan(fraction: 0.5))
        XCTAssertEqual(host.controlsLevel, .scrubbing(headSeconds: 290))
    }

    /// A second Menu during the dismiss animation must not leave twice.
    func testExitFiresOnce() {
        let host = host()
        host.send(.menu)
        host.send(.menu)
        XCTAssertEqual(dismissals, 1)
    }

    // MARK: - Top row

    func testUpShowsTheTopRowAndMenuStepsBack() {
        let host = host()
        host.send(.select)
        XCTAssertTrue(host.topRow.isVisible)
        XCTAssertFalse(host.topRow.isActive)
        host.send(.up)
        XCTAssertTrue(host.topRow.isActive)
        host.openTab(.speed)
        XCTAssertEqual(host.controlsLevel, .topRow(open: .speed))
        XCTAssertEqual(host.topRow.rows.map(\.id), ["0.5", "0.75", "1", "1.25", "1.5", "2"])
        host.send(.menu)
        XCTAssertEqual(host.controlsLevel, .topRow(open: nil))
        XCTAssertTrue(host.topRow.rows.isEmpty)
        host.send(.menu)
        XCTAssertEqual(host.controlsLevel, .bar)
        XCTAssertFalse(host.topRow.isActive)
        XCTAssertEqual(dismissals, 0)
    }

    func testPickingARowClosesTheMenuAndApplies() async throws {
        let host = host()
        host.send(.select)
        host.send(.up)
        host.openTab(.speed)
        let row = try XCTUnwrap(host.topRow.rows.first { $0.id == "1.5" })
        await host.choose(row)
        XCTAssertEqual(engine.rate, 1.5)
        XCTAssertEqual(host.controlsLevel, .topRow(open: nil))
    }

    /// Info has no rows but opens its panel (title and stream details);
    /// Menu closes it back to the tab, and the next Menu leaves the row.
    func testInfoOpensItsPanelAndMenuStepsBack() throws {
        vm.currentItem = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"m1","Name":"Dune","Type":"Movie"}"#.utf8))
        let host = host()
        host.send(.select)
        host.send(.up)
        host.openTab(.info)
        XCTAssertEqual(host.controlsLevel, .topRow(open: .info))
        XCTAssertEqual(host.topRow.info?.title, "Dune")
        XCTAssertEqual(host.topRow.info?.rows.first?.value, "mpv")
        XCTAssertEqual(host.topRow.rows, [])
        host.send(.menu)
        XCTAssertEqual(host.controlsLevel, .topRow(open: nil))
        XCTAssertNil(host.topRow.info)
        host.send(.menu)
        XCTAssertEqual(host.controlsLevel, .bar)
    }

    /// Arrows on the top row move focus between tabs; they must not skip.
    func testArrowsOnTheTopRowDoNotSkip() {
        let host = host()
        host.send(.select)
        host.send(.up)
        host.openTab(.speed)
        host.send(.down)
        XCTAssertEqual(host.controlsLevel, .topRow(open: .speed))
        XCTAssertEqual(engine.seeks, [])
    }

    func testAttachedEngineGetsTheActiveViewMode() throws {
        let suite = "MPVPlayerViewControllerTests-\(UUID().uuidString)"
        let store = VideoViewModeStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        store.choose(.stretch)
        let host = MPVPlayerViewController(viewModel: vm, onDismiss: {}, viewModes: store)
        host.show(engine: engine, subtitles: vm.subtitleManager)
        XCTAssertEqual(engine.viewModes, [.stretch])
    }

    /// Two selects on Episodes while its season loads leave it open.
    func testEpisodesSelectedTwiceWhileLoadingStaysOpen() async throws {
        let episodes = try (1...2).map { index in
            try JSONDecoder().decode(BaseItemDto.self, from: Data(#"""
                {"Id":"episode-\#(index)","Name":"E\#(index)","Type":"Episode","SeasonId":"season-1","IndexNumber":\#(index)}
                """#.utf8))
        }
        vm = PlayerViewModel(
            client: JellyfinClient(),
            navigationClient: SeasonClient(episodes: episodes),
            reporter: ChannelPlaybackReporter()
        )
        vm.engine = engine
        vm.currentItem = episodes[0]
        let host = host()
        host.send(.select)
        host.send(.up)
        host.openTab(.episodes)
        host.openTab(.episodes)
        for _ in 0..<200 where host.controlsLevel != .topRow(open: .episodes) || vm.seasonEpisodes.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(host.controlsLevel, .topRow(open: .episodes))
        XCTAssertEqual(host.topRow.rows.map(\.id), ["episode-1", "episode-2"])
    }
}

private actor SeasonClient: PlayerEpisodeNavigationClient {
    let episodes: [BaseItemDto]
    init(episodes: [BaseItemDto]) { self.episodes = episodes }

    func getPlayerItems(parentId: String, includeTypes: [ItemType], sortBy: String, limit: Int) async throws -> ItemsResponse {
        // Slow enough that the second select lands mid-load.
        try await Task.sleep(for: .milliseconds(50))
        return ItemsResponse(items: episodes, totalRecordCount: episodes.count)
    }
}
