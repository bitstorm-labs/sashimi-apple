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
        engine.emit { $0.time = 100; $0.duration = 3600; $0.isPlaying = true; $0.hasRenderedFirstFrame = true }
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
        engine.land(at: 110)
        host.send(.left)
        XCTAssertEqual(engine.seeks, [110, 100])
    }

    func testSkipClampsToTheTitle() {
        let host = host()
        engine.emit { $0.time = 3595 }
        host.send(.right)
        engine.land(at: 4)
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

    /// mpv says that a seek has started a moment after it is asked. A press in
    /// that moment used to build on the old position: one skip was lost (#1261).
    func testAPressBeforeTheSeekStartsIsNotLost() {
        let host = host()
        host.send(.right)
        engine.emit { $0.time = 100.1 }
        host.refresh()
        XCTAssertEqual(host.controls.position, 110)
        host.send(.right)
        engine.emit { $0.time = nil; $0.isSeeking = true }
        host.send(.right)
        XCTAssertEqual(engine.seeks, [110, 120, 130])
    }

    /// The first of two skips lands: the bar stays on the second's target.
    func testTheFirstSkipLandingDoesNotLoseTheSecond() {
        let host = host()
        host.send(.right)
        engine.emit { $0.time = nil; $0.isSeeking = true }
        host.send(.right)
        engine.emit { $0.isSeeking = false; $0.playbackRestarts += 1; $0.time = 110 }
        host.refresh()
        XCTAssertEqual(host.controls.position, 120)
        host.send(.right)
        XCTAssertEqual(engine.seeks, [110, 120, 130])
    }

    func testSkipWithUnknownDurationOnlyClampsAtZero() {
        engine.emit { $0.duration = nil }
        let host = host()
        host.send(.right)
        XCTAssertEqual(engine.seeks, [110])
    }

    /// A pause from outside the screen (the iPhone Remote, a TV remote over
    /// HDMI) brings the controls up, as on Apple's player; playing on does not.
    func testOutsidePauseShowsTheControls() {
        let host = host()
        host.refresh()
        XCTAssertEqual(host.controlsLevel, .hidden)
        engine.emit { $0.isPlaying = false }
        host.refresh()
        XCTAssertEqual(host.controlsLevel, .bar)
    }

    /// mpv draws subtitles into the picture: they rise above the controls
    /// while those show and go back down when they hide.
    func testSubtitlesClearTheControlsWhileTheyShow() {
        let host = host()
        host.send(.select)
        host.send(.menu)
        XCTAssertEqual(engine.subtitleLifts, [true, false])
    }

    /// A title still loading reads as paused; that is not a pause.
    func testLoadingDoesNotShowTheControls() {
        engine.emit { $0.isPlaying = false }
        let host = host()
        host.refresh()
        XCTAssertEqual(host.controlsLevel, .hidden)
    }

    func testThePauseAtTheEndLeavesTheControlsDown() {
        let host = host()
        host.refresh()
        engine.emit { $0.isPlaying = false; $0.didEnd = true }
        host.refresh()
        XCTAssertEqual(host.controlsLevel, .hidden)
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

    /// An old skip's target must not outlive the seek it started: once that
    /// has landed, later skips build on the real position.
    func testLandedSeekForgetsItsTarget() {
        let host = host()
        host.send(.right)
        engine.land(at: 2500)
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

    /// Play/Pause is the screen's on the top row and in a menu: it toggles
    /// playback and leaves the row (and the open menu) where they are.
    func testPlayPauseOnTheTopRowAndInAMenuToggles() {
        let host = host()
        host.send(.select)
        host.send(.up)
        XCTAssertTrue(host.takes(.playPause))
        host.send(.playPause)
        XCTAssertEqual(engine.pauseCount, 1)
        XCTAssertEqual(host.controlsLevel, .topRow(open: nil))
        host.openTab(.speed)
        XCTAssertTrue(host.takes(.playPause))
        engine.emit { $0.isPlaying = false }
        host.send(.playPause)
        XCTAssertEqual(engine.playCount, 1)
        XCTAssertEqual(host.controlsLevel, .topRow(open: .speed))
    }

    /// Play/Pause mid-scrub (paused) seeks to the head and plays.
    func testPlayPauseWhileScrubbingCommitsAndResumes() {
        let host = host()
        host.send(.select)
        host.send(.select)
        XCTAssertEqual(engine.pauseCount, 1)
        engine.emit { $0.isPlaying = false }
        host.send(.pan(fraction: 0.5))
        host.send(.playPause)
        XCTAssertEqual(engine.seeks, [280])
        XCTAssertEqual(engine.playCount, 1)
        XCTAssertEqual(host.controlsLevel, .bar)
    }

    /// Menu closing a menu keeps the bar from taking focus until focus is
    /// back on a tab: otherwise UIKit can re-home focus there while the
    /// panel goes, which reads as down and skips a level.
    func testClosingAMenuKeepsTheBarUnfocusable() {
        let host = host()
        host.loadViewIfNeeded()
        host.send(.select)
        XCTAssertTrue(host.barAnchor.focusAllowed)
        host.send(.up)
        host.openTab(.speed)
        XCTAssertFalse(host.barAnchor.focusAllowed)
        host.send(.menu)
        XCTAssertEqual(host.controlsLevel, .topRow(open: nil))
        XCTAssertFalse(host.barAnchor.focusAllowed)
        host.send(.menu)
        XCTAssertEqual(host.controlsLevel, .bar)
        XCTAssertTrue(host.barAnchor.focusAllowed)
    }

    func testBarTakesFocusRule() {
        typealias Host = MPVPlayerViewController
        for level: MPVControlsState.Level in [.hidden, .bar, .scrubbing(headSeconds: 10)] {
            XCTAssertTrue(Host.barTakesFocus(level: level, skipPillOwnsFocus: false, focusIsOnTab: false))
            XCTAssertFalse(Host.barTakesFocus(level: level, skipPillOwnsFocus: true, focusIsOnTab: true))
        }
        // Menu closed a menu with rows: focus is still on its row.
        XCTAssertFalse(Host.barTakesFocus(level: .topRow(open: nil), skipPillOwnsFocus: false, focusIsOnTab: false))
        // Info closed, or select on the open tab: focus never left the tab.
        XCTAssertTrue(Host.barTakesFocus(level: .topRow(open: nil), skipPillOwnsFocus: false, focusIsOnTab: true))
        // Info open: focus is on its tab, but the bar stays out.
        XCTAssertFalse(Host.barTakesFocus(level: .topRow(open: .info), skipPillOwnsFocus: false, focusIsOnTab: true))
    }

    /// Closing Info (no rows, focus stays on its tab) or select on the open
    /// tab moves no focus: the bar takes a swipe down at once.
    func testClosingWithFocusOnTheTabFreesTheBar() throws {
        vm.currentItem = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"m1","Name":"Dune","Type":"Movie"}"#.utf8))
        for close in [MPVControlsState.Input.menu, .select] {
            let host = host()
            host.loadViewIfNeeded()
            host.send(.select)
            host.send(.up)
            host.topRow.onTabFocus(true)
            XCTAssertTrue(host.barAnchor.focusAllowed, "focus on a tab, no menu")
            host.openTab(.info)
            XCTAssertFalse(host.barAnchor.focusAllowed)
            if close == .menu { host.send(.menu) } else { host.openTab(.info) }
            XCTAssertEqual(host.controlsLevel, .topRow(open: nil))
            XCTAssertTrue(host.barAnchor.focusAllowed, "\(close)")
        }
    }

    /// Menu from a menu with rows: the bar opens only once the row reports
    /// focus back on the tab.
    func testClosingFromAMenuRowWaitsForTheTab() {
        let host = host()
        host.loadViewIfNeeded()
        host.send(.select)
        host.send(.up)
        host.openTab(.speed)
        host.topRow.onTabFocus(false)
        host.send(.menu)
        XCTAssertFalse(host.barAnchor.focusAllowed)
        host.topRow.onTabFocus(true)
        XCTAssertTrue(host.barAnchor.focusAllowed)
    }

    /// Episodes whose season fails to load (or comes back empty) says so
    /// instead of ignoring the select.
    func testEpisodesThatFailToLoadShowANotice() async throws {
        let episode = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"""
            {"Id":"episode-1","Name":"E1","Type":"Episode","SeasonId":"season-1","IndexNumber":1}
            """#.utf8))
        for client in [SeasonClient(episodes: [], fails: true), SeasonClient(episodes: [])] {
            vm = PlayerViewModel(client: JellyfinClient(), navigationClient: client, reporter: ChannelPlaybackReporter())
            vm.engine = engine
            vm.currentItem = episode
            let host = host()
            host.send(.select)
            host.send(.up)
            host.openTab(.episodes)
            for _ in 0..<200 where vm.playbackNotice == nil {
                try? await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(vm.playbackNotice, "Couldn't load episodes")
            XCTAssertEqual(host.controlsLevel, .topRow(open: nil))
        }
    }

    /// The Skip pill's seek moves the bar at once, and the bar holds it
    /// while mpv seeks (no time reported).
    func testSkipPillMovesTheBar() throws {
        engine.emit { $0.time = 15; $0.duration = 1400 }
        let host = host()
        host.loadViewIfNeeded()
        host.send(.select)
        vm.currentSegment = MediaSegmentDto(id: "intro", type: .intro, startSeconds: 10, endSeconds: 70)
        vm.showingSkipButton = true
        try XCTUnwrap(host.skipVC?.onSkip)()
        XCTAssertEqual(engine.seeks, [70])
        XCTAssertEqual(host.transport.position, 70)
        engine.emit { $0.time = nil; $0.isSeeking = true }
        host.refresh()
        XCTAssertEqual(host.transport.position, 70)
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
    let fails: Bool
    init(episodes: [BaseItemDto], fails: Bool = false) {
        self.episodes = episodes
        self.fails = fails
    }

    func getPlayerItems(parentId: String, includeTypes: [ItemType], sortBy: String, limit: Int) async throws -> ItemsResponse {
        // Slow enough that the second select lands mid-load.
        try await Task.sleep(for: .milliseconds(50))
        if fails { throw URLError(.notConnectedToInternet) }
        return ItemsResponse(items: episodes, totalRecordCount: episodes.count)
    }
}
