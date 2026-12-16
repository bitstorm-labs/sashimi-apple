import XCTest
@testable import Sashimi

final class EngineTrackMapTests: XCTestCase {
    private func stream(_ type: String, _ index: Int?, external: Bool = false) -> MediaStream {
        MediaStream(
            type: type, codec: nil, language: nil, displayTitle: nil, title: nil,
            height: nil, width: nil, channels: nil, index: index, isDefault: nil,
            isExternal: external, isForced: nil, videoRangeType: nil, bitRate: nil,
            deliveryUrl: nil, deliveryMethod: nil
        )
    }

    private func track(_ kind: EngineTrack.Kind, _ id: Int, ff: Int?, external: Bool = false) -> EngineTrack {
        EngineTrack(id: id, kind: kind, language: nil, title: nil, codec: nil, channels: nil,
                    isDefault: false, isForced: false, isExternal: external, containerIndex: ff)
    }

    func testJellyfinMapUsesContainerIndexAndExternalSubtitlesLast() {
        let streams = [stream("Video", 0), stream("Audio", 1), stream("Audio", 2),
                       stream("Subtitle", 3), stream("Subtitle", 4, external: true)]
        let tracks = [track(.audio, 1, ff: 1), track(.audio, 2, ff: 2),
                      track(.subtitle, 1, ff: 3), track(.subtitle, 2, ff: nil, external: true)]
        let map = EngineTrackMap(streams: streams, tracks: tracks, matchesContainerIndex: true)
        XCTAssertEqual(map.engineTrackID(forStreamIndex: 2), 2)
        XCTAssertEqual(map.engineTrackID(forStreamIndex: 3), 1)
        XCTAssertEqual(map.engineTrackID(forStreamIndex: 4), 2)
        XCTAssertEqual(map.streamIndex(forEngineTrackID: 2, kind: .subtitle), 4)
        XCTAssertEqual(map.streamIndex(forEngineTrackID: 2, kind: .audio), 2, "kinds have separate id spaces")
        XCTAssertNil(map.engineTrackID(forStreamIndex: 0), "video is not mapped")
        XCTAssertNil(map.engineTrackID(forStreamIndex: 99))
        XCTAssertNil(map.streamIndex(forEngineTrackID: 9, kind: .audio))
    }

    func testPlexMapMatchesByOrdinal() {
        let streams = [stream("Video", 4410), stream("Audio", 4411), stream("Audio", 4412),
                       stream("Subtitle", 4420, external: true), stream("Subtitle", 4419)]
        let tracks = [track(.audio, 1, ff: 1), track(.audio, 2, ff: 2),
                      track(.subtitle, 1, ff: 3), track(.subtitle, 2, ff: nil, external: true)]
        let map = EngineTrackMap(streams: streams, tracks: tracks, matchesContainerIndex: false)
        XCTAssertEqual(map.engineTrackID(forStreamIndex: 4411), 1)
        XCTAssertEqual(map.engineTrackID(forStreamIndex: 4412), 2)
        XCTAssertEqual(map.engineTrackID(forStreamIndex: 4419), 1, "embedded subtitle first")
        XCTAssertEqual(map.engineTrackID(forStreamIndex: 4420), 2, "external subtitle last")
        XCTAssertEqual(map.streamIndex(forEngineTrackID: 2, kind: .audio), 4412)
        XCTAssertEqual(map.streamIndex(forEngineTrackID: 2, kind: .subtitle), 4420)
    }

    func testStreamsWithoutATrackAreUnmapped() {
        let map = EngineTrackMap(streams: [stream("Audio", 1), stream("Audio", 2)],
                                 tracks: [track(.audio, 1, ff: 1)], matchesContainerIndex: false)
        XCTAssertEqual(map.engineTrackID(forStreamIndex: 1), 1)
        XCTAssertNil(map.engineTrackID(forStreamIndex: 2))
    }

    /// A Plex stream without an id is still a track in the file: it holds
    /// its ordinal, so the streams after it keep their tracks.
    func testPlexStreamWithoutIndexKeepsLaterOrdinals() {
        let streams = [stream("Audio", 4411), stream("Audio", nil), stream("Audio", 4413)]
        let tracks = [track(.audio, 1, ff: 1), track(.audio, 2, ff: 2), track(.audio, 3, ff: 3)]
        let map = EngineTrackMap(streams: streams, tracks: tracks, matchesContainerIndex: false)
        XCTAssertEqual(map.engineTrackID(forStreamIndex: 4411), 1)
        XCTAssertEqual(map.engineTrackID(forStreamIndex: 4413), 3)
        XCTAssertNil(map.streamIndex(forEngineTrackID: 2, kind: .audio))
    }

    /// External tracks are matched in the order given (the order the app
    /// added them to the engine), not by index.
    func testExternalTracksMatchInTheGivenOrder() {
        let streams = [stream("Subtitle", 20, external: true), stream("Subtitle", 10, external: true)]
        let tracks = [track(.subtitle, 1, ff: nil, external: true), track(.subtitle, 2, ff: nil, external: true)]
        let map = EngineTrackMap(streams: streams, tracks: tracks, matchesContainerIndex: true)
        XCTAssertEqual(map.engineTrackID(forStreamIndex: 20), 1)
        XCTAssertEqual(map.engineTrackID(forStreamIndex: 10), 2)
    }
}
