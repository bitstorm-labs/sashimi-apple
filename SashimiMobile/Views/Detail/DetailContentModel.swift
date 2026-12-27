import SwiftData
import SwiftUI

/// What a movie, series or episode page shows and does, on iPhone
/// (`PhoneDetailView`), iPad and Mac (`MobileDetailView`): loading (offline
/// from the downloads), the season list, watched state and the admin actions.
/// The views own their layout and what they present. The season page has its
/// own `SeasonDetailViewModel` and shares the static helpers.
@MainActor
final class DetailContentModel: ObservableObject {
    /// List and search endpoints omit heavy fields like People, so `load`
    /// swaps in the full item.
    @Published private(set) var item: BaseItemDto
    @Published private(set) var seasons: [BaseItemDto] = []
    @Published private(set) var episodes: [BaseItemDto] = []
    @Published private(set) var selectedSeason: BaseItemDto?
    /// What a series' Play button plays.
    @Published private(set) var nextPlay: PlayChoice<BaseItemDto> = .finding
    /// A press on it. Shuffle and Trailer end its wait, or two would start.
    @Published var playPress = PlayPress()
    @Published private(set) var isLoadingEpisodes = false
    @Published private(set) var isWatched = false
    @Published private(set) var isFavorite = false
    /// A favorite mark is on its way. A second one waits for it: of two at
    /// once, the page would keep whichever was answered last.
    @Published private(set) var isSendingFavorite = false
    @Published private(set) var hasProgress = false
    /// The episode's series: Go to Series, and the ratings and airing status
    /// an episode has none of its own of.
    @Published private(set) var series: BaseItemDto?
    @Published private(set) var mediaInfo: MediaSourceInfo?
    @Published private(set) var isRefreshing = false
    /// A failed action's message, shown until dismissed.
    @Published var errorMessage: String?

    /// Goes up with every season tab tapped, so a load still running can tell
    /// that the viewer has picked a season since it began.
    private var seasonPicks = 0

    /// Goes up with every favorite mark, so an answer asked for before one
    /// doesn't undo it.
    private var favoriteMarks = 0

    /// Whether `item` is the server's full one, not a list's.
    private var isFullItem = false
    /// Whether the server was asked for the full item, answered or not: what
    /// it says about a trailer is known by then.
    @Published private(set) var hasAskedForFullItem = false

    let serverID: String?
    /// The season a Siri deep-link asked for, instead of Next Up's.
    private let initialSeasonID: String?
    private let clientOverride: (any MediaServerClient)?
    private let isOnlineOverride: (@MainActor () -> Bool)?

    /// `client` and `isOnline` stand in for the page's server and the network
    /// in tests.
    init(
        item: BaseItemDto,
        serverID: String? = nil,
        initialSeasonID: String? = nil,
        client: (any MediaServerClient)? = nil,
        isOnline: (@MainActor () -> Bool)? = nil
    ) {
        self.item = item
        self.serverID = serverID
        self.initialSeasonID = initialSeasonID
        clientOverride = client
        isOnlineOverride = isOnline
        // From the row, or Start Over would push the buttons after it along.
        show(item)
    }

    /// The client for the server this page's title is on.
    private var client: any MediaServerClient {
        clientOverride ?? SessionManager.shared.screenClient(forServerID: serverID)
    }

    private var isOnline: Bool { isOnlineOverride?() ?? NetworkMonitor.shared.isOnline }

    /// Refresh Metadata / Delete for this viewer (administrators; `CanDelete`).
    var serverActions: ItemServerActions {
        SessionManager.shared.itemServerActions(for: item, serverID: serverID)
    }

    var isSeries: Bool { item.type == .series }
    var nextEpisodeToPlay: BaseItemDto? { nextPlay.target }
    var isEpisode: Bool { item.type == .episode }
    /// The item's own Start Over. A movie's waits for the full item: a trailer
    /// that came in later would push it along (#1168).
    var offersStartOver: Bool { hasProgress && (!isMovie || hasAskedForFullItem) }
    var isMovie: Bool { item.type == .movie }
    /// Over the episode list; an episode's page lists the others, as on tvOS.
    var episodesHeading: LocalizedStringKey { isEpisode ? "More Episodes" : "Episodes" }
    var communityRating: Double? { item.communityRating ?? series?.communityRating }
    var criticRating: Int? { item.criticRating ?? series?.criticRating }
    var seriesStatus: String? { series?.status }

    /// The series whose seasons/episodes this page lists (self for a series,
    /// the parent for an episode).
    var contentSeriesId: String {
        if isSeries { return item.id }
        return item.seriesId ?? item.parentId ?? item.id
    }

    /// The episode this page treats as "current": the open episode itself,
    /// or the series page's next-up.
    var currentEpisodeId: String? { isEpisode ? item.id : nextEpisodeToPlay?.id }

    // MARK: - Loading

    func load() async {
        let picks = seasonPicks
        let marks = favoriteMarks
        if isOnline, let fresh = try? await client.getItem(itemId: item.id) {
            isFullItem = true
            show(fresh, isFromServer: marks == favoriteMarks)
        } else {
            show(item)
        }
        hasAskedForFullItem = true
        if isSeries {
            await loadSeriesContent(since: picks)
        } else if isEpisode {
            await loadEpisodeContent(since: picks)
        }

        guard isOnline else { return }
        if !isSeries {
            let info = try? await client.getPlaybackInfo(itemId: item.id, itemType: item.type, engine: .avFoundation)
            if let info { mediaInfo = info.mediaSources?.first }
        }
    }

    /// `isFromServer`: a fresh answer. A row's copy, or an answer asked for
    /// before a favorite was marked, gives way to that mark.
    private func show(_ fresh: BaseItemDto, isFromServer: Bool = false) {
        item = fresh
        isFavorite = isFromServer ? fresh.userData?.isFavorite == true : ItemStateOverrides.shared.isFavorite(fresh)
        isWatched = fresh.userData?.played ?? false
        hasProgress = fresh.progressPercent > 0
    }

    /// The series, fetched now if More was opened before the page had it.
    func loadedSeries(id seriesId: String) async -> BaseItemDto? {
        if series == nil {
            series = try? await client.getItem(itemId: seriesId)
        }
        return series
    }

    /// The season on screen, or fetched.
    func season(id seasonId: String) async -> BaseItemDto? {
        if let selectedSeason, selectedSeason.id == seasonId { return selectedSeason }
        return try? await client.getItem(itemId: seasonId)
    }

    /// `picks` is `seasonPicks` as the load began: a season tapped since then
    /// stays, with the episodes its own tap loads.
    private func loadSeriesContent(since picks: Int) async {
        guard isOnline else {
            if nextPlay == .finding { nextPlay = .nothing }
            if seasonPicks == picks { loadOfflineSeriesContent() }
            return
        }
        do {
            seasons = try await client.getSeasons(seriesId: item.id)
            let requestedSeason = initialSeasonID.flatMap { seasonID in
                seasons.first { $0.id == seasonID }
            }
            await findNextEpisodeToPlay(preferredSeasonID: requestedSeason?.id)
            guard seasonPicks == picks else { return }

            // Before a reload, a tapped season's episodes may still be on
            // their way: dropped when they land, so they can't end this.
            isLoadingEpisodes = false
            if let requestedSeason {
                selectedSeason = requestedSeason
            } else if let seasonId = nextEpisodeToPlay?.seasonId {
                selectedSeason = seasons.first { $0.id == seasonId }
            } else if let firstSeason = seasons.first {
                selectedSeason = firstSeason
            } else {
                return
            }
            if let selectedSeason { await loadEpisodes(of: selectedSeason) }
        } catch {
            if nextPlay == .finding { nextPlay = .failed }
            guard seasonPicks == picks else { return }
            loadOfflineSeriesContent()
        }
    }

    /// Seasons made up from the downloaded episodes, open on the first.
    private func loadOfflineSeriesContent() {
        let downloaded = offlineEpisodes(ofSeries: item.id)
        guard !downloaded.isEmpty else { return }

        let seasonNumbers = Array(Set(downloaded.compactMap { $0.seasonNumber })).sorted()
        seasons = seasonNumbers.map { offlineSeason(number: $0) }
        guard let firstSeason = seasons.first else { return }
        selectedSeason = firstSeason
        isLoadingEpisodes = false
        episodes = downloaded
            .filter { $0.seasonNumber == firstSeason.indexNumber }
            .map { $0.asBaseItemDto }
    }

    private func offlineSeason(number: Int) -> BaseItemDto {
        BaseItemDto(
            id: "offline-season-\(number)", name: String(localized: "Season \(String(number))"), type: .season,
            seriesName: nil, seriesId: item.id, seasonId: nil, parentId: nil,
            indexNumber: number, parentIndexNumber: nil, overview: nil, runTimeTicks: nil,
            userData: nil, imageTags: nil, backdropImageTags: nil, parentBackdropImageTags: nil,
            primaryImageAspectRatio: nil, mediaType: nil, libraryName: nil, productionYear: nil,
            communityRating: nil, officialRating: nil, genres: nil, taglines: nil,
            people: nil, criticRating: nil, premiereDate: nil, chapters: nil,
            path: nil, remoteTrailers: nil, localTrailerCount: nil, mediaStreams: nil
        )
    }

    private func offlineEpisodes(ofSeries seriesId: String) -> [DownloadedItem] {
        guard let container = DownloadManager.shared.modelContainer else { return [] }
        let context = ModelContext(container)
        let predicate = #Predicate<DownloadedItem> { $0.statusRaw == "completed" }
        guard let items = try? context.fetch(FetchDescriptor<DownloadedItem>(predicate: predicate)) else { return [] }
        return OfflineSeriesEpisodes.episodes(
            in: items,
            seriesId: seriesId,
            // An episode page asks for its own show: match that show's name.
            seriesName: isSeries ? item.name : item.seriesName,
            serverID: serverID ?? SessionManager.shared.activeServerId
        )
    }

    /// An episode page lists its whole season, with the show's season list
    /// above it and the show's ratings and status as fallbacks.
    private func loadEpisodeContent(since picks: Int) async {
        guard let seriesId = item.seriesId else { return }
        if let show = try? await client.getItem(itemId: seriesId) { series = show }
        if let loaded = try? await client.getSeasons(seriesId: seriesId) { seasons = loaded }
        guard let seasonId = item.seasonId, seasonPicks == picks else { return }
        selectedSeason = seasons.first { $0.id == seasonId }
        isLoadingEpisodes = false
        if let loaded = try? await client.getEpisodes(seriesId: seriesId, seasonId: seasonId), seasonPicks == picks {
            episodes = loaded
        }
    }

    /// Another season's tab: selected at once, its episodes as they arrive.
    @discardableResult
    func select(_ season: BaseItemDto) -> Task<Void, Never> {
        seasonPicks += 1
        selectedSeason = season
        return Task { await loadEpisodes(of: season) }
    }

    private func loadEpisodes(of season: BaseItemDto) async {
        let seriesId = contentSeriesId
        isLoadingEpisodes = true
        if isOnline, let loaded = try? await client.getEpisodes(seriesId: seriesId, seasonId: season.id) {
            // Another chip was tapped meanwhile: its own load fills the list.
            guard SeasonEpisodesLoad.applies(loadedSeasonID: season.id, selectedSeasonID: selectedSeason?.id) else { return }
            episodes = loaded
            isLoadingEpisodes = false
            return
        }
        guard SeasonEpisodesLoad.applies(loadedSeasonID: season.id, selectedSeasonID: selectedSeason?.id) else { return }
        episodes = offlineEpisodes(ofSeries: seriesId)
            .filter { $0.seasonNumber == season.indexNumber }
            .map { $0.asBaseItemDto }
        isLoadingEpisodes = false
    }

    /// Play pressed after a look that failed.
    func lookForNextEpisodeAgain() async {
        nextPlay = .finding
        await load()
    }

    private func findNextEpisodeToPlay(preferredSeasonID: String? = nil) async {
        nextPlay = nextPlay.lookingAgain
        nextPlay = await PlayChoice.nextEpisode(
            of: contentSeriesId, seasons: seasons, seasonID: preferredSeasonID, client: client
        )
    }
}

// MARK: - Watched state

extension DetailContentModel {
    func toggleWatched() async {
        let newState = !isWatched
        let hadProgress = hasProgress
        isWatched = newState
        if newState { hasProgress = false }
        do {
            try await PlaybackReportDelivery.shared.mark(
                item.id, played: newState, hasEpisodes: item.hasEpisodes, on: serverID, through: client)
        } catch {
            isWatched = !newState
            hasProgress = hadProgress
        }
    }

    /// Shown at once and taken back if the server refuses, as on tvOS. The
    /// cards' menus follow through `ItemStateOverrides`.
    func toggleFavorite() async {
        guard !isSendingFavorite else { return }
        isSendingFavorite = true
        defer { isSendingFavorite = false }
        let newState = !isFavorite
        let mark = ItemStateOverrides.Mark.favorite(newState)
        favoriteMarks += 1
        isFavorite = newState
        let accepted = await ItemStateOverrides.shared.apply(mark, to: item.id) {
            if newState {
                try await client.markFavorite(itemId: item.id)
            } else {
                try await client.removeFavorite(itemId: item.id)
            }
        }
        // Also over a reload that landed in between.
        isFavorite = accepted ? newState : !newState
        if !accepted { errorMessage = mark.failureMessage }
    }

    func seasonWatchAction(for season: BaseItemDto) -> SeasonWatchAction {
        // `episodes` only describes the selected season, and only once loaded.
        let loaded = season.id == selectedSeason?.id && !isLoadingEpisodes ? episodes : nil
        return SeasonWatchAction.resolve(season: season, loadedEpisodes: loaded)
    }

    /// Marks the season on this page's own server, then refreshes what that
    /// touches (watched badges, the season list, Next Up / Play), staying on
    /// the season on screen.
    func applySeasonWatch(_ request: SeasonWatchRequest) async {
        do {
            try await request.action.apply(seasonId: request.season.id, on: serverID, using: client)
        } catch {
            errorMessage = SeasonWatchAction.failureMessage
            return
        }
        if let fresh = try? await client.getItem(itemId: item.id) {
            isWatched = fresh.userData?.played ?? false
            hasProgress = fresh.progressPercent > 0 && !isWatched
        }
        if let reloaded = try? await client.getSeasons(seriesId: contentSeriesId) {
            seasons = reloaded
            selectedSeason = reloaded.first { $0.id == selectedSeason?.id } ?? selectedSeason
        }
        if let selectedSeason { await loadEpisodes(of: selectedSeason) }
        if isSeries { await findNextEpisodeToPlay() }
    }

    /// After playback: "Ends at" counts from the item's own position, and a
    /// series moves on to its next episode.
    func refreshPlaybackState() async {
        let marks = favoriteMarks
        guard let fresh = try? await client.getItem(itemId: item.id) else { return }
        show(fresh, isFromServer: marks == favoriteMarks)
        if isSeries { await findNextEpisodeToPlay() }
    }

    /// A watched mark made anywhere (the episode page over this one, a context
    /// menu, a season or series mark) shows on this page's episodes (#750).
    func applyPlayedStateChange(_ change: PlayedStateChange) async {
        if change.itemId == item.id {
            isWatched = change.played
            if change.played { hasProgress = false }
        }
        let seasonId = selectedSeason?.id
        guard isOnline,
              let fresh = await change.refreshedEpisodes(
                showing: episodes,
                containerIds: [item.id, item.seriesId, item.seasonId],
                seriesId: contentSeriesId,
                seasonId: seasonId,
                client: client
              ),
              selectedSeason?.id == seasonId else { return }
        episodes = fresh
    }
}

// MARK: - Actions

extension DetailContentModel {
    /// The item's local trailer (Trailarr), to play inline.
    func trailerToPlay() async -> BaseItemDto? {
        playPress.cancel()
        // Stopped before the network round-trip, not after: otherwise the
        // theme keeps playing through the fetch, and never stops if it fails.
        DetailAmbience.stopForPlayback()
        return try? await client.getLocalTrailers(itemId: item.id).first
    }

    /// Shuffle: a random episode of this series.
    func randomEpisodeToPlay() async -> BaseItemDto? {
        playPress.cancel()
        guard let episode = try? await client.getRandomItem(parentId: contentSeriesId, itemTypes: [.episode]) else { return nil }
        DetailAmbience.stopForPlayback()
        return episode
    }

    func refreshMetadata() async {
        guard serverActions.refreshMetadata else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            try await JellyfinClient.shared.refreshMetadata(itemId: item.id)
            // Give the server a beat, then pull the refreshed item.
            try? await Task.sleep(for: .seconds(2))
            DetailLogo.forgetMissing()
            if let fresh = try? await client.getItem(itemId: item.id) { item = fresh }
        } catch {
            errorMessage = String(localized: "Failed to refresh metadata: \(error.localizedDescription)")
        }
    }

    /// An administrator changed a title: shown here if it is on this page.
    func titleDidChange(id: String) async {
        let isPageTitle = id == item.id || id == series?.id || id == item.seriesId
        guard isOnline, isPageTitle || seasons.contains(where: { $0.id == id }) || episodes.contains(where: { $0.id == id }) else { return }
        if isPageTitle {
            // The logo's address stays the same when the logo changes.
            if let url = logoURL(for: id) {
                SashimiImagePipeline.shared.cache.removeCachedImage(for: SashimiImagePipeline.request(url: url, serverID: serverID))
            }
            DetailLogo.forgetMissing()
        }
        guard let fresh = try? await client.getItem(itemId: id) else { return }
        if item.id == id { item = fresh }
        if series?.id == id { series = fresh }
        if selectedSeason?.id == id { selectedSeason = fresh }
        if let index = seasons.firstIndex(where: { $0.id == id }) { seasons[index] = fresh }
        if let index = episodes.firstIndex(where: { $0.id == id }) { episodes[index] = fresh }
    }

    /// Whether the item is gone, and the page with it.
    func deleteItem() async -> Bool {
        guard serverActions.delete else { return false }
        do {
            try await JellyfinClient.shared.deleteItem(itemId: item.id)
            return true
        } catch {
            errorMessage = String(localized: "Failed to delete: \(error.localizedDescription)")
            return false
        }
    }
}

// MARK: - Pictures

extension DetailContentModel {
    /// The page's backdrop for a width in pixels; offline, the downloaded
    /// one (a series': its first downloaded episode's).
    func heroURL(maxWidth: Int, isYouTube: Bool) -> URL? {
        guard isOnline else {
            let download = isSeries ? offlineEpisodes(ofSeries: item.id).first : nil
            let itemId = download?.itemId ?? item.id
            let owner = download.map(\.serverID) ?? serverID
            return OfflineImageHelper.backdropURL(for: itemId, serverID: owner)
                ?? OfflineImageHelper.thumbnailURL(for: itemId, serverID: owner)
        }
        return Self.heroURL(for: item, maxWidth: maxWidth, isYouTubeSeries: isSeries && isYouTube, serverID: serverID, client: client)
    }

    /// A picture carrying the item's tag for it, so a changed server image is
    /// a new cache key. Not gated on the network: a false "offline" as the
    /// page is built would hide it for good, and offline it comes from the
    /// cache or shows its placeholder.
    func imageURL(_ itemId: String, _ imageType: String, maxWidth: Int) -> URL? {
        Self.imageURL(DetailHero.Image(itemId: itemId, type: imageType), of: item, maxWidth: maxWidth, serverID: serverID, client: client)
    }

    /// Whether the item says there is a logo; only the full item can.
    func reportsLogo(for itemId: String) -> Bool { item.imageTag(for: "Logo", itemId: itemId) != nil }

    /// The logo of this title, or of its show; nil when it is known to have none.
    func logoURL(for itemId: String) -> URL? {
        if isFullItem, client.kind == .jellyfin, item.saysNoLogo { return nil }
        // Deliberately untagged: OfflineShowView looks this exact URL up
        // cache-only (`returnCacheDataDontLoad`) with no tag to hand.
        return client.syncImageURL(
            itemId: itemId,
            imageType: "Logo",
            maxWidth: ImageSizing.mobileLogoWidth,
            tag: nil,
            serverURL: Self.serverURL(forServerID: serverID)
        )
    }
}

// MARK: - Shared with the season page

extension DetailContentModel {
    /// By library name, never `collectionType` ("tvshows" for both); by path
    /// where the page doesn't know its library.
    static func isYouTube(_ item: BaseItemDto, libraryName: String?) -> Bool {
        libraryName?.lowercased().contains("youtube") == true
            || item.path?.lowercased().contains("youtube") == true
    }

    static func serverURL(forServerID serverID: String?) -> URL? {
        guard let serverID else { return SessionManager.shared.serverURL }
        return SessionManager.shared.servers.first { $0.id == serverID }?.url
    }

    static func heroURL(
        for item: BaseItemDto,
        maxWidth: Int,
        isYouTubeSeries: Bool,
        serverID: String?,
        client: any MediaServerClient
    ) -> URL? {
        let hero = DetailHero.mobileImage(for: item, isYouTubeSeries: isYouTubeSeries)
        let width = heroRequestWidth(maxWidth, isBanner: hero.type == "Banner")
        return imageURL(hero, of: item, maxWidth: width, serverID: serverID, client: client)
    }

    /// A channel banner is a wide strip cropped to a taller frame, so it is
    /// asked for at 1920 at least, however small the window it is drawn in.
    static func heroRequestWidth(_ drawnWidth: Int, isBanner: Bool) -> Int {
        isBanner ? max(1920, drawnWidth) : drawnWidth
    }

    /// The iPhone banner's picture width in pixels, drawn `points` wide.
    /// Before layout (0) it assumes a portrait iPhone's full width.
    static func phoneHeroWidth(points: CGFloat, isBanner: Bool) -> Int {
        isBanner ? 1920 : ImageSizing.backdropPixelWidth(points: points >= 1 ? points : 440)
    }

    private static func imageURL(
        _ image: DetailHero.Image,
        of item: BaseItemDto,
        maxWidth: Int,
        serverID: String?,
        client: any MediaServerClient
    ) -> URL? {
        // A server that is no longer saved: no picture, rather than the
        // active server's for an id that isn't its own.
        guard let serverURL = Self.serverURL(forServerID: serverID) else { return nil }
        return client.syncImageURL(
            itemId: image.itemId,
            imageType: image.type,
            maxWidth: maxWidth,
            tag: item.imageTag(for: image.type, itemId: image.itemId),
            serverURL: serverURL
        )
    }
}
