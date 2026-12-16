import Foundation

/// Parses mpv's node properties, which libmpv hands back as JSON when read
/// with `mpv_get_property_string`. Pure Swift so it is unit-testable.
enum MPVTrackList {
    /// mpv `track-list`. mpv's type `"sub"` becomes `.subtitle`; unknown types
    /// and malformed entries are skipped.
    static func tracks(fromJSON json: String) -> [EngineTrack] {
        guard let entries = array(json) else { return [] }
        return entries.compactMap { entry in
            guard let id = entry["id"] as? Int,
                  let type = entry["type"] as? String,
                  let kind = kind(forMPVType: type) else { return nil }
            return EngineTrack(
                id: id,
                kind: kind,
                language: entry["lang"] as? String,
                title: entry["title"] as? String,
                codec: entry["codec"] as? String,
                channels: entry["demux-channel-count"] as? Int,
                isDefault: entry["default"] as? Bool ?? false,
                isForced: entry["forced"] as? Bool ?? false,
                isExternal: entry["external"] as? Bool ?? false,
                containerIndex: entry["ff-index"] as? Int,
                externalFilename: entry["external-filename"] as? String
            )
        }
    }

    /// The ids mpv marks `"selected": true`, per kind.
    static func selectedIDs(fromJSON json: String) -> [EngineTrack.Kind: Int] {
        var result: [EngineTrack.Kind: Int] = [:]
        for entry in array(json) ?? [] where entry["selected"] as? Bool == true {
            if let id = entry["id"] as? Int, let type = entry["type"] as? String,
               let kind = kind(forMPVType: type) {
                result[kind] = id
            }
        }
        return result
    }

    /// mpv `chapter-list`: `[{"title": ..., "time": seconds}]`.
    static func chapters(fromJSON json: String) -> [EngineChapter] {
        (array(json) ?? []).compactMap { entry in
            guard let time = (entry["time"] as? NSNumber)?.doubleValue else { return nil }
            return EngineChapter(title: entry["title"] as? String, startSeconds: time)
        }
    }

    private static func kind(forMPVType type: String) -> EngineTrack.Kind? {
        switch type {
        case "video": return .video
        case "audio": return .audio
        case "sub": return .subtitle
        default: return nil
        }
    }

    private static func array(_ json: String) -> [[String: Any]]? {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return object as? [[String: Any]]
    }
}
