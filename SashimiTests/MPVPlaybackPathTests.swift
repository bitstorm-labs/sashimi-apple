import Combine
import XCTest
@testable import Sashimi

/// The view model's mpv path (mpv plan 1, Task 6): which engine a title is
/// negotiated for, what reaches the engine, and how its state drives
/// readiness, resume and end of item. AVPlayer stays the path under Apple.
@MainActor
final class MPVPlaybackPathTests: XCTestCase {
    private let itemID = "movie-1"

    func testMPVSettingRequestsMPVProfileAndLoadsStaticURLAtResumePoint() async throws {
        setPlayerEngine(.mpv)
        let (fake, item) = try await makeClient(itemStreams: Self.sdrStreams)
        let engine = FakePlaybackEngine(kind: .mpv)
        let vm = makeViewModel(client: fake, engine: engine)
        // An image subtitle pick: AVPlayer would ask the server to burn it in.
        vm.sessionSubtitlePreference = .init(language: "eng", displayTitle: "English PGS", isExternal: false)

        await vm.loadMedia(item: item)

        let calls = await fake.calls.filter { $0.hasPrefix("getPlaybackInfo") }
        XCTAssertFalse(calls.isEmpty)
        XCTAssertTrue(calls.allSatisfy { $0.contains("engine:mpv") }, "\(calls)")
        XCTAssertTrue(calls.allSatisfy { $0.contains("subtitleStreamIndex:-1") }, "\(calls)")
        XCTAssertEqual(engine.loads.first?.start, 2400)
        XCTAssertEqual(engine.loads.first?.url, Self.staticURL)
        XCTAssertEqual(engine.loads.count, 1)
        XCTAssertEqual(engine.playCount, 1)
        XCTAssertNil(vm.player)
        XCTAssertNil(vm.hlsPlaylistLoader)
        XCTAssertTrue(vm.engine === engine)
        XCTAssertEqual(vm.activeEngineKind, .mpv)
        XCTAssertNil(vm.error)
    }

    func testAppleSettingKeepsTheAVPlayerPath() async throws {
        setPlayerEngine(.apple)
        let (fake, item) = try await makeClient(itemStreams: Self.sdrStreams)
        var madeEngines = 0
        let vm = makeViewModel(client: fake, engine: FakePlaybackEngine(kind: .mpv))
        vm.makePlaybackEngine = { _ in madeEngines += 1; return FakePlaybackEngine(kind: .mpv) }
        // The test file doesn't exist, so AVPlayer can fail and be torn down
        // before loadMedia returns: record that one was built at all.
        var builtPlayer = false
        let watch = vm.$player.sink { if $0 != nil { builtPlayer = true } }
        defer { watch.cancel() }

        await vm.loadMedia(item: item)

        let calls = await fake.calls.filter { $0.hasPrefix("getPlaybackInfo") }
        XCTAssertTrue(calls.allSatisfy { $0.contains("engine:avFoundation") }, "\(calls)")
        XCTAssertEqual(madeEngines, 0)
        XCTAssertNil(vm.engine)
        XCTAssertTrue(builtPlayer)
        XCTAssertEqual(vm.activeEngineKind, .avFoundation)
    }

    /// Device checks read what mpv parsed from the log: one line per load,
    /// counts and ids only.
    func testEngineMediaLineIsWrittenOncePerLoadWithCounts() async throws {
        setPlayerEngine(.mpv)
        let (fake, item) = try await makeClient(itemStreams: Self.sdrStreams)
        let engine = FakePlaybackEngine(kind: .mpv)
        let vm = makeViewModel(client: fake, engine: engine)
        var lines: [String] = []
        vm.diagObserver = { _, fields in
            if fields.contains("phase=engine-media") { lines.append(fields.joined(separator: " ")) }
        }
        await vm.loadMedia(item: item)

        // Video info alone, or tracks alone, is not yet the whole picture.
        engine.emit { $0.videoInfo = EngineVideoInfo(width: 3840, height: 2160, transfer: "pq", primaries: "bt.2020", fps: 23.976) }
        XCTAssertTrue(lines.isEmpty)
        let track = { (id: Int, kind: EngineTrack.Kind) in
            EngineTrack(id: id, kind: kind, language: "eng", title: "secret title", codec: nil, channels: nil,
                        isDefault: false, isForced: false, isExternal: false, containerIndex: nil)
        }
        engine.emit {
            $0.audioTracks = [track(1, .audio), track(2, .audio)]
            $0.subtitleTracks = [track(3, .subtitle)]
            $0.selectedAudioTrackID = 1
            $0.chapters = [EngineChapter(title: "secret", startSeconds: 0), EngineChapter(title: nil, startSeconds: 60)]
            $0.decodePath = "videotoolbox"
        }
        engine.emit { $0.time = 5 }

        XCTAssertEqual(lines.count, 1, "\(lines)")
        let line = lines.first ?? ""
        for expected in ["video=3840x2160", "fps=23.98", "hwdec=videotoolbox", "audioTracks=2", "subtitleTracks=1",
                         "audioID=1", "subtitleID=nil", "chapters=2"] {
            XCTAssertTrue(line.contains(expected), "\(expected) missing from \(line)")
        }
        XCTAssertFalse(line.contains("secret"))
    }

    /// Review focus 4: Continue Watching, Top Shelf and Plex hand over items
    /// without streams. Under Automatic on a Dolby Vision display, the
    /// response's DV source is re-decided onto AVPlayer before it plays.
    func testAutomaticRedecidesFromResponseWhenItemHasNoStreams() async throws {
        setPlayerEngine(.automatic)
        let (fake, item) = try await makeClient(itemStreams: nil, sourceRange: "DOVIWithHDR10")
        var madeEngines = 0
        let vm = makeViewModel(client: fake, engine: FakePlaybackEngine(kind: .mpv))
        vm.makePlaybackEngine = { _ in madeEngines += 1; return FakePlaybackEngine(kind: .mpv) }
        vm.displaySupportsDolbyVision = { true }

        await vm.loadMedia(item: item)

        let calls = await fake.calls.filter { $0.hasPrefix("getPlaybackInfo") }
        XCTAssertTrue(calls.first?.contains("engine:mpv") == true, "\(calls)")
        XCTAssertTrue(calls.dropFirst().contains { $0.contains("engine:avFoundation") }, "\(calls)")
        XCTAssertTrue(calls.last?.contains("engine:avFoundation") == true, "\(calls)")
        XCTAssertEqual(madeEngines, 0)
        XCTAssertNotNil(vm.player)
        XCTAssertNil(vm.engine)
    }

    /// Original picked on mpv, then the response re-decides the play onto
    /// AVPlayer: the re-decided request must carry Auto's caps (here the
    /// Settings cap) and no forced direct play, not Original's uncapped ask.
    func testRedecidedOffMPVOriginalRequestsWithAutoCaps() async throws {
        setPlayerEngine(.automatic)
        let savedCap = PlaybackSettings.shared.maxBitrate
        PlaybackSettings.shared.maxBitrate = 8_000_000
        defer { PlaybackSettings.shared.maxBitrate = savedCap }
        let (fake, item) = try await makeClient(itemStreams: nil, sourceRange: "DOVIWithHDR10")
        let vm = makeViewModel(client: fake, engine: FakePlaybackEngine(kind: .mpv))
        vm.displaySupportsDolbyVision = { true }
        vm.selectedQuality = .original

        try? await vm.setupPlayer(for: item)

        let calls = await fake.calls.filter { $0.hasPrefix("getPlaybackInfo") }
        XCTAssertTrue(calls.first?.contains("engine:mpv") == true, "\(calls)")
        let redecided = calls.dropFirst()
        XCTAssertFalse(redecided.isEmpty, "\(calls)")
        XCTAssertTrue(redecided.allSatisfy {
            $0.contains("engine:avFoundation") && $0.contains("maxBitrate:8000000") && $0.contains("forceDirectPlay:false")
        }, "\(calls)")
        XCTAssertEqual(vm.selectedQuality, .auto)
        XCTAssertEqual(vm.activeBitrateCap, 8_000_000)
    }

    /// The same item on a non-DV display stays on mpv after the re-decision.
    func testAutomaticKeepsMPVWhenTheResponseSaysSoToo() async throws {
        setPlayerEngine(.automatic)
        let (fake, item) = try await makeClient(itemStreams: nil, sourceRange: "DOVIWithHDR10")
        let engine = FakePlaybackEngine(kind: .mpv)
        let vm = makeViewModel(client: fake, engine: engine)
        vm.displaySupportsDolbyVision = { false }

        await vm.loadMedia(item: item)

        let calls = await fake.calls.filter { $0.hasPrefix("getPlaybackInfo") }
        XCTAssertTrue(calls.allSatisfy { $0.contains("engine:mpv") }, "\(calls)")
        XCTAssertTrue(vm.engine === engine)
        XCTAssertNil(vm.player)
    }

    func testFirstFrameMakesPlayerReadyAndLandedResumeClearsPending() async throws {
        setPlayerEngine(.mpv)
        let (fake, item) = try await makeClient(itemStreams: Self.sdrStreams)
        let engine = FakePlaybackEngine(kind: .mpv)
        let vm = makeViewModel(client: fake, engine: engine)
        await vm.loadMedia(item: item)
        XCTAssertFalse(vm.isPlayerReady)
        XCTAssertEqual(vm.pendingResumeTicks, 24_000_000_000)

        // Still seeking to the resume point: nothing lands yet.
        engine.emit { $0.time = 3; $0.isSeeking = true }
        XCTAssertEqual(vm.pendingResumeTicks, 24_000_000_000)

        engine.emit { $0.hasRenderedFirstFrame = true; $0.isSeeking = false; $0.isPlaying = true; $0.time = 2399 }

        XCTAssertTrue(vm.isPlayerReady)
        XCTAssertEqual(vm.pendingResumeTicks, 0)
    }

    /// Review focus 3, end to end: `eof-reached` toggling true twice (a seek
    /// back near the end, `keep-open=yes`) completes the item once. Both the
    /// rising edge and `isHandlingEnd` hold this; the edge alone is pinned by
    /// `testEngineEndActsOnlyOnTheRisingEdge`.
    func testEndOfFileCompletesOnce() async throws {
        setPlayerEngine(.mpv)
        let (fake, item) = try await makeClient(itemStreams: Self.sdrStreams)
        let engine = FakePlaybackEngine(kind: .mpv)
        let reporter = CompletionReporter()
        let vm = makeViewModel(client: fake, engine: engine, reporter: reporter)
        await vm.loadMedia(item: item)
        engine.emit { $0.hasRenderedFirstFrame = true; $0.time = 7199; $0.duration = 7200 }

        engine.emit { $0.didEnd = true }
        engine.emit { $0.didEnd = false; $0.time = 7190 }
        engine.emit { $0.didEnd = true; $0.time = 7200 }
        await waitUntil { !reporter.completedTicks.isEmpty }
        for _ in 0..<20 { await Task.yield() }

        XCTAssertEqual(reporter.completedTicks.count, 1)
    }

    /// The edge on its own: with `isHandlingEnd` reset after the first end
    /// (as a new load does), a later state that still says ended (a pause,
    /// a clock tick on the held last frame) must not end the item again.
    func testEngineEndActsOnlyOnTheRisingEdge() async throws {
        setPlayerEngine(.mpv)
        let (fake, item) = try await makeClient(itemStreams: Self.sdrStreams)
        let engine = FakePlaybackEngine(kind: .mpv)
        let reporter = CompletionReporter()
        let vm = makeViewModel(client: fake, engine: engine, reporter: reporter)
        await vm.loadMedia(item: item)
        engine.emit { $0.hasRenderedFirstFrame = true; $0.time = 7199; $0.duration = 7200 }

        engine.emit { $0.didEnd = true; $0.time = 7200 }
        await waitUntil { !reporter.completedTicks.isEmpty }
        vm.isHandlingEnd = false
        engine.emit { $0.isPlaying = false }
        for _ in 0..<20 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(reporter.completedTicks.count, 1)
    }

    /// Final review 1: mpv's first frame lands near the resume point (its
    /// keyframe before 40:00). Pending clears; reports use the engine's clock.
    func testResumeLandingNearTheTargetClearsPendingOnFirstFrame() async throws {
        let (vm, engine, reporter) = try await loadedResumedMovie()

        engine.emit { $0.hasRenderedFirstFrame = true; $0.isPlaying = true; $0.time = 2395 }
        XCTAssertEqual(vm.pendingResumeTicks, 0)
        engine.emit { $0.time = 2396 }
        await vm.reportProgress()

        XCTAssertEqual(reporter.progressTicks.last, 23_960_000_000)
    }

    /// Final review 1: a landing far from the target (a transcode's grid, a
    /// server that ignored `start=`) still ends the pending window, or every
    /// report would resend 40:00 for the whole session.
    func testResumeLandingFarFromTheTargetStillClearsPendingOnFirstFrame() async throws {
        let (vm, engine, reporter) = try await loadedResumedMovie()

        engine.emit { $0.hasRenderedFirstFrame = true; $0.isPlaying = true; $0.time = 2300 }
        engine.emit { $0.time = 2310 }
        await vm.reportProgress()

        XCTAssertEqual(vm.pendingResumeTicks, 0)
        XCTAssertEqual(reporter.progressTicks.last, 23_100_000_000)
    }

    /// Final review 2: mpv on a Metal layer does not hold off the
    /// screensaver as AVPlayer does, so the view model asks while it plays.
    func testEngineKeepsTheScreenAwakeOnlyWhilePlaying() async throws {
        let (vm, engine, _) = try await loadedResumedMovie()
        XCTAssertFalse(vm.keepsScreenAwake)

        engine.emit { $0.hasRenderedFirstFrame = true; $0.isPlaying = true; $0.time = 2400 }
        XCTAssertTrue(vm.keepsScreenAwake)
        engine.emit { $0.isPlaying = false }
        XCTAssertFalse(vm.keepsScreenAwake, "paused")
        engine.emit { $0.isPlaying = true }
        XCTAssertTrue(vm.keepsScreenAwake)
        engine.emit { $0.didEnd = true }
        XCTAssertFalse(vm.keepsScreenAwake, "ended")
        engine.emit { $0.didEnd = false }
        XCTAssertTrue(vm.keepsScreenAwake)

        vm.retireEngine()
        XCTAssertFalse(vm.keepsScreenAwake, "engine gone")
    }

    /// Final review 4: an mpv choice stored while the hidden row was offered
    /// does not count once the row is hidden again.
    func testStoredMPVWithTheRowHiddenPlaysOnApple() async throws {
        setPlayerEngine(.mpv, offered: false)
        let (fake, item) = try await makeClient(itemStreams: Self.sdrStreams)
        var madeEngines = 0
        let vm = makeViewModel(client: fake, engine: FakePlaybackEngine(kind: .mpv))
        vm.makePlaybackEngine = { _ in madeEngines += 1; return FakePlaybackEngine(kind: .mpv) }

        await vm.loadMedia(item: item)

        let calls = await fake.calls.filter { $0.hasPrefix("getPlaybackInfo") }
        XCTAssertTrue(calls.allSatisfy { $0.contains("engine:avFoundation") }, "\(calls)")
        XCTAssertEqual(madeEngines, 0)
        XCTAssertNil(vm.engine)
        XCTAssertEqual(vm.activeEngineKind, .avFoundation)
    }

    /// Final review 9: subtitles off for this play loads mpv with them off,
    /// so a default- or forced-flagged track cannot appear.
    func testSubtitlesOffLoadsTheEngineWithSubtitlesOff() async throws {
        setSubtitlesEnabled(false)
        let (vm, engine, _) = try await loadedResumedMovie()
        XCTAssertNil(vm.sessionSubtitlePreference)
        XCTAssertEqual(engine.loads.first?.subtitlesOff, true)
    }

    /// A subtitle on (Settings or this session's pick) leaves mpv's default.
    func testSubtitlesOnLeavesTheEnginesDefault() async throws {
        setSubtitlesEnabled(true)
        let (_, engine, _) = try await loadedResumedMovie()
        XCTAssertEqual(engine.loads.first?.subtitlesOff, false)
    }

    /// Final review 12: before the engine's first frame Now Playing shows
    /// where it starts, not the server's saved position.
    func testNowPlayingBeforeTheFirstFrameUsesTheEngineStartNotUserData() async throws {
        setPlayerEngine(.mpv)
        let (fake, item) = try await makeClient(itemStreams: Self.sdrStreams)
        let engine = FakePlaybackEngine(kind: .mpv)
        let vm = makeViewModel(client: fake, engine: engine)
        await vm.loadMedia(item: item, startFromBeginning: true)
        XCTAssertEqual(vm.pendingResumeTicks, 0)
        XCTAssertEqual(vm.nowPlayingElapsedSeconds(item: item), 0)

        let resumed = makeViewModel(client: fake, engine: FakePlaybackEngine(kind: .mpv))
        await resumed.loadMedia(item: item)
        XCTAssertEqual(resumed.nowPlayingElapsedSeconds(item: item), 2400)
    }

    /// An end reported by an engine from an attempt that has been replaced
    /// completes nothing.
    func testEngineStateFromAStaleGenerationIsIgnored() async throws {
        setPlayerEngine(.mpv)
        let (fake, item) = try await makeClient(itemStreams: Self.sdrStreams)
        let engine = FakePlaybackEngine(kind: .mpv)
        let vm = makeViewModel(client: fake, engine: engine)
        await vm.loadMedia(item: item)

        vm.engineStateChanged(
            PlaybackEngineState(time: 2400, hasRenderedFirstFrame: true),
            generation: PlayerViewModel.PlaybackGeneration(itemID: itemID, attempt: vm.playbackAttempt - 1)
        )

        XCTAssertFalse(vm.isPlayerReady)
        XCTAssertEqual(vm.pendingResumeTicks, 24_000_000_000)
    }

    /// Carried from Task 3: engine ticks still inside the intro after an
    /// auto-skip (mpv has not applied the seek yet) must not seek again; a
    /// later return into the intro skips it again.
    func testAutoSkipSeeksOnceUntilTheEngineLeavesTheSegment() async {
        let saved = PlaybackSettings.shared.autoSkipIntro
        PlaybackSettings.shared.autoSkipIntro = true
        defer { PlaybackSettings.shared.autoSkipIntro = saved }
        let vm = PlayerViewModel(client: JellyfinClient(), reporter: CompletionReporter())
        let engine = FakePlaybackEngine(kind: .mpv)
        vm.engine = engine
        engine.emit { $0.duration = 1400 }
        vm.segments = [MediaSegmentDto(id: "intro", type: .intro, startSeconds: 10, endSeconds: 70)]
        vm.setupSegmentTracking()

        engine.emit { $0.time = 15 }
        engine.emit { $0.time = 15.5 }
        engine.emit { $0.time = 16 }
        XCTAssertEqual(engine.seeks, [70])
        XCTAssertFalse(vm.showingSkipButton)

        engine.emit { $0.time = 70.2 }
        engine.emit { $0.time = 20 }
        XCTAssertEqual(engine.seeks, [70, 70])
    }

    // MARK: - Helpers

    private static let staticURL = URL(fileURLWithPath: "/nonexistent/sashimi-mpv-test.mkv")
    private static let sdrStreams = #"[{"Type":"Video","Index":0,"VideoRangeType":"SDR"}]"#

    private func setSubtitlesEnabled(_ enabled: Bool) {
        let saved = PlaybackSettings.shared.subtitlesEnabled
        PlaybackSettings.shared.subtitlesEnabled = enabled
        addTeardownBlock { @MainActor in PlaybackSettings.shared.subtitlesEnabled = saved }
    }

    /// The resumed movie loaded on mpv, before its first frame.
    private func loadedResumedMovie() async throws -> (PlayerViewModel, FakePlaybackEngine, CompletionReporter) {
        setPlayerEngine(.mpv)
        let (fake, item) = try await makeClient(itemStreams: Self.sdrStreams)
        let engine = FakePlaybackEngine(kind: .mpv)
        let reporter = CompletionReporter()
        let vm = makeViewModel(client: fake, engine: engine, reporter: reporter)
        await vm.loadMedia(item: item)
        XCTAssertEqual(vm.pendingResumeTicks, 24_000_000_000)
        return (vm, engine, reporter)
    }

    private func makeViewModel(
        client: FakeMediaServerClient,
        engine: FakePlaybackEngine,
        reporter: CompletionReporter? = nil
    ) -> PlayerViewModel {
        let vm = PlayerViewModel(client: client, reporter: reporter ?? CompletionReporter())
        vm.makePlaybackEngine = { _ in engine }
        vm.mpvAvailable = true
        vm.displaySupportsDolbyVision = { false }
        return vm
    }

    /// A movie resumed at 40:00, served as a direct-play MKV whose source
    /// carries video, English audio and an English PGS subtitle.
    private func makeClient(itemStreams: String?, sourceRange: String = "SDR") async throws -> (FakeMediaServerClient, BaseItemDto) {
        let streamsField = itemStreams.map { #","MediaStreams":\#($0)"# } ?? ""
        let item = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"""
            {"Id":"movie-1","Name":"m","Type":"Movie","RunTimeTicks":72000000000,
             "UserData":{"PlaybackPositionTicks":24000000000}\#(streamsField)}
            """#.utf8))
        let source = try JSONDecoder().decode(MediaSourceInfo.self, from: Data(#"""
            {"Id":"movie-1","Container":"mkv","SupportsDirectPlay":true,"MediaStreams":[
             {"Type":"Video","Index":0,"VideoRangeType":"\#(sourceRange)"},
             {"Type":"Audio","Index":1,"Language":"eng","IsDefault":true},
             {"Type":"Subtitle","Index":2,"Codec":"PGSSUB","Language":"eng","DisplayTitle":"English PGS"}]}
            """#.utf8))
        let fake = FakeMediaServerClient(kind: .jellyfin)
        await fake.configure {
            $0.items = ["movie-1": item]
            $0.playbackInfo = PlaybackInfoResponse(mediaSources: [source], playSessionId: "session-1")
            $0.playbackURL = Self.staticURL
        }
        return (fake, item)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// Records completions and progress; every other report is dropped.
@MainActor
private final class CompletionReporter: PlayerPlaybackReporting {
    private(set) var completedTicks: [Int64] = []
    private(set) var progressTicks: [Int64] = []

    func reset() {}
    func prepareStopped(itemID: String, positionTicks: Int64, playSessionID: String?) {}
    func start(itemID: String, positionTicks: Int64, playSessionID: String?, playMethod: String) async {}
    func progress(itemID: String, positionTicks: Int64, isPaused: Bool, playSessionID: String?) async {
        progressTicks.append(positionTicks)
    }
    func stopped(itemID: String, positionTicks: Int64, playSessionID: String?) async {}
    func completed(itemID: String, positionTicks: Int64, playSessionID: String?) async {
        completedTicks.append(positionTicks)
    }
}
