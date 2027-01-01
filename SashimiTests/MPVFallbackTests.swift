import AVFoundation
import XCTest
@testable import Sashimi

/// mpv failing on a play (mpv plan 1, Task 7): early failures rebuild once on
/// AVPlayer at the same position, a late one retries mpv first, and a
/// fallback for a title the viewer has left does nothing.
@MainActor
final class MPVFallbackTests: XCTestCase {
    /// Review focus 1: resumed at 40:00, mpv errors 5 s in. AVPlayer takes
    /// over at the resume point; nothing completes, nothing reports 0.
    func testEarlyErrorOnResumedTitleFallsBackAtResumePoint() async throws {
        setPlayerEngine(.mpv)
        let fake = try await makeClient()
        let reporter = TickReporter()
        let engines = EngineMaker()
        let vm = makeViewModel(client: fake, engines: engines, reporter: reporter)
        await vm.loadMedia(item: try Self.item(id: "movie-1"))
        let engine = try XCTUnwrap(engines.made.first)

        engine.emit { $0.hasRenderedFirstFrame = true; $0.isPlaying = true; $0.time = 2400 }
        engine.emit { $0.time = 2405 }
        engine.emit { $0.failure = .playbackError("decoder died") }
        await waitUntil { vm.player != nil }
        // Read before any await: the fake's file does not exist, so AVPlayer's
        // own recovery can replace (and briefly nil) the player meanwhile.
        let playerAfterFallback = vm.player

        // The fallback asks once for AVPlayer without forcing a transcode.
        // (The fake's file does not exist, so AVPlayer's own recovery may
        // follow with transcodes of its own; all on AVPlayer.)
        let calls = await fake.calls.filter { $0.hasPrefix("getPlaybackInfo") }
        XCTAssertGreaterThanOrEqual(calls.count, 2, "\(calls)")
        XCTAssertTrue(calls.first?.contains("engine:mpv") == true, "\(calls)")
        XCTAssertTrue(calls.dropFirst().allSatisfy { $0.contains("engine:avFoundation") }, "\(calls)")
        XCTAssertTrue(calls.dropFirst().first?.contains("forceTranscode:false") == true, "\(calls)")
        XCTAssertNotNil(playerAfterFallback)
        XCTAssertNil(vm.engine)
        XCTAssertEqual(engine.stopCount, 1)
        XCTAssertEqual(engines.kinds, [.mpv])
        XCTAssertTrue(vm.engineFallback.fellBack)
        XCTAssertEqual(vm.lastEngineFallbackReason, "decoder died")
        XCTAssertEqual(vm.pendingResumeTicks, 24_050_000_000)
        XCTAssertTrue(reporter.completed.isEmpty)
        XCTAssertFalse(reporter.allTicks.isEmpty)
        XCTAssertTrue(reporter.allTicks.allSatisfy { $0 >= 24_000_000_000 }, "\(reporter.allTicks)")
        XCTAssertNil(vm.playbackNotice)
    }

    /// Review round 1: an error mid-seek after the resume point landed
    /// (time nil, no pending resume) falls back at the last position.
    func testErrorWhileSeekingAfterResumeFallsBackAtLastPosition() async throws {
        setPlayerEngine(.mpv)
        let fake = try await makeClient()
        let reporter = TickReporter()
        let engines = EngineMaker()
        let vm = makeViewModel(client: fake, engines: engines, reporter: reporter)
        await vm.loadMedia(item: try Self.item(id: "movie-1"))
        let engine = try XCTUnwrap(engines.made.first)

        engine.emit { $0.hasRenderedFirstFrame = true; $0.isPlaying = true; $0.time = 2400 }
        engine.emit { $0.time = 2405 }
        XCTAssertEqual(vm.pendingResumeTicks, 0)
        engine.emit { $0.isSeeking = true; $0.time = nil }
        engine.emit { $0.failure = .playbackError("died mid-seek") }
        await waitUntil { vm.player != nil }

        XCTAssertNotNil(vm.player)
        XCTAssertEqual(vm.pendingResumeTicks, 24_050_000_000)
        XCTAssertTrue(reporter.allTicks.allSatisfy { $0 >= 24_000_000_000 }, "\(reporter.allTicks)")
    }

    /// An error during a skip: AVPlayer takes over where the skip was going (#1261).
    func testErrorDuringASkipFallsBackAtItsTarget() async throws {
        setPlayerEngine(.mpv)
        let fake = try await makeClient()
        let engines = EngineMaker()
        let vm = makeViewModel(client: fake, engines: engines)
        await vm.loadMedia(item: try Self.item(id: "movie-1"))
        let engine = try XCTUnwrap(engines.made.first)

        engine.emit { $0.hasRenderedFirstFrame = true; $0.isPlaying = true; $0.time = 2400 }
        vm.seekEngine(to: 2500)
        engine.emit { $0.isSeeking = true; $0.time = nil }
        engine.emit { $0.failure = .playbackError("died mid-seek") }
        await waitUntil { vm.player != nil }

        XCTAssertNotNil(vm.player)
        XCTAssertEqual(vm.pendingResumeTicks, 25_000_000_000)
        XCTAssertNil(vm.engineSeekTarget)
    }

    func testAQualityChangeDuringASkipLoadsAtItsTarget() async throws {
        setPlayerEngine(.mpv)
        let fake = try await makeClient()
        let engines = EngineMaker()
        let vm = makeViewModel(client: fake, engines: engines)
        await vm.loadMedia(item: try Self.item(id: "movie-1"))
        let first = try XCTUnwrap(engines.made.first)

        first.emit { $0.hasRenderedFirstFrame = true; $0.isPlaying = true; $0.time = 2400 }
        vm.seekEngine(to: 2500)
        first.emit { $0.isSeeking = true; $0.time = nil }
        await vm.changeQuality(.quality720p)
        await waitUntil { engines.made.count > 1 && engines.made.last?.loads.isEmpty == false }

        XCTAssertFalse(vm.engine === first)
        XCTAssertEqual(engines.made.last?.loads.map(\.start), [2500])
        XCTAssertNil(vm.engineSeekTarget)
    }

    /// Another title started during a skip begins at its own resume point.
    func testASkipDoesNotReachTheNextTitle() async throws {
        setPlayerEngine(.mpv)
        let fake = try await makeClient()
        let engines = EngineMaker()
        let vm = makeViewModel(client: fake, engines: engines)
        await vm.loadMedia(item: try Self.item(id: "movie-1"))
        engines.made.first?.emit { $0.hasRenderedFirstFrame = true; $0.isPlaying = true; $0.time = 2400 }
        vm.seekEngine(to: 2500)

        await vm.loadMedia(item: try Self.item(id: "movie-2"))

        XCTAssertEqual(engines.made.last?.loads.map(\.start), [2400])
        XCTAssertNil(vm.engineSeekTarget)
        XCTAssertEqual(vm.livePositionTicks(), 24_000_000_000)
    }

    /// The same on established playback: the mpv retry loads where the skip
    /// was going, not at the place before it and not at 0.
    func testRetryAfterErrorWhileSeekingLoadsAtTheTarget() async throws {
        setPlayerEngine(.mpv)
        let fake = try await makeClient()
        let engines = EngineMaker()
        let vm = makeViewModel(client: fake, engines: engines)
        var now = Date(timeIntervalSinceReferenceDate: 0)
        vm.engineNow = { now }
        await vm.loadMedia(item: try Self.item(id: "movie-1"))
        let first = try XCTUnwrap(engines.made.first)

        first.emit { $0.hasRenderedFirstFrame = true; $0.isPlaying = true; $0.time = 2400 }
        now += 31
        first.emit { $0.time = 2431 }
        vm.seekEngine(to: 2441)
        first.emit { $0.isSeeking = true; $0.time = nil }
        vm.seekEngine(to: 2451)
        first.emit { $0.failure = .playbackError("late") }
        // The load follows the new engine: wait for it, not the engine.
        await waitUntil { engines.made.count == 2 && vm.engine === engines.made.last && engines.made.last?.loads.isEmpty == false }

        XCTAssertEqual(engines.kinds, [.mpv, .mpv])
        XCTAssertEqual(engines.made.last?.loads.first?.start ?? 0, 2451, accuracy: 0.001)
    }

    /// Review round 1: a failure while another rebuild is in flight waits
    /// for it, leaves the policy alone meanwhile, then falls back.
    func testFailureDuringATransitionFallsBackOnceItFinishes() async throws {
        setPlayerEngine(.mpv)
        let fake = try await makeClient()
        let engines = EngineMaker()
        let vm = makeViewModel(client: fake, engines: engines)
        await vm.loadMedia(item: try Self.item(id: "movie-1"))
        let engine = try XCTUnwrap(engines.made.first)
        vm.transitionState.isTransitioning = true

        engine.emit { $0.failure = .loadFailed("bad file") }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(vm.engineFallback.fellBack)
        XCTAssertTrue(vm.engine === engine)
        XCTAssertNil(vm.player)

        vm.transitionState.isTransitioning = false
        await waitUntil { vm.player != nil }

        XCTAssertTrue(vm.engineFallback.fellBack)
        XCTAssertNil(vm.engine)
        XCTAssertNotNil(vm.player)
        let calls = await fake.calls.filter { $0.hasPrefix("getPlaybackInfo") }
        XCTAssertTrue(calls.dropFirst().first?.contains("engine:avFoundation") == true, "\(calls)")
    }

    /// Final review 6: a transition that ends and starts again before the
    /// fallback runs is waited out too; nothing is decided while one runs.
    func testFailureWaitsAgainWhenATransitionRestartsBeforeTheFallback() async throws {
        setPlayerEngine(.mpv)
        let fake = try await makeClient()
        let engines = EngineMaker()
        let vm = makeViewModel(client: fake, engines: engines)
        await vm.loadMedia(item: try Self.item(id: "movie-1"))
        let engine = try XCTUnwrap(engines.made.first)
        vm.transitionState.isTransitioning = true

        engine.emit { $0.failure = .loadFailed("bad file") }
        try await Task.sleep(for: .milliseconds(100))
        vm.transitionState.isTransitioning = false
        vm.transitionState.isTransitioning = true
        try await Task.sleep(for: .milliseconds(150))

        XCTAssertFalse(vm.engineFallback.fellBack, "decided while a transition ran")
        XCTAssertTrue(vm.engine === engine)

        vm.transitionState.isTransitioning = false
        await waitUntil { vm.player != nil }
        XCTAssertTrue(vm.engineFallback.fellBack)
        XCTAssertNotNil(vm.player)
    }

    /// Final review 6: a transition that never finishes does not strand the
    /// dead engine: past the timeout the play stops with a retryable error.
    func testFailureGivesUpWhenATransitionNeverFinishes() async throws {
        setPlayerEngine(.mpv)
        let fake = try await makeClient()
        let engines = EngineMaker()
        let vm = makeViewModel(client: fake, engines: engines)
        vm.engineFallbackTransitionTimeout = .milliseconds(200)
        await vm.loadMedia(item: try Self.item(id: "movie-1"))
        let engine = try XCTUnwrap(engines.made.first)
        vm.transitionState.isTransitioning = true

        engine.emit { $0.failure = .loadFailed("bad file") }
        await waitUntil { vm.error != nil }

        XCTAssertNotNil(vm.error)
        XCTAssertNotNil(vm.errorMessage)
        XCTAssertNil(vm.engine)
        XCTAssertEqual(engine.stopCount, 1)
        XCTAssertNil(vm.player)
        XCTAssertFalse(vm.engineFallback.fellBack)
    }

    /// Review round 1: the fallback asks for the normal AVPlayer profile even
    /// when the viewer picked a quality (no forced transcode).
    func testFallbackDoesNotForceATranscodeForAPickedQuality() async throws {
        setPlayerEngine(.mpv)
        let fake = try await makeClient()
        let engines = EngineMaker()
        let vm = makeViewModel(client: fake, engines: engines)
        await vm.loadMedia(item: try Self.item(id: "movie-1"))
        vm.selectedQuality = .quality720p

        engines.made.first?.emit { $0.failure = .loadFailed("bad file") }
        await waitUntil { vm.player != nil }

        let calls = await fake.calls.filter { $0.hasPrefix("getPlaybackInfo") }
        let fallback = try XCTUnwrap(calls.dropFirst().first, "\(calls)")
        XCTAssertTrue(fallback.contains("engine:avFoundation"), fallback)
        XCTAssertTrue(fallback.contains("forceTranscode:false"), fallback)
    }

    func testNoFirstFrameWithinFifteenSecondsFallsBack() async throws {
        setPlayerEngine(.mpv)
        let fake = try await makeClient()
        let engines = EngineMaker()
        let vm = makeViewModel(client: fake, engines: engines)
        vm.engineStartDeadline = 0.05
        await vm.loadMedia(item: try Self.item(id: "movie-1"))
        XCTAssertNotNil(vm.engineStartDeadlineTask)

        await waitUntil { vm.player != nil }

        let calls = await fake.calls.filter { $0.hasPrefix("getPlaybackInfo") }
        XCTAssertTrue(calls.last?.contains("engine:avFoundation") == true, "\(calls)")
        XCTAssertNil(vm.engine)
        XCTAssertEqual(engines.made.first?.stopCount, 1)
        XCTAssertEqual(vm.pendingResumeTicks, 24_000_000_000)
    }

    /// A first frame in time disarms the deadline.
    func testFirstFrameCancelsTheStartDeadline() async throws {
        setPlayerEngine(.mpv)
        let fake = try await makeClient()
        let engines = EngineMaker()
        let vm = makeViewModel(client: fake, engines: engines)
        vm.engineStartDeadline = 0.05
        await vm.loadMedia(item: try Self.item(id: "movie-1"))

        engines.made.first?.emit { $0.hasRenderedFirstFrame = true; $0.isPlaying = true; $0.time = 2400 }
        XCTAssertNil(vm.engineStartDeadlineTask)
        try await Task.sleep(for: .milliseconds(200))

        XCTAssertNil(vm.player)
        XCTAssertTrue(vm.engine === engines.made.first)
        let calls = await fake.calls.filter { $0.hasPrefix("getPlaybackInfo") }
        XCTAssertEqual(calls.count, 1)
    }

    func testLateErrorRetriesMPVOnceThenFallsBack() async throws {
        setPlayerEngine(.mpv)
        let fake = try await makeClient()
        let engines = EngineMaker()
        let vm = makeViewModel(client: fake, engines: engines)
        var now = Date(timeIntervalSinceReferenceDate: 0)
        vm.engineNow = { now }
        await vm.loadMedia(item: try Self.item(id: "movie-1"))
        let first = try XCTUnwrap(engines.made.first)

        first.emit { $0.hasRenderedFirstFrame = true; $0.isPlaying = true; $0.time = 2400 }
        now += 31
        first.emit { $0.time = 2431 }
        first.emit { $0.failure = .playbackError("late") }
        // The load follows the new engine: wait for it, not the engine.
        await waitUntil { engines.made.count == 2 && vm.engine === engines.made.last && engines.made.last?.loads.isEmpty == false }

        XCTAssertEqual(engines.kinds, [.mpv, .mpv])
        XCTAssertNil(vm.player)
        XCTAssertEqual(engines.made.last?.loads.first?.start ?? 0, 2431, accuracy: 0.001)
        XCTAssertEqual(first.stopCount, 1)
        XCTAssertTrue(vm.engineFallback.mpvRetried)
        XCTAssertFalse(vm.engineFallback.fellBack)

        // The retry plays well past 30 s and errors: no second retry.
        let second = try XCTUnwrap(engines.made.last)
        second.emit { $0.hasRenderedFirstFrame = true; $0.isPlaying = true; $0.time = 2431 }
        now += 300
        second.emit { $0.time = 2731 }
        second.emit { $0.failure = .playbackError("again") }
        await waitUntil { vm.player != nil }

        XCTAssertEqual(engines.kinds, [.mpv, .mpv])
        XCTAssertNil(vm.engine)
        XCTAssertNotNil(vm.player)
        let calls = await fake.calls.filter { $0.hasPrefix("getPlaybackInfo") }
        XCTAssertTrue(calls.last?.contains("engine:avFoundation") == true, "\(calls)")
    }

    /// The retry makes its engine, then waits for the server's segments, and
    /// only then loads. A slow Mac stopped the test above in that gap, where
    /// nothing is loaded yet (#1075); held there, the viewer's position is
    /// already kept and is where the load starts.
    func testTheRetryKeepsThePositionWhileTheServerIsSlow() async throws {
        setPlayerEngine(.mpv)
        let fake = try await makeClient()
        let engines = EngineMaker()
        let vm = makeViewModel(client: fake, engines: engines)
        var now = Date(timeIntervalSinceReferenceDate: 0)
        vm.engineNow = { now }
        await vm.loadMedia(item: try Self.item(id: "movie-1"))
        let first = try XCTUnwrap(engines.made.first)
        await fake.configure { $0.holds = ["getMediaSegments"] }

        first.emit { $0.hasRenderedFirstFrame = true; $0.isPlaying = true; $0.time = 2400 }
        now += 31
        first.emit { $0.time = 2431 }
        first.emit { $0.failure = .playbackError("late") }
        for _ in 0..<1500 {
            if await fake.isHolding("getMediaSegments") { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        let second = try XCTUnwrap(engines.made.last)
        XCTAssertFalse(second === first)
        XCTAssertTrue(vm.engine === second)
        XCTAssertTrue(second.loads.isEmpty, "the engine is there before its load")
        XCTAssertEqual(vm.pendingResumeTicks, 24_310_000_000)

        await fake.release("getMediaSegments")
        await waitUntil { !second.loads.isEmpty }
        XCTAssertEqual(second.loads.map(\.start), [2431])
    }

    /// Review focus 5: a fallback whose title the viewer has already left
    /// does nothing, and the next title tries mpv again.
    func testStaleFallbackIsIgnoredAndNextPlayTriesMPV() async throws {
        setPlayerEngine(.mpv)
        let fake = try await makeClient()
        let engines = EngineMaker()
        let vm = makeViewModel(client: fake, engines: engines)
        await vm.loadMedia(item: try Self.item(id: "movie-1"))
        let first = try XCTUnwrap(engines.made.first)

        // The failure lands; before its rebuild runs, the viewer starts the
        // next title.
        first.emit { $0.failure = .loadFailed("bad file") }
        await vm.loadMedia(item: try Self.item(id: "movie-2"))
        try await Task.sleep(for: .milliseconds(100))

        // movie-2 asks twice (the fake's source is named movie-1, so the
        // track pass asks again); movie-1 is never rebuilt.
        let calls = await fake.calls.filter { $0.hasPrefix("getPlaybackInfo") }
        XCTAssertEqual(calls.filter { $0.contains("itemId:movie-1") }.count, 1, "\(calls)")
        XCTAssertTrue(calls.contains { $0.contains("itemId:movie-2") }, "\(calls)")
        XCTAssertTrue(calls.allSatisfy { $0.contains("engine:mpv") }, "\(calls)")
        XCTAssertEqual(engines.kinds, [.mpv, .mpv])
        XCTAssertTrue(vm.engine === engines.made.last)
        XCTAssertNil(vm.player)
        XCTAssertFalse(vm.engineFallback.fellBack)
        XCTAssertNil(vm.lastEngineFallbackReason)
        XCTAssertEqual(vm.currentItem?.id, "movie-2")
    }

    /// Carried from the Task 6 review: an engine error, or a skip seek that
    /// ends with the clock still inside the segment, must not leave the
    /// skip guard suppressing the button or auto-skip.
    func testEngineErrorClearsTheSkipGuard() {
        let (vm, engine) = makeSkippingViewModel()
        engine.emit { $0.time = 15 }
        XCTAssertEqual(vm.engineSkippedSegmentID, "intro")

        engine.emit { $0.failure = .playbackError("x") }

        XCTAssertNil(vm.engineSkippedSegmentID)
    }

    func testSkipSeekThatDoesNotLandSkipsAgain() {
        let (vm, engine) = makeSkippingViewModel()
        engine.emit { $0.time = 15 }
        engine.emit { $0.time = 15.5 }
        XCTAssertEqual(engine.seeks, [70])

        // mpv ran the seek and came back inside the intro.
        engine.emit { $0.isSeeking = true; $0.time = nil }
        engine.emit { $0.isSeeking = false }
        XCTAssertNil(vm.engineSkippedSegmentID)
        engine.emit { $0.time = 16 }

        XCTAssertEqual(engine.seeks, [70, 70])
    }

    // MARK: - Speed

    /// The Speed pick lasts the session (#1070): AVPlayer taking over from
    /// mpv plays at it, not at 1x.
    func testASpeedPickSurvivesTheFallbackToAVPlayer() async throws {
        setPlayerEngine(.mpv)
        let fake = try await makeClient()
        let engines = EngineMaker()
        let vm = makeViewModel(client: fake, engines: engines)
        await vm.loadMedia(item: try Self.item(id: "movie-1"))

        vm.setPlaybackSpeed(1.5)
        XCTAssertEqual(engines.made.first?.rate, 1.5)
        engines.made.first?.emit { $0.failure = .loadFailed("bad file") }

        await assertAVPlayerPlaysAt(1.5, in: vm)
    }

    /// A quality change rebuilds the player (#1070).
    func testASpeedPickSurvivesAQualityChange() async throws {
        setPlayerEngine(.apple)
        let fake = try await makeClient()
        let vm = makeViewModel(client: fake, engines: EngineMaker())
        // Its file doesn't exist, so it would go on recovering during later tests.
        defer { vm.beginStop() }
        await vm.loadMedia(item: try Self.item(id: "movie-1"))
        await waitUntil { vm.player != nil }
        let before = vm.player

        vm.setPlaybackSpeed(1.5)
        await vm.changeQuality(.quality720p)

        await assertAVPlayerPlaysAt(1.5, in: vm, otherThan: before)
    }

    /// Reads the speed of the first player that is not `old`, in the turn it
    /// is seen: the fake's file does not exist, so AVPlayer's own recovery
    /// can replace (and briefly nil) the player at any await after that.
    private func assertAVPlayerPlaysAt(
        _ speed: Float, in vm: PlayerViewModel, otherThan old: AVPlayer? = nil, file: StaticString = #filePath, line: UInt = #line
    ) async {
        var seen: Float?
        await waitUntil {
            guard let player = vm.player, player !== old else { return false }
            seen = PlaybackSpeed.current(of: player)
            return true
        }
        XCTAssertEqual(seen, speed, file: file, line: line)
    }

    // MARK: - Helpers

    private static let staticURL = URL(fileURLWithPath: "/nonexistent/sashimi-mpv-fallback.mkv")

    private func makeSkippingViewModel() -> (PlayerViewModel, FakePlaybackEngine) {
        let saved = PlaybackSettings.shared.autoSkipIntro
        PlaybackSettings.shared.autoSkipIntro = true
        addTeardownBlock { @MainActor in PlaybackSettings.shared.autoSkipIntro = saved }
        let vm = PlayerViewModel(client: JellyfinClient(), reporter: TickReporter())
        let engine = FakePlaybackEngine(kind: .mpv)
        vm.engine = engine
        engine.emit { $0.duration = 1400 }
        vm.segments = [MediaSegmentDto(id: "intro", type: .intro, startSeconds: 10, endSeconds: 70)]
        vm.setupSegmentTracking()
        return (vm, engine)
    }

    private func makeViewModel(
        client: FakeMediaServerClient,
        engines: EngineMaker,
        reporter: TickReporter? = nil
    ) -> PlayerViewModel {
        let vm = PlayerViewModel(client: client, reporter: reporter ?? TickReporter())
        vm.makePlaybackEngine = { engines.make($0) }
        vm.mpvAvailable = true
        vm.displaySupportsDolbyVision = { false }
        return vm
    }

    /// A movie resumed at 40:00 with an SDR video stream.
    private static func item(id: String) throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data(#"""
            {"Id":"\#(id)","Name":"m","Type":"Movie","RunTimeTicks":72000000000,
             "UserData":{"PlaybackPositionTicks":24000000000},
             "MediaStreams":[{"Type":"Video","Index":0,"VideoRangeType":"SDR"}]}
            """#.utf8))
    }

    private func makeClient() async throws -> FakeMediaServerClient {
        let source = try JSONDecoder().decode(MediaSourceInfo.self, from: Data(#"""
            {"Id":"movie-1","Container":"mkv","SupportsDirectPlay":true,"MediaStreams":[
             {"Type":"Video","Index":0,"VideoRangeType":"SDR"},
             {"Type":"Audio","Index":1,"Language":"eng","IsDefault":true}]}
            """#.utf8))
        let items = try ["movie-1": Self.item(id: "movie-1"), "movie-2": Self.item(id: "movie-2")]
        let fake = FakeMediaServerClient(kind: .jellyfin)
        await fake.configure {
            $0.items = items
            $0.playbackInfo = PlaybackInfoResponse(mediaSources: [source], playSessionId: "session-1")
            $0.playbackURL = Self.staticURL
        }
        return fake
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<1500 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// Hands out a fresh fake engine per request and records what was asked.
@MainActor
private final class EngineMaker {
    private(set) var kinds: [PlaybackEngineKind] = []
    private(set) var made: [FakePlaybackEngine] = []

    func make(_ kind: PlaybackEngineKind) -> (any PlaybackEngine)? {
        kinds.append(kind)
        let engine = FakePlaybackEngine(kind: kind)
        made.append(engine)
        return engine
    }
}

/// Records every position a report carries.
@MainActor
private final class TickReporter: PlayerPlaybackReporting {
    private(set) var allTicks: [Int64] = []
    private(set) var completed: [Int64] = []

    func reset() {}
    func prepareStopped(itemID: String, positionTicks: Int64, playSessionID: String?) { allTicks.append(positionTicks) }
    func start(itemID: String, positionTicks: Int64, playSessionID: String?, playMethod: String) async {
        allTicks.append(positionTicks)
    }
    func progress(itemID: String, positionTicks: Int64, isPaused: Bool, playSessionID: String?) async {
        allTicks.append(positionTicks)
    }
    func stopped(itemID: String, positionTicks: Int64, playSessionID: String?) async { allTicks.append(positionTicks) }
    func completed(itemID: String, positionTicks: Int64, playSessionID: String?) async {
        allTicks.append(positionTicks)
        completed.append(positionTicks)
    }
}
