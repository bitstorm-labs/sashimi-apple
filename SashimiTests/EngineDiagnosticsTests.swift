import XCTest
@testable import Sashimi

/// What the mpv Info panel says about the stream, and the engine fields the
/// player's lifecycle log lines carry (`engineDiagnosticFields`).
@MainActor
final class EngineDiagnosticsTests: XCTestCase {
    private var vm: PlayerViewModel!
    private var engine: FakePlaybackEngine!

    override func setUp() async throws {
        vm = PlayerViewModel(client: JellyfinClient(), reporter: ChannelPlaybackReporter())
        engine = FakePlaybackEngine(kind: .mpv)
        vm.engine = engine
        vm.currentMediaSource = try JSONDecoder().decode(MediaSourceInfo.self, from: Data(#"""
            {"Id":"src-1","Container":"mkv","MediaStreams":[
              {"Type":"Video","Index":0,"Codec":"hevc","Width":3840,"Height":2160,"VideoRangeType":"DOVIWithHDR10"},
              {"Type":"Audio","Index":1,"Codec":"truehd","IsDefault":true},
              {"Type":"Audio","Index":2,"Codec":"ac3"}]}
            """#.utf8))
        engine.emit {
            $0.decodePath = "videotoolbox"
            $0.droppedFrames = 2
            $0.videoInfo = EngineVideoInfo(width: 3840, height: 2160, transfer: "pq", primaries: "bt.2020", fps: 23.976)
        }
    }

    func testDetailsFromEngineState() {
        // engine state decodePath "videotoolbox", droppedFrames 2, videoInfo 3840×2160 transfer "pq"; source container "mkv", range "DOVIWithHDR10"
        XCTAssertEqual(vm.streamDetails, StreamDetails(engine: "mpv", container: "mkv", videoCodec: "hevc", audioCodec: "truehd",
            resolution: "3840×2160", dynamicRange: "Dolby Vision (HDR10 base)", decodePath: "Hardware (VideoToolbox)", droppedFrames: 2, fallbackReason: nil))
    }

    func testFallbackReasonShowsAfterFallback() {
        vm.engine = nil
        vm.lastEngineFallbackReason = "load-failed: demuxer"
        let details = vm.streamDetails
        XCTAssertEqual(details.engine, "Apple")
        XCTAssertEqual(details.fallbackReason, "load-failed: demuxer")
        // AVPlayer reports neither a decode path nor dropped frames here.
        XCTAssertNil(details.decodePath)
        XCTAssertNil(details.droppedFrames)
        XCTAssertEqual(details.resolution, "3840×2160")
    }

    func testDiagnosticFieldsNameTheEngine() {
        XCTAssertTrue(vm.engineDiagnosticFields().contains("engine=mpv"))
    }

    func testDiagnosticFieldsCarryDecodeDropsAndFallback() {
        XCTAssertEqual(vm.engineDiagnosticFields(),
                       ["engine=mpv", "hwdec=videotoolbox", "droppedFrames=2", "fallbackReason=nil"])
        vm.engine = nil
        vm.lastEngineFallbackReason = "no-audio-or-video"
        XCTAssertEqual(vm.engineDiagnosticFields(),
                       ["engine=avFoundation", "hwdec=nil", "droppedFrames=nil", "fallbackReason=no-audio-or-video"])
    }

    func testSoftwareDecodeAndRangeFromEngineWhenServerSaysNothing() throws {
        engine.emit { $0.decodePath = "no" }
        vm.currentMediaSource = try JSONDecoder().decode(MediaSourceInfo.self, from: Data(#"""
            {"Id":"src-2","Container":"mp4","MediaStreams":[{"Type":"Video","Index":0,"Codec":"h264"}]}
            """#.utf8))
        let details = vm.streamDetails
        XCTAssertEqual(details.decodePath, "Software")
        XCTAssertEqual(details.dynamicRange, "HDR10")
        XCTAssertNil(details.audioCodec)
    }

    func testEngineFieldsRideTeardownAndLoadReadyLinesOnly() {
        var lines: [(PlayerDiagnostics.Stage, [String])] = []
        vm.diagObserver = { lines.append(($0, $1)) }
        vm.diag(.teardown, ["reason=user-stop"])
        vm.diag(.loadReady, [])
        vm.diag(.progress, [])
        vm.diag(.seek, [])
        XCTAssertEqual(lines.filter { $0.1.contains("engine=mpv") }.map(\.0), [.teardown, .loadReady, .progress])
        XCTAssertEqual(lines.first?.1.first, "reason=user-stop")
    }

    func testProgressDiagnosticEveryFiveMinutes() {
        XCTAssertFalse(PlayerViewModel.logsProgressDiagnostic(onTick: 59))
        XCTAssertTrue(PlayerViewModel.logsProgressDiagnostic(onTick: 60))
        XCTAssertTrue(PlayerViewModel.logsProgressDiagnostic(onTick: 120))
        XCTAssertFalse(PlayerViewModel.logsProgressDiagnostic(onTick: 0))
    }

    func testInfoPanelShowsTitleMetaOverviewAndStreamRows() throws {
        vm.currentItem = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"""
            {"Id":"m1","Name":"Dune","Type":"Movie","ProductionYear":2021,"OfficialRating":"PG-13",
             "CommunityRating":7.9,"Overview":"Spice."}
            """#.utf8))
        vm.lastEngineFallbackReason = nil
        let info = try XCTUnwrap(MPVInfoContent.make(viewModel: vm))
        XCTAssertEqual(info.title, "Dune")
        XCTAssertNil(info.subtitle)
        XCTAssertEqual(info.meta, "2021 · PG-13 · ★ 7.9")
        XCTAssertEqual(info.overview, "Spice.")
        XCTAssertEqual(info.rows.map(\.label), ["Player", "Container", "Video", "Audio", "Resolution",
                                                "Range", "Decoding", "Dropped frames"])
        XCTAssertEqual(info.rows.first { $0.label == "Video" }?.value, "HEVC")
        XCTAssertFalse(info.rows.contains { $0.label == "Fallback" })
    }

    func testInfoPanelNamesTheFallback() throws {
        vm.currentItem = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"m1","Name":"Dune","Type":"Movie"}"#.utf8))
        vm.engine = nil
        vm.lastEngineFallbackReason = "decoder died"
        let info = try XCTUnwrap(MPVInfoContent.make(viewModel: vm))
        XCTAssertEqual(info.rows.first { $0.label == "Fallback" }?.value, "decoder died")
        XCTAssertNil(info.meta)
    }

    func testInfoTabOpensAPanelAndPicksNothing() {
        let store = VideoViewModeStore(defaults: UserDefaults(suiteName: "EngineDiag-\(UUID())") ?? .standard)
        XCTAssertTrue(MPVMenuContent.hasContent(.info, viewModel: vm, viewModes: store))
        XCTAssertTrue(MPVMenuContent.rows(for: .info, viewModel: vm, viewModes: store).isEmpty)
    }
}
