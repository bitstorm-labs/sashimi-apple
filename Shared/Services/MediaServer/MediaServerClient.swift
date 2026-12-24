import Foundation

// swiftlint:disable discouraged_optional_boolean function_parameter_count
// `isPlayed`/`isFavorite`/`isResumable` are tri-state filters (nil = no
// filter), and the getItems/getPlaybackInfo requirements mirror
// JellyfinClient's full parameter lists (protocol requirements cannot take
// defaults, so SwiftLint counts every parameter).

/// The order `getContents` is asked for, in Jellyfin's words.
struct ContentsSort: Equatable, Sendable {
    let by: String
    let order: String

    /// What is inside `type`: nil for a collection and a playlist, which have
    /// an order of their own. A folder has none: a test server listed it by
    /// name without being asked, but nothing promises that, so ask for it.
    static func inside(_ type: ItemType?) -> ContentsSort? {
        switch type {
        case .boxSet, .playlist: nil
        default: ContentsSort(by: "SortName", order: "Ascending")
        }
    }
}

/// Everything the v1 tvOS browse, detail and home screens call. Requirements
/// are `async` so actor-isolated `JellyfinClient` methods satisfy them as they
/// are. Requirements cannot carry default arguments; the extension below
/// supplies the shorter call shapes with Jellyfin's exact defaults.
protocol MediaLibraryClient: Sendable {
    var kind: ServerKind { get }
    var capabilities: ServerCapabilities { get }
    var currentServerURL: URL? { get async }
    var currentUserId: String? { get async }
    func getLibraryViews() async throws -> [JellyfinLibrary]
    func getItems(
        parentId: String?, includeTypes: [ItemType]?, sortBy: String, sortOrder: String,
        limit: Int, startIndex: Int, isPlayed: Bool?, isFavorite: Bool?, isResumable: Bool?,
        personId: String?, searchTerm: String?
    ) async throws -> ItemsResponse
    /// What is directly inside a library, collection, folder or playlist;
    /// without a `sort`, in the server's own order for it. Photos are
    /// left out: nothing here shows them.
    func getContents(of containerId: String, sort: ContentsSort?, limit: Int, startIndex: Int) async throws -> ItemsResponse
    func getItem(itemId: String) async throws -> BaseItemDto
    func getSeasons(seriesId: String) async throws -> [BaseItemDto]
    func getEpisodes(seriesId: String, seasonId: String?) async throws -> [BaseItemDto]
    func getNextUp(seriesId: String?, limit: Int) async throws -> [BaseItemDto]
    func getResumeItems(limit: Int) async throws -> [BaseItemDto]
    func getContinueWatching(limit: Int) async throws -> [BaseItemDto]?
    func getRecentlyPlayedEpisodes(limit: Int) async throws -> [BaseItemDto]
    func getLatestMedia(
        parentId: String?, limit: Int, includeWatched: Bool, collectionType: String?, groupItems: Bool
    ) async throws -> [BaseItemDto]
    func search(query: String, limit: Int) async throws -> [BaseItemDto]
    func getRandomItem(parentId: String, itemTypes: [ItemType]) async throws -> BaseItemDto?
    func firstRegularEpisode(seriesId: String, unplayedOnly: Bool) async throws -> BaseItemDto?
    func getItemAncestors(itemId: String) async throws -> [BaseItemDto]
    func getLocalTrailers(itemId: String) async throws -> [BaseItemDto]
    func getThemeSongs(itemId: String) async throws -> [BaseItemDto]
    func getAudioStreamURL(itemId: String) async -> URL?
    func markPlayed(itemId: String) async throws
    func markUnplayed(itemId: String) async throws
    func markFavorite(itemId: String) async throws
    func removeFavorite(itemId: String) async throws
    func setPlaybackPosition(itemId: String, ticks: Int64) async throws
    func hideFromContinueWatching(episodeId: String) async throws -> Bool
    func unhideFromContinueWatching(episodeId: String) async throws
    func syncImageURL(itemId: String, imageType: String, maxWidth: Int, tag: String?, serverURL: URL?) -> URL?
    func personImageURL(personId: String, maxWidth: Int, tag: String?, serverURL: URL?) -> URL?
}

/// What `PlayerViewModel` calls. Channel calls stay on `JellyfinClient`.
protocol PlayerServerClient: Sendable {
    func getPlaybackInfo(
        itemId: String, itemType: ItemType?, engine: PlaybackEngineKind, maxBitrate: Int?,
        maxWidth: Int?, forceDirectPlay: Bool, forceTranscode: Bool,
        allowVideoStreamCopy: Bool, allowAudioStreamCopy: Bool,
        tracks: StreamTrackRequest?
    ) async throws -> PlaybackInfoResponse
    func resolveHLSStreamURL(transcodingPath: String) async -> JellyfinClient.HLSStreamResolution?
    func getPlaybackURL(itemId: String, mediaSourceId: String, container: String?) async -> URL?
    func getMediaSegments(itemId: String) async throws -> [MediaSegmentDto]
    func stopActiveEncoding(playSessionId: String) async throws
    func getOwnSession() async throws -> SessionInfoDto?
    var bandwidthStatus: JellyfinClient.BandwidthStatus { get async }
    func waitForBandwidthMeasurement(upTo timeout: Duration) async
    func waitForAnyBandwidthMeasurement(upTo timeout: Duration) async
    /// Starts (or restarts) a probe round for this client's server, as a
    /// network path change needs.
    func startBandwidthMeasurement() async
    func startBandwidthMeasurementIfDue() async
    func recordSustainedThroughput(bitsPerSecond: Double, bytesTransferred: Int64) async
    /// The authenticated request for a sideloaded text subtitle; nil when this
    /// source has none or the client has no credential.
    func subtitleRequest(itemId: String, mediaSourceId: String?, subtitleIndex: Int) async -> URLRequest?
    /// The authenticated request for one trickplay sheet; nil when the
    /// server has no trickplay (Plex) or the client has no credential.
    func trickplayTileRequest(itemId: String, mediaSourceId: String, width: Int, sheetIndex: Int) async -> URLRequest?
    /// Stores a track pick made without a new stream (mpv switches tracks
    /// itself), so the server keeps it as it does a pick sent with a stream
    /// request. Plex: `PUT /library/parts/{id}`. Jellyfin: nothing, because its
    /// pick travels in the next PlaybackInfo request. Never throws: a refused
    /// or failed store leaves playback alone.
    func storeTrackPicks(_ tracks: StreamTrackRequest, itemId: String) async
}

/// One server's whole client surface, whichever software it runs.
protocol MediaServerClient: MediaLibraryClient, PlayerServerClient, PlaybackReportingClient,
                            PlayedStateMarking, TVShuffleSource, PlayerEpisodeNavigationClient {}

// MARK: - Default arguments

/// The shorter call shapes that call sites moved onto the seam use, each
/// forwarding with exactly `JellyfinClient`'s own defaults, so a Jellyfin
/// request is byte-identical whether it is made on `JellyfinClient` directly
/// or through `any MediaLibraryClient` (pinned by `MediaServerSeamTests`).
///
/// Shapes covered (call site → overload):
/// - `getItems(parentId:includeTypes:sortBy:limit:)` (PlayerViewModel+EpisodeNavigation,
///   PlayerViewModel+Loading), `…limit:isPlayed:)` (PlayerViewModel+Loading),
///   `…sortOrder:limit:startIndex:isPlayed:isFavorite:)` (LibraryView),
///   `…sortOrder:limit:)` (RecentlyAddedLibraryRow) → `getItems(…isFavorite:)`.
/// - `getNextUp()` (HomeViewModel), `getNextUp(limit:)` (MediaDetailView+Loading).
/// - `getResumeItems()`, `getContinueWatching()`, `getRecentlyPlayedEpisodes()` (HomeViewModel).
/// - `getLatestMedia(parentId:limit:groupItems:)` (HomeViewModel),
///   `getLatestMedia(parentId:limit:includeWatched:collectionType:)` (RecentlyAddedLibraryRow).
/// - `getEpisodes(seriesId:)`, `search(query:)`.
/// - `syncImageURL(itemId:imageType:maxWidth:tag:)`, `personImageURL(personId:maxWidth:tag:)`.
extension MediaLibraryClient {
    /// Jellyfin defaults: every filter nil, `SortName` ascending, 100 from 0.
    /// Omits only `isResumable` and `personId` (nil), which the full
    /// requirement takes.
    func getItems(
        parentId: String? = nil,
        includeTypes: [ItemType]? = nil,
        sortBy: String = "SortName",
        sortOrder: String = "Ascending",
        limit: Int = 100,
        startIndex: Int = 0,
        isPlayed: Bool? = nil,
        isFavorite: Bool? = nil,
        searchTerm: String? = nil
    ) async throws -> ItemsResponse {
        try await getItems(
            parentId: parentId, includeTypes: includeTypes, sortBy: sortBy, sortOrder: sortOrder,
            limit: limit, startIndex: startIndex, isPlayed: isPlayed, isFavorite: isFavorite,
            isResumable: nil, personId: nil, searchTerm: searchTerm
        )
    }

    func getNextUp(limit: Int = 50) async throws -> [BaseItemDto] {
        try await getNextUp(seriesId: nil, limit: limit)
    }

    func getResumeItems() async throws -> [BaseItemDto] {
        try await getResumeItems(limit: 20)
    }

    func getContinueWatching() async throws -> [BaseItemDto]? {
        try await getContinueWatching(limit: 20)
    }

    func getRecentlyPlayedEpisodes() async throws -> [BaseItemDto] {
        try await getRecentlyPlayedEpisodes(limit: 100)
    }

    /// Jellyfin defaults: 16 items, unwatched only, any collection type, grouped.
    func getLatestMedia(
        parentId: String? = nil,
        limit: Int = 16,
        includeWatched: Bool = false,
        collectionType: String? = nil
    ) async throws -> [BaseItemDto] {
        try await getLatestMedia(
            parentId: parentId, limit: limit, includeWatched: includeWatched,
            collectionType: collectionType, groupItems: true
        )
    }

    /// `groupItems` has no default here: with one, a call naming only
    /// `parentId`/`limit` would match this and the overload above.
    func getLatestMedia(parentId: String?, limit: Int = 16, groupItems: Bool) async throws -> [BaseItemDto] {
        try await getLatestMedia(
            parentId: parentId, limit: limit, includeWatched: false, collectionType: nil, groupItems: groupItems
        )
    }

    func getEpisodes(seriesId: String) async throws -> [BaseItemDto] {
        try await getEpisodes(seriesId: seriesId, seasonId: nil)
    }

    func search(query: String) async throws -> [BaseItemDto] {
        try await search(query: query, limit: 50)
    }

    func syncImageURL(itemId: String, imageType: String = "Primary", maxWidth: Int = 400, tag: String? = nil) -> URL? {
        syncImageURL(itemId: itemId, imageType: imageType, maxWidth: maxWidth, tag: tag, serverURL: nil)
    }

    func personImageURL(personId: String, maxWidth: Int = 150, tag: String? = nil) -> URL? {
        personImageURL(personId: personId, maxWidth: maxWidth, tag: tag, serverURL: nil)
    }
}

/// `getPlaybackInfo(itemId:itemType:engine:)` (MediaDetailView+Loading) and
/// every shorter shape, with `JellyfinClient.getPlaybackInfo`'s defaults.
/// Omits only `tracks` (nil), which the full requirement takes.
extension PlayerServerClient {
    func getPlaybackInfo(
        itemId: String,
        itemType: ItemType? = nil,
        engine: PlaybackEngineKind,
        maxBitrate: Int? = nil,
        maxWidth: Int? = nil,
        forceDirectPlay: Bool = false,
        forceTranscode: Bool = false,
        allowVideoStreamCopy: Bool = true,
        allowAudioStreamCopy: Bool = true
    ) async throws -> PlaybackInfoResponse {
        try await getPlaybackInfo(
            itemId: itemId, itemType: itemType, engine: engine, maxBitrate: maxBitrate,
            maxWidth: maxWidth, forceDirectPlay: forceDirectPlay, forceTranscode: forceTranscode,
            allowVideoStreamCopy: allowVideoStreamCopy, allowAudioStreamCopy: allowAudioStreamCopy,
            tracks: nil
        )
    }
}

// swiftlint:enable discouraged_optional_boolean function_parameter_count

// MARK: - Jellyfin

/// `JellyfinClient` already has every method; `subtitleRequest` and
/// `trickplayTileRequest` live in JellyfinClient.swift because they read the
/// client's private credentials.
extension JellyfinClient: MediaServerClient {
    nonisolated var kind: ServerKind { .jellyfin }
    nonisolated var capabilities: ServerCapabilities { .jellyfin }
}
