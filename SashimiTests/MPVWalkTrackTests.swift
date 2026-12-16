import XCTest
@testable import Sashimi

/// Track bugs from the 2026-12-16 hardware walk on mpv: the Audio and
/// Subtitles menus stayed empty on a direct play, and the Audio menu ticked
/// one track while mpv played another.
@MainActor
final class MPVWalkTrackTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        setPlayerEngine(.mpv)
        setTrackSettings()
    }

    /// The walk's title as Jellyfin 12 lists it: the sidecar SRT first at
    /// index 0, so every embedded stream sits one above its container index.
    /// Video 1 (ff 0), DTS 2 (ff 1), AC-3 commentary 3 (ff 2), PGS 4 (ff 3).
    static let externalFirstStreams = #"""
        {"Type":"Subtitle","Index":0,"Codec":"subrip","Language":"eng","IsExternal":true},
        {"Type":"Video","Index":1,"VideoRangeType":"SDR"},
        {"Type":"Audio","Index":2,"Language":"eng","Codec":"dts","DisplayTitle":"English DTS","IsDefault":true},
        {"Type":"Audio","Index":3,"Language":"eng","Codec":"ac3","DisplayTitle":"Commentary"},
        {"Type":"Subtitle","Index":4,"Codec":"PGSSUB","Language":"eng","DisplayTitle":"English"}
        """#

    /// mpv's list for that file: aid 1 = DTS, aid 2 = AC-3, sid 1 = PGS,
    /// mpv's own pick aid 1.
    static func externalFirstTracks(_ state: inout PlaybackEngineState) {
        state.audioTracks = [MPVTrackPlay.track(1, .audio, ff: 1), MPVTrackPlay.track(2, .audio, ff: 2)]
        state.subtitleTracks = [MPVTrackPlay.track(1, .subtitle, ff: 3)]
        state.selectedAudioTrackID = 1
    }

    // MARK: - Bug 3: menus on mpv

    func testDirectPlayOnMPVFillsBothMenusWithoutTheView() async throws {
        let play = try await MPVTrackPlay.start()

        XCTAssertTrue(play.vm.usesEngineTrackSelection)
        XCTAssertEqual(play.vm.audioTracks.map(\.index), [1, 2, 3])
        XCTAssertEqual(play.vm.subtitleTracks.map(\.id), ["off", "4", "5"])
    }

    func testTranscodeOnMPVFillsBothMenusWithoutTheView() async throws {
        let play = try await MPVTrackPlay.start(transcode: true) { state in
            state.audioTracks = [MPVTrackPlay.track(1, .audio, ff: 1)]
        }

        XCTAssertFalse(play.vm.audioTracks.isEmpty)
        XCTAssertEqual(play.vm.subtitleTracks.first?.id, "off")
        XCTAssertGreaterThan(play.vm.subtitleTracks.count, 1)
    }

    // MARK: - Bug 4: menu and engine agree

    func testJellyfinExternalFirstIndexesMapToTheRightEngineTracks() throws {
        let all = try JSONDecoder().decode([MediaStream].self, from: Data("[\(Self.externalFirstStreams)]".utf8))
        XCTAssertEqual(EngineTrackMap.containerIndexOffset(streams: all), 1)
        var state = PlaybackEngineState()
        Self.externalFirstTracks(&state)
        let map = EngineTrackMap(
            streams: all.filter { $0.isExternal != true }, tracks: state.audioTracks + state.subtitleTracks,
            matchesContainerIndex: true, containerIndexOffset: EngineTrackMap.containerIndexOffset(streams: all)
        )

        XCTAssertEqual(map.engineTrackID(forStreamIndex: 2), 1, "English DTS is mpv's first audio")
        XCTAssertEqual(map.engineTrackID(forStreamIndex: 3), 2, "the commentary is mpv's second")
        XCTAssertEqual(map.engineTrackID(forStreamIndex: 4), 1, "the PGS track")
        XCTAssertEqual(map.streamIndex(forEngineTrackID: 1, kind: .audio), 2)
    }

    /// Two sidecars listed first: every embedded stream sits two above its
    /// container index (video 2 = ff 0, audio 3 = ff 1, 4 = ff 2, PGS 5 = ff 3).
    func testTwoExternalsListedFirstShiftByTwo() throws {
        let all = try JSONDecoder().decode([MediaStream].self, from: Data(#"""
            [{"Type":"Subtitle","Index":0,"Codec":"subrip","IsExternal":true},
             {"Type":"Subtitle","Index":1,"Codec":"ass","IsExternal":true},
             {"Type":"Video","Index":2},
             {"Type":"Audio","Index":3},{"Type":"Audio","Index":4},
             {"Type":"Subtitle","Index":5,"Codec":"PGSSUB"}]
            """#.utf8))
        let offset = EngineTrackMap.containerIndexOffset(streams: all)
        XCTAssertEqual(offset, 2)
        var state = PlaybackEngineState()
        Self.externalFirstTracks(&state)
        let map = EngineTrackMap(
            streams: all.filter { $0.isExternal != true }, tracks: state.audioTracks + state.subtitleTracks,
            matchesContainerIndex: true, containerIndexOffset: offset
        )

        XCTAssertEqual(map.engineTrackID(forStreamIndex: 3), 1)
        XCTAssertEqual(map.engineTrackID(forStreamIndex: 4), 2)
        XCTAssertEqual(map.engineTrackID(forStreamIndex: 5), 1, "the PGS track")
        XCTAssertNil(map.engineTrackID(forStreamIndex: 2), "video is not mapped")
        XCTAssertEqual(map.streamIndex(forEngineTrackID: 2, kind: .audio), 4)
    }

    func testExternalsListedLastShiftNothing() throws {
        let streams = try JSONDecoder().decode([MediaStream].self, from: Data(#"""
            [{"Type":"Video","Index":0},{"Type":"Audio","Index":1},{"Type":"Subtitle","Index":2,"IsExternal":true}]
            """#.utf8))
        XCTAssertEqual(EngineTrackMap.containerIndexOffset(streams: streams), 0)
    }

    /// The walk: the menu ticked English DTS, mpv played the AC-3 commentary.
    func testPickingEnglishDTSPlaysTheDTSTrack() async throws {
        let play = try await MPVTrackPlay.start(streams: Self.externalFirstStreams, arrive: Self.externalFirstTracks)
        let commentary = try XCTUnwrap(play.vm.audioTracks.first { $0.index == 3 })
        let english = try XCTUnwrap(play.vm.audioTracks.first { $0.index == 2 })

        play.vm.selectAudioTrack(commentary)
        play.vm.selectAudioTrack(english)

        XCTAssertEqual(play.engine.selectedAudio, [2, 1])
        XCTAssertEqual(play.vm.selectedAudioTrackId, "2")
    }

    /// The server's default audio is not mpv's own pick: the engine is moved
    /// onto it when the track list arrives, so the tick and the sound agree.
    func testServerDefaultAudioIsAppliedWhenTheTrackListArrives() async throws {
        var lines: [[String]] = []
        let play = try await MPVTrackPlay.start(
            streams: Self.externalFirstStreams, arrive: Self.externalFirstTracks,
            sourceFields: #","DefaultAudioStreamIndex":3"#
        ) { vm in
            vm.diagObserver = { stage, fields in if stage == .tracks { lines.append(fields) } }
        }

        XCTAssertEqual(play.engine.selectedAudio, [2], "the commentary, mpv aid 2")
        XCTAssertEqual(play.vm.selectedAudioTrackId, "3")
        let apply = try XCTUnwrap(lines.first { $0.contains("phase=engine-audio") })
        XCTAssertTrue(apply.contains("streamIndex=3"), "\(apply)")
        XCTAssertTrue(apply.contains("aid=2"), "\(apply)")
    }

    /// The session's pick (the commentary, chosen on an earlier transcode)
    /// lands on the commentary track, not on nothing.
    func testSessionAudioPickIsAppliedThroughTheOffset() async throws {
        let streams = try JSONDecoder().decode([MediaStream].self, from: Data("[\(Self.externalFirstStreams)]".utf8))
        let name = PlaybackSelection.audioDisplayName(for: try XCTUnwrap(streams.first { $0.index == 3 }))
        let play = try await MPVTrackPlay.start(
            streams: Self.externalFirstStreams, arrive: Self.externalFirstTracks
        ) { vm in
            vm.sessionAudioPreference = PlayerViewModel.AudioPreference(language: "eng", displayName: name)
        }

        XCTAssertEqual(play.engine.selectedAudio, [2])
        XCTAssertEqual(play.vm.selectedAudioTrackId, "3")
    }
}
