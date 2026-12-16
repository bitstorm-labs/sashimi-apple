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
    /// Plex (indexes are Plex stream ids): match by ordinal within kind, external last.
    /// External tracks match by ordinal in both modes.
    init(streams: [MediaStream], tracks: [EngineTrack], matchesContainerIndex: Bool) {
        for kind in [EngineTrack.Kind.audio, .subtitle] {
            let kindStreams = streams.filter { Self.kind(of: $0) == kind && $0.index != nil }
                .sorted { ($0.index ?? 0) < ($1.index ?? 0) }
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
            for (stream, track) in zip(externalStreams, externalTracks) {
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
