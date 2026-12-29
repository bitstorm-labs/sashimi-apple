import Foundation

/// A downloaded item the player can switch to without the server.
struct OfflinePlaybackMedia {
    /// The item to play. Its `userData` carries the locally saved resume
    /// point (none once it counts as played), which `loadMedia` resumes from.
    let item: BaseItemDto
    let fileURL: URL
    let subtitles: [OfflineSubtitle]
    var pictures: OfflinePictures?
}

/// Scrubbing pictures that came with a download: `<sheet>.jpg` in a folder.
struct OfflinePictures: Equatable {
    let info: TrickplayInfo
    let folder: URL

    static func file(_ sheet: Int, in folder: URL) -> URL { folder.appendingPathComponent("\(sheet).jpg") }
}

/// Episode navigation over downloads, for local-file playback. The iOS app
/// supplies one backed by its downloads; tvOS has none, so local playback
/// there (and anywhere this is nil) keeps the old no-navigation behavior.
@MainActor
protocol OfflineEpisodeSource: AnyObject {
    /// The downloaded episodes either side of `item` in its series.
    func adjacentEpisodes(to item: BaseItemDto) -> (previous: BaseItemDto?, next: BaseItemDto?)
    /// The local file, subtitles and resume point for `item`, if downloaded.
    func media(for item: BaseItemDto) -> OfflinePlaybackMedia?
    /// Saves where this play of `item` got to (sent to the server later).
    /// `finished`: it played to its end.
    func recordPosition(_ positionTicks: Int64, for item: BaseItemDto, playID: String, finished: Bool)
}
