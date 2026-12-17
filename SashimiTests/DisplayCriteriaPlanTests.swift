import CoreMedia
import XCTest
@testable import Sashimi

/// mpv plan 2, Task 7: the TV is asked for the title's dynamic range and
/// frame rate before mpv loads it, and let go of on every way out.
@MainActor
final class DisplayCriteriaPlanTests: XCTestCase {
    // MARK: - The plan

    func testRangeAndRate() {
        XCTAssertEqual(DisplayCriteriaPlan.make(for: stream(range: "DOVIWithHDR10", fps: 23.976))?.transfer, .pq)
        XCTAssertEqual(DisplayCriteriaPlan.make(for: stream(range: "HLG", fps: 50))?.refreshRate, 50)
        XCTAssertEqual(DisplayCriteriaPlan.make(for: stream(range: nil, fps: nil))?.refreshRate, 23.976)
        XCTAssertEqual(DisplayCriteriaPlan.make(for: stream(range: "SDR", fps: 59.9401))?.refreshRate, 59.94)
    }

    func testEveryRangeMapsToItsTransfer() {
        let expected: [(String?, DisplayCriteriaPlan.Transfer)] = [
            ("DOVI", .pq), ("DOVIWithHDR10", .pq), ("DOVIWithHDR10Plus", .pq), ("DOVIWithEL", .pq),
            ("HDR10", .pq), ("HDR10Plus", .pq),
            ("HLG", .hlg), ("DOVIWithHLG", .hlg),
            ("SDR", .sdr), ("DOVIWithSDR", .sdr), (nil, .sdr), ("Unknown", .sdr)
        ]
        for (range, transfer) in expected {
            XCTAssertEqual(DisplayCriteriaPlan.make(for: stream(range: range, fps: 24))?.transfer, transfer, range ?? "nil")
        }
    }

    func testRateSnapsToTheNearestTVRate() {
        let expected: [(Float, Float)] = [
            (23.976025, 23.976), (24, 24), (24.2, 24), (25, 25), (29.97003, 29.97), (30, 30),
            (47.952, 47.952), (48, 48), (50, 50), (59.94006, 59.94), (60, 60),
            (100, 100), (119.88, 119.88), (120, 120)
        ]
        for (fps, rate) in expected {
            XCTAssertEqual(DisplayCriteriaPlan.make(for: stream(range: "SDR", fps: fps))?.refreshRate, rate, "\(fps)")
        }
    }

    func testAverageFrameRateWhenNoRealOne() {
        let video = MediaStream(
            type: "Video", codec: "hevc", language: nil, displayTitle: nil, title: nil, height: 2160, width: 3840,
            channels: nil, index: 0, isDefault: true, isExternal: false, isForced: false, videoRangeType: "HDR10",
            bitRate: nil, deliveryUrl: nil, deliveryMethod: nil, averageFrameRate: 25
        )
        XCTAssertEqual(DisplayCriteriaPlan.make(for: video)?.refreshRate, 25)
    }

    func testFrameRatesDecodeFromJellyfin() throws {
        let video = try JSONDecoder().decode(MediaStream.self, from: Data(#"""
            {"Type":"Video","RealFrameRate":23.976025,"AverageFrameRate":23.97}
            """#.utf8))
        XCTAssertEqual(video.realFrameRate ?? 0, 23.976025, accuracy: 0.0001)
        XCTAssertEqual(video.averageFrameRate ?? 0, 23.97, accuracy: 0.0001)
    }

    func testNoVideoStreamMeansNoPlan() {
        XCTAssertNil(DisplayCriteriaPlan.make(for: nil))
        let audio = MediaStream(
            type: "Audio", codec: "eac3", language: "eng", displayTitle: nil, title: nil, height: nil, width: nil,
            channels: 6, index: 1, isDefault: true, isExternal: false, isForced: false, videoRangeType: nil,
            bitRate: nil, deliveryUrl: nil, deliveryMethod: nil
        )
        XCTAssertNil(DisplayCriteriaPlan.make(for: audio))
    }

    func testHDRFormatDescriptionIsPQBT2020() throws {
        let plan = try XCTUnwrap(DisplayCriteriaPlan.make(for: stream(range: "DOVIWithHDR10", fps: 23.976)))
        let format = try XCTUnwrap(plan.formatDescription())
        // HEVC, never Dolby Vision: mpv outputs the base layer.
        XCTAssertEqual(CMFormatDescriptionGetMediaSubType(format), kCMVideoCodecType_HEVC)
        XCTAssertEqual(extensionValue(format, kCMFormatDescriptionExtension_TransferFunction),
                       kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
        XCTAssertEqual(extensionValue(format, kCMFormatDescriptionExtension_ColorPrimaries),
                       kCMFormatDescriptionColorPrimaries_ITU_R_2020 as String)
        let dimensions = CMVideoFormatDescriptionGetDimensions(format)
        XCTAssertEqual(dimensions.width, 3840)
        XCTAssertEqual(dimensions.height, 2160)
    }

    func testHLGAndSDRFormatDescriptions() throws {
        let hlg = try XCTUnwrap(DisplayCriteriaPlan.make(for: stream(range: "HLG", fps: 50))?.formatDescription())
        XCTAssertEqual(extensionValue(hlg, kCMFormatDescriptionExtension_TransferFunction),
                       kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
        XCTAssertEqual(extensionValue(hlg, kCMFormatDescriptionExtension_ColorPrimaries),
                       kCMFormatDescriptionColorPrimaries_ITU_R_2020 as String)
        let sdr = try XCTUnwrap(DisplayCriteriaPlan.make(for: stream(range: "SDR", fps: 24))?.formatDescription())
        XCTAssertEqual(extensionValue(sdr, kCMFormatDescriptionExtension_TransferFunction),
                       kCMFormatDescriptionTransferFunction_ITU_R_709_2 as String)
    }

    // MARK: - Transcodes

    /// Review round 1: a server transcode that tone-maps to SDR must not
    /// ask the TV for HDR. Each signal on its own forces SDR.
    func testJellyfinToneMapTranscodeIsSDR() throws {
        let source = try Self.hdrSource(transcodingUrl:
            "/videos/m/master.m3u8?VideoCodec=hevc&TranscodeReasons=VideoRangeTypeNotSupported")
        XCTAssertTrue(source.transcodeOutputsSDR)
        XCTAssertEqual(DisplayCriteriaPlan.make(for: source)?.transfer, .sdr)
    }

    func testJellyfinH264TranscodeIsSDR() throws {
        for codec in ["h264", "h264,hevc", "avc"] {
            let source = try Self.hdrSource(transcodingUrl:
                "/videos/m/master.m3u8?VideoCodec=\(codec)&TranscodeReasons=ContainerNotSupported")
            XCTAssertTrue(source.transcodeOutputsSDR, codec)
            XCTAssertEqual(DisplayCriteriaPlan.make(for: source)?.transfer, .sdr, codec)
        }
    }

    func testHEVCTranscodeAndDirectPlayKeepHDR() throws {
        let hevc = try Self.hdrSource(transcodingUrl:
            "/videos/m/master.m3u8?VideoCodec=hevc,h264&TranscodeReasons=ContainerNotSupported")
        XCTAssertFalse(hevc.transcodeOutputsSDR)
        XCTAssertEqual(DisplayCriteriaPlan.make(for: hevc)?.transfer, .pq)
        let direct = try Self.hdrSource(transcodingUrl: nil)
        XCTAssertFalse(direct.transcodeOutputsSDR)
        XCTAssertEqual(DisplayCriteriaPlan.make(for: direct)?.transfer, .pq)
    }

    func testPlexVideoTranscodeIsSDRUnlessItsOutputIsHDR() throws {
        var source = try Self.hdrSource(transcodingUrl: "/video/:/transcode/universal/start.m3u8?path=x")
        XCTAssertFalse(source.transcodeOutputsSDR, "no Plex flag, no Jellyfin signal")
        source.videoTranscodeOutputsSDR = true
        XCTAssertEqual(DisplayCriteriaPlan.make(for: source)?.transfer, .sdr)

        func decision(_ video: String) throws -> PlexDecision {
            try JSONDecoder().decode(PlexDecision.self, from: Data(#"""
                {"Metadata":[{"ratingKey":"1","Media":[{"Part":[{"id":5,"decision":"transcode","Stream":[\#(video)]}]}]}]}
                """#.utf8))
        }
        XCTAssertTrue(PlexClient.videoTranscodeOutputsSDR(
            try decision(#"{"streamType":1,"codec":"h264","decision":"transcode"}"#)))
        XCTAssertFalse(PlexClient.videoTranscodeOutputsSDR(
            try decision(#"{"streamType":1,"codec":"hevc","decision":"transcode","colorTrc":"smpte2084"}"#)))
        XCTAssertFalse(PlexClient.videoTranscodeOutputsSDR(
            try decision(#"{"streamType":1,"codec":"hevc","decision":"transcode","colorTrc":"arib-std-b67"}"#)))
        XCTAssertFalse(PlexClient.videoTranscodeOutputsSDR(
            try decision(#"{"streamType":1,"codec":"hevc","decision":"copy"}"#)), "copied video keeps its range")
    }

    /// The view model plans from the playing source: a tone-mapped HDR10
    /// title asks the TV for SDR.
    func testToneMappedLoadAsksForSDR() async throws {
        setPlayerEngine(.mpv)
        fake = try await makeClient()
        let toneMapped = try Self.hdrSource(transcodingUrl:
            "/videos/movie-1/master.m3u8?VideoCodec=hevc&TranscodeReasons=VideoRangeTypeNotSupported")
        await fake.configure {
            $0.playbackInfo = PlaybackInfoResponse(mediaSources: [toneMapped], playSessionId: "s3")
            $0.hlsResolution = JellyfinClient.HLSStreamResolution(
                url: Self.staticURL, pinnedVariant: false, pinnedMultivariantPlaylist: nil
            )
        }
        let recorder = CriteriaRecorder()
        let vm = makeViewModel(recorder: recorder)

        await vm.loadMedia(item: try Self.item(id: "movie-1"))

        XCTAssertNotNil(vm.engine)
        XCTAssertEqual(recorder.events, [.apply(DisplayCriteriaPlan(transfer: .sdr, refreshRate: 24, width: 3840, height: 2160))])
    }

    /// A source that lists no video stream: the plan comes from the item's
    /// own (SDR, no measured rate, so 23.976 at 1080p).
    func testSourceWithoutVideoPlansFromTheItem() async throws {
        setPlayerEngine(.mpv)
        fake = try await makeClient()
        let audioOnly = try JSONDecoder().decode(MediaSourceInfo.self, from: Data(#"""
            {"Id":"movie-1","Container":"mkv","SupportsDirectPlay":true,"MediaStreams":[
             {"Type":"Audio","Index":1,"Language":"eng","IsDefault":true}]}
            """#.utf8))
        await fake.configure { $0.playbackInfo = PlaybackInfoResponse(mediaSources: [audioOnly], playSessionId: "s4") }
        let recorder = CriteriaRecorder()
        let vm = makeViewModel(recorder: recorder)

        await vm.loadMedia(item: try Self.item(id: "movie-1"))

        XCTAssertEqual(recorder.events, [.apply(DisplayCriteriaPlan(
            transfer: .sdr, refreshRate: DisplayCriteriaPlan.defaultRate, width: 1920, height: 1080
        ))])
    }

    // MARK: - The view model

    /// Review focus 4: whichever way the viewer leaves an mpv play, the TV
    /// is let go of (Menu, error Dismiss and Up Next Done all leave through
    /// `beginStop(.userStop)`, as `PlayerView` shows).
    func testCriteriaClearedOnEveryExit() async throws {
        let stops: [(String, PlayerDiagnostics.TeardownReason)] = [
            ("menu", .userStop), ("remote-stop", .remoteStop), ("background", .sceneBackground)
        ]
        for (name, reason) in stops {
            let (vm, _, recorder) = try await loadedMovie()
            vm.beginStop(reason: reason)
            assertClearedOnce(recorder, name)
        }

        // Error Dismiss: the error screen's Dismiss.
        do {
            let (vm, _, recorder) = try await loadedMovie()
            vm.error = PlayerError.sourceNotPlayable
            vm.errorMessage = "x"
            vm.beginStop(reason: .userStop)
            assertClearedOnce(recorder, "error-dismiss")
        }

        // Up Next Done: the item ran out, the card is cancelled, then Done.
        do {
            let (vm, engine, recorder) = try await loadedMovie()
            engine.emit { $0.hasRenderedFirstFrame = true; $0.isPlaying = true; $0.time = 2400; $0.duration = 7200 }
            engine.emit { $0.didEnd = true }
            await waitUntil { vm.playbackEnded }
            vm.cancelUpNext()
            vm.beginStop(reason: .userStop)
            assertClearedOnce(recorder, "up-next-done")
        }

        // Fallback to AVPlayer: an early mpv error rebuilds on AVPlayer,
        // which applies its own criteria.
        do {
            let (vm, engine, recorder) = try await loadedMovie()
            engine.emit { $0.hasRenderedFirstFrame = true; $0.isPlaying = true; $0.time = 2400 }
            engine.emit { $0.failure = .playbackError("decoder died") }
            await waitUntil { vm.player != nil }
            XCTAssertNil(vm.engine)
            assertClearedOnce(recorder, "fallback")
        }
    }

    /// mpv's one retry is a new load: the criteria are asked for again,
    /// with no return to the default mode in between.
    func testMPVRetryReappliesWithoutClearing() async throws {
        var now = Date(timeIntervalSinceReferenceDate: 0)
        let (vm, first, recorder) = try await loadedMovie(now: { now })
        first.emit { $0.hasRenderedFirstFrame = true; $0.isPlaying = true; $0.time = 2400 }
        now += 31
        first.emit { $0.time = 2431 }
        first.emit { $0.failure = .playbackError("late") }
        // The criteria follow the new engine: wait for them, not the engine.
        await waitUntil { vm.engine != nil && vm.engine !== first && recorder.events.count >= 2 }

        XCTAssertEqual(recorder.events, [.apply(Self.sdr24), .apply(Self.sdr24)])
    }

    /// The next episode at another rate and range: the new plan replaces
    /// the old one directly.
    func testNextItemAtAnotherRateReapplies() async throws {
        let (vm, _, recorder) = try await loadedMovie()
        let hdrSource = Self.source(range: "HDR10", fps: 50)
        await fake.configure {
            $0.playbackInfo = PlaybackInfoResponse(mediaSources: [hdrSource], playSessionId: "s2")
        }

        await vm.loadMedia(item: try Self.item(id: "movie-2"))

        let hdr50 = DisplayCriteriaPlan(transfer: .pq, refreshRate: 50, width: 3840, height: 2160)
        XCTAssertEqual(recorder.events, [.apply(Self.sdr24), .apply(hdr50)])
        vm.beginStop(reason: .userStop)
        XCTAssertEqual(recorder.events.last, .clear)
    }

    /// A rebuild that fails after the old engine went (`forReload`) leaves
    /// the mode for the error screen; its Dismiss lets go of it.
    func testFailedRebuildThenDismissClears() async throws {
        let (vm, _, recorder) = try await loadedMovie()
        await fake.configure { $0.playbackInfoError = URLError(.notConnectedToInternet) }

        _ = await vm.rebuildStream(for: .quality(.quality720p))
        XCTAssertNil(vm.engine)
        XCTAssertEqual(recorder.events, [.apply(Self.sdr24)], "deferred while the rebuild runs")

        vm.beginStop(reason: .userStop)
        XCTAssertEqual(recorder.events, [.apply(Self.sdr24), .clear])
    }

    /// The mpv screen is built after the load starts: the plan in force is
    /// handed to the applier when it arrives.
    func testApplierAttachedAfterTheLoadGetsTheCurrentPlan() async throws {
        let (vm, _, _) = try await loadedMovie(attachRecorder: false)
        let late = CriteriaRecorder()

        vm.displayCriteria = late

        XCTAssertEqual(late.events, [.apply(Self.sdr24)])
    }

    /// The Apple path is untouched: AVPlayer handles its own criteria.
    func testAVPlayerPathNeitherAppliesNorClears() async throws {
        setPlayerEngine(.apple)
        fake = try await makeClient()
        let recorder = CriteriaRecorder()
        let vm = makeViewModel(recorder: recorder)

        await vm.loadMedia(item: try Self.item(id: "movie-1"))
        vm.beginStop(reason: .userStop)

        XCTAssertEqual(recorder.events, [])
    }

    // MARK: - Helpers

    private static let staticURL = URL(fileURLWithPath: "/nonexistent/sashimi-mpv-criteria.mkv")
    private static let sdr24 = DisplayCriteriaPlan(transfer: .sdr, refreshRate: 24, width: 1920, height: 1080)
    private var fake = FakeMediaServerClient(kind: .jellyfin)
    private let engines = CriteriaEngineMaker()

    private func stream(range: String?, fps: Float?) -> MediaStream {
        MediaStream(
            type: "Video", codec: "hevc", language: nil, displayTitle: nil, title: nil, height: 2160, width: 3840,
            channels: nil, index: 0, isDefault: true, isExternal: false, isForced: false, videoRangeType: range,
            bitRate: nil, deliveryUrl: nil, deliveryMethod: nil, realFrameRate: fps
        )
    }

    private func extensionValue(_ format: CMFormatDescription, _ key: CFString) -> String? {
        CMFormatDescriptionGetExtension(format, extensionKey: key) as? String
    }

    private func assertClearedOnce(_ recorder: CriteriaRecorder, _ name: String, line: UInt = #line) {
        XCTAssertEqual(recorder.events, [.apply(Self.sdr24), .clear], name, line: line)
    }

    /// A movie resumed at 40:00 loaded on mpv, with a recorder as the applier.
    private func loadedMovie(
        attachRecorder: Bool = true, now: (() -> Date)? = nil
    ) async throws -> (PlayerViewModel, FakePlaybackEngine, CriteriaRecorder) {
        setPlayerEngine(.mpv)
        fake = try await makeClient()
        let recorder = CriteriaRecorder()
        let vm = makeViewModel(recorder: attachRecorder ? recorder : nil)
        if let now { vm.engineNow = now }
        await vm.loadMedia(item: try Self.item(id: "movie-1"))
        let engine = try XCTUnwrap(vm.engine as? FakePlaybackEngine)
        return (vm, engine, recorder)
    }

    private func makeViewModel(recorder: CriteriaRecorder?) -> PlayerViewModel {
        let vm = PlayerViewModel(client: fake, reporter: CriteriaSilentReporter())
        vm.makePlaybackEngine = { [engines] in engines.make($0) }
        vm.mpvAvailable = true
        vm.displaySupportsDolbyVision = { false }
        vm.displayCriteria = recorder
        return vm
    }

    /// The item carries no frame rate; the response's source does (24 fps,
    /// SDR, 1080p): the plan comes from the source.
    private static func item(id: String) throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data(#"""
            {"Id":"\#(id)","Name":"m","Type":"Movie","RunTimeTicks":72000000000,
             "UserData":{"PlaybackPositionTicks":24000000000},
             "MediaStreams":[{"Type":"Video","Index":0,"VideoRangeType":"SDR"}]}
            """#.utf8))
    }

    /// A 4K HDR10 24 fps source, transcoded when `transcodingUrl` is set.
    private static func hdrSource(transcodingUrl: String?) throws -> MediaSourceInfo {
        let url = transcodingUrl.map { #","TranscodingUrl":"\#($0)""# } ?? ""
        return try JSONDecoder().decode(MediaSourceInfo.self, from: Data(#"""
            {"Id":"movie-1","Container":"mkv","SupportsDirectPlay":\#(transcodingUrl == nil)\#(url),"MediaStreams":[
             {"Type":"Video","Index":0,"VideoRangeType":"HDR10","RealFrameRate":24,"Width":3840,"Height":2160},
             {"Type":"Audio","Index":1,"Language":"eng","IsDefault":true}]}
            """#.utf8))
    }

    private static func source(range: String, fps: Float) -> MediaSourceInfo {
        let (width, height) = range == "SDR" ? (1920, 1080) : (3840, 2160)
        // swiftlint:disable:next force_try
        return try! JSONDecoder().decode(MediaSourceInfo.self, from: Data(#"""
            {"Id":"movie-1","Container":"mkv","SupportsDirectPlay":true,"MediaStreams":[
             {"Type":"Video","Index":0,"VideoRangeType":"\#(range)","RealFrameRate":\#(fps),
              "Width":\#(width),"Height":\#(height)},
             {"Type":"Audio","Index":1,"Language":"eng","IsDefault":true}]}
            """#.utf8))
    }

    private func makeClient() async throws -> FakeMediaServerClient {
        let items = try ["movie-1": Self.item(id: "movie-1"), "movie-2": Self.item(id: "movie-2")]
        let source = Self.source(range: "SDR", fps: 24)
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

/// Records what the view model asks of the TV, in order.
@MainActor
final class CriteriaRecorder: DisplayCriteriaApplying {
    enum Event: Equatable { case apply(DisplayCriteriaPlan?), clear }
    private(set) var events: [Event] = []

    func apply(_ plan: DisplayCriteriaPlan?) { events.append(.apply(plan)) }
    func clear() { events.append(.clear) }
}

/// A fresh fake engine per request.
@MainActor
private final class CriteriaEngineMaker {
    func make(_ kind: PlaybackEngineKind) -> (any PlaybackEngine)? { FakePlaybackEngine(kind: kind) }
}

@MainActor
private final class CriteriaSilentReporter: PlayerPlaybackReporting {
    func reset() {}
    func prepareStopped(itemID: String, positionTicks: Int64, playSessionID: String?) {}
    func start(itemID: String, positionTicks: Int64, playSessionID: String?, playMethod: String) async {}
    func progress(itemID: String, positionTicks: Int64, isPaused: Bool, playSessionID: String?) async {}
    func stopped(itemID: String, positionTicks: Int64, playSessionID: String?) async {}
    func completed(itemID: String, positionTicks: Int64, playSessionID: String?) async {}
}
