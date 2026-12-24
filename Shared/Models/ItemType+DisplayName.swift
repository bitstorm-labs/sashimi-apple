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
        case .playlist: return String(localized: "Playlist")
        case .musicAlbum, .audio, .person, .genre, .trailer, .tvChannel, .unknown: return String(localized: "Item", comment: "media item of unknown type")
        }
    }
}

extension BaseItemDto {
    /// Drawn where the picture is missing. A folder without one looked like a
    /// video whose picture had failed, so nobody could tell that it opens.
    var placeholderSymbol: String {
        type?.opensItsContents == true ? "folder" : "photo"
    }

    /// A card's title as VoiceOver reads it: what opens says what it is.
    func spokenTitle(_ title: String) -> String {
        guard let type, type.opensItsContents else { return title }
        return "\(title), \(type.displayName)"
    }
}
