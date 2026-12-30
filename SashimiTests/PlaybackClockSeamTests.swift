import AVFoundation
import XCTest
@testable import Sashimi

/// The clock seam (`PlayerViewModel+PlaybackClock`): with an engine attached
/// every position, duration and pause read and every pause/resume goes to the
/// engine; with none, the AVPlayer expressions run exactly as before.
@MainActor
final class PlaybackClockSeamTests: XCTestCase {
    private var item: BaseItemDto { Self.makeItem() }

    // MARK: - Reporting

    func testProgressReportReadsTheEngineClock() async {
        let reporter = RecordingReporter()
        let vm = makeViewModel(reporter: reporter)
        let engine = FakePlaybackEngine(kind: .mpv)
        vm.engine = engine
        vm.setCurrentItem(item)
        engine.emit { $0.time = 61.5; $0.isPlaying = false }

        await vm.reportProgress()

        XCTAssertEqual(reporter.progress, [Progress(ticks: 615_000_000, isPaused: true)])
    }

    /// Review focus 2: leaving while mpv is seeking (no clock yet) reports the
    /// pending resume point, never 0.
    func testStoppedReportWhileEngineSeekingUsesPendingResume() {
        let reporter = RecordingReporter()
        let vm = makeViewModel(reporter: reporter)
        let engine = FakePlaybackEngine(kind: .mpv)
        vm.engine = engine
        vm.setCurrentItem(item)
        vm.pendingResumeTicks = 24_000_000_000
        engine.emit { $0.time = nil; $0.isSeeking = true }

        vm.preparePendingStoppedReportIfNeeded()

        XCTAssertEqual(reporter.preparedTicks, [24_000_000_000])
    }

    /// Leaving during a skip, with no pending resume, reports where the skip
    /// was going, as the bar showed (#1261); not the place before it, 0 or nil.
    func testReportsWhileEngineSeekingUseTheTarget() async {
        let reporter = RecordingReporter()
        let vm = makeViewModel(reporter: reporter)
        let engine = FakePlaybackEngine(kind: .mpv)
        vm.engine = engine
        vm.setCurrentItem(item)
        vm.playbackStartDate = Date().addingTimeInterval(-120)
        engine.emit { $0.hasRenderedFirstFrame = true; $0.time = 1000 }
        vm.seekEngine(to: 1010)
        engine.emit { $0.time = nil; $0.isSeeking = true }
        vm.seekEngine(to: 1020)

        await vm.reportProgress()
        await vm.stop(reason: .userStop)

        XCTAssertEqual(reporter.progress.map(\.ticks), [10_200_000_000])
        XCTAssertEqual(reporter.preparedTicks, [10_200_000_000])
        XCTAssertEqual(reporter.stoppedTicks, [10_200_000_000])
        XCTAssertNil(vm.engineSeekTarget)
    }

    /// A seek nobody asked the view model for has no target: the last
    /// position, not 0 or nil.
    func testStoppedReportWhileEngineSeekingWithNoTargetUsesLastPosition() {
        let reporter = RecordingReporter()
        let vm = makeViewModel(reporter: reporter)
        let engine = FakePlaybackEngine(kind: .mpv)
        vm.engine = engine
        vm.setCurrentItem(item)
        vm.playbackStartDate = Date().addingTimeInterval(-120)
        engine.emit { $0.time = 3000 }
        engine.emit { $0.time = nil; $0.isSeeking = true }

        vm.preparePendingStoppedReportIfNeeded()

        XCTAssertEqual(reporter.preparedTicks, [30_000_000_000])
    }

    func testStoppedReportWithEngineAndNoClockReportsNothingRatherThanZero() {
        let reporter = RecordingReporter()
        let vm = makeViewModel(reporter: reporter)
        let engine = FakePlaybackEngine(kind: .mpv)
        vm.engine = engine
        vm.setCurrentItem(item)
        vm.playbackStartDate = Date().addingTimeInterval(-120)
        engine.emit { $0.time = nil }

        vm.preparePendingStoppedReportIfNeeded()

        XCTAssertEqual(reporter.preparedTicks, [])
    }

    func testStoppedReportReadsTheEngineClockWithoutAnAVPlayer() {
        let reporter = RecordingReporter()
        let vm = makeViewModel(reporter: reporter)
        let engine = FakePlaybackEngine(kind: .mpv)
        vm.engine = engine
        vm.setCurrentItem(item)
        vm.playbackStartDate = Date().addingTimeInterval(-120)
        engine.emit { $0.time = 300 }

        vm.preparePendingStoppedReportIfNeeded()

        XCTAssertEqual(reporter.preparedTicks, [3_000_000_000])
    }

    // MARK: - Segments

    func testSegmentTickFromEngineShowsSkipButton() async {
        let saved = PlaybackSettings.shared.autoSkipIntro
        PlaybackSettings.shared.autoSkipIntro = false
        defer { PlaybackSettings.shared.autoSkipIntro = saved }
        let vm = makeViewModel()
        let engine = FakePlaybackEngine(kind: .mpv)
        vm.engine = engine
        vm.segments = [MediaSegmentDto(id: "intro", type: .intro, startSeconds: 10, endSeconds: 70)]

        vm.setupSegmentTracking()
        engine.emit { $0.time = 15 }
        await Task.yield()

        XCTAssertTrue(vm.showingSkipButton)

        vm.cleanupSegmentTracking()
        XCTAssertNil(vm.engineTickCancellable)
    }

    func testSkippingAnIntroSeeksTheEngine() {
        let vm = makeViewModel()
        let engine = FakePlaybackEngine(kind: .mpv)
        vm.engine = engine
        engine.emit { $0.time = 15; $0.duration = 1400 }
        vm.currentSegment = MediaSegmentDto(id: "intro", type: .intro, startSeconds: 10, endSeconds: 70)

        vm.skipCurrentSegment()

        XCTAssertEqual(engine.seeks, [70])
        XCTAssertFalse(vm.showingSkipButton)
    }

    func testSkippingCreditsToTheEndUsesEngineDurationAndEndsOnce() async {
        let reporter = RecordingReporter()
        let vm = makeViewModel(reporter: reporter)
        let engine = FakePlaybackEngine(kind: .mpv)
        vm.engine = engine
        vm.setCurrentItem(item)
        engine.emit { $0.time = 1310; $0.duration = 1400 }
        vm.currentSegment = MediaSegmentDto(id: "outro", type: .outro, startSeconds: 1300, endSeconds: 1400)

        vm.skipCurrentSegment()
        await waitUntil { vm.playbackEnded }
        await vm.handlePlaybackEnded(itemID: item.id, attempt: vm.playbackAttempt)

        XCTAssertEqual(reporter.completedTicks, [14_000_000_000])
        XCTAssertEqual(engine.seeks, [])
    }

    func testEndOfItemReportsEngineDuration() async {
        let reporter = RecordingReporter()
        let vm = makeViewModel(reporter: reporter)
        let engine = FakePlaybackEngine(kind: .mpv)
        vm.engine = engine
        vm.setCurrentItem(item)
        engine.emit { $0.time = 1399; $0.duration = 1400 }

        await vm.handlePlaybackEnded(itemID: item.id, attempt: vm.playbackAttempt)

        XCTAssertEqual(reporter.completedTicks, [14_000_000_000])
    }

    // MARK: - Pause, resume, retire

    func testPauseAndRetireReachTheEngine() {
        let vm = makeViewModel()
        let engine = FakePlaybackEngine(kind: .mpv)
        vm.engine = engine
        vm.setCurrentItem(item)

        vm.pausePlayback()
        XCTAssertEqual(engine.pauseCount, 1)
        vm.resumePlayback()
        XCTAssertEqual(engine.playCount, 1)

        vm.beginStop(reason: .userStop)
        XCTAssertEqual(engine.stopCount, 1)
        XCTAssertNil(vm.engine)
        XCTAssertNil(vm.engineTickCancellable)
    }

    func testStationPauseToggleReachesTheEngine() {
        let vm = makeViewModel()
        let engine = FakePlaybackEngine(kind: .mpv)
        vm.engine = engine
        vm.channelContext = ChannelPlaybackContext(
            channelID: "channel", startPositionSeconds: 0, endsAt: Date().addingTimeInterval(3600), nextItemID: nil)
        engine.emit { $0.isPlaying = true }

        vm.toggleStationPause()
        XCTAssertEqual(engine.pauseCount, 1)
        engine.emit { $0.isPlaying = false }
        vm.toggleStationPause()
        XCTAssertEqual(engine.playCount, 1)
    }

    func testReportsFireOncePerPlaySeekStop() async {
        let reporter = RecordingReporter()
        let vm = makeViewModel(reporter: reporter)
        let engine = FakePlaybackEngine(kind: .mpv)
        vm.engine = engine
        vm.setCurrentItem(item)
        vm.playbackStartDate = Date().addingTimeInterval(-120)
        engine.emit { $0.time = 0; $0.isPlaying = true }

        await vm.reportPlaybackStart(item: item, positionTicks: 0)
        engine.emit { $0.time = 600 }
        await vm.reportProgress()
        await vm.stop(reason: .userStop)

        XCTAssertEqual([reporter.startCount, reporter.progress.count, reporter.stoppedTicks.count], [1, 1, 1])
        XCTAssertEqual(reporter.progress.first?.ticks, 6_000_000_000)
        XCTAssertEqual(reporter.stoppedTicks, [6_000_000_000])
    }

    // MARK: - AVPlayer path

    func testAVPlayerPathUnchanged() {
        let vm = makeViewModel()
        let player = AVPlayer(playerItem: AVPlayerItem(url: URL(fileURLWithPath: "/nonexistent/sashimi-test.mp4")))
        vm.player = player

        XCTAssertNil(vm.engine)
        XCTAssertTrue(vm.hasActivePlayback)
        XCTAssertEqual(vm.currentPlaybackSeconds(), player.currentItem?.currentTime().seconds)
        let duration = vm.playbackDurationSeconds()
        let expected = player.currentItem?.duration.seconds
        // An unloaded item's duration is indefinite (NaN): compare as such.
        XCTAssertEqual(duration?.isNaN, expected?.isNaN)
        XCTAssertEqual(vm.playbackIsPaused(), true)

        vm.retirePlayer()
        XCTAssertNil(vm.player)
        XCTAssertFalse(vm.hasActivePlayback)
        XCTAssertNil(vm.currentPlaybackSeconds())
        XCTAssertNil(vm.playbackIsPaused())
    }

    // MARK: - Helpers

    private func makeViewModel(reporter: RecordingReporter? = nil) -> PlayerViewModel {
        PlayerViewModel(client: JellyfinClient(), reporter: reporter ?? RecordingReporter())
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func makeItem() -> BaseItemDto {
        BaseItemDto(
            id: "movie-1", name: "Movie", type: .movie, seriesName: nil, seriesId: nil,
            seasonId: nil, parentId: nil, indexNumber: nil, parentIndexNumber: nil, overview: nil,
            runTimeTicks: 14_000_000_000, userData: nil, imageTags: nil, backdropImageTags: nil,
            parentBackdropImageTags: nil, primaryImageAspectRatio: nil, mediaType: nil,
            libraryName: "Movies", productionYear: 2026, communityRating: nil, officialRating: nil,
            genres: nil, taglines: nil, people: nil, criticRating: nil, premiereDate: nil, chapters: nil,
            path: nil, remoteTrailers: nil, localTrailerCount: nil, mediaStreams: nil
        )
    }
}

private struct Progress: Equatable {
    let ticks: Int64
    let isPaused: Bool
}

/// Records every report and the position it carried.
@MainActor
private final class RecordingReporter: PlayerPlaybackReporting {
    private(set) var startCount = 0
    private(set) var preparedTicks: [Int64] = []
    private(set) var stoppedTicks: [Int64] = []
    private(set) var progress: [Progress] = []
    private(set) var completedTicks: [Int64] = []

    func reset() {}
    func prepareStopped(itemID: String, positionTicks: Int64, playSessionID: String?) {
        preparedTicks.append(positionTicks)
    }
    func start(itemID: String, positionTicks: Int64, playSessionID: String?, playMethod: String) async {
        startCount += 1
    }
    func progress(itemID: String, positionTicks: Int64, isPaused: Bool, playSessionID: String?) async {
        progress.append(Progress(ticks: positionTicks, isPaused: isPaused))
    }
    func stopped(itemID: String, positionTicks: Int64, playSessionID: String?) async {
        stoppedTicks.append(positionTicks)
    }
    func completed(itemID: String, positionTicks: Int64, playSessionID: String?) async {
        completedTicks.append(positionTicks)
    }
}
