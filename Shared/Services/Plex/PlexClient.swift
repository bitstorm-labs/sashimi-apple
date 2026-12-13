import Foundation
import os

/// What `PlexClient` reports to its owner (`SessionManager`, Task 13), which
/// re-resolves the connection on `.network` and asks for sign-in on `.unauthorized`.
enum PlexClientFailure: Equatable, Sendable {
    case network
    case unauthorized
}

// swiftlint:disable discouraged_optional_boolean function_parameter_count
// The getItems/getPlaybackInfo requirements mirror JellyfinClient's parameter
// lists, tri-state filters included (nil = no filter).

/// One Plex Media Server, reached at one connection with that server's own
/// token. Translates Plex JSON into Sashimi's models through `PlexTranslator`.
///
/// Every request carries the token in the `X-Plex-Token` header. The only URLs
/// with a token in them are the ones handed to AVPlayer (`getAudioStreamURL`),
/// and those are never logged.
///
/// Playback, artwork and progress arrive in Tasks 9–11; until then their
/// throwing members throw `PlexError.unsupported` and the others return nil
/// or do nothing.
actor PlexClient: MediaServerClient {
    nonisolated let serverID: String
    nonisolated let machineIdentifier: String
    nonisolated let accountUUID: String
    nonisolated var kind: ServerKind { .plex }
    nonisolated var capabilities: ServerCapabilities { .plex }

    /// The connection in use. Lock-protected rather than actor state so the
    /// nonisolated image builders (Task 9) can read it; `repoint` moves it.
    nonisolated private let base: OSAllocatedUnfairLock<URL>
    nonisolated var baseURL: URL { base.withLock { $0 } }

    private let token: String
    private let defaults: UserDefaults
    private let session: URLSession
    /// Clock for the timeline throttle and journal (Task 11).
    let now: @Sendable () -> Date
    /// `randomIndex(n)` returns an index in `0..<n`; injected so tests can pick.
    private let randomIndex: @Sendable (Int) -> Int
    private let logger = Logger(subsystem: "com.mondominator.sashimi", category: "PlexClient")

    /// Called on transport failures and 401s; SessionManager sets it (Task 13).
    private(set) var onFailure: (@Sendable (PlexClientFailure) async -> Void)?

    init(
        serverID: String,
        baseURL: URL,
        token: String,
        accountUUID: String,
        machineIdentifier: String,
        defaults: UserDefaults = .standard,
        now: @escaping @Sendable () -> Date = Date.init,
        randomIndex: @escaping @Sendable (Int) -> Int = { Int.random(in: 0..<$0) }
    ) {
        self.serverID = serverID
        self.base = OSAllocatedUnfairLock(initialState: baseURL)
        self.token = token
        self.accountUUID = accountUUID
        self.machineIdentifier = machineIdentifier
        self.defaults = defaults
        self.now = now
        self.randomIndex = randomIndex
        self.session = PlexHTTP.makeSession()
    }

    func repoint(baseURL: URL) {
        base.withLock { $0 = baseURL }
    }

    func setOnFailure(_ handler: (@Sendable (PlexClientFailure) async -> Void)?) {
        onFailure = handler
    }

    // MARK: - Requests

    /// `{base}{path}?{query}`, keeping any path the base URL already has.
    nonisolated private func url(_ path: String, query: [URLQueryItem] = []) -> URL? {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        let basePath = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = basePath + path
        components.queryItems = query.isEmpty ? nil : query
        return components.url
    }

    /// GETs `path` and decodes its `MediaContainer`. `start`/`size` page
    /// through Plex's container headers. A 401 or transport failure tells
    /// `onFailure` before it is thrown.
    fileprivate func fetch(
        _ path: String, query: [URLQueryItem] = [], start: Int? = nil, size: Int? = nil
    ) async throws -> PlexMediaContainer {
        guard let url = url(path, query: query) else { throw PlexError.decoding }
        var request = URLRequest(url: url)
        for (field, value) in PlexHTTP.headers(token: token, defaults: defaults) {
            request.setValue(value, forHTTPHeaderField: field)
        }
        if let start { request.setValue(String(start), forHTTPHeaderField: "X-Plex-Container-Start") }
        if let size { request.setValue(String(size), forHTTPHeaderField: "X-Plex-Container-Size") }

        let data: Data
        do {
            data = try await PlexHTTP.data(for: request, session: session)
        } catch let error as PlexError {
            // The endpoint path only: never the host, query or token.
            logger.error("Plex \(path, privacy: .public) failed")
            switch error {
            case .unauthorized: await onFailure?(.unauthorized)
            case .network: await onFailure?(.network)
            default: break
            }
            throw error
        }
        guard let decoded = try? JSONDecoder().decode(PlexResponse<PlexMediaContainer>.self, from: data) else {
            throw PlexError.decoding
        }
        return decoded.mediaContainer
    }

    fileprivate func items(_ container: PlexMediaContainer) -> [BaseItemDto] {
        (container.metadata ?? []).map { PlexTranslator.item($0, libraryName: container.librarySectionTitle) }
    }

    /// The section key in a library id, or nil for an item id.
    nonisolated private func sectionKey(_ id: String) -> String? {
        guard id.hasPrefix(PlexTranslator.sectionIdPrefix) else { return nil }
        return String(id.dropFirst(PlexTranslator.sectionIdPrefix.count))
    }

    /// `/library/metadata/{id}`. A library section id is never an item id.
    private func metadataPath(_ id: String, _ suffix: String = "") throws -> String {
        guard sectionKey(id) == nil, !id.isEmpty else { throw PlexError.unsupported }
        return "/library/metadata/\(id)\(suffix)"
    }

    /// The raw metadata of one item, with markers, guids and extras.
    private func metadata(_ id: String) async throws -> (PlexMetadata, PlexMediaContainer) {
        let container = try await fetch(try metadataPath(id), query: [
            URLQueryItem(name: "includeMarkers", value: "1"),
            URLQueryItem(name: "includeGuids", value: "1"),
            URLQueryItem(name: "includeExtras", value: "1")
        ])
        guard let first = container.metadata?.first else { throw PlexError.httpStatus(404) }
        return (first, container)
    }

    // MARK: - Sorting and filters

    /// Plex's `sort` for a Jellyfin `SortBy`, or nil to keep Plex's natural
    /// order. Index sorts always keep it (episodes in season/episode order). On
    /// an item's children `SortName` keeps it too: Jellyfin's episode and
    /// season sort names follow their index, while `titleSort` would put
    /// "Season 10" before "Season 2".
    static func plexSort(sortBy: String, sortOrder: String, isSection: Bool) -> String? {
        let field: String?
        switch sortBy {
        case "IndexNumber", "ParentIndexNumber,IndexNumber", "ParentIndexNumber": field = nil
        case "SortName": field = isSection ? "titleSort" : nil
        case "DateCreated": field = "addedAt"
        case "PremiereDate", "ProductionYear": field = "originallyAvailableAt"
        case "CommunityRating": field = "audienceRating"
        case "Random": field = "random"
        default: field = "titleSort"
        }
        guard let field else { return nil }
        return sortOrder == "Descending" ? field + ":desc" : field
    }

    /// Plex's numeric `type` filter for a section listing.
    private static func plexType(_ types: [ItemType]?) -> String? {
        for type in types ?? [] {
            switch type {
            case .movie: return "1"
            case .series: return "2"
            case .season: return "3"
            case .episode: return "4"
            default: continue
            }
        }
        return nil
    }

    // MARK: - MediaLibraryClient

    var currentServerURL: URL? { baseURL }
    var currentUserId: String? { accountUUID }

    /// Movie and show sections only; music, photo and other-video sections are hidden in v1.
    func getLibraryViews() async throws -> [JellyfinLibrary] {
        let container = try await fetch("/library/sections")
        return (container.directories ?? []).compactMap(PlexTranslator.library)
    }

    /// A section id lists the section (`/all`); an item id lists its children,
    /// or every episode under it (`/allLeaves`) when episodes are asked for.
    /// `isPlayed: false` sends `unwatched=1`; `isPlayed: true` uses
    /// `watchedFilter` on a section and `playedChildren` under an item.
    /// Favorites, resumable and person filters have no Plex equivalent; their
    /// call sites are gated, so reaching one throws `.unsupported`.
    func getItems(
        parentId: String?, includeTypes: [ItemType]?, sortBy: String, sortOrder: String,
        limit: Int, startIndex: Int, isPlayed: Bool?, isFavorite: Bool?, isResumable: Bool?,
        personId: String?
    ) async throws -> ItemsResponse {
        guard personId == nil, isFavorite == nil, isResumable == nil, let parentId else {
            throw PlexError.unsupported
        }
        var query: [URLQueryItem] = []
        let path: String
        let section = sectionKey(parentId)
        let type = Self.plexType(includeTypes)
        if let section {
            path = "/library/sections/\(section)/all"
            if let type { query.append(URLQueryItem(name: "type", value: type)) }
        } else {
            path = try metadataPath(parentId, includeTypes?.contains(.episode) == true ? "/allLeaves" : "/children")
        }
        if let sort = Self.plexSort(sortBy: sortBy, sortOrder: sortOrder, isSection: section != nil) {
            query.append(URLQueryItem(name: "sort", value: sort))
        }
        if isPlayed == false { query.append(URLQueryItem(name: "unwatched", value: "1")) }
        if isPlayed == true {
            guard section != nil else {
                return try await playedChildren(path, query: query, startIndex: startIndex, limit: limit)
            }
            query.append(Self.watchedFilter(sectionType: type))
        }

        let container = try await fetch(path, query: query, start: startIndex, size: limit)
        let items = items(container)
        return ItemsResponse(items: items, totalRecordCount: container.totalSize ?? container.size ?? items.count)
    }

    func getItem(itemId: String) async throws -> BaseItemDto {
        let (metadata, container) = try await metadata(itemId)
        return PlexTranslator.item(metadata, libraryName: container.librarySectionTitle)
    }

    func getSeasons(seriesId: String) async throws -> [BaseItemDto] {
        items(try await fetch(try metadataPath(seriesId, "/children")))
    }

    func getEpisodes(seriesId: String, seasonId: String?) async throws -> [BaseItemDto] {
        let path = try seasonId.map { try metadataPath($0, "/children") } ?? metadataPath(seriesId, "/allLeaves")
        return items(try await fetch(path))
    }

    /// On Deck, or a series' first unwatched episode.
    func getNextUp(seriesId: String?, limit: Int) async throws -> [BaseItemDto] {
        guard let seriesId else {
            return items(try await fetch("/library/onDeck", size: limit))
        }
        // The first unwatched episode outside the specials season, as
        // firstRegularEpisode picks it.
        let container = try await fetch(
            try metadataPath(seriesId, "/allLeaves"), query: [URLQueryItem(name: "unwatched", value: "1")]
        )
        return (container.metadata ?? [])
            .first { ($0.parentIndex ?? 0) > 0 }
            .map { [PlexTranslator.item($0, libraryName: container.librarySectionTitle)] } ?? []
    }

    /// Continue Watching hub entries that have a resume position.
    func getResumeItems(limit: Int) async throws -> [BaseItemDto] {
        let container = try await fetch("/hubs/continueWatching/items", size: limit)
        return (container.metadata ?? [])
            .filter { $0.viewOffset != nil }
            .map { PlexTranslator.item($0, libraryName: container.librarySectionTitle) }
    }

    /// nil: HomeViewModel builds the row itself, as for a Jellyfin server without the plugin.
    func getContinueWatching(limit: Int) async throws -> [BaseItemDto]? { nil }

    func getRecentlyPlayedEpisodes(limit: Int) async throws -> [BaseItemDto] { [] }

    func getLatestMedia(
        parentId: String?, limit: Int, includeWatched: Bool, collectionType: String?, groupItems: Bool
    ) async throws -> [BaseItemDto] {
        let path: String
        if let parentId {
            guard let section = sectionKey(parentId) else { throw PlexError.unsupported }
            path = "/library/sections/\(section)/recentlyAdded"
        } else {
            path = "/library/recentlyAdded"
        }
        let query = includeWatched ? [] : [URLQueryItem(name: "unwatched", value: "1")]
        return items(try await fetch(path, query: query, size: limit))
    }

    /// Movie, show and episode hubs, flattened in the order Plex ranks them.
    func search(query: String, limit: Int) async throws -> [BaseItemDto] {
        let container = try await fetch("/hubs/search", query: [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "limit", value: String(limit))
        ])
        let kept: Set<String> = ["movie", "show", "episode"]
        let results = (container.hubs ?? [])
            .filter { kept.contains($0.type ?? "") }
            .flatMap { ($0.metadata ?? []).map { PlexTranslator.item($0, libraryName: nil) } }
        // Plex's limit is per hub; the caller's is for the whole list.
        return Array(results.prefix(max(0, limit)))
    }

    func getRandomItem(parentId: String, itemTypes: [ItemType]) async throws -> BaseItemDto? {
        if let section = sectionKey(parentId) {
            var query = [URLQueryItem(name: "sort", value: "random")]
            if let type = Self.plexType(itemTypes) { query.append(URLQueryItem(name: "type", value: type)) }
            return items(try await fetch("/library/sections/\(section)/all", query: query, size: 1)).first
        }
        let suffix = itemTypes.contains(.episode) ? "/allLeaves" : "/children"
        let candidates = items(try await fetch(try metadataPath(parentId, suffix)))
        guard !candidates.isEmpty else { return nil }
        let index = randomIndex(candidates.count)
        return candidates.indices.contains(index) ? candidates[index] : candidates.first
    }

    /// The first episode outside the specials season (season 0).
    func firstRegularEpisode(seriesId: String, unplayedOnly: Bool) async throws -> BaseItemDto? {
        let query = unplayedOnly ? [URLQueryItem(name: "unwatched", value: "1")] : []
        let container = try await fetch(try metadataPath(seriesId, "/allLeaves"), query: query)
        return (container.metadata ?? [])
            .first { ($0.parentIndex ?? 0) > 0 }
            .map { PlexTranslator.item($0, libraryName: container.librarySectionTitle) }
    }

    /// The series an episode or season belongs to.
    func getItemAncestors(itemId: String) async throws -> [BaseItemDto] {
        guard let seriesId = try await getItem(itemId: itemId).seriesId else { return [] }
        return [try await getItem(itemId: seriesId)]
    }

    func getLocalTrailers(itemId: String) async throws -> [BaseItemDto] {
        let container = try await fetch(try metadataPath(itemId, "/extras"))
        return (container.metadata ?? [])
            .filter { $0.subtype == "trailer" }
            .map { PlexTranslator.item($0, libraryName: nil) }
    }

    /// One synthetic item whose id is the theme's path, which
    /// `getAudioStreamURL` turns into a playable URL.
    func getThemeSongs(itemId: String) async throws -> [BaseItemDto] {
        let (metadata, _) = try await metadata(itemId)
        guard let path = metadata.theme ?? metadata.grandparentTheme, path.hasPrefix("/") else { return [] }
        return [BaseItemDto(
            id: path, name: metadata.grandparentTitle ?? metadata.title ?? "", type: .unknown,
            seriesName: nil, seriesId: nil, seasonId: nil, parentId: metadata.ratingKey,
            indexNumber: nil, parentIndexNumber: nil, overview: nil, runTimeTicks: nil, userData: nil,
            imageTags: nil, backdropImageTags: nil, parentBackdropImageTags: nil,
            primaryImageAspectRatio: nil, mediaType: "Audio", libraryName: nil, productionYear: nil,
            communityRating: nil, officialRating: nil, genres: nil, taglines: nil, people: nil,
            criticRating: nil, premiereDate: nil, chapters: nil, path: nil, remoteTrailers: nil,
            localTrailerCount: nil, mediaStreams: nil
        )]
    }

    /// An AVPlayer URL for a theme path: the token sits in the query because
    /// AVPlayer can't send headers (same exception as `JellyfinClient.getPlaybackURL`).
    /// Never log it.
    func getAudioStreamURL(itemId: String) async -> URL? {
        guard itemId.hasPrefix("/") else { return nil }
        return url(itemId, query: [URLQueryItem(name: "X-Plex-Token", value: token)])
    }

    // Task 11.
    func markPlayed(itemId: String) async throws { throw PlexError.unsupported }
    func markUnplayed(itemId: String) async throws { throw PlexError.unsupported }
    func setPlaybackPosition(itemId: String, ticks: Int64) async throws { throw PlexError.unsupported }

    /// Plex has no favorites; the UI hides them, so these never call the server.
    func markFavorite(itemId: String) async throws {}
    func removeFavorite(itemId: String) async throws {}

    /// false: no server-side hiding, so the app's local hiding takes over.
    func hideFromContinueWatching(episodeId: String) async throws -> Bool { false }
    func unhideFromContinueWatching(episodeId: String) async throws {}

    // Task 9.
    nonisolated func syncImageURL(itemId: String, imageType: String, maxWidth: Int, tag: String?, serverURL: URL?) -> URL? {
        nil
    }

    nonisolated func personImageURL(personId: String, maxWidth: Int, tag: String?, serverURL: URL?) -> URL? {
        nil
    }
}

// MARK: - Members Tasks 9–11 complete, and protocol forwarding

extension PlexClient {
    // MARK: Watched filter

    /// Plex's watched-only filter for a section listing. `viewCount>>=0` is
    /// "viewCount greater than 0" (`>>` is Plex's greater-than; `viewCount>>=1`
    /// would mean more than one play). A show counts as watched only when every
    /// episode is, like Jellyfin's `IsPlayed` on a series: `unwatchedLeaves=0`
    /// (`unwatched=0` on shows also returns partly watched ones).
    static func watchedFilter(sectionType: String?) -> URLQueryItem {
        sectionType == "2"
            ? URLQueryItem(name: "unwatchedLeaves", value: "0")
            : URLQueryItem(name: "viewCount>>", value: "0")
    }

    /// Watched-only children of an item. Plex's `/allLeaves` ignores every
    /// watched filter (only `unwatched=1` works there), so the whole list is
    /// fetched, filtered here and paged locally. A show's leaves are bounded.
    fileprivate func playedChildren(
        _ path: String, query: [URLQueryItem], startIndex: Int, limit: Int
    ) async throws -> ItemsResponse {
        let played = items(try await fetch(path, query: query)).filter { $0.userData?.played == true }
        let page = played.dropFirst(max(0, startIndex)).prefix(max(0, limit))
        return ItemsResponse(items: Array(page), totalRecordCount: played.count)
    }

    // MARK: PlayerServerClient (Task 10)

    func getPlaybackInfo(
        itemId: String, itemType: ItemType?, engine: PlaybackEngineKind, maxBitrate: Int?,
        maxWidth: Int?, forceDirectPlay: Bool, forceTranscode: Bool,
        allowVideoStreamCopy: Bool, allowAudioStreamCopy: Bool,
        tracks: StreamTrackRequest?
    ) async throws -> PlaybackInfoResponse {
        throw PlexError.unsupported
    }

    func resolveHLSStreamURL(transcodingPath: String) async -> JellyfinClient.HLSStreamResolution? { nil }
    func getPlaybackURL(itemId: String, mediaSourceId: String, container: String?) async -> URL? { nil }
    func getMediaSegments(itemId: String) async throws -> [MediaSegmentDto] { throw PlexError.unsupported }
    func stopActiveEncoding(playSessionId: String) async throws { throw PlexError.unsupported }
    func getOwnSession() async throws -> SessionInfoDto? { throw PlexError.unsupported }

    var bandwidthStatus: JellyfinClient.BandwidthStatus {
        JellyfinClient.BandwidthStatus(measuredBitrate: nil, cap: 0, isLocalServer: false, isWired: false)
    }

    func waitForBandwidthMeasurement(upTo timeout: Duration) async {}
    func waitForAnyBandwidthMeasurement(upTo timeout: Duration) async {}
    func startBandwidthMeasurementIfNeverRun() async {}
    func recordSustainedThroughput(bitsPerSecond: Double, bytesTransferred: Int64) async {}
    func subtitleRequest(itemId: String, mediaSourceId: String?, subtitleIndex: Int) async -> URLRequest? { nil }

    // MARK: PlaybackReportingClient (Task 11)

    func reportPlaybackStart(itemId: String, positionTicks: Int64, playSessionId: String?, playMethod: String) async throws {
        throw PlexError.unsupported
    }

    func reportPlaybackProgress(itemId: String, positionTicks: Int64, isPaused: Bool, playSessionId: String?) async throws {
        throw PlexError.unsupported
    }

    func reportPlaybackStopped(itemId: String, positionTicks: Int64, playSessionId: String?) async throws {
        throw PlexError.unsupported
    }

    // MARK: TVShuffleSource

    func randomItem(parentId: String, itemTypes: [ItemType]) async throws -> BaseItemDto? {
        try await getRandomItem(parentId: parentId, itemTypes: itemTypes)
    }

    func nextUpEpisode(seriesId: String) async throws -> BaseItemDto? {
        try await getNextUp(seriesId: seriesId, limit: 1).first
    }

    // MARK: PlayerEpisodeNavigationClient

    func getPlayerItems(parentId: String, includeTypes: [ItemType], sortBy: String, limit: Int) async throws -> ItemsResponse {
        try await getItems(
            parentId: parentId, includeTypes: includeTypes, sortBy: sortBy, sortOrder: "Ascending",
            limit: limit, startIndex: 0, isPlayed: nil, isFavorite: nil, isResumable: nil, personId: nil
        )
    }
}

// swiftlint:enable discouraged_optional_boolean function_parameter_count
