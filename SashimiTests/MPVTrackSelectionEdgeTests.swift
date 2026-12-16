import XCTest
@testable import Sashimi

/// The harder corners of mpv track picks (plan 2, Task 5 review): text
/// subtitles on a transcode, sideloaded tracks mpv lists late or never,
/// Settings picks of image subtitles, repeated picks and Plex's stream ids.
@MainActor
final class MPVTrackSelectionEdgeTests: XCTestCase {
    private static let frenchExternal =
        #",{"Type":"Subtitle","Index":6,"Codec":"srt","Language":"fre","DisplayTitle":"French","IsExternal":true}"#

    override func setUp() async throws {
        try await super.setUp()
        setPlayerEngine(.mpv)
        setTrackSettings()
        JellyfinRouteStub.reset()
    }

    override func tearDown() async throws {
        JellyfinRouteStub.reset()
        try await super.tearDown()
    }

    /// A transcode carries no subtitle on mpv, so a text track is drawn by
    /// the overlay, timed by the engine's clock (there is no AVPlayer).
    func testTextSubtitleOnTranscodeDrawsOverlayOnEngineClock() async throws {
        let play = try await MPVTrackPlay.start(transcode: true)
        let (vm, engine) = (play.vm, play.engine)
        let url = try XCTUnwrap(URL(string: "http://stub.local/Videos/movie-1/movie-1/Subtitles/5/Stream.vtt"))
        await play.fake.configure { $0.subtitlesByIndex[5] = URLRequest(url: url) }
        JellyfinRouteStub.routes["GET /Videos/movie-1/movie-1/Subtitles/5/Stream.vtt"] =
            (200, "WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nHello there\n")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [JellyfinRouteStub.self]
        let session = URLSession(configuration: config)
        vm.subtitleManager.urlSession = { session }

        vm.selectSubtitleTrack(try XCTUnwrap(vm.subtitleTracks.first { $0.index == 5 }))
        await waitForCondition("cues") { !vm.subtitleManager.cues.isEmpty }
        // Tracking starts once the load returns.
        try await Task.sleep(for: .milliseconds(20))

        engine.emit { $0.time = 2 }
        XCTAssertEqual(vm.subtitleManager.currentCue?.text, "Hello there")
        engine.emit { $0.time = 5 }
        XCTAssertNil(vm.subtitleManager.currentCue)
        XCTAssertEqual(vm.selectedSubtitleTrackId, "5")
        XCTAssertTrue(engine.externalSubtitles.isEmpty, "the overlay, not the engine, shows it")
    }

    /// A sideloaded track mpv never lists (its add failed) must not take the
    /// next one's place: tracks match on the URL they were added with.
    func testFailedAddDoesNotShiftLaterExternals() async throws {
        let play = try await MPVTrackPlay.start(streams: MPVTrackPlay.jellyfinStreams + Self.frenchExternal)
        let (vm, engine) = (play.vm, play.engine)
        let url4 = try XCTUnwrap(URL(string: "http://stub.local/sub4.vtt"))
        let url6 = try XCTUnwrap(URL(string: "http://stub.local/sub6.vtt"))
        await play.fake.configure {
            $0.subtitlesByIndex = [4: URLRequest(url: url4), 6: URLRequest(url: url6)]
        }

        vm.selectSubtitleTrack(try XCTUnwrap(vm.subtitleTracks.first { $0.index == 4 }))
        await waitForCondition("the first add") { engine.externalSubtitles.count == 1 }
        vm.selectSubtitleTrack(try XCTUnwrap(vm.subtitleTracks.first { $0.index == 6 }))
        await waitForCondition("the second add") { engine.externalSubtitles.count == 2 }
        // mpv lists only the French file: the first add failed.
        engine.emit {
            $0.subtitleTracks.append(MPVTrackPlay.track(2, .subtitle, ff: nil, external: true, filename: url6.absoluteString))
            $0.selectedSubtitleTrackID = 2
        }
        XCTAssertEqual(vm.selectedSubtitleTrackId, "6")

        vm.selectSubtitleTrack(try XCTUnwrap(vm.subtitleTracks.first { $0.index == 5 }))
        vm.selectSubtitleTrack(try XCTUnwrap(vm.subtitleTracks.first { $0.index == 6 }))
        XCTAssertEqual(engine.selectedSubtitle.last, .some(2))
    }

    /// Picked, left and picked again before mpv listed it: when it appears,
    /// the engine is moved onto it.
    func testExternalPickedAgainBeforeListedIsSelectedWhenListed() async throws {
        let play = try await MPVTrackPlay.start()
        let (vm, engine) = (play.vm, play.engine)
        let url = try XCTUnwrap(URL(string: "http://stub.local/sub4.vtt"))
        await play.fake.configure { $0.subtitlesByIndex[4] = URLRequest(url: url) }
        let external = try XCTUnwrap(vm.subtitleTracks.first { $0.index == 4 })

        vm.selectSubtitleTrack(external)
        await waitForCondition("the add") { engine.externalSubtitles.count == 1 }
        vm.selectSubtitleTrack(try XCTUnwrap(vm.subtitleTracks.first { $0.index == 5 }))
        engine.emit { $0.selectedSubtitleTrackID = 1 }
        vm.selectSubtitleTrack(external)
        XCTAssertEqual(engine.selectedSubtitle.last, .some(1), "not listed yet: nothing to select")

        engine.emit {
            $0.subtitleTracks.append(MPVTrackPlay.track(2, .subtitle, ff: nil, external: true, filename: url.absoluteString))
        }

        XCTAssertEqual(engine.selectedSubtitle.last, .some(2))
        XCTAssertEqual(vm.selectedSubtitleTrackId, "4")
        XCTAssertEqual(engine.externalSubtitles.count, 1)
    }

    /// mpv draws image subtitles itself, so the Settings preference may land
    /// on one (AVPlayer would need a burn-in and skips it).
    func testPreferredImageSubtitleIsShownByEngine() async throws {
        setTrackSettings(subtitlesEnabled: true, subtitleLanguage: "eng")
        let streams = #"""
            {"Type":"Video","Index":0,"VideoRangeType":"SDR"},
            {"Type":"Audio","Index":1,"Language":"eng","Codec":"ac3"},
            {"Type":"Subtitle","Index":2,"Codec":"PGSSUB","Language":"eng","DisplayTitle":"English PGS"}
            """#
        let play = try await MPVTrackPlay.start(streams: streams) { state in
            state.audioTracks = [MPVTrackPlay.track(1, .audio, ff: 1)]
            state.subtitleTracks = [MPVTrackPlay.track(1, .subtitle, ff: 2)]
            state.selectedAudioTrackID = 1
        }

        XCTAssertEqual(play.engine.selectedSubtitle.last, .some(1))
        XCTAssertEqual(play.vm.selectedSubtitleTrackId, "2")
    }

    func testSameAudioPickIsStoredOnce() async throws {
        let play = try await MPVTrackPlay.start()
        let track = play.vm.audioTracks[1]

        play.vm.selectAudioTrack(track)
        play.vm.selectAudioTrack(track)
        await waitForCondition("a stored pick") { await !play.storeCalls().isEmpty }
        try await Task.sleep(for: .milliseconds(50))

        let stores = await play.storeCalls()
        XCTAssertEqual(stores.count, 1, "\(stores)")
    }

    /// Plex stream ids are not container positions: picks map by ordinal
    /// and are stored under the Plex ids.
    func testPlexPicksMapByOrdinalAndStoreStreamIDs() async throws {
        let streams = #"""
            {"Type":"Video","Index":4410,"VideoRangeType":"SDR"},
            {"Type":"Audio","Index":4411,"Language":"eng","Codec":"ac3","DisplayTitle":"English"},
            {"Type":"Audio","Index":4412,"Language":"eng","Codec":"ac3","DisplayTitle":"Commentary"},
            {"Type":"Subtitle","Index":4419,"Codec":"srt","Language":"eng","DisplayTitle":"English SRT"}
            """#
        let play = try await MPVTrackPlay.start(kind: .plex, streams: streams) { state in
            state.audioTracks = [MPVTrackPlay.track(1, .audio, ff: 1), MPVTrackPlay.track(2, .audio, ff: 2)]
            state.subtitleTracks = [MPVTrackPlay.track(1, .subtitle, ff: 3)]
            state.selectedAudioTrackID = 1
        }
        let (vm, engine) = (play.vm, play.engine)
        XCTAssertEqual(vm.selectedAudioTrackId, "4411")

        vm.selectAudioTrack(try XCTUnwrap(vm.audioTracks.first { $0.index == 4412 }))
        vm.selectSubtitleTrack(try XCTUnwrap(vm.subtitleTracks.first { $0.index == 4419 }))

        XCTAssertEqual(engine.selectedAudio, [2])
        XCTAssertEqual(engine.selectedSubtitle.last, .some(1))
        await waitForCondition("two stored picks") { await play.storeCalls().count >= 2 }
        let stores = await play.storeCalls()
        XCTAssertEqual(Set(stores), [
            "storeTrackPicks(movie-1 source:movie-1 audio:4412 subtitle:-1 clears:false)",
            "storeTrackPicks(movie-1 source:movie-1 audio:nil subtitle:4419 clears:false)"
        ])
    }
}
