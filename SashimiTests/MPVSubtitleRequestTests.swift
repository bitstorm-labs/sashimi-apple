import XCTest
@testable import Sashimi

/// Which subtitle an mpv stream request asks the server for (plan 2, Task 5
/// review round 2): none while the answer may be direct play (mpv loads it
/// itself; a subtitle never forces a transcode), the viewer's in-stream
/// track once the stream is a transcode anyway. AVPlayer is unchanged.
@MainActor
final class MPVSubtitleRequestTests: XCTestCase {
    /// `MPVTrackPlay.jellyfinStreams` plus an English PGS track, index 6.
    private static let streamsWithPGS = MPVTrackPlay.jellyfinStreams
        + #",{"Type":"Subtitle","Index":6,"Codec":"PGSSUB","Language":"eng","DisplayTitle":"English PGS"}"#

    override func setUp() async throws {
        try await super.setUp()
        setPlayerEngine(.mpv)
        setTrackSettings()
    }

    /// A capped tier is a forced transcode: the burn-in rebuild asks for the
    /// PGS track, and picking it again doesn't rebuild.
    func testCappedTierBurnInCarriesTheSubtitle() async throws {
        let play = try await MPVTrackPlay.start(transcode: true, streams: Self.streamsWithPGS, arrive: nil)
        let vm = play.vm
        await vm.changeQuality(.quality1080p)
        let before = await play.playbackInfoCalls().count
        let pgs = try XCTUnwrap(vm.subtitleTracks.first { $0.index == 6 })

        vm.selectSubtitleTrack(pgs)
        await waitForCondition("the burn-in rebuild") { await play.playbackInfoCalls().count > before }
        await waitForCondition("the rebuild to finish") { !vm.transitionState.isTransitioning }

        // The item carries no streams, so the source's answer resolves the
        // pick (a second request); the forced transcode keeps it.
        let calls = await play.playbackInfoCalls()
        XCTAssertTrue(calls.dropFirst(before).allSatisfy { $0.contains("forceTranscode:true") }, "\(calls)")
        XCTAssertTrue(calls.last?.contains("subtitleStreamIndex:6") == true, "\(calls)")
        XCTAssertEqual(vm.burnedInSubtitleIndex, 6)

        vm.selectSubtitleTrack(pgs)
        try await Task.sleep(for: .milliseconds(50))
        let after = await play.playbackInfoCalls()
        XCTAssertEqual(after.count, calls.count, "a second pick doesn't rebuild")
    }

    /// At Auto the rebuild may direct play, so it first asks for no
    /// subtitle; the server answers with a transcode, so it asks again
    /// with the PGS track.
    func testAutoTranscodeAsksAgainWithTheSubtitle() async throws {
        let play = try await MPVTrackPlay.start(transcode: true, streams: Self.streamsWithPGS, arrive: nil)
        let vm = play.vm
        let before = await play.playbackInfoCalls().count

        vm.selectSubtitleTrack(try XCTUnwrap(vm.subtitleTracks.first { $0.index == 6 }))
        await waitForCondition("the burn-in rebuild") { await play.playbackInfoCalls().count >= before + 2 }
        await waitForCondition("the rebuild to finish") { !vm.transitionState.isTransitioning }

        let rebuild = await play.playbackInfoCalls().dropFirst(before)
        XCTAssertEqual(rebuild.count, 2, "\(rebuild)")
        XCTAssertTrue(rebuild.first?.contains("subtitleStreamIndex:-1") == true, "\(rebuild)")
        XCTAssertTrue(rebuild.last?.contains("subtitleStreamIndex:6") == true, "\(rebuild)")
        XCTAssertEqual(vm.burnedInSubtitleIndex, 6)
    }

    /// Original direct plays: mpv draws the PGS track itself.
    func testOriginalAsksForNoSubtitle() async throws {
        let play = try await MPVTrackPlay.start(streams: Self.streamsWithPGS) { vm in
            vm.selectedQuality = .original
            vm.sessionSubtitlePreference = .init(language: "eng", displayTitle: "English PGS", isExternal: false)
        }
        let calls = await play.playbackInfoCalls()
        XCTAssertFalse(calls.isEmpty)
        XCTAssertTrue(calls.allSatisfy { $0.contains("subtitleStreamIndex:-1") }, "\(calls)")
    }

    /// Auto's first decision on a source that direct plays: no subtitle.
    func testAutoDirectPlayAsksForNoSubtitle() async throws {
        let play = try await MPVTrackPlay.start(streams: Self.streamsWithPGS) { vm in
            vm.sessionSubtitlePreference = .init(language: "eng", displayTitle: "English PGS", isExternal: false)
        }
        let calls = await play.playbackInfoCalls()
        XCTAssertEqual(calls.count, 1, "\(calls)")
        XCTAssertTrue(calls.first?.contains("subtitleStreamIndex:-1") == true, "\(calls)")
    }

    /// AVPlayer asks for the PGS track once the source names it, as before.
    func testAVPlayerStillAsksForTheBurnIn() async throws {
        setPlayerEngine(.apple)
        let play = try await MPVTrackPlay.start(transcode: true, streams: Self.streamsWithPGS, expectsEngine: false, arrive: nil) { vm in
            vm.sessionSubtitlePreference = .init(language: "eng", displayTitle: "English PGS", isExternal: false)
        }
        let calls = await play.playbackInfoCalls()
        XCTAssertTrue(calls.last?.contains("subtitleStreamIndex:6") == true, "\(calls)")
    }

    /// Plex embedded text on an mpv transcode travels as a WebVTT rendition
    /// in the playlist: once mpv lists it, it is selected.
    func testPlexEmbeddedTextOnTranscodeSelectsTheEngineRendition() async throws {
        let streams = #"""
            {"Type":"Video","Index":4410,"VideoRangeType":"SDR"},
            {"Type":"Audio","Index":4411,"Language":"eng","Codec":"ac3"},
            {"Type":"Subtitle","Index":4419,"Codec":"srt","Language":"eng","DisplayTitle":"English SRT"}
            """#
        let play = try await MPVTrackPlay.start(kind: .plex, transcode: true, streams: streams, arrive: nil)
        let (vm, engine) = (play.vm, play.engine)
        let before = await play.playbackInfoCalls().count

        vm.selectSubtitleTrack(try XCTUnwrap(vm.subtitleTracks.first { $0.index == 4419 }))
        await waitForCondition("the rebuild") { await play.playbackInfoCalls().count > before }
        await waitForCondition("the rebuild to finish") { !vm.transitionState.isTransitioning }
        let calls = await play.playbackInfoCalls()
        XCTAssertTrue(calls.last?.contains("subtitleStreamIndex:4419") == true, "\(calls)")
        XCTAssertEqual(vm.selectedSubtitleTrackId, "4419")

        engine.emit {
            $0.audioTracks = [MPVTrackPlay.track(1, .audio, ff: 0)]
            $0.subtitleTracks = [MPVTrackPlay.track(1, .subtitle, ff: 2)]
        }

        XCTAssertEqual(engine.selectedSubtitle.last, .some(1))
    }

    /// The transcode came without a WebVTT rendition: once mpv lists its
    /// tracks (audio only), the pick fails visibly instead of staying ticked.
    func testPlexInStreamPickFailsWhenTheTranscodeHasNoRendition() async throws {
        let play = try await MPVTrackPlay.start(kind: .plex, transcode: true, streams: Self.plexStreams, arrive: nil)
        let (vm, engine) = (play.vm, play.engine)
        let before = await play.playbackInfoCalls().count

        vm.selectSubtitleTrack(try XCTUnwrap(vm.subtitleTracks.first { $0.index == 4419 }))
        await waitForCondition("the rebuild") { await play.playbackInfoCalls().count > before }
        await waitForCondition("the rebuild to finish") { !vm.transitionState.isTransitioning }
        XCTAssertEqual(vm.selectedSubtitleTrackId, "4419")

        engine.emit { $0.audioTracks = [MPVTrackPlay.track(1, .audio, ff: 0)] }

        XCTAssertEqual(vm.selectedSubtitleTrackId, "off")
        XCTAssertNotNil(vm.playbackNotice)
        XCTAssertTrue(engine.selectedSubtitle.allSatisfy { $0 == nil }, "\(engine.selectedSubtitle)")
    }

    /// A request that may direct play and comes back a transcode asks only
    /// once when no in-stream subtitle is wanted.
    func testTranscodeWithoutASubtitleAsksOnce() async throws {
        let play = try await MPVTrackPlay.start(transcode: true, arrive: nil)
        let calls = await play.playbackInfoCalls()
        XCTAssertEqual(calls.count, 1, "\(calls)")
    }

    /// An external text pick is drawn by the overlay, never carried by the
    /// stream: one request.
    func testTranscodeWithExternalTextPickAsksOnce() async throws {
        let play = try await MPVTrackPlay.start(transcode: true, arrive: nil) { vm in
            vm.sessionSubtitlePreference = .init(language: "eng", displayTitle: "English SDH", isExternal: true)
        }
        let calls = await play.playbackInfoCalls()
        XCTAssertEqual(calls.count, 1, "\(calls)")
        XCTAssertTrue(calls.first?.contains("subtitleStreamIndex:-1") == true, "\(calls)")
    }

    /// Plex: Settings' preferred embedded text on a transcode is asked for
    /// (it can only travel in the stream) and selected once mpv lists it.
    func testPlexTranscodeCarriesThePreferredEmbeddedText() async throws {
        setTrackSettings(subtitlesEnabled: true, subtitleLanguage: "eng")
        let play = try await MPVTrackPlay.start(kind: .plex, transcode: true, streams: Self.plexStreams, arrive: nil)
        let (vm, engine) = (play.vm, play.engine)

        let calls = await play.playbackInfoCalls()
        XCTAssertTrue(calls.first?.contains("subtitleStreamIndex:-1") == true, "\(calls)")
        XCTAssertTrue(calls.last?.contains("subtitleStreamIndex:4419") == true, "\(calls)")
        XCTAssertEqual(vm.selectedSubtitleTrackId, "4419")

        engine.emit {
            $0.audioTracks = [MPVTrackPlay.track(1, .audio, ff: 0)]
            $0.subtitleTracks = [MPVTrackPlay.track(1, .subtitle, ff: 2)]
        }
        XCTAssertEqual(engine.selectedSubtitle.last, .some(1))
    }

    private static let plexStreams = #"""
        {"Type":"Video","Index":4410,"VideoRangeType":"SDR"},
        {"Type":"Audio","Index":4411,"Language":"eng","Codec":"ac3"},
        {"Type":"Subtitle","Index":4419,"Codec":"srt","Language":"eng","DisplayTitle":"English SRT"}
        """#
}
