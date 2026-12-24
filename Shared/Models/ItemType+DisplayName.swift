import Foundation

extension ItemType {
    /// The type's name on screen. `rawValue` is the server's identifier and
    /// must never be shown or translated.
    var displayName: String {
        switch self {
        case .movie: return String(localized: "Movie")
        case .series: return String(localized: "Series")
        case .season: return String(localized: "Season")
        case .episode: return String(localized: "Episode")
        case .video: return String(localized: "Video")
        case .boxSet: return String(localized: "Collection")
        case .folder, .photoAlbum: return String(localized: "Folder")
        case .collectionFolder: return String(localized: "Library")
        case .playlist, .musicAlbum, .audio, .person, .genre, .trailer, .tvChannel, .unknown: return String(localized: "Item", comment: "media item of unknown type")
        }
    }
}
