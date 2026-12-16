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

    /// Jellyfin: match embedded streams on `MediaStream.index == EngineTrack.containerIndex`.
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
        externalFilenames: [String: Int] = [:]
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
                    if let ff = track.containerIndex, embeddedStreams.contains(where: { $0.index == ff }) {
                        link(streamIndex: ff, track: track)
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
