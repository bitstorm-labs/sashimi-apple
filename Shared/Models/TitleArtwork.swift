import Foundation

/// A picture a title has: one entry of Jellyfin's `GET /Items/{id}/Images`.
struct TitleArtwork: Decodable, Equatable, Sendable {
    /// Jellyfin's name for the kind: "Primary", "Backdrop"…
    let type: String
    /// Its place among several of a kind.
    let index: Int?
    let tag: String?

    enum CodingKeys: String, CodingKey {
        case type = "ImageType"
        case index = "ImageIndex"
        case tag = "ImageTag"
    }
}

/// A picture from one of the server's providers.
struct OfferedArtwork: Decodable, Hashable, Sendable {
    let url: String?
    let thumbnailUrl: String?
    let provider: String?
    let width: Int?
    let height: Int?
    let language: String?

    enum CodingKeys: String, CodingKey {
        case url = "Url"
        case thumbnailUrl = "ThumbnailUrl"
        case provider = "ProviderName"
        case width = "Width"
        case height = "Height"
        case language = "Language"
    }
}

struct OfferedArtworkPage: Decodable {
    let images: [OfferedArtwork]?

    enum CodingKeys: String, CodingKey { case images = "Images" }
}
