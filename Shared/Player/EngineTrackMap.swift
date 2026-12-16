import Foundation

/// Maps Jellyfin/Plex `MediaStream.index` values to the track ids an engine
/// reports, and back. Engine ids are per kind (mpv `aid` and `sid` both start
/// at 1), so reverse lookups take the kind.
struct EngineTrackMap {
    private struct Key: Hashable {
        let kind: EngineTrack.Kind
        let id: Int
    }

    private var trackIDByStreamIndex: [Int: Int] = [:]
    private var streamIndexByTrack: [Key: Int] = [:]

    /// Jellyfin: match embedded streams on `MediaStream.index ==
    /// EngineTrack.containerIndex + containerIndexOffset` (see
    /// `containerIndexOffset(streams:)`).
    /// Plex (indexes are Plex stream ids): match by ordinal within kind, in
    /// the order the server lists them (file order), external last. A stream
    /// without an id still holds its ordinal (it is a track in the file), so
    /// the streams after it keep their tracks; it is just never mapped.
    /// External tracks match first on `externalFilename` (the URL each
    /// stream was added with, in `externalFilenames`), so a failed add can't
    /// shift the others; the rest by ordinal in both modes, in the order
    /// given: pass them in the order they were added to the engine.
    init(
        streams: [MediaStream], tracks: [EngineTrack], matchesContainerIndex: Bool,
        containerIndexOffset: Int = 0, externalFilenames: [String: Int] = [:]
    ) {
        for kind in [EngineTrack.Kind.audio, .subtitle] {
            let kindStreams = streams.filter { Self.kind(of: $0) == kind }
            let kindTracks = tracks.filter { $0.kind == kind }
            let embeddedStreams = kindStreams.filter { $0.isExternal != true }
            let externalStreams = kindStreams.filter { $0.isExternal == true }
            let embeddedTracks = kindTracks.filter { !$0.isExternal }
            let externalTracks = kindTracks.filter(\.isExternal)

            if matchesContainerIndex {
                for track in embeddedTracks {
                    if let ff = track.containerIndex,
                       embeddedStreams.contains(where: { $0.index == ff + containerIndexOffset }) {
                        link(streamIndex: ff + containerIndexOffset, track: track)
                    }
                }
            } else {
                for (stream, track) in zip(embeddedStreams, embeddedTracks) {
                    link(streamIndex: stream.index, track: track)
                }
            }
            var unmatchedTracks: [EngineTrack] = []
            var matchedIndexes: Set<Int> = []
            for track in externalTracks {
                if let name = track.externalFilename, let index = externalFilenames[name],
                   externalStreams.contains(where: { $0.index == index }) {
                    link(streamIndex: index, track: track)
                    matchedIndexes.insert(index)
                } else {
                    unmatchedTracks.append(track)
                }
            }
            let unmatchedStreams = externalStreams.filter { $0.index.map { !matchedIndexes.contains($0) } ?? true }
            for (stream, track) in zip(unmatchedStreams, unmatchedTracks) {
                link(streamIndex: stream.index, track: track)
            }
        }
    }

    /// How far Jellyfin's embedded stream indexes sit above the file's own
    /// (ffmpeg) indexes. Jellyfin 10.9+ lists external subtitles first, as
    /// indexes 0..<n, and shifts every embedded stream up by n: a file with
    /// one sidecar SRT has video 1, audio 2, 3 where the container (and
    /// mpv's `ff-index`) says 0, 1, 2. Older servers list externals after the
    /// embedded streams, which shifts nothing. So the offset is the number of
    /// external streams indexed below the first embedded one. Takes every
    /// stream of the source, not only the externals added to the engine.
    static func containerIndexOffset(streams: [MediaStream]) -> Int {
        guard let firstEmbedded = streams.filter({ $0.isExternal != true }).compactMap(\.index).min() else { return 0 }
        return streams.filter { $0.isExternal == true && ($0.index ?? .max) < firstEmbedded }.count
    }

    func engineTrackID(forStreamIndex index: Int) -> Int? {
        trackIDByStreamIndex[index]
    }

    func streamIndex(forEngineTrackID id: Int, kind: EngineTrack.Kind) -> Int? {
        streamIndexByTrack[Key(kind: kind, id: id)]
    }

    private mutating func link(streamIndex: Int?, track: EngineTrack) {
        guard let streamIndex else { return }
        trackIDByStreamIndex[streamIndex] = track.id
        streamIndexByTrack[Key(kind: track.kind, id: track.id)] = streamIndex
    }

    private static func kind(of stream: MediaStream) -> EngineTrack.Kind? {
        switch stream.type?.lowercased() {
        case "audio": return .audio
        case "subtitle": return .subtitle
        default: return nil
        }
    }
}
