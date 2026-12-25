import Foundation
// Compiled into both test targets (project.yml lists it under
// SashimiMobileTests' sources too).
#if os(tvOS)
@testable import Sashimi
#else
@testable import SashimiMobile
#endif

// swiftlint:disable discouraged_optional_boolean function_parameter_count
// The fake implements the protocol requirements, whose parameter lists mirror
// JellyfinClient's (tri-state filters included).

/// A scriptable `MediaServerClient` for tests: canned results in settable
/// properties, every call recorded in `calls` with its full argument list
/// (after default-argument forwarding), so a test can check what reached the
/// server seam without a network.
actor FakeMediaServerClient: MediaServerClient {
    struct Failure: Error, Equatable {}

    nonisolated let kind: ServerKind
    nonisolated let capabilities: ServerCapabilities

    private(set) var calls: [String] = []
    /// Thrown by every throwing call when set.
    var error: Error?
    /// Thrown by `getPlaybackInfo` alone when set.
    var playbackInfoError: Error?
    /// Answers `getPlaybackInfo` by the bitrate asked for (nil = Auto), before
    /// `playbackInfo`: a server that sends one stream and not another.
    var playbackInfoForBitrate: (@Sendable (Int?) throws -> PlaybackInfoResponse)?
    /// The `tracks` of the last `getPlaybackInfo`.
    private(set) var lastTracks: StreamTrackRequest?
    private(set) var lastTranscodingPath: String?

    var serverURL: URL?
    var userId: String?
    var libraryViews: [JellyfinLibrary] = []
    var itemsResponse = ItemsResponse(items: [], totalRecordCount: 0)
    /// Answers for `getItems` in call order, each after its delay, before
    /// `itemsResponse`: lets a test have an older request land last.
    var itemsScript: [(delay: Duration, response: ItemsResponse)] = []
    /// Thrown by `getResumeItems` and `getNextUp` alone when set: the
    /// Continue Watching row fails while the rest of Home loads.
    var continueWatchingError: Error?
    var items: [String: BaseItemDto] = [:]
    /// What `getContents` pages through, by container id; one missing here
    /// fails as `contentsError`, as a deleted container does on Jellyfin (400).
    var contents: [String: [BaseItemDto]] = [:]
    var contentsError: Error = JellyfinError.httpError(statusCode: 400)
    /// Thrown by `getItem` for an id `items` doesn't have.
    var missingItemError: Error = Failure()
    var seasons: [BaseItemDto] = []
    var episodes: [BaseItemDto] = []
    /// Per-season answers for `getEpisodes`; `episodes` otherwise.
    var episodesBySeason: [String: [BaseItemDto]] = [:]
    var nextUp: [BaseItemDto] = []
    var resumeItems: [BaseItemDto] = []
    var continueWatching: [BaseItemDto]?
    var recentlyPlayedEpisodes: [BaseItemDto] = []
    var latestMedia: [BaseItemDto] = []
    /// Per-library answers for `getLatestMedia`; `latestMedia` otherwise.
    var latestByLibrary: [String: [BaseItemDto]] = [:]
    var searchResults: [BaseItemDto] = []
    var randomItem: BaseItemDto?
    var firstRegularEpisode: BaseItemDto?
    var ancestors: [BaseItemDto] = []
    var localTrailers: [BaseItemDto] = []
    var themeSongs: [BaseItemDto] = []
    var audioStreamURL: URL?
    var hideFromContinueWatchingResult = false
    /// What `setPlaybackPosition` does, besides being noted.
    var positionSet: (@Sendable (Int64) async throws -> Void)?
    var playbackInfo = PlaybackInfoResponse(mediaSources: nil, playSessionId: nil)
    var hlsResolution: JellyfinClient.HLSStreamResolution?
    var playbackURL: URL?
    var mediaSegments: [MediaSegmentDto] = []
    var ownSession: SessionInfoDto?
    var bandwidth = JellyfinClient.BandwidthStatus(measuredBitrate: nil, cap: 0, isLocalServer: true, isWired: true)
    var subtitle: URLRequest?
    /// Per-index answers for `subtitleRequest`, before `subtitle`.
    var subtitlesByIndex: [Int: URLRequest] = [:]
    var trickplayRequest: URLRequest?
    var playerItems = ItemsResponse(items: [], totalRecordCount: 0)
    /// `getResumeItems` answers only once `getLatestMedia` has been called
    /// (or after 2 s, noted in `holdTimedOut`): proves the two are in
    /// flight together.
    var holdResumeUntilLatest = false
    private(set) var holdTimedOut = false
    private var latestCalled = false
    /// Libraries whose `getLatestMedia` doesn't answer until the test
    /// removes them from this set: a slow library.
    var holdLatestFor: Set<String> = []
    /// Calls named here ("getItem", "getContents", "getPlaybackInfo", "getEpisodes(<season>)") wait at their start
    /// until `release(_:)`, so a test can act while one is in flight.
    var holds: Set<String> = []
    private var held: [String: [CheckedContinuation<Void, Never>]] = [:]

    init(kind: ServerKind = .plex, capabilities: ServerCapabilities? = nil, serverURL: URL? = nil, userId: String? = nil) {
        self.kind = kind
        self.capabilities = capabilities ?? (kind == .plex ? .plex : .jellyfin)
        self.serverURL = serverURL
        self.userId = userId
    }

    /// Sets canned values from a test: `await fake.configure { $0.items = ["1": item] }`.
    /// (Key paths to actor-isolated properties can't be formed outside the actor.)
    func configure(_ body: @Sendable (isolated FakeMediaServerClient) -> Void) {
        body(self)
    }

    /// Whether a call named in `holds` is waiting.
    func isHolding(_ call: String) -> Bool {
        !(held[call] ?? []).isEmpty
    }

    func waitingCount(_ call: String) -> Int { held[call]?.count ?? 0 }

    /// Lets the longest waiting `call` go on; the others and new ones wait.
    func releaseFirst(_ call: String) {
        guard waitingCount(call) > 0 else { return }
        held[call]?.removeFirst().resume()
    }

    /// Lets every waiting `call` go on, and stops holding new ones.
    func release(_ call: String) {
        holds.remove(call)
        held.removeValue(forKey: call)?.forEach { $0.resume() }
    }

    private func holdIfAsked(_ call: String) async {
        guard holds.contains(call) else { return }
        await withCheckedContinuation { held[call, default: []].append($0) }
    }

    private func record(_ call: String) throws {
        calls.append(call)
        if let error { throw error }
    }

    private static func text(_ value: Any?) -> String {
        guard let value else { return "nil" }
        if let types = value as? [ItemType] { return "[" + types.map(\.rawValue).joined(separator: ",") + "]" }
        return "\(value)"
    }

    // MARK: MediaLibraryClient

    var currentServerURL: URL? { serverURL }
    var currentUserId: String? { userId }

    func getLibraryViews() async throws -> [JellyfinLibrary] {
        try record("getLibraryViews")
        return libraryViews
    }

    func getItems(
        parentId: String?, includeTypes: [ItemType]?, sortBy: String, sortOrder: String,
        limit: Int, startIndex: Int, isPlayed: Bool?, isFavorite: Bool?, isResumable: Bool?,
        personId: String?, searchTerm: String?
    ) async throws -> ItemsResponse {
        let args = [
            "parentId:\(Self.text(parentId))", "includeTypes:\(Self.text(includeTypes))",
            "sortBy:\(sortBy)", "sortOrder:\(sortOrder)", "limit:\(limit)", "startIndex:\(startIndex)",
            "isPlayed:\(Self.text(isPlayed))", "isFavorite:\(Self.text(isFavorite))",
            "isResumable:\(Self.text(isResumable))", "personId:\(Self.text(personId))"
        ] + (searchTerm.map { ["searchTerm:\($0)"] } ?? [])
        try record("getItems(\(args.joined(separator: " ")))")
        if !itemsScript.isEmpty {
            let (delay, response) = itemsScript.removeFirst()
            try await Task.sleep(for: delay)
            return response
        }
        return itemsResponse
    }

    func getContents(of containerId: String, sort: ContentsSort?, limit: Int, startIndex: Int) async throws -> ItemsResponse {
        let order = sort.map { "sort:\($0.by) \($0.order) " } ?? ""
        try record("getContents(\(containerId) \(order)limit:\(limit) startIndex:\(startIndex))")
        await holdIfAsked("getContents")
        try Task.checkCancellation()
        guard let all = contents[containerId] else { throw contentsError }
        return ItemsResponse(items: Array(all.dropFirst(startIndex).prefix(limit)), totalRecordCount: all.count)
    }

    func getItem(itemId: String) async throws -> BaseItemDto {
        await holdIfAsked("getItem")
        try record("getItem(\(itemId))")
        guard let item = items[itemId] else { throw missingItemError }
        return item
    }

    func getSeasons(seriesId: String) async throws -> [BaseItemDto] {
        try record("getSeasons(\(seriesId))")
        return seasons
    }

    func getEpisodes(seriesId: String, seasonId: String?) async throws -> [BaseItemDto] {
        await holdIfAsked("getEpisodes(\(Self.text(seasonId)))")
        try record("getEpisodes(seriesId:\(seriesId) seasonId:\(Self.text(seasonId)))")
        return seasonId.flatMap { episodesBySeason[$0] } ?? episodes
    }

    func getNextUp(seriesId: String?, limit: Int) async throws -> [BaseItemDto] {
        try record("getNextUp(seriesId:\(Self.text(seriesId)) limit:\(limit))")
        if let continueWatchingError { throw continueWatchingError }
        return nextUp
    }

    func getResumeItems(limit: Int) async throws -> [BaseItemDto] {
        try record("getResumeItems(limit:\(limit))")
        if let continueWatchingError { throw continueWatchingError }
        if holdResumeUntilLatest {
            let deadline = Date().addingTimeInterval(2)
            while !latestCalled, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
            holdTimedOut = !latestCalled
        }
        return resumeItems
    }

    func getContinueWatching(limit: Int) async throws -> [BaseItemDto]? {
        try record("getContinueWatching(limit:\(limit))")
        return continueWatching
    }

    func getRecentlyPlayedEpisodes(limit: Int) async throws -> [BaseItemDto] {
        try record("getRecentlyPlayedEpisodes(limit:\(limit))")
        return recentlyPlayedEpisodes
    }

    func getLatestMedia(
        parentId: String?, limit: Int, includeWatched: Bool, collectionType: String?, groupItems: Bool
    ) async throws -> [BaseItemDto] {
        latestCalled = true
        while let parentId, holdLatestFor.contains(parentId) {
            try await Task.sleep(for: .milliseconds(10))
        }
        try record(
            "getLatestMedia(parentId:\(Self.text(parentId)) limit:\(limit) includeWatched:\(includeWatched) "
                + "collectionType:\(Self.text(collectionType)) groupItems:\(groupItems))"
        )
        return parentId.flatMap { latestByLibrary[$0] } ?? latestMedia
    }

    func search(query: String, limit: Int) async throws -> [BaseItemDto] {
        try record("search(query:\(query) limit:\(limit))")
        return searchResults
    }

    func getRandomItem(parentId: String, itemTypes: [ItemType]) async throws -> BaseItemDto? {
        try record("getRandomItem(parentId:\(parentId) itemTypes:\(Self.text(itemTypes)))")
        return randomItem
    }

    func firstRegularEpisode(seriesId: String, unplayedOnly: Bool) async throws -> BaseItemDto? {
        try record("firstRegularEpisode(seriesId:\(seriesId) unplayedOnly:\(unplayedOnly))")
        return firstRegularEpisode
    }

    func getItemAncestors(itemId: String) async throws -> [BaseItemDto] {
        try record("getItemAncestors(\(itemId))")
        return ancestors
    }

    func getLocalTrailers(itemId: String) async throws -> [BaseItemDto] {
        try record("getLocalTrailers(\(itemId))")
        return localTrailers
    }

    func getThemeSongs(itemId: String) async throws -> [BaseItemDto] {
        try record("getThemeSongs(\(itemId))")
        return themeSongs
    }

    func getAudioStreamURL(itemId: String) async -> URL? {
        calls.append("getAudioStreamURL(\(itemId))")
        return audioStreamURL
    }

    func markPlayed(itemId: String) async throws { try record("markPlayed(\(itemId))") }
    func markUnplayed(itemId: String) async throws { try record("markUnplayed(\(itemId))") }
    func markFavorite(itemId: String) async throws {
        await holdIfAsked("markFavorite")
        try record("markFavorite(\(itemId))")
    }
    func removeFavorite(itemId: String) async throws { try record("removeFavorite(\(itemId))") }

    func setPlaybackPosition(itemId: String, ticks: Int64) async throws {
        try record("setPlaybackPosition(\(itemId) ticks:\(ticks))")
        try await positionSet?(ticks)
    }

    func hideFromContinueWatching(episodeId: String) async throws -> Bool {
        try record("hideFromContinueWatching(\(episodeId))")
        return hideFromContinueWatchingResult
    }

    func unhideFromContinueWatching(episodeId: String) async throws {
        try record("unhideFromContinueWatching(\(episodeId))")
    }

    nonisolated func syncImageURL(itemId: String, imageType: String, maxWidth: Int, tag: String?, serverURL: URL?) -> URL? {
        URL(string: "https://fake.example/image/\(itemId)/\(imageType)?maxWidth=\(maxWidth)&tag=\(tag ?? "nil")")
    }

    nonisolated func personImageURL(personId: String, maxWidth: Int, tag: String?, serverURL: URL?) -> URL? {
        URL(string: "https://fake.example/person/\(personId)?maxWidth=\(maxWidth)&tag=\(tag ?? "nil")")
    }

    // MARK: PlayerServerClient

    func getPlaybackInfo(
        itemId: String, itemType: ItemType?, engine: PlaybackEngineKind, maxBitrate: Int?,
        maxWidth: Int?, forceDirectPlay: Bool, forceTranscode: Bool,
        allowVideoStreamCopy: Bool, allowAudioStreamCopy: Bool,
        tracks: StreamTrackRequest?
    ) async throws -> PlaybackInfoResponse {
        let args = [
            "itemId:\(itemId)", "itemType:\(Self.text(itemType?.rawValue))", "engine:\(engine.rawValue)",
            "maxBitrate:\(Self.text(maxBitrate))", "maxWidth:\(Self.text(maxWidth))",
            "forceDirectPlay:\(forceDirectPlay)", "forceTranscode:\(forceTranscode)",
            "allowVideoStreamCopy:\(allowVideoStreamCopy)", "allowAudioStreamCopy:\(allowAudioStreamCopy)",
            "tracks:\(tracks.map { "set subtitleStreamIndex:\($0.subtitleStreamIndex)" } ?? "nil")"
        ]
        await holdIfAsked("getPlaybackInfo")
        try record("getPlaybackInfo(\(args.joined(separator: " ")))")
        lastTracks = tracks
        if let playbackInfoError { throw playbackInfoError }
        return try playbackInfoForBitrate?(maxBitrate) ?? playbackInfo
    }

    func resolveHLSStreamURL(transcodingPath: String) async -> JellyfinClient.HLSStreamResolution? {
        calls.append("resolveHLSStreamURL")
        lastTranscodingPath = transcodingPath
        return hlsResolution
    }

    func getPlaybackURL(itemId: String, mediaSourceId: String, container: String?) async -> URL? {
        calls.append("getPlaybackURL(\(itemId) mediaSourceId:\(mediaSourceId) container:\(Self.text(container)))")
        return playbackURL
    }

    func getMediaSegments(itemId: String) async throws -> [MediaSegmentDto] {
        await holdIfAsked("getMediaSegments")
        try record("getMediaSegments(\(itemId))")
        return mediaSegments
    }

    func stopActiveEncoding(playSessionId: String) async throws {
        try record("stopActiveEncoding(\(playSessionId))")
    }

    func getOwnSession() async throws -> SessionInfoDto? {
        try record("getOwnSession")
        return ownSession
    }

    var bandwidthStatus: JellyfinClient.BandwidthStatus { bandwidth }

    func waitForBandwidthMeasurement(upTo timeout: Duration) async {
        calls.append("waitForBandwidthMeasurement")
    }

    func waitForAnyBandwidthMeasurement(upTo timeout: Duration) async {
        calls.append("waitForAnyBandwidthMeasurement")
    }

    func startBandwidthMeasurement() async {
        calls.append("startBandwidthMeasurement")
    }

    func startBandwidthMeasurementIfDue() async {
        calls.append("startBandwidthMeasurementIfDue")
    }

    func recordSustainedThroughput(bitsPerSecond: Double, bytesTransferred: Int64) async {
        calls.append("recordSustainedThroughput")
    }

    func subtitleRequest(itemId: String, mediaSourceId: String?, subtitleIndex: Int) async -> URLRequest? {
        calls.append("subtitleRequest(\(itemId) mediaSourceId:\(Self.text(mediaSourceId)) index:\(subtitleIndex))")
        return subtitlesByIndex[subtitleIndex] ?? subtitle
    }

    func trickplayTileRequest(itemId: String, mediaSourceId: String, width: Int, sheetIndex: Int) async -> URLRequest? {
        calls.append("trickplayTileRequest(\(itemId) mediaSourceId:\(mediaSourceId) width:\(width) sheet:\(sheetIndex))")
        return trickplayRequest
    }

    func storeTrackPicks(_ tracks: StreamTrackRequest, itemId: String) async {
        calls.append(
            "storeTrackPicks(\(itemId) source:\(tracks.mediaSourceId) audio:\(Self.text(tracks.audioStreamIndex)) "
                + "subtitle:\(tracks.subtitleStreamIndex) clears:\(tracks.clearsStoredSubtitle))"
        )
    }

    // MARK: PlaybackReportingClient

    func reportPlaybackStart(itemId: String, positionTicks: Int64, playSessionId: String?, playMethod: String) async throws {
        try record("reportPlaybackStart(\(itemId) ticks:\(positionTicks) method:\(playMethod))")
    }

    func reportPlaybackProgress(itemId: String, positionTicks: Int64, isPaused: Bool, playSessionId: String?) async throws {
        try record("reportPlaybackProgress(\(itemId) ticks:\(positionTicks) paused:\(isPaused))")
    }

    func reportPlaybackStopped(itemId: String, positionTicks: Int64, playSessionId: String?) async throws {
        try record("reportPlaybackStopped(\(itemId) ticks:\(positionTicks))")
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
        try record("getPlayerItems(parentId:\(parentId) includeTypes:\(Self.text(includeTypes)) sortBy:\(sortBy) limit:\(limit))")
        return playerItems
    }
}

// swiftlint:enable discouraged_optional_boolean function_parameter_count
