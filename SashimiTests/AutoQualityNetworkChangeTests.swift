import AVFoundation
import XCTest
@testable import Sashimi

/// #1089: an Auto stream started on Wi-Fi kept its Wi-Fi quality, up to the
/// untouched 4K file, after the device moved to cellular. Driven through a
/// real load on a fake engine, so nothing here depends on a network.
@MainActor
final class AutoQualityNetworkChangeTests: XCTestCase {
    private let monitor = NetworkConnectionMonitor.shared
    private let settings = PlaybackSettings.shared
    private var saved = (maxBitrate: 0, forceDirectPlay: false)
    private var suite = ""
    private var players: [PlayerViewModel] = []

    override func setUp() async throws {
        try await super.setUp()
        saved = (settings.maxBitrate, settings.forceDirectPlay)
        settings.maxBitrate = 0
        settings.forceDirectPlay = false
        setPlayerEngine(.mpv)
        suite = "network-change-\(UUID().uuidString)"
        monitor.setMeteredForTesting(false)
    }

    override func tearDown() async throws {
        players.forEach { $0.beginStop() }
        players = []
        monitor.setMeteredForTesting(nil)
        settings.maxBitrate = saved.maxBitrate
        settings.forceDirectPlay = saved.forceDirectPlay
        UserDefaults().removePersistentDomain(forName: suite)
        try await super.tearDown()
    }

    // MARK: - Onto a metered network

    func testAnAutoStreamFollowsTheDeviceOntoCellular() async throws {
        for kind in [ServerKind.jellyfin, .plex] {
            let play = try await playing(kind: kind)
            XCTAssertEqual(play.vm.activeBitrateCap, 100_000_000, "\(kind)")
            let audio = PlayerViewModel.AudioPreference(language: "jpn", displayName: "Japanese")
            play.vm.sessionAudioPreference = audio
            play.vm.sessionPlaybackSpeed = 1.5
            play.engines.last.emit { $0.time = 3000 }

            await goCellular(play)
            await wait { play.engines.all.count == 2 && play.engines.last.loads.count == 1 }

            XCTAssertEqual(play.engines.all.count, 2, "\(kind): one rebuild")
            XCTAssertEqual(play.vm.activeBitrateCap, 4_000_000, "\(kind): at the metered cap")
            XCTAssertEqual(play.engines.last.loads.first?.start, 3000, "\(kind): where the viewer was")
            XCTAssertEqual(play.engines.last.rate, 1.5, "\(kind)")
            XCTAssertEqual(play.vm.sessionAudioPreference, audio, "\(kind)")
            let tracks = await play.client.lastTracks
            XCTAssertEqual(tracks?.audioStreamIndex, 2, "\(kind): the picked audio is asked for")
            XCTAssertEqual(play.vm.selectedQuality, .auto, "\(kind)")
            XCTAssertNil(play.vm.error, "\(kind)")

            // Already at the cap: nothing more happens.
            start(play.engines.last, at: 3001)
            try await Task.sleep(for: .milliseconds(600))
            XCTAssertEqual(play.engines.all.count, 2, "\(kind)")
            monitor.setMeteredForTesting(false)
        }
    }

    /// The tier came from a stall, not the viewer, and is above the cap.
    func testATierAutoSteppedDownToFollowsToo() async throws {
        let play = try await playing()
        play.vm.selectedQuality = .quality1080p
        play.vm.autoSteppedDown = true
        play.vm.activeBitrateCap = 10_000_000
        await goCellular(play)
        await wait { play.vm.activeBitrateCap == 4_000_000 }
        XCTAssertEqual(play.vm.activeBitrateCap, 4_000_000)
        XCTAssertEqual(play.vm.selectedQuality, .auto)
    }

    func testABriefDropOffWiFiChangesNothing() async throws {
        let play = try await playing()
        play.vm.networkSettleTime = .seconds(2)
        await goCellular(play)
        try await Task.sleep(for: .milliseconds(150))
        await returnToWiFi(play)
        try await Task.sleep(for: .milliseconds(2500))
        XCTAssertEqual(play.engines.all.count, 1)

        await goCellular(play)
        await wait { play.engines.all.count == 2 }
        XCTAssertEqual(play.engines.all.count, 2, "a move that lasts is followed")
    }

    // MARK: - Left alone

    func testAQualityTheViewerPickedStays() async throws {
        let picked = try await playing()
        picked.vm.selectedQuality = .quality1080p
        let original = try await playing()
        original.vm.selectedQuality = .original
        let capped = try await playing()
        settings.maxBitrate = 20_000_000
        for play in [picked, original, capped] { await goCellular(play) }
        try await Task.sleep(for: .milliseconds(800))
        for play in [picked, original, capped] { XCTAssertEqual(play.engines.all.count, 1) }
    }

    func testForceDirectPlayStays() async throws {
        settings.forceDirectPlay = true
        try await assertNoRebuild(try await playing())
    }

    /// The next title would be direct played on cellular too.
    func testAFileUnderTheCapStays() async throws {
        try await assertNoRebuild(try await playing(sourceBitrate: 3_000_000))
    }

    func testAFinishedTitleStays() async throws {
        let play = try await playing()
        play.vm.playbackEnded = true
        try await assertNoRebuild(play)
    }

    func testADownloadStays() async throws {
        let play = try await playing()
        play.vm.isOfflinePlayback = true
        try await assertNoRebuild(play)
    }

    // MARK: - Waits for the right moment

    /// A rebuild starts playing: paused video must not start by itself.
    func testAPausedStreamWaitsForPlay() async throws {
        let play = try await playing()
        play.engines.last.emit { $0.isPlaying = false }
        try await assertNoRebuild(play)
        play.engines.last.emit { $0.isPlaying = true }
        await wait { play.engines.all.count == 2 }
        XCTAssertEqual(play.vm.activeBitrateCap, 4_000_000)
    }

    /// A rebuild takes the video layer down, which closes Picture in Picture
    /// (and, from the background, stops the player).
    func testPictureInPictureIsNotClosed() async throws {
        let play = try await playing()
        play.vm.isPictureInPictureActive = true
        try await assertNoRebuild(play)
        play.vm.isPictureInPictureActive = false
        await wait { play.engines.all.count == 2 }
        XCTAssertEqual(play.vm.activeBitrateCap, 4_000_000)
    }

    /// A home-only address doesn't answer on cellular: what is buffered plays
    /// on instead of being thrown away for an error.
    func testAnUnreachableServerDoesNotEndPlayback() async throws {
        let play = try await playing()
        let items = await play.client.items
        await play.client.configure { $0.items = [:] }
        try await assertNoRebuild(play)
        XCTAssertNil(play.vm.error)
        await play.client.configure { $0.items = items }
        await wait { play.engines.all.count == 2 }
        XCTAssertEqual(play.vm.activeBitrateCap, 4_000_000)
    }

    /// The other automatic rebuilds had the same three problems.
    func testNoAutomaticUpgradeWhilePausedOrPlayingElsewhere() throws {
        func model(_ player: AVPlayer) throws -> PlayerViewModel {
            let vm = PlayerViewModel(client: FakeMediaServerClient(kind: .jellyfin))
            vm.activeBitrateCap = 4_000_000
            vm.activeCapIsUnmeasuredDefault = true
            vm.currentMediaSource = try source(bitrate: 68_000_000, transcoding: true)
            vm.player = player
            return vm
        }
        let wait = PlaybackSelection.UpwardRenegotiation.after(PlaybackSelection.upwardRenegotiationRecoveryQuietPeriod)

        XCTAssertEqual(try model(StubPlayer()).upwardRenegotiation(measuredCap: 100_000_000), .now)
        XCTAssertEqual(try model(StubPlayer(isPaused: true)).upwardRenegotiation(measuredCap: 100_000_000), wait)
        XCTAssertEqual(try model(StubPlayer(isExternal: true)).upwardRenegotiation(measuredCap: 100_000_000), wait, "AirPlay")
        let inPictureInPicture = try model(StubPlayer())
        inPictureInPicture.isPictureInPictureActive = true
        XCTAssertEqual(inPictureInPicture.upwardRenegotiation(measuredCap: 100_000_000), wait)
    }

    // MARK: - Back on Wi-Fi

    /// A few minutes on cellular must not leave the rest of a film at 4 Mbps.
    func testBackOnWiFiTheStreamIsRaisedOnce() async throws {
        let play = try await playing(transcoding: true, metered: true)
        XCTAssertEqual(play.vm.activeBitrateCap, 4_000_000)
        // The look for a measurement at the start is over: it found none.
        await play.vm.bandwidthUpgradeTask?.value
        await returnToWiFi(play)
        await wait { play.engines.all.count == 2 }
        XCTAssertEqual(play.engines.all.count, 2)
        XCTAssertGreaterThan(play.vm.activeBitrateCap ?? 0, 4_000_000)
    }

    // MARK: - Helpers

    @MainActor
    private final class Engines {
        private(set) var all: [FakePlaybackEngine] = []
        var last: FakePlaybackEngine { all[all.count - 1] }
        func make() -> FakePlaybackEngine {
            all.append(FakePlaybackEngine(kind: .mpv))
            return last
        }
    }

    private struct Play {
        let vm: PlayerViewModel
        let client: FakeMediaServerClient
        let engines: Engines
    }

    private final class StubPlayer: AVPlayer {
        private let paused: Bool
        private let external: Bool
        init(isPaused: Bool = false, isExternal: Bool = false) {
            paused = isPaused
            external = isExternal
            super.init()
        }
        override var timeControlStatus: AVPlayer.TimeControlStatus { paused ? .paused : .playing }
        override var isExternalPlaybackActive: Bool { external }
    }

    private nonisolated static let onWiFi = JellyfinClient.BandwidthStatus(
        measuredBitrate: 300_000_000, cap: 100_000_000, isLocalServer: false, isWired: false
    )
    private nonisolated static let onCellular = JellyfinClient.BandwidthStatus(
        measuredBitrate: nil, cap: 4_000_000, isLocalServer: false, isWired: false, skippedOnMeteredNetwork: true
    )

    private func source(bitrate: Int, transcoding: Bool) throws -> MediaSourceInfo {
        let delivery = transcoding ? #""TranscodingUrl":"/videos/x/master.m3u8""# : #""SupportsDirectPlay":true"#
        return try JSONDecoder().decode(MediaSourceInfo.self, from: Data(#"""
        {"Id":"movie-1","Container":"mkv","Bitrate":\#(bitrate),"SupportsTranscoding":true,\#(delivery),"MediaStreams":[
          {"Type":"Video","Index":0,"Width":3840,"Height":2160,"VideoRangeType":"SDR"},
          {"Type":"Audio","Index":1,"Language":"eng","DisplayTitle":"English","IsDefault":true},
          {"Type":"Audio","Index":2,"Language":"jpn","DisplayTitle":"Japanese"}]}
        """#.utf8))
    }

    /// A film playing on Auto, forty minutes in.
    private func playing(
        kind: ServerKind = .jellyfin, sourceBitrate: Int = 68_000_000, transcoding: Bool = false, metered: Bool = false
    ) async throws -> Play {
        monitor.setMeteredForTesting(metered)
        let item = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"""
        {"Id":"movie-1","Name":"m","Type":"Movie","RunTimeTicks":72000000000,"UserData":{"PlaybackPositionTicks":24000000000},
         "MediaStreams":[{"Type":"Video","Index":0,"VideoRangeType":"SDR"}]}
        """#.utf8))
        let source = try source(bitrate: sourceBitrate, transcoding: transcoding)
        let url = URL(fileURLWithPath: "/nonexistent/network-change.mkv")
        let client = FakeMediaServerClient(kind: kind)
        await client.configure {
            $0.items = ["movie-1": item]
            $0.playbackInfo = PlaybackInfoResponse(mediaSources: [source], playSessionId: "session-1")
            $0.playbackURL = url
            $0.hlsResolution = JellyfinClient.HLSStreamResolution(url: url, pinnedVariant: false, pinnedMultivariantPlaylist: nil)
            $0.bandwidth = metered ? Self.onCellular : Self.onWiFi
        }
        let engines = Engines()
        let vm = PlayerViewModel(client: client, reporter: SilentReporter())
        vm.trackMemory = PlaybackTrackMemory(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        vm.makePlaybackEngine = { _ in engines.make() }
        vm.mpvAvailable = true
        vm.displaySupportsDolbyVision = { false }
        vm.networkPollInterval = .milliseconds(20)
        vm.networkSettleTime = .milliseconds(200)
        players.append(vm)
        await vm.loadMedia(item: item)
        XCTAssertEqual(engines.all.count, 1)
        start(engines.last, at: 2400)
        return Play(vm: vm, client: client, engines: engines)
    }

    private func start(_ engine: FakePlaybackEngine, at time: Double) {
        engine.emit {
            $0.duration = 7200
            $0.time = time
            $0.hasRenderedFirstFrame = true
            $0.isPlaying = true
        }
    }

    private func goCellular(_ play: Play) async {
        await play.client.configure { $0.bandwidth = Self.onCellular }
        monitor.setMeteredForTesting(true)
    }

    private func returnToWiFi(_ play: Play) async {
        await play.client.configure { $0.bandwidth = Self.onWiFi }
        monitor.setMeteredForTesting(false)
    }

    private func assertNoRebuild(_ play: Play, line: UInt = #line) async throws {
        await goCellular(play)
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(play.engines.all.count, 1, "the stream was rebuilt", line: line)
    }

    private func wait(for condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

@MainActor
private final class SilentReporter: PlayerPlaybackReporting {
    func reset() {}
    func prepareStopped(itemID: String, positionTicks: Int64, playSessionID: String?) {}
    func start(itemID: String, positionTicks: Int64, playSessionID: String?, playMethod: String) async {}
    func progress(itemID: String, positionTicks: Int64, isPaused: Bool, playSessionID: String?) async {}
    func stopped(itemID: String, positionTicks: Int64, playSessionID: String?) async {}
    func completed(itemID: String, positionTicks: Int64, playSessionID: String?) async {}
}
