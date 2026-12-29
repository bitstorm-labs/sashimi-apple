import Foundation

/// What the player's timeline shows: chapters and scrubbing pictures.
extension PlexTranslator {
    static func chapters(_ m: PlexMetadata) -> [ChapterInfo]? {
        let chapters = (m.chapters ?? []).compactMap { chapter in
            chapter.startTimeOffset.map {
                ChapterInfo(startPositionTicks: Int64($0) * ticksPerMillisecond, name: chapter.tag, imageTag: nil)
            }
        }
        return chapters.isEmpty ? nil : chapters
    }

    /// Plex answers any moment with the nearest picture it has. Asking for one
    /// every ten seconds, as Jellyfin makes them, keeps the requests few.
    static let pictureInterval = 10_000
    /// The only size Plex makes.
    private static let pictureWidth = 320

    /// Plex's pictures come one by one: a "sheet" with a single picture each.
    /// By part id, which is the media source's id. Nil when no file has any.
    static func scrubbingPictures(_ m: PlexMetadata) -> [String: [String: TrickplayInfo]]? {
        var pictures: [String: [String: TrickplayInfo]] = [:]
        for media in m.media ?? [] {
            for part in media.parts ?? [] where part.indexes?.split(separator: ",").contains("sd") == true {
                guard let id = part.id, let duration = part.duration ?? media.duration ?? m.duration, duration > 0 else { continue }
                pictures[String(id)] = [String(pictureWidth): TrickplayInfo(
                    width: pictureWidth, height: pictureHeight(media), tileWidth: 1, tileHeight: 1,
                    thumbnailCount: duration / pictureInterval + 1, interval: pictureInterval
                )]
            }
        }
        return pictures.isEmpty ? nil : pictures
    }

    /// In the video's own shape; 16:9 when Plex doesn't know it.
    private static func pictureHeight(_ media: PlexMedia) -> Int {
        guard let width = media.width, let height = media.height, width > 0, height > 0 else { return pictureWidth * 9 / 16 }
        return max(1, Int((Double(pictureWidth) * Double(height) / Double(width)).rounded()))
    }
}
