import Foundation

/// The season page (#760): one season of a show, its episodes with their
/// watched state, Play for the next unwatched episode and the season-wide
/// watched mark. Shared by the tvOS and iOS season pages.
@MainActor
final class SeasonDetailViewModel: ObservableObject {
    @Published private(set) var season: BaseItemDto
    @Published private(set) var series: BaseItemDto?
    @Published var episodes: [BaseItemDto] = []
    @Published private(set) var isLoading = false
    @Published private(set) var hasLoaded = false
    @Published private(set) var loadFailed = false

    private var hasFetched = false
    private let clientOverride: (any MediaServerClient)?
    private let serverID: String?
    private var client: any MediaServerClient {
        clientOverride ?? SessionManager.shared.screenClient(forServerID: serverID)
    }

    /// `serverID` is the server the season is on (nil: the active one).
    init(season: BaseItemDto, serverID: String? = nil, client: (any MediaServerClient)? = nil) {
        self.season = season
        self.serverID = serverID
        clientOverride = client
    }

    var seriesId: String? { season.seriesId ?? season.parentId }

    /// The show's name: the page's title.
    var title: String { season.seriesName ?? series?.name ?? season.name }

    /// The season's name alone until its episodes are known: "0 episodes" would be wrong.
    var subtitle: String {
        hasLoaded && !loadFailed ? SeasonPageText.subtitle(seasonName: season.name, episodes: episodes) : season.name
    }

    var playTarget: SeasonPlayTarget? { SeasonPlayTarget.choose(from: episodes) }

    /// What Play plays, or whether that is still being looked for.
    var playChoice: PlayChoice<SeasonPlayTarget> {
        if let playTarget { return .found(playTarget) }
        if loadFailed { return isLoading ? .finding : .failed }
        return hasLoaded ? .nothing : .finding
    }

    /// Mark Season Watched, or Unwatched once every episode is watched.
    var watchAction: SeasonWatchAction {
        SeasonWatchAction.resolve(season: season, loadedEpisodes: hasLoaded ? episodes : nil)
    }

    var status: SeriesStatus? { SeriesStatus(item: season, seriesStatus: series?.status) }

    /// The season's own rating is rarely set; the show's is.
    var officialRating: String? { season.officialRating ?? series?.officialRating }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        if let fresh = try? await client.getItem(itemId: season.id) {
            season = fresh
        }
        if series == nil, let seriesId {
            series = try? await client.getItem(itemId: seriesId)
        }
        guard let seriesId else {
            loadFailed = true
            return
        }
        do {
            episodes = try await client.getEpisodes(seriesId: seriesId, seasonId: season.id)
            loadFailed = false
            hasFetched = true
        } catch {
            loadFailed = !hasFetched
        }
        hasLoaded = true
    }

    /// Apply a confirmed season-wide mark, then show the result. Returns
    /// false when the server refused it.
    func applySeasonWatch(_ action: SeasonWatchAction) async -> Bool {
        do {
            try await action.apply(seasonId: season.id, on: serverID, using: client)
        } catch {
            return false
        }
        await load()
        return true
    }

    /// A watched mark made anywhere (the episode page over this one, a
    /// context menu, a series mark) shows on this page's checkmarks.
    func apply(_ change: PlayedStateChange) async {
        guard let seriesId, let fresh = await change.refreshedEpisodes(
            showing: episodes,
            containerIds: [season.id, seriesId],
            seriesId: seriesId,
            seasonId: season.id,
            client: client
        ) else { return }
        episodes = fresh
    }

    /// An administrator changed a title: shown here if it is on this page.
    func titleDidChange(id: String) async {
        guard id == season.id || id == series?.id || episodes.contains(where: { $0.id == id }),
              let fresh = try? await client.getItem(itemId: id) else { return }
        if season.id == id { season = fresh }
        if series?.id == id { series = fresh }
        if let index = episodes.firstIndex(where: { $0.id == id }) { episodes[index] = fresh }
    }
}
