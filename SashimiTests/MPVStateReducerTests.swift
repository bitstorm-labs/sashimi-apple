import XCTest
@testable import Sashimi

final class MPVStateReducerTests: XCTestCase {
    private func reduce(_ events: [MPVEvent], from state: PlaybackEngineState = .init()) -> PlaybackEngineState {
        events.reduce(state) { MPVStateReducer.reduce($0, $1) }
    }

    // MARK: Track list and chapters

    func testTrackListParsesAudioAndSubtitlesWithContainerIndex() {
        let tracks = MPVTrackList.tracks(fromJSON: Self.doctorWhoTrackList)
        XCTAssertEqual(tracks.filter { $0.kind == .audio }.map(\.containerIndex), [1])
        XCTAssertEqual(tracks.first { $0.kind == .subtitle }?.codec, "hdmv_pgs_subtitle")
    }

    func testTrackListReadsFlagsLanguageAndChannels() throws {
        let tracks = MPVTrackList.tracks(fromJSON: Self.doctorWhoTrackList)
        let audio = try XCTUnwrap(tracks.first { $0.kind == .audio })
        XCTAssertEqual(audio.id, 1)
        XCTAssertEqual(audio.language, "eng")
        XCTAssertEqual(audio.channels, 6)
        XCTAssertTrue(audio.isDefault)
        let subs = tracks.filter { $0.kind == .subtitle }
        XCTAssertEqual(subs.map(\.id), [1, 2])
        XCTAssertTrue(subs[0].isForced)
        XCTAssertFalse(subs[0].isExternal)
        XCTAssertTrue(subs[1].isExternal)
        XCTAssertNil(subs[1].containerIndex, "external tracks have no ff-index")
        XCTAssertEqual(tracks.first { $0.kind == .video }?.id, 1)
    }

    func testMalformedTrackListYieldsNothing() {
        XCTAssertEqual(MPVTrackList.tracks(fromJSON: "not json"), [])
        XCTAssertEqual(MPVTrackList.tracks(fromJSON: "{}"), [])
        XCTAssertEqual(MPVTrackList.tracks(fromJSON: ""), [])
    }

    func testChaptersParse() {
        let chapters = MPVTrackList.chapters(fromJSON: #"[{"title":"Cold open","time":0.0},{"title":"Titles","time":95.5}]"#)
        XCTAssertEqual(chapters, [EngineChapter(title: "Cold open", startSeconds: 0),
                                  EngineChapter(title: "Titles", startSeconds: 95.5)])
        XCTAssertEqual(MPVTrackList.chapters(fromJSON: "garbage"), [])
    }

    // MARK: Reducer

    func testTimeIsNilWhileSeeking() {
        var s = MPVStateReducer.reduce(.init(), .playbackRestart); s = MPVStateReducer.reduce(s, .timePos(30))
        s = MPVStateReducer.reduce(s, .seeking(true)); XCTAssertNil(s.time)
        XCTAssertTrue(s.isSeeking)
        s = MPVStateReducer.reduce(s, .timePos(31)); XCTAssertNil(s.time, "position updates during a seek are ignored")
        s = MPVStateReducer.reduce(s, .seeking(false)); s = MPVStateReducer.reduce(s, .timePos(90)); XCTAssertEqual(s.time, 90)
    }

    func testTimeIsNilBeforeFirstFrame() {
        var s = reduce([.timePos(12)])
        XCTAssertNil(s.time)
        s = reduce([.playbackRestart, .timePos(12)], from: s)
        XCTAssertTrue(s.hasRenderedFirstFrame)
        XCTAssertEqual(s.time, 12)
    }

    func testEveryRestartIsCounted() {
        XCTAssertEqual(reduce([.playbackRestart, .seeking(true), .seeking(false), .playbackRestart]).playbackRestarts, 2)
    }

    func testPauseAndPausedForCacheFlags() {
        var s = reduce([.pause(false)])
        XCTAssertTrue(s.isPlaying)
        XCTAssertFalse(s.isPaused)
        s = reduce([.pause(true), .pausedForCache(true)], from: s)
        XCTAssertFalse(s.isPlaying)
        XCTAssertTrue(s.isBuffering)
        s = reduce([.pausedForCache(false)], from: s)
        XCTAssertFalse(s.isBuffering)
    }

    func testEndOfFileSetsAndClearsDidEnd() {
        var s = reduce([.eofReached(true)])
        XCTAssertTrue(s.didEnd)
        s = reduce([.eofReached(false)], from: s)
        XCTAssertFalse(s.didEnd)
    }

    func testDurationAndDiagnostics() {
        let s = reduce([.duration(3600), .hwdecCurrent("videotoolbox"), .frameDropCount(4)])
        XCTAssertEqual(s.duration, 3600)
        XCTAssertEqual(s.decodePath, "videotoolbox")
        XCTAssertEqual(s.droppedFrames, 4)
        XCTAssertNil(reduce([.hwdecCurrent("no")]).decodePath)
    }

    func testErrorBeforeFirstFrameIsLoadFailure() {
        XCTAssertEqual(MPVStateReducer.reduce(.init(), .endFile(error: "unrecognized file format")).failure,
                       .loadFailed("unrecognized file format"))
    }

    func testErrorAfterFirstFrameIsPlaybackError() {
        let s = reduce([.playbackRestart, .endFile(error: "demuxer died")])
        XCTAssertEqual(s.failure, .playbackError("demuxer died"))
    }

    func testCleanEndFileIsNotAFailure() {
        XCTAssertNil(reduce([.playbackRestart, .endFile(error: nil)]).failure)
    }

    func testTrackListEventReplacesListsAndSelectsSelected() {
        let s = reduce([.trackList(Self.doctorWhoTrackList)])
        XCTAssertEqual(s.audioTracks.map(\.id), [1])
        XCTAssertEqual(s.subtitleTracks.map(\.id), [1, 2])
        XCTAssertEqual(s.selectedAudioTrackID, 1)
        XCTAssertEqual(s.selectedSubtitleTrackID, 2)
        let cleared = reduce([.trackList("[]")], from: s)
        XCTAssertEqual(cleared.audioTracks, [])
        XCTAssertNil(cleared.selectedSubtitleTrackID)
    }

    func testAidSidEventsSetAndClearSelection() {
        var s = reduce([.aid(2), .sid(3)])
        XCTAssertEqual(s.selectedAudioTrackID, 2)
        XCTAssertEqual(s.selectedSubtitleTrackID, 3)
        s = reduce([.sid(nil)], from: s)
        XCTAssertNil(s.selectedSubtitleTrackID)
    }

    func testVideoParamsAndFps() {
        let s = reduce([.videoParams(width: 3840, height: 2160, gamma: "pq", primaries: "bt.2020"), .fps(23.976)])
        XCTAssertEqual(s.videoInfo, EngineVideoInfo(width: 3840, height: 2160, transfer: "pq",
                                                    primaries: "bt.2020", fps: 23.976))
        let again = reduce([.videoParams(width: 1920, height: 1080, gamma: nil, primaries: nil)], from: s)
        XCTAssertEqual(again.videoInfo?.fps, 23.976, "new params keep the known frame rate")
    }

    func testFpsBeforeVideoParamsIsKept() {
        let s = reduce([.fps(23.976), .videoParams(width: 1920, height: 1080, gamma: nil, primaries: nil)])
        XCTAssertEqual(s.videoInfo?.fps, 23.976)
        XCTAssertEqual(s.videoInfo?.width, 1920)
    }

    func testChapterListEvent() {
        let s = reduce([.chapterList(#"[{"title":"A","time":1}]"#)])
        XCTAssertEqual(s.chapters, [EngineChapter(title: "A", startSeconds: 1)])
    }

    // MARK: Fixture

    /// Shape of a real mpv `track-list` for the Doctor Who PGS title.
    static let doctorWhoTrackList = """
    [
     {"id":1,"type":"video","src-id":0,"ff-index":0,"codec":"hevc","default":true,"forced":false,
      "external":false,"selected":true},
     {"id":1,"type":"audio","src-id":1,"ff-index":1,"lang":"eng","title":"English 5.1","codec":"eac3",
      "demux-channel-count":6,"default":true,"forced":false,"external":false,"selected":true},
     {"id":1,"type":"sub","src-id":2,"ff-index":3,"lang":"eng","codec":"hdmv_pgs_subtitle",
      "default":false,"forced":true,"external":false,"selected":false},
     {"id":2,"type":"sub","codec":"subrip","lang":"eng","title":"English.srt",
      "default":false,"forced":false,"external":true,"selected":true}
    ]
    """
}
