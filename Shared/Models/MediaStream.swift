import Foundation

// DTO decoded from the Jellyfin API: a missing field stays nil (as in
// JellyfinModels.swift).
// swiftlint:disable discouraged_optional_boolean
struct MediaStream: Codable, Equatable {
    let type: String?
    let codec: String?
    let language: String?
    let displayTitle: String?
    let title: String?
    let height: Int?
    let width: Int?
    let channels: Int?
    let index: Int?
    let isDefault: Bool?
    let isExternal: Bool?
    let isForced: Bool?
    let videoRangeType: String?
    let bitRate: Int?
    /// Server-relative URL for fetching an external (sidecar) subtitle
    /// stream. Only populated for external streams; an engine that renders
    /// subtitles itself loads these instead of overlaying VTT app-side.
    let deliveryUrl: String?
    /// How the server intends the stream to reach the client
    /// ("Embed", "External", "Encode", "Hls", "Drop").
    let deliveryMethod: String?
    /// The codec's profile, e.g. "Dolby Digital Plus + Dolby Atmos" or
    /// "DTS-HD MA": what tells two same-codec audio tracks apart (#808).
    var profile: String?
    /// Video only: the stream's frame rate, as the server measured it
    /// (`RealFrameRate`, else `AverageFrameRate`). What the TV is asked to
    /// match when mpv plays (`DisplayCriteriaPlan`).
    var realFrameRate: Float?
    var averageFrameRate: Float?

    enum CodingKeys: String, CodingKey {
        case type = "Type"
        case codec = "Codec"
        case language = "Language"
        case displayTitle = "DisplayTitle"
        case title = "Title"
        case height = "Height"
        case width = "Width"
        case channels = "Channels"
        case index = "Index"
        case isDefault = "IsDefault"
        case isExternal = "IsExternal"
        case isForced = "IsForced"
        case videoRangeType = "VideoRangeType"
        case bitRate = "BitRate"
        case deliveryUrl = "DeliveryUrl"
        case deliveryMethod = "DeliveryMethod"
        case profile = "Profile"
        case realFrameRate = "RealFrameRate"
        case averageFrameRate = "AverageFrameRate"
    }
}
