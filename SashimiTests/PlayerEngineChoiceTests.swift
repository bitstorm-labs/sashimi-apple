import XCTest
@testable import Sashimi

/// The view model's own engine decisions (which engine a title plays on,
/// whether the load asks for subtitles), the resume override, and how the
/// TV's display mode is held across a rebuild.
@MainActor
final class PlayerEngineChoiceTests: XCTestCase {
    private func movie() throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data(#"""
            {"Id":"movie-1","Name":"m","Type":"Movie","RunTimeTicks":72000000000}
            """#.utf8))
    }

    private func viewModel(dolbyVisionDisplay: Bool = false) -> PlayerViewModel {
        let vm = PlayerViewModel(client: FakeMediaServerClient(kind: .jellyfin), reporter: QuietReporter())
        vm.mpvAvailable = true
        vm.displaySupportsDolbyVision = { dolbyVisionDisplay }
        return vm
    }

    // MARK: - chooseEngine

    func testThePlayerSettingDecidesTheEngine() throws {
        let item = try movie()
        let vm = viewModel()

        setPlayerEngine(.mpv)
        XCTAssertEqual(vm.chooseEngine(for: item, videoRangeType: "SDR"), .mpv)
        setPlayerEngine(.apple)
        XCTAssertEqual(vm.chooseEngine(for: item, videoRangeType: "SDR"), .avFoundation)
    }

    func testAutomaticSendsDolbyVisionToApplePlayerOnlyOnADolbyVisionDisplay() throws {
        let item = try movie()
        setPlayerEngine(.automatic)

        XCTAssertEqual(
            viewModel(dolbyVisionDisplay: true).chooseEngine(for: item, videoRangeType: "DOVIWithHDR10"), .avFoundation
        )
        XCTAssertEqual(
            viewModel(dolbyVisionDisplay: false).chooseEngine(for: item, videoRangeType: "DOVIWithHDR10"), .mpv
        )
    }

    func testABuildWithoutMPVPlaysOnApplePlayerWhateverTheSetting() throws {
        setPlayerEngine(.mpv)
        let vm = viewModel()
        vm.mpvAvailable = false

        XCTAssertEqual(vm.chooseEngine(for: try movie(), videoRangeType: "SDR"), .avFoundation)
    }

    /// A fallback refuses mpv for the rest of this play: the retry through
    /// `setupPlayer` must land on AVPlayer, not ask mpv again.
    func testAfterAFallbackMPVIsRefusedForTheRestOfThePlay() throws {
        setPlayerEngine(.mpv)
        let vm = viewModel()
        XCTAssertEqual(vm.chooseEngine(for: try movie(), videoRangeType: "SDR"), .mpv)

        XCTAssertEqual(vm.engineFallback.decide(.loadFailed("boom")), .fallBackToAVPlayer)

        XCTAssertEqual(vm.chooseEngine(for: try movie(), videoRangeType: "SDR"), .avFoundation)
    }

    func testOfflinePlaybackNeverUsesMPV() throws {
        setPlayerEngine(.mpv)
        let vm = viewModel()
        vm.isOfflinePlayback = true

        XCTAssertEqual(vm.chooseEngine(for: try movie(), videoRangeType: "SDR"), .avFoundation)
    }

    // MARK: - engineSubtitlesOff

    private func setSubtitlesEnabled(_ enabled: Bool) {
        let saved = PlaybackSettings.shared.subtitlesEnabled
        PlaybackSettings.shared.subtitlesEnabled = enabled
        addTeardownBlock { @MainActor in PlaybackSettings.shared.subtitlesEnabled = saved }
    }

    func testSubtitlesAreOffWhenNothingWasPickedAndSettingsHasThemOff() {
        setSubtitlesEnabled(false)
        XCTAssertTrue(viewModel().engineSubtitlesOff)
    }

    func testSubtitlesAreNotOffWhenSettingsHasThemOn() {
        setSubtitlesEnabled(true)
        XCTAssertFalse(viewModel().engineSubtitlesOff)
    }

    /// A pick this session outranks Settings, so the load must not start with
    /// subtitles forced off under the viewer's choice.
    func testASessionPickKeepsSubtitlesOnEvenWithSettingsOff() {
        setSubtitlesEnabled(false)
        let vm = viewModel()
        vm.sessionSubtitlePreference = .init(language: "eng", displayTitle: "English SRT", isExternal: false)

        XCTAssertFalse(vm.engineSubtitlesOff)
    }

    // MARK: - overrideResumePosition

    func testAResumeOverrideSetsBothTheDisplayedAndThePendingPosition() {
        let vm = viewModel()

        vm.overrideResumePosition(ticks: 600_000_000)

        XCTAssertEqual(vm.resumePositionTicks, 600_000_000)
        XCTAssertEqual(vm.pendingResumeTicks, 600_000_000)
    }

    func testANonPositiveResumeOverrideIsIgnored() {
        let vm = viewModel()
        vm.overrideResumePosition(ticks: 600_000_000)

        vm.overrideResumePosition(ticks: 0)
        vm.overrideResumePosition(ticks: -5)

        XCTAssertEqual(vm.resumePositionTicks, 600_000_000)
        XCTAssertEqual(vm.pendingResumeTicks, 600_000_000)
    }

    // MARK: - Display criteria across a rebuild

    private func requested() -> (PlayerViewModel, CriteriaRecorder) {
        let vm = viewModel()
        let recorder = CriteriaRecorder()
        vm.displayCriteria = recorder
        vm.applyDisplayCriteria()
        return (vm, recorder)
    }

    /// A rebuild waits: asking for the default and then the same mode again
    /// would switch the TV twice.
    func testAReloadReleaseDefersTheClear() {
        let (vm, recorder) = requested()

        vm.releaseDisplayCriteria(forReload: true)

        XCTAssertEqual(recorder.events, [.apply(nil)])
        XCTAssertTrue(vm.displayCriteriaClearDeferred)
        XCTAssertTrue(vm.displayCriteriaRequested)
    }

    func testTheNextLoadReplacesADeferredClearWithoutClearing() {
        let (vm, recorder) = requested()
        vm.releaseDisplayCriteria(forReload: true)

        vm.applyDisplayCriteria()

        XCTAssertEqual(recorder.events, [.apply(nil), .apply(nil)])
        XCTAssertFalse(vm.displayCriteriaClearDeferred)
    }

    /// The rebuild landed on AVPlayer: mpv's mode is let go of, once.
    func testSettlingADeferredClearClearsOnce() {
        let (vm, recorder) = requested()
        vm.releaseDisplayCriteria(forReload: true)

        vm.settleDeferredDisplayCriteria()
        vm.settleDeferredDisplayCriteria()

        XCTAssertEqual(recorder.events, [.apply(nil), .clear])
        XCTAssertFalse(vm.displayCriteriaRequested)
        XCTAssertFalse(vm.displayCriteriaClearDeferred)
        XCTAssertNil(vm.displayCriteriaPlan)
    }

    func testSettlingWithNothingDeferredLeavesTheModeAlone() {
        let (vm, recorder) = requested()

        vm.settleDeferredDisplayCriteria()

        XCTAssertEqual(recorder.events, [.apply(nil)])
        XCTAssertTrue(vm.displayCriteriaRequested)
    }

    func testReleasingWhenNothingWasAskedForTouchesNothing() {
        let vm = viewModel()
        let recorder = CriteriaRecorder()
        vm.displayCriteria = recorder

        vm.releaseDisplayCriteria()
        vm.releaseDisplayCriteria(forReload: true)

        XCTAssertTrue(recorder.events.isEmpty)
        XCTAssertFalse(vm.displayCriteriaClearDeferred)
    }

    func testAPlainReleaseClearsAtOnce() {
        let (vm, recorder) = requested()

        vm.releaseDisplayCriteria()

        XCTAssertEqual(recorder.events, [.apply(nil), .clear])
        XCTAssertFalse(vm.displayCriteriaRequested)
    }
}

/// Swallows every report.
@MainActor
private final class QuietReporter: PlayerPlaybackReporting {
    func reset() {}
    func prepareStopped(itemID: String, positionTicks: Int64, playSessionID: String?) {}
    func start(itemID: String, positionTicks: Int64, playSessionID: String?, playMethod: String) async {}
    func progress(itemID: String, positionTicks: Int64, isPaused: Bool, playSessionID: String?) async {}
    func stopped(itemID: String, positionTicks: Int64, playSessionID: String?) async {}
    func completed(itemID: String, positionTicks: Int64, playSessionID: String?) async {}
}
