// swiftlint:disable discouraged_optional_boolean
// Plex answers with optional booleans throughout; nil means "Plex didn't say".
import Foundation

// Decodable Plex Media Server and plex.tv responses.
//
// Every field except the JSON's own structure is optional, and decoding is
// lenient: Plex sends some ids as a number in one endpoint and a string in
// another (`ratingKey`, `librarySectionID`), so ids decode from either, and a
// field with an unexpected type decodes as nil instead of failing the whole
// response. Unknown keys are ignored. `PlexTranslator` turns these into
// Sashimi's models; nothing outside the Plex layer should use them.

/// The `{"MediaContainer": …}` envelope every Plex Media Server response has.
struct PlexResponse<T: Decodable & Sendable>: Decodable, Sendable {
    let mediaContainer: T

    private enum CodingKeys: String, CodingKey {
        case mediaContainer = "MediaContainer"
    }
}

/// A server `MediaContainer`: lists of items, sections or hubs, or `/identity`.
struct PlexMediaContainer: Decodable, Sendable {
    let size: Int?
    let totalSize: Int?
    let offset: Int?
    let title1: String?
    let librarySectionID: Int?
    let librarySectionTitle: String?
    let machineIdentifier: String?
    let version: String?
    let metadata: [PlexMetadata]?
    let directories: [PlexDirectory]?
    let hubs: [PlexHub]?

    private enum CodingKeys: String, CodingKey {
        case size, totalSize, offset, title1, librarySectionID, librarySectionTitle, machineIdentifier, version
        case metadata = "Metadata"
        case directories = "Directory"
        case hubs = "Hub"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        size = c.lossyInt(.size)
        totalSize = c.lossyInt(.totalSize)
        offset = c.lossyInt(.offset)
        title1 = c.lossyString(.title1)
        librarySectionID = c.lossyInt(.librarySectionID)
        librarySectionTitle = c.lossyString(.librarySectionTitle)
        machineIdentifier = c.lossyString(.machineIdentifier)
        version = c.lossyString(.version)
        metadata = c.lossy(.metadata)
        directories = c.lossy(.directories)
        hubs = c.lossy(.hubs)
    }
}

/// A movie, show, season, episode or extra.
struct PlexMetadata: Decodable, Sendable {
    let ratingKey: String?
    let key: String?
    let type: String?
    let title: String?
    /// The title Plex sorts by, without a leading article. Absent when it
    /// matches `title`.
    let titleSort: String?
    let summary: String?
    let year: Int?
    let contentRating: String?
    let audienceRating: Double?
    let rating: Double?
    /// Milliseconds.
    let duration: Int?
    /// Resume position, milliseconds.
    let viewOffset: Int?
    let viewCount: Int?
    let lastViewedAt: Int?
    let leafCount: Int?
    let viewedLeafCount: Int?
    let index: Int?
    let parentIndex: Int?
    let parentRatingKey: String?
    let grandparentRatingKey: String?
    let parentTitle: String?
    let grandparentTitle: String?
    let librarySectionTitle: String?
    let librarySectionID: Int?
    let thumb: String?
    let art: String?
    let parentThumb: String?
    let grandparentThumb: String?
    let grandparentArt: String?
    let theme: String?
    let grandparentTheme: String?
    let originallyAvailableAt: String?
    let tagline: String?
    let studio: String?
    let addedAt: Int?
    let subtype: String?
    let genres: [PlexTag]?
    let roles: [PlexTag]?
    let directors: [PlexTag]?
    let writers: [PlexTag]?
    let guids: [PlexGuid]?
    let images: [PlexImage]?
    let markers: [PlexMarker]?
    /// Only in single-item answers asked with `includeChapters=1`.
    let chapters: [PlexChapter]?
    let media: [PlexMedia]?
    /// Trailers among the item's `Extras` (single-item answers asked with
    /// `includeExtras=1`); nil when the answer carries no Extras (lists).
    let trailerCount: Int?

    private enum CodingKeys: String, CodingKey {
        case ratingKey, key, type, title, titleSort, summary, year, contentRating, audienceRating, rating, duration
        case viewOffset, viewCount, lastViewedAt, leafCount, viewedLeafCount, index, parentIndex
        case parentRatingKey, grandparentRatingKey, parentTitle, grandparentTitle
        case librarySectionTitle, librarySectionID, thumb, art, parentThumb, grandparentThumb, grandparentArt
        case theme, grandparentTheme, originallyAvailableAt, tagline, studio, addedAt, subtype
        case genres = "Genre"
        case roles = "Role"
        case directors = "Director"
        case writers = "Writer"
        case guids = "Guid"
        case images = "Image"
        case markers = "Marker"
        case chapters = "Chapter"
        case media = "Media"
        case extras = "Extras"
    }

    /// Only the extras' subtypes are read.
    private struct Extras: Decodable {
        struct Extra: Decodable { let subtype: String? }
        let metadata: [Extra]?
        private enum CodingKeys: String, CodingKey { case metadata = "Metadata" }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ratingKey = c.lossyString(.ratingKey)
        key = c.lossyString(.key)
        type = c.lossyString(.type)
        title = c.lossyString(.title)
        titleSort = c.lossyString(.titleSort)
        summary = c.lossyString(.summary)
        year = c.lossyInt(.year)
        contentRating = c.lossyString(.contentRating)
        audienceRating = c.lossyDouble(.audienceRating)
        rating = c.lossyDouble(.rating)
        duration = c.lossyInt(.duration)
        viewOffset = c.lossyInt(.viewOffset)
        viewCount = c.lossyInt(.viewCount)
        lastViewedAt = c.lossyInt(.lastViewedAt)
        leafCount = c.lossyInt(.leafCount)
        viewedLeafCount = c.lossyInt(.viewedLeafCount)
        index = c.lossyInt(.index)
        parentIndex = c.lossyInt(.parentIndex)
        parentRatingKey = c.lossyString(.parentRatingKey)
        grandparentRatingKey = c.lossyString(.grandparentRatingKey)
        parentTitle = c.lossyString(.parentTitle)
        grandparentTitle = c.lossyString(.grandparentTitle)
        librarySectionTitle = c.lossyString(.librarySectionTitle)
        librarySectionID = c.lossyInt(.librarySectionID)
        thumb = c.lossyString(.thumb)
        art = c.lossyString(.art)
        parentThumb = c.lossyString(.parentThumb)
        grandparentThumb = c.lossyString(.grandparentThumb)
        grandparentArt = c.lossyString(.grandparentArt)
        theme = c.lossyString(.theme)
        grandparentTheme = c.lossyString(.grandparentTheme)
        originallyAvailableAt = c.lossyString(.originallyAvailableAt)
        tagline = c.lossyString(.tagline)
        studio = c.lossyString(.studio)
        addedAt = c.lossyInt(.addedAt)
        subtype = c.lossyString(.subtype)
        genres = c.lossy(.genres)
        roles = c.lossy(.roles)
        directors = c.lossy(.directors)
        writers = c.lossy(.writers)
        guids = c.lossy(.guids)
        images = c.lossy(.images)
        markers = c.lossy(.markers)
        chapters = c.lossy(.chapters)
        media = c.lossy(.media)
        trailerCount = (try? c.decodeIfPresent(Extras.self, forKey: .extras))
            .flatMap { $0?.metadata?.filter { $0.subtype == "trailer" }.count }
    }
}

/// One version of a title (a file set).
struct PlexMedia: Decodable, Sendable {
    let id: Int?
    let duration: Int?
    /// Kilobits per second.
    let bitrate: Int?
    let width: Int?
    let height: Int?
    let container: String?
    let videoCodec: String?
    let audioCodec: String?
    let videoResolution: String?
    let parts: [PlexPart]?

    private enum CodingKeys: String, CodingKey {
        case id, duration, bitrate, width, height, container, videoCodec, audioCodec, videoResolution
        case parts = "Part"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lossyInt(.id)
        duration = c.lossyInt(.duration)
        bitrate = c.lossyInt(.bitrate)
        width = c.lossyInt(.width)
        height = c.lossyInt(.height)
        container = c.lossyString(.container)
        videoCodec = c.lossyString(.videoCodec)
        audioCodec = c.lossyString(.audioCodec)
        videoResolution = c.lossyString(.videoResolution)
        parts = c.lossy(.parts)
    }
}

/// One file of a media version. `decision` is set in decision responses
/// ("directplay", "copy", "transcode").
struct PlexPart: Decodable, Sendable {
    let id: Int?
    let key: String?
    let container: String?
    let duration: Int?
    /// The file's size in bytes.
    let size: Int?
    let streams: [PlexStream]?
    let decision: String?
    /// "sd" when the server has made scrubbing pictures for this file. Its
    /// default is to make none.
    let indexes: String?

    private enum CodingKeys: String, CodingKey {
        case id, key, container, duration, size, decision, indexes
        case streams = "Stream"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lossyInt(.id)
        key = c.lossyString(.key)
        container = c.lossyString(.container)
        duration = c.lossyInt(.duration)
        size = c.lossyInt(.size)
        streams = c.lossy(.streams)
        decision = c.lossyString(.decision)
        indexes = c.lossyString(.indexes)
    }
}

/// A video (1), audio (2) or subtitle (3) stream. External subtitles carry a
/// `key` to fetch them from.
struct PlexStream: Decodable, Sendable {
    let id: Int?
    let streamType: Int?
    let codec: String?
    let languageCode: String?
    let displayTitle: String?
    let extendedDisplayTitle: String?
    let title: String?
    let isDefault: Bool?
    let selected: Bool?
    let forced: Bool?
    let channels: Int?
    let height: Int?
    let width: Int?
    let bitrate: Int?
    let colorTrc: String?
    /// Video only, e.g. 23.976.
    let frameRate: Double?
    let doviPresent: Bool?
    let doviProfile: Int?
    let doviBLCompatID: Int?
    let key: String?
    let profile: String?
    /// Decision responses only: "directplay", "copy" or "transcode".
    let decision: String?

    private enum CodingKeys: String, CodingKey {
        case id, streamType, codec, languageCode, displayTitle, extendedDisplayTitle, title
        case isDefault = "default"
        case selected, forced, channels, height, width, bitrate, colorTrc, frameRate
        case doviPresent = "DOVIPresent"
        case doviProfile = "DOVIProfile"
        case doviBLCompatID = "DOVIBLCompatID"
        case key, profile, decision
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lossyInt(.id)
        streamType = c.lossyInt(.streamType)
        codec = c.lossyString(.codec)
        languageCode = c.lossyString(.languageCode)
        displayTitle = c.lossyString(.displayTitle)
        extendedDisplayTitle = c.lossyString(.extendedDisplayTitle)
        title = c.lossyString(.title)
        isDefault = c.lossyBool(.isDefault)
        selected = c.lossyBool(.selected)
        forced = c.lossyBool(.forced)
        channels = c.lossyInt(.channels)
        height = c.lossyInt(.height)
        width = c.lossyInt(.width)
        bitrate = c.lossyInt(.bitrate)
        colorTrc = c.lossyString(.colorTrc)
        frameRate = c.lossyDouble(.frameRate)
        doviPresent = c.lossyBool(.doviPresent)
        doviProfile = c.lossyInt(.doviProfile)
        doviBLCompatID = c.lossyInt(.doviBLCompatID)
        key = c.lossyString(.key)
        profile = c.lossyString(.profile)
        decision = c.lossyString(.decision)
    }
}

/// A chapter of the file; the offset is milliseconds. One without a name has
/// no `tag`.
struct PlexChapter: Decodable, Sendable {
    let tag: String?
    let startTimeOffset: Int?

    private enum CodingKeys: String, CodingKey { case tag, startTimeOffset }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tag = c.lossyString(.tag)
        startTimeOffset = c.lossyInt(.startTimeOffset)
    }
}

/// An intro or credits marker; offsets are milliseconds.
struct PlexMarker: Decodable, Sendable {
    let id: Int?
    let type: String?
    let startTimeOffset: Int?
    let endTimeOffset: Int?

    private enum CodingKeys: String, CodingKey {
        case id, type, startTimeOffset, endTimeOffset
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lossyInt(.id)
        type = c.lossyString(.type)
        startTimeOffset = c.lossyInt(.startTimeOffset)
        endTimeOffset = c.lossyInt(.endTimeOffset)
    }
}

/// A genre, cast or crew entry. `thumb` is an absolute plex.tv URL for people.
struct PlexTag: Decodable, Sendable {
    let id: Int?
    let tag: String?
    let role: String?
    let thumb: String?

    private enum CodingKeys: String, CodingKey {
        case id, tag, role, thumb
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lossyInt(.id)
        tag = c.lossyString(.tag)
        role = c.lossyString(.role)
        thumb = c.lossyString(.thumb)
    }
}

/// An external id such as `imdb://tt0111161`, `tmdb://278` or `tvdb://190`.
struct PlexGuid: Decodable, Sendable {
    let id: String?

    private enum CodingKeys: String, CodingKey {
        case id
    }

    init(from decoder: Decoder) throws {
        id = try decoder.container(keyedBy: CodingKeys.self).lossyString(.id)
    }
}

/// Extra artwork (`clearLogo`, `coverPoster`, `background`, …).
struct PlexImage: Decodable, Sendable {
    let type: String?
    let url: String?

    private enum CodingKeys: String, CodingKey {
        case type, url
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = c.lossyString(.type)
        url = c.lossyString(.url)
    }
}

/// A library section from `/library/sections`.
struct PlexDirectory: Decodable, Sendable {
    let key: String?
    let title: String?
    let type: String?
    /// Whether the owner lets this viewer download from the library.
    let allowSync: Bool?

    private enum CodingKeys: String, CodingKey {
        case key, title, type, allowSync
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = c.lossyString(.key)
        title = c.lossyString(.title)
        type = c.lossyString(.type)
        allowSync = c.lossyBool(.allowSync)
    }
}

/// A hub (a titled row of items), from `/hubs/...`.
struct PlexHub: Decodable, Sendable {
    let type: String?
    let hubIdentifier: String?
    let title: String?
    let size: Int?
    let metadata: [PlexMetadata]?

    private enum CodingKeys: String, CodingKey {
        case type, hubIdentifier, title, size
        case metadata = "Metadata"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = c.lossyString(.type)
        hubIdentifier = c.lossyString(.hubIdentifier)
        title = c.lossyString(.title)
        size = c.lossyInt(.size)
        metadata = c.lossy(.metadata)
    }
}

/// One entry of plex.tv's `/api/v2/resources` (a top-level JSON array).
/// `accessToken` is the per-server token: never log it.
struct PlexResource: Decodable, Sendable {
    let name: String?
    let provides: String?
    let clientIdentifier: String?
    let accessToken: String?
    let owned: Bool?
    let sourceTitle: String?
    let connections: [PlexResourceConnection]?
    /// False while the server is offline.
    let presence: Bool?

    private enum CodingKeys: String, CodingKey {
        case name, provides, clientIdentifier, accessToken, owned, sourceTitle, connections, presence
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.lossyString(.name)
        provides = c.lossyString(.provides)
        clientIdentifier = c.lossyString(.clientIdentifier)
        accessToken = c.lossyString(.accessToken)
        owned = c.lossyBool(.owned)
        sourceTitle = c.lossyString(.sourceTitle)
        connections = c.lossy(.connections)
        presence = c.lossyBool(.presence)
    }
}

struct PlexResourceConnection: Decodable, Sendable {
    let uri: URL?
    let local: Bool?
    let relay: Bool?
    let connectionProtocol: String?

    private enum CodingKeys: String, CodingKey {
        case uri, local, relay
        case connectionProtocol = "protocol"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uri = c.lossyString(.uri).flatMap(URL.init(string:))
        local = c.lossyBool(.local)
        relay = c.lossyBool(.relay)
        connectionProtocol = c.lossyString(.connectionProtocol)
    }
}

/// plex.tv's `/api/v2/user` (top-level object).
struct PlexUser: Decodable, Sendable {
    let uuid: String?
    let username: String?
    let title: String?
    let thumb: String?
    /// The account's Plex Pass.
    let subscriptionIsActive: Bool?

    private enum CodingKeys: String, CodingKey {
        case uuid, username, title, thumb, subscription
    }

    private enum SubscriptionKeys: String, CodingKey { case active }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uuid = c.lossyString(.uuid)
        username = c.lossyString(.username)
        title = c.lossyString(.title)
        thumb = c.lossyString(.thumb)
        subscriptionIsActive = (try? c.nestedContainer(keyedBy: SubscriptionKeys.self, forKey: .subscription))?.lossyBool(.active)
    }
}

/// The `MediaContainer` of `/video/:/transcode/universal/decision`.
/// `generalDecisionCode` 1000–1999 means Plex will play it.
struct PlexDecision: Decodable, Sendable {
    let generalDecisionCode: Int?
    let generalDecisionText: String?
    let directPlayDecisionCode: Int?
    let transcodeDecisionCode: Int?
    let metadata: [PlexMetadata]?

    private enum CodingKeys: String, CodingKey {
        case generalDecisionCode, generalDecisionText, directPlayDecisionCode, transcodeDecisionCode
        case metadata = "Metadata"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        generalDecisionCode = c.lossyInt(.generalDecisionCode)
        generalDecisionText = c.lossyString(.generalDecisionText)
        directPlayDecisionCode = c.lossyInt(.directPlayDecisionCode)
        transcodeDecisionCode = c.lossyInt(.transcodeDecisionCode)
        metadata = c.lossy(.metadata)
    }
}

// MARK: - Lenient decoding

/// Shared by the Plex model files (PlexSessionModels.swift).
extension KeyedDecodingContainer {
    /// A string, or a number written as one (`"12"` and `12` both give "12").
    func lossyString(_ key: Key) -> String? {
        if let value = try? decodeIfPresent(String.self, forKey: key) { return value }
        if let value = try? decodeIfPresent(Int.self, forKey: key) { return String(value) }
        if let value = try? decodeIfPresent(Double.self, forKey: key) { return String(value) }
        return nil
    }

    /// An integer, or a string holding one.
    func lossyInt(_ key: Key) -> Int? {
        if let value = try? decodeIfPresent(Int.self, forKey: key) { return value }
        if let value = try? decodeIfPresent(String.self, forKey: key) { return Int(value) }
        if let value = try? decodeIfPresent(Double.self, forKey: key) { return Int(exactly: value) }
        return nil
    }

    func lossyDouble(_ key: Key) -> Double? {
        if let value = try? decodeIfPresent(Double.self, forKey: key) { return value }
        if let value = try? decodeIfPresent(String.self, forKey: key) { return Double(value) }
        return nil
    }

    /// `true`/`false`, `1`/`0` or `"1"`/`"0"`.
    func lossyBool(_ key: Key) -> Bool? {
        if let value = try? decodeIfPresent(Bool.self, forKey: key) { return value }
        if let value = try? decodeIfPresent(Int.self, forKey: key) { return value != 0 }
        if let value = try? decodeIfPresent(String.self, forKey: key) {
            switch value.lowercased() {
            case "1", "true": return true
            case "0", "false": return false
            default: return nil
            }
        }
        return nil
    }

    /// A nested value; nil when absent or malformed.
    func lossy<T: Decodable>(_ key: Key) -> T? {
        (try? decodeIfPresent(T.self, forKey: key)).flatMap { $0 }
    }
}
