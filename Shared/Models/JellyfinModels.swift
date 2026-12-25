import Foundation

// MARK: - String Extensions

extension String {
    /// Cleans up YouTube channel titles by removing common suffixes like " - Videos"
    var cleanedYouTubeTitle: String {
        if hasSuffix(" - Videos") {
            return String(dropLast(9))
        }
        return self
    }
}

// swiftlint:disable discouraged_optional_boolean
// Jellyfin API models use optional booleans - this matches the server response structure

struct AuthenticationResult: Codable {
    let user: UserDto
    let accessToken: String
    let serverId: String

    enum CodingKeys: String, CodingKey {
        case user = "User"
        case accessToken = "AccessToken"
        case serverId = "ServerId"
    }
}

struct UserDto: Codable, Identifiable {
    let id: String
    let name: String
    let serverID: String?
    let primaryImageTag: String?
    /// Present on `/Users/{id}`; absent from the trimmed user an
    /// authentication result or a restored session carries.
    var policy: UserPolicy?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case serverID = "ServerId"
        case primaryImageTag = "PrimaryImageTag"
        case policy = "Policy"
    }
}

/// The slice of Jellyfin's `UserPolicy` the app acts on.
struct UserPolicy: Codable, Equatable {
    let isAdministrator: Bool

    enum CodingKeys: String, CodingKey {
        case isAdministrator = "IsAdministrator"
    }

    init(isAdministrator: Bool) {
        self.isAdministrator = isAdministrator
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isAdministrator = try container.decodeIfPresent(Bool.self, forKey: .isAdministrator) ?? false
    }
}

struct MediaUrl: Codable, Hashable {
    let name: String?
    let url: String?

    enum CodingKeys: String, CodingKey {
        case name = "Name"
        case url = "Url"
    }
}

struct BaseItemDto: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let type: ItemType?
    let seriesName: String?
    let seriesId: String?
    let seasonId: String?
    let parentId: String?
    let indexNumber: Int?
    let parentIndexNumber: Int?
    let overview: String?
    let runTimeTicks: Int64?
    let userData: UserItemDataDto?
    let imageTags: [String: String]?
    let backdropImageTags: [String]?
    let parentBackdropImageTags: [String]?
    let primaryImageAspectRatio: Double?
    let mediaType: String?
    /// Jellyfin includes the owning library on item responses when available.
    /// Keeping it on the item lets shared search/detail routes preserve the
    /// library-specific YouTube presentation without guessing from a file path.
    let libraryName: String?
    let productionYear: Int?
    let communityRating: Double?
    let officialRating: String?
    let genres: [String]?
    let taglines: [String]?
    let people: [PersonInfo]?
    let criticRating: Int?
    let premiereDate: String?
    let chapters: [ChapterInfo]?
    let path: String?
    let remoteTrailers: [MediaUrl]?
    /// Count of local trailer files (from Trailarr etc.) — present when the
    /// query requests Fields=LocalTrailerCount. Drives the local-first Trailer
    /// button (plays inline vs the remote YouTube hand-off).
    let localTrailerCount: Int?
    /// Present only when the item query requests Fields=MediaStreams. Used for
    /// the resolution badge on cover art; nil for series/seasons (no stream).
    let mediaStreams: [MediaStream]?
    /// A series' airing status ("Continuing", "Ended", "Unreleased"). Jellyfin
    /// returns it on full item fetches. A `var` with a default so the
    /// memberwise initialiser used for offline items doesn't need it.
    var status: String?
    // Parent/series image tags. Optional `var`s (not `let`) so the synthesised
    // memberwise init keeps working for callers that predate them. Jellyfin
    // includes them on item responses by default; they feed `imageTag(for:itemId:)`.
    var parentBackdropItemId: String?
    var parentThumbItemId: String?
    var parentThumbImageTag: String?
    var parentLogoItemId: String?
    var parentLogoImageTag: String?
    var seriesPrimaryImageTag: String?
    var seriesThumbImageTag: String?
    /// The entry's id within a playlist (shared lists): what remove and move
    /// address. Only playlist item listings carry it.
    var playlistItemId: String?
    /// External ids ("Tmdb", "Imdb", "Tvdb"), when the query asks for the
    /// ProviderIds field. Search uses the TMDB id to keep Seerr's results
    /// from repeating what the library row already shows.
    var providerIds: [String: String]?
    /// The title the server sorts by, with leading articles dropped ("The
    /// Matrix" sorts as "matrix"/"Matrix"). Jellyfin returns it when the query
    /// asks for the SortName field; Plex's `titleSort`, or the title when the
    /// two match. The A-Z jump matches letters against it, because a grid
    /// sorted by name is ordered by this, not by `name`.
    var sortName: String?
    /// Trickplay thumbnails: media source id → tile width → sheet layout.
    /// Jellyfin returns it when the query asks for the Trickplay field;
    /// Plex items never carry it.
    var trickplay: [String: [String: TrickplayInfo]]?
    /// Whether this user may delete the item: the server's own answer, when
    /// the query asks for the CanDelete field. Gates More › Delete
    /// (`ItemServerActions`).
    var canDelete: Bool?
    /// A library's type (`JellyfinLibrary.collectionType`); nil on other items.
    var collectionType: String?

    /// Resolution chip for cover art: "4K", "HD", or "SD". Nil when the item
    /// has no video stream (series/season) or dimensions are unknown.
    var qualityBadge: String? {
        guard let stream = mediaStreams?.first(where: { $0.type == "Video" }) else { return nil }
        let width = stream.width ?? 0
        let height = stream.height ?? 0
        guard width > 0 || height > 0 else { return nil }
        if width >= 3200 || height >= 2160 { return "4K" }
        if width >= 1280 || height >= 720 { return "HD" }
        return "SD"
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case mediaStreams = "MediaStreams"
        case name = "Name"
        case type = "Type"
        case seriesName = "SeriesName"
        case seriesId = "SeriesId"
        case seasonId = "SeasonId"
        case parentId = "ParentId"
        case indexNumber = "IndexNumber"
        case parentIndexNumber = "ParentIndexNumber"
        case overview = "Overview"
        case runTimeTicks = "RunTimeTicks"
        case userData = "UserData"
        case imageTags = "ImageTags"
        case backdropImageTags = "BackdropImageTags"
        case parentBackdropImageTags = "ParentBackdropImageTags"
        case primaryImageAspectRatio = "PrimaryImageAspectRatio"
        case mediaType = "MediaType"
        case libraryName = "LibraryName"
        case productionYear = "ProductionYear"
        case communityRating = "CommunityRating"
        case officialRating = "OfficialRating"
        case genres = "Genres"
        case taglines = "Taglines"
        case people = "People"
        case criticRating = "CriticRating"
        case premiereDate = "PremiereDate"
        case chapters = "Chapters"
        case path = "Path"
        case remoteTrailers = "RemoteTrailers"
        case localTrailerCount = "LocalTrailerCount"
        case status = "Status"
        case collectionType = "CollectionType"
        case parentBackdropItemId = "ParentBackdropItemId"
        case parentThumbItemId = "ParentThumbItemId"
        case parentThumbImageTag = "ParentThumbImageTag"
        case parentLogoItemId = "ParentLogoItemId"
        case parentLogoImageTag = "ParentLogoImageTag"
        case seriesPrimaryImageTag = "SeriesPrimaryImageTag", seriesThumbImageTag = "SeriesThumbImageTag"
        case playlistItemId = "PlaylistItemId"
        case providerIds = "ProviderIds", sortName = "SortName", trickplay = "Trickplay"
        case canDelete = "CanDelete"
    }

    /// Equality is the compiler's own and compares every field: SwiftUI skips
    /// drawing for an equal value, so anything left out of it goes stale on
    /// screen (#1129). Hashing stays on `id`; equal items still hash alike.
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    var displayTitle: String {
        if type == .episode, let seriesName = seriesName {
            let seasonEp = [parentIndexNumber, indexNumber]
                .compactMap { $0 }
                .enumerated()
                .map { $0.offset == 0 ? "S\($0.element)" : "E\($0.element)" }
                .joined()
            return "\(seriesName) \(seasonEp)"
        }
        return name
    }

    /// Jellyfin normally provides ProductionYear. PremiereDate is a useful
    /// fallback for libraries whose metadata only carries the full date.
    var displayYear: Int? {
        if let productionYear {
            return productionYear
        }
        guard let premiereDate, premiereDate.count >= 4 else { return nil }
        return Int(premiereDate.prefix(4))
    }

    var progressPercent: Double {
        guard let playbackTicks = userData?.playbackPositionTicks,
              let totalTicks = runTimeTicks,
              totalTicks > 0 else { return 0 }
        return Double(playbackTicks) / Double(totalTicks)
    }
}

enum ItemType: String, Codable {
    case movie = "Movie"
    case series = "Series"
    case season = "Season"
    case episode = "Episode"
    case video = "Video"
    case boxSet = "BoxSet"
    case folder = "Folder"
    /// A folder with at least one photo in it. It holds videos and more
    /// folders just the same.
    case photoAlbum = "PhotoAlbum"
    case collectionFolder = "CollectionFolder"
    case playlist = "Playlist"
    case musicAlbum = "MusicAlbum"
    case audio = "Audio"
    case person = "Person"
    case genre = "Genre"
    case trailer = "Trailer"
    case tvChannel = "TvChannel"
    case unknown

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        self = ItemType(rawValue: rawValue) ?? .unknown
    }

    /// Whether an item of this type has media sources of its own and can be
    /// posted to `/Items/{id}/PlaybackInfo`. Container types (Series, Season,
    /// BoxSet, folders) make the server throw `InvalidCastException … to
    /// 'IHasMediaSources'` (HTTP 500) — they must be resolved to an episode
    /// or movie first, as do Playlist, MusicAlbum, Person and Genre. `.unknown`
    /// stays playable on purpose: server types this enum doesn't model are
    /// individual videos. Audio, Trailer and TvChannel have sources of their own.
    var isPlayableMediaType: Bool {
        switch self {
        case .series, .season, .boxSet, .folder, .photoAlbum, .collectionFolder, .playlist, .musicAlbum, .person, .genre:
            return false
        case .movie, .episode, .video, .audio, .trailer, .tvChannel, .unknown:
            return true
        }
    }

    /// Opens a page with the titles inside it (`ContainerPage`) instead of a
    /// title page: there is nothing in it to play itself (#1160).
    var opensItsContents: Bool {
        switch self {
        case .boxSet, .folder, .photoAlbum, .collectionFolder, .playlist: return true
        case .movie, .series, .season, .episode, .video, .musicAlbum, .audio, .person, .genre, .trailer, .tvChannel,
             .unknown: return false
        }
    }
}

struct UserItemDataDto: Codable, Equatable {
    let playbackPositionTicks: Int64?
    let playCount: Int?
    let isFavorite: Bool?
    let played: Bool?
    let lastPlayedDate: String?
    let unplayedItemCount: Int?

    enum CodingKeys: String, CodingKey {
        case playbackPositionTicks = "PlaybackPositionTicks"
        case playCount = "PlayCount"
        case isFavorite = "IsFavorite"
        case played = "Played"
        case lastPlayedDate = "LastPlayedDate"
        case unplayedItemCount = "UnplayedItemCount"
    }
}

/// Jellyfin returns `/Persons` as a paged query result on current servers.
/// Older/server-compatible implementations may return the people as a bare
/// array, so keep the decoder tolerant of both shapes.
struct PeopleResponse: Decodable {
    let items: [PersonInfo]

    private enum CodingKeys: String, CodingKey {
        case items = "Items"
    }

    init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: CodingKeys.self) {
            items = try container.decode([PersonInfo].self, forKey: .items)
        } else {
            let container = try decoder.singleValueContainer()
            items = try container.decode([PersonInfo].self)
        }
    }
}

struct PlaybackInfoResponse: Codable {
    let mediaSources: [MediaSourceInfo]?
    let playSessionId: String?

    enum CodingKeys: String, CodingKey {
        case mediaSources = "MediaSources"
        case playSessionId = "PlaySessionId"
    }
}

/// Response shape for `/Items/{id}/ThemeMedia`. The server returns three
/// sibling result sets (songs, videos, soundtrack); only `ThemeSongsResult`
/// is relevant here. A file-scope (not function-local) type so tests can
/// decode it directly via `@testable import Sashimi` and exercise the real
/// `CodingKeys` mapping, rather than re-implementing it and testing a copy.
struct ThemeMediaResponse: Decodable {
    struct Result: Decodable {
        let items: [BaseItemDto]?
        enum CodingKeys: String, CodingKey { case items = "Items" }
    }
    let themeSongsResult: Result?
    enum CodingKeys: String, CodingKey { case themeSongsResult = "ThemeSongsResult" }
}

struct MediaSourceInfo: Codable {
    let id: String
    let path: String?
    let container: String?
    let supportsDirectPlay: Bool?
    let supportsDirectStream: Bool?
    let supportsTranscoding: Bool?
    let transcodingUrl: String?
    let mediaStreams: [MediaStream]?
    let bitrate: Int?
    /// The audio stream the server will play for this source: the requested
    /// `AudioStreamIndex` when one was sent, otherwise the user's default.
    let defaultAudioStreamIndex: Int?
    /// The subtitle stream the server actually put into this stream
    /// (`StreamTrackRequest.noSubtitle` for none), when the server reports it:
    /// Plex, where a refused track pick leaves the stored tracks in force. Nil
    /// from Jellyfin, which always honours the request. Not decoded.
    var appliedSubtitleStreamIndex: Int?
    /// Plex: the decision re-encodes the video to SDR (`transcodeOutputsSDR`).
    /// Not decoded.
    var videoTranscodeOutputsSDR = false
    /// Plex: whether the decision re-encodes the video (`reencodesVideo`).
    /// Nil from Jellyfin, which says so in TranscodeReasons. Not decoded.
    var videoIsReencoded: Bool?

    /// Whether the server re-encodes this stream's video rather than copying
    /// it: Plex's decision when it gave one, else Jellyfin's reasons.
    var reencodesVideo: Bool {
        videoIsReencoded ?? PlaybackSelection.reencodesVideo(transcodeReasons)
    }

    /// Why the server decided this source cannot be played as-is
    /// (e.g. "ContainerNotSupported", "VideoCodecNotSupported"). Jellyfin
    /// marks the `TranscodeReasons` property `[JsonIgnore]`, so PlaybackInfo
    /// never sends it as a field; the reasons travel only as the
    /// `TranscodeReasons` query parameter of `TranscodingUrl`. Nil when there
    /// is no transcoding URL or it names no reasons.
    var transcodeReasons: [String]? {
        transcodingQueryList("TranscodeReasons")
    }

    /// The comma-separated values of one `TranscodingUrl` query parameter
    /// (matched case-insensitively), e.g. `VideoCodec=hevc,h264`. Nil with no
    /// transcoding URL or no such parameter. Only values leave here: the URL
    /// itself carries the token and is never logged or shown.
    func transcodingQueryList(_ name: String) -> [String]? {
        guard let transcodingUrl,
              let value = URLComponents(string: transcodingUrl)?.queryItems?
                .first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })?
                .value else { return nil }
        let values = value.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return values.isEmpty ? nil : values
    }

    var videoCodec: String? {
        mediaStreams?.first(where: { $0.type == "Video" })?.codec
    }

    var videoResolution: String? {
        guard let stream = mediaStreams?.first(where: { $0.type == "Video" }) else { return nil }
        let width = stream.width ?? 0
        let height = stream.height ?? 0
        guard width > 0 || height > 0 else { return nil }
        // Classify by width first: wide-aspect releases (3840x1920, 3840x1600
        // scope) have sub-2160 heights and would otherwise mislabel as 1080p.
        if width >= 3200 || height >= 2160 { return "4K" }
        if width >= 1800 || height >= 1080 { return "1080p" }
        if width >= 1200 || height >= 720 { return "720p" }
        if height > 0 { return "\(height)p" }
        return "SD"
    }

    var audioCodec: String? {
        mediaStreams?.first(where: { $0.type == "Audio" })?.codec
    }

    var audioChannels: Int? {
        mediaStreams?.first(where: { $0.type == "Audio" })?.channels
    }

    var audioStreams: [MediaStream] {
        mediaStreams?.filter { $0.type == "Audio" } ?? []
    }

    var subtitleStreams: [MediaStream] {
        mediaStreams?.filter { $0.type == "Subtitle" } ?? []
    }

    /// Returns unique audio languages (e.g., ["English", "Spanish", "Japanese"])
    var audioLanguages: [String] {
        let languages = audioStreams.compactMap { stream -> String? in
            if let displayTitle = stream.displayTitle, !displayTitle.isEmpty {
                return displayTitle
            }
            if let language = stream.language, !language.isEmpty {
                return Locale.current.localizedString(forLanguageCode: language) ?? language.uppercased()
            }
            return nil
        }
        // Remove duplicates while preserving order
        var seen = Set<String>()
        return languages.filter { seen.insert($0).inserted }
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case path = "Path"
        case container = "Container"
        case supportsDirectPlay = "SupportsDirectPlay"
        case supportsDirectStream = "SupportsDirectStream"
        case supportsTranscoding = "SupportsTranscoding"
        case transcodingUrl = "TranscodingUrl"
        case mediaStreams = "MediaStreams"
        case bitrate = "Bitrate"
        case defaultAudioStreamIndex = "DefaultAudioStreamIndex"
    }
}

// MARK: - Session info (live playback truth from the server)

/// Subset of /Sessions used by the player's stream-info chip. The server is
/// the only source that can distinguish a full transcode from a remux with
/// the video stream copied (IsVideoDirect).
struct SessionInfoDto: Codable {
    let deviceId: String?
    let playState: SessionPlayState?
    let transcodingInfo: SessionTranscodingInfo?
    let nowPlayingItemId: NowPlayingItemRef?

    enum CodingKeys: String, CodingKey {
        case deviceId = "DeviceId"
        case playState = "PlayState"
        case transcodingInfo = "TranscodingInfo"
        case nowPlayingItemId = "NowPlayingItem"
    }
}

/// Minimal reference to the session's playing item (id only — avoids
/// re-decoding a full BaseItemDto we don't need).
struct NowPlayingItemRef: Codable {
    let id: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
    }
}

struct SessionPlayState: Codable {
    /// "DirectPlay" | "DirectStream" | "Transcode"
    let playMethod: String?

    enum CodingKeys: String, CodingKey {
        case playMethod = "PlayMethod"
    }
}

struct SessionTranscodingInfo: Codable {
    let videoCodec: String?
    let audioCodec: String?
    let bitrate: Int?
    let width: Int?
    let height: Int?
    let isVideoDirect: Bool?
    let isAudioDirect: Bool?
    let transcodeReasons: [String]?

    enum CodingKeys: String, CodingKey {
        case videoCodec = "VideoCodec"
        case audioCodec = "AudioCodec"
        case bitrate = "Bitrate"
        case width = "Width"
        case height = "Height"
        case isVideoDirect = "IsVideoDirect"
        case isAudioDirect = "IsAudioDirect"
        case transcodeReasons = "TranscodeReasons"
    }
}

struct PersonInfo: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let role: String?
    let type: String?
    let primaryImageTag: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case role = "Role"
        case type = "Type"
        case primaryImageTag = "PrimaryImageTag"
    }
}

extension PersonInfo {
    /// Matching key used when resolving the same person across Jellyfin
    /// servers. Servers may differ in casing, diacritics, or punctuation in
    /// their person records (for example, "Jr" versus "Jr.").
    var matchingNameKey: String {
        Self.matchingNameKey(for: name)
    }

    static func matchingNameKey(for name: String) -> String {
        name
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
            .lowercased()
            .filter { $0.isLetter || $0.isNumber }
    }

    /// The most useful role to show when Jellyfin does not provide a character
    /// name. Crew entries commonly have no Role, but their Type still tells a
    /// user why they are in the roster.
    var displayRole: String? {
        if let role, !role.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return role
        }
        guard let type, !type.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return type
    }

    /// On screen rather than behind the camera. Jellyfin types an episode's
    /// guest actors as GuestStar, so Actor alone sorted them in with the crew.
    var isCast: Bool {
        guard let type else { return false }
        return type.caseInsensitiveCompare("Actor") == .orderedSame
            || type.caseInsensitiveCompare("GuestStar") == .orderedSame
    }

    /// Actors lead the roster while directors, writers, and other people stay
    /// discoverable behind them. A stable name sort keeps the section calm
    /// when a server returns people in a different order.
    static func sortedForDisplay(_ people: [PersonInfo], limit: Int = 20) -> [PersonInfo] {
        let sorted = people.sorted { lhs, rhs in
            let lhsIsActor = lhs.isCast
            let rhsIsActor = rhs.isCast
            if lhsIsActor != rhsIsActor {
                return lhsIsActor
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        var seenIDs = Set<String>()
        let unique = sorted.filter { seenIDs.insert($0.id).inserted }
        return Array(unique.prefix(max(0, limit)))
    }
}

struct JellyfinLibrary: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let collectionType: String?
    let imageTags: [String: String]?

    /// Whether the app lists this library at all. Not Music: there is no
    /// music player (#1163). Both servers' `getLibraryViews` go by this, so a
    /// hidden library is missing everywhere: menus, Home, Settings, Siri.
    var isListed: Bool { Self.isListed(collectionType: collectionType) }

    static func isListed(collectionType: String?) -> Bool { collectionType?.lowercased() != "music" }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case collectionType = "CollectionType"
        case imageTags = "ImageTags"
    }
}

struct LibraryViewsResponse: Codable {
    let items: [JellyfinLibrary]

    enum CodingKeys: String, CodingKey {
        case items = "Items"
    }
}

// MARK: - Chapters

struct ChapterInfo: Codable, Equatable {
    let startPositionTicks: Int64
    let name: String?
    let imageTag: String?

    enum CodingKeys: String, CodingKey {
        case startPositionTicks = "StartPositionTicks"
        case name = "Name"
        case imageTag = "ImageTag"
    }

    var startSeconds: Double {
        Double(startPositionTicks) / 10_000_000.0
    }
}

extension BaseItemDto {
    /// The server's chapters in playing order, for a player that has no list
    /// of its own. A single chapter is the whole title, so it is none.
    var playerChapters: [EngineChapter] {
        guard let chapters, chapters.count > 1 else { return [] }
        return chapters
            .map { EngineChapter(title: $0.name, startSeconds: $0.startSeconds) }
            .sorted { $0.startSeconds < $1.startSeconds }
    }
}

extension BaseItemDto {
    /// An episode of Season 0. Specials play after the regular seasons.
    var isSpecial: Bool { type == .episode && parentIndexNumber == 0 }
}

extension Array where Element == BaseItemDto {
    /// Seasons with Specials (Season 0) moved to the end, the order a viewer
    /// works through a show. Relative order is otherwise kept.
    var specialsLast: [BaseItemDto] {
        filter { $0.indexNumber != 0 } + filter { $0.indexNumber == 0 }
    }
}
