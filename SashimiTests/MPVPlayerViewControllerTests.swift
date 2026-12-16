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
        let host = host(idle: .seconds(1))
        host.send(.select)
        try? await Task.sleep(for: .milliseconds(700))
        host.send(.right)
        try? await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(host.controlsLevel, .bar)
    }
}
