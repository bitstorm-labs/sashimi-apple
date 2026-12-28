import SwiftUI
import SwiftData
import UIKit

// MARK: - Entries

/// One completed download, copied out of SwiftData as plain values so the
/// offline screens never hold live model objects across a reload.
struct OfflineEntry: Identifiable, Equatable {
    let recordID: String
    let itemId: String
    let serverID: String?
    let name: String
    let itemType: ItemType
    let seriesId: String?
    let seriesName: String?
    let seasonId: String?
    let seasonNumber: Int?
    let episodeNumber: Int?
    let overview: String?
    let runTimeTicks: Int64?
    let productionYear: Int?
    let positionTicks: Int64
    /// A position saved offline that the server has not heard about yet.
    let needsSync: Bool
    /// Watched, and maybe opened again, before the server was told.
    let isWatchedUnsent: Bool
    let dateCompleted: Date?

    var id: String { recordID }

    @MainActor
    init(_ record: DownloadedItem) {
        recordID = record.recordID
        itemId = record.itemId
        serverID = record.serverID
        name = record.name
        itemType = record.itemType
        seriesId = record.seriesId
        seriesName = record.seriesName
        seasonId = record.seasonId
        seasonNumber = record.seasonNumber
        episodeNumber = record.episodeNumber
        overview = record.overview
        runTimeTicks = record.runTimeTicks
        productionYear = record.productionYear
        positionTicks = record.lastPlaybackPositionTicks
        needsSync = DownloadManager.shared.hasUnsentPosition(record)
        isWatchedUnsent = DownloadManager.shared.isWatchedUnsent(record)
        dateCompleted = record.dateCompleted
    }

    var isPlayed: Bool {
        isWatchedUnsent || OfflinePlaybackRules.isPlayed(positionTicks: positionTicks, runTimeTicks: runTimeTicks)
    }

    var isInProgress: Bool {
        OfflinePlaybackRules.isInProgress(positionTicks: positionTicks, runTimeTicks: runTimeTicks)
    }

    /// One show per server: ids are only unique within a Jellyfin server, and
    /// old records may lack a series id.
    var seriesKey: String {
        "\(serverID ?? "legacy"):\(seriesId ?? seriesName ?? itemId)"
    }

    var episodeKey: OfflineEpisodeKey {
        OfflineEpisodeKey(
            id: itemId,
            seriesKey: seriesKey,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            isPlayed: isPlayed,
            isInProgress: isInProgress
        )
    }

    /// The item as the player and the shared cards expect it, carrying the
    /// local resume point and watched state.
    var item: BaseItemDto {
        BaseItemDto.offlineItem(
            id: itemId,
            name: name,
            type: itemType,
            seriesName: seriesName,
            seriesId: seriesId,
            seasonId: seasonId,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            overview: overview,
            runTimeTicks: runTimeTicks,
            productionYear: productionYear,
            positionTicks: positionTicks
        )
    }
}

/// The downloaded episodes of one show.
struct OfflineShow: Identifiable, Equatable {
    let id: String
    let name: String
    let seriesId: String?
    let serverID: String?
    /// Season/episode order; episodes that can't be ordered go last.
    let episodes: [OfflineEntry]

    var seasons: [Int] {
        Array(Set(episodes.compactMap(\.seasonNumber))).sorted()
    }

    var unplayedCount: Int {
        episodes.filter { !$0.isPlayed }.count
    }

    var needsSync: Bool {
        episodes.contains(where: \.needsSync)
    }

    var year: Int? {
        episodes.compactMap(\.productionYear).min()
    }

    /// What the show's Play / Resume button starts.
    var playTarget: OfflineEntry? {
        guard let key = OfflineEpisodeOrder.playTarget(in: episodes.map(\.episodeKey)) else {
            return episodes.first
        }
        return episodes.first { $0.itemId == key.id }
    }

    /// A series item for the shared poster card (no server metadata offline).
    var seriesItem: BaseItemDto {
        BaseItemDto.offlineItem(
            id: seriesId ?? id,
            name: name,
            type: .series,
            productionYear: year,
            markPlayed: unplayedCount == 0
        )
    }

    /// A representative episode: its directory holds the series poster.
    var artworkEntry: OfflineEntry? {
        episodes.first
    }
}

/// How a pushed offline show page is addressed (navigation values must be
/// Hashable; the page re-reads the show so it stays current).
struct OfflineShowRoute: Hashable {
    let key: String
}

// MARK: - Library

/// The offline screens' lists, derived once per reload: they used to be
/// computed properties that each view body read several times, every one an
/// O(n^2) scan of the downloads (fine for tens, slow for hundreds).
struct OfflineLibraryIndex: Equatable {
    var continueWatching: [OfflineEntry] = []
    var nextUp: [OfflineEntry] = []
    var movies: [OfflineEntry] = []
    /// By name.
    var shows: [OfflineShow] = []
    var showsByKey: [String: OfflineShow] = [:]

    init() {}

    /// `entries` most recently downloaded first.
    init(entries: [OfflineEntry]) {
        continueWatching = entries.filter(\.isInProgress)
        movies = entries.filter { $0.itemType != .episode }

        let episodes = entries.filter { $0.itemType == .episode }
        let byShowAndID = Dictionary(
            episodes.map { ("\($0.seriesKey)\u{1F}\($0.itemId)", $0) },
            uniquingKeysWith: { first, _ in first }
        )
        nextUp = OfflineEpisodeOrder.nextUp(in: episodes.map(\.episodeKey)).compactMap { key in
            byShowAndID["\(key.seriesKey)\u{1F}\(key.id)"]
        }

        shows = Dictionary(grouping: episodes, by: \.seriesKey).map { key, showEpisodes in
            let byID = Dictionary(showEpisodes.map { ($0.itemId, $0) }, uniquingKeysWith: { first, _ in first })
            let ordered = OfflineEpisodeOrder.sorted(showEpisodes.map(\.episodeKey)).compactMap { byID[$0.id] }
            let orderedIDs = Set(ordered.map(\.itemId))
            let unordered = showEpisodes.filter { !orderedIDs.contains($0.itemId) }
            let first = showEpisodes[0]
            return OfflineShow(
                id: key,
                name: first.seriesName ?? first.name,
                seriesId: first.seriesId,
                serverID: first.serverID,
                episodes: ordered + unordered
            )
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        showsByKey = Dictionary(shows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
}

/// The completed downloads, grouped and ordered for the offline screens.
/// Re-reads the store on `reload()`; the views call it on appear and whenever
/// `DownloadManager.stateVersion` moves (a position saved or synced, a
/// download finished or deleted).
@MainActor
final class OfflineLibrary: ObservableObject {
    /// Most recently downloaded first.
    @Published private(set) var entries: [OfflineEntry] = []
    /// Everything the screens list, derived from `entries` once per change.
    @Published private(set) var index = OfflineLibraryIndex()
    /// The hero rotation, likewise (it also reads artwork from disk).
    @Published private(set) var heroEntries: [OfflineEntry] = []
    /// The store has been read at least once: empty `entries` then means no
    /// downloads, not "not read yet".
    @Published private(set) var hasLoaded = false

    func reload() {
        if !hasLoaded { hasLoaded = true }
        guard let container = DownloadManager.shared.modelContainer else {
            apply([])
            return
        }
        let context = ModelContext(container)
        let descriptor = FetchDescriptor<DownloadedItem>(
            predicate: #Predicate { $0.statusRaw == "completed" },
            sortBy: [SortDescriptor(\.dateCompleted, order: .reverse)]
        )
        apply(((try? context.fetch(descriptor)) ?? []).map(OfflineEntry.init))
    }

    private func apply(_ fresh: [OfflineEntry]) {
        if fresh != entries {
            entries = fresh
            index = OfflineLibraryIndex(entries: fresh)
        }
        // Every reload: artwork can land after the download it belongs to.
        let slides = Self.makeHeroEntries(entries: entries, index: index)
        if slides != heroEntries { heroEntries = slides }
    }

    var continueWatching: [OfflineEntry] { index.continueWatching }
    var nextUp: [OfflineEntry] { index.nextUp }
    var movies: [OfflineEntry] { index.movies }
    var shows: [OfflineShow] { index.shows }

    func show(forKey key: String) -> OfflineShow? {
        index.showsByKey[key]
    }

    /// The hero rotation: what is in progress, then Next Up, then the latest
    /// downloads; one slide per show, only items with landscape artwork.
    private static func makeHeroEntries(entries: [OfflineEntry], index: OfflineLibraryIndex) -> [OfflineEntry] {
        var seen = Set<String>()
        var slides: [OfflineEntry] = []
        for entry in index.continueWatching + index.nextUp + entries {
            let showKey = entry.itemType == .episode ? entry.seriesKey : entry.recordID
            guard seen.insert(showKey).inserted, OfflineArtwork.landscape(for: entry) != nil else { continue }
            slides.append(entry)
            if slides.count == 6 { break }
        }
        return slides
    }
}

// MARK: - Artwork

/// Images saved with each download (poster.jpg, backdrop.jpg and, for
/// episodes, series_poster.jpg), decoded once and cached.
enum OfflineArtwork {
    private static let cache = NSCache<NSString, UIImage>()

    /// Portrait poster: a movie's poster, or the show's for an episode.
    static func poster(for entry: OfflineEntry) -> Image? {
        image(for: entry, files: entry.itemType == .episode ? ["series_poster.jpg", "poster.jpg"] : ["poster.jpg"])
    }

    /// Landscape art: the backdrop, or an episode's own still.
    static func landscape(for entry: OfflineEntry) -> Image? {
        image(for: entry, files: entry.itemType == .episode ? ["backdrop.jpg", "poster.jpg"] : ["backdrop.jpg"])
    }

    /// An episode's still (its Primary image, saved as poster.jpg).
    static func thumbnail(for entry: OfflineEntry) -> Image? {
        image(for: entry, files: ["poster.jpg"])
    }

    private static func image(for entry: OfflineEntry, files: [String]) -> Image? {
        let directory = DownloadFileManager.itemDirectory(for: entry.itemId, serverID: entry.serverID)
        for file in files {
            if let image = image(at: directory.appendingPathComponent(file)) { return image }
        }
        return nil
    }

    /// A saved image file, decoded once.
    static func image(at url: URL) -> Image? {
        let path = url.path
        if let cached = cache.object(forKey: path as NSString) {
            return Image(uiImage: cached)
        }
        guard let loaded = UIImage(contentsOfFile: path) else { return nil }
        cache.setObject(loaded, forKey: path as NSString)
        return Image(uiImage: loaded)
    }
}

// MARK: - Items for offline playback and display

extension BaseItemDto {
    /// A media item built from what a download stored. The resume point is
    /// dropped once the item counts as played, so it starts over rather than
    /// resuming in the credits. `markPlayed` forces the watched check (a show
    /// whose downloads are all watched).
    static func offlineItem(
        id: String,
        name: String,
        type: ItemType,
        seriesName: String? = nil,
        seriesId: String? = nil,
        seasonId: String? = nil,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil,
        overview: String? = nil,
        runTimeTicks: Int64? = nil,
        productionYear: Int? = nil,
        positionTicks: Int64 = 0,
        markPlayed: Bool = false
    ) -> BaseItemDto {
        let isPlayed = markPlayed
            || OfflinePlaybackRules.isPlayed(positionTicks: positionTicks, runTimeTicks: runTimeTicks)
        let resumeTicks = isPlayed ? 0 : positionTicks
        let userData: UserItemDataDto? = (isPlayed || resumeTicks > 0)
            ? UserItemDataDto(
                playbackPositionTicks: resumeTicks,
                playCount: isPlayed ? 1 : 0,
                isFavorite: false,
                played: isPlayed,
                lastPlayedDate: nil,
                unplayedItemCount: nil
            )
            : nil
        return BaseItemDto(
            id: id, name: name, type: type,
            seriesName: seriesName, seriesId: seriesId, seasonId: seasonId, parentId: nil,
            indexNumber: episodeNumber, parentIndexNumber: seasonNumber,
            overview: overview, runTimeTicks: runTimeTicks, userData: userData,
            imageTags: nil, backdropImageTags: nil, parentBackdropImageTags: nil,
            primaryImageAspectRatio: nil, mediaType: nil, libraryName: nil, productionYear: productionYear,
            communityRating: nil, officialRating: nil, genres: nil, taglines: nil,
            people: nil, criticRating: nil, premiereDate: nil, chapters: nil,
            path: nil, remoteTrailers: nil, localTrailerCount: nil, mediaStreams: nil
        )
    }
}

extension DownloadedItem {
    /// Create a series-type DTO from an episode (for navigating to series detail offline)
    var asSeriesDto: BaseItemDto {
        BaseItemDto.offlineItem(id: seriesId ?? itemId, name: seriesName ?? name, type: .series)
    }

    var asBaseItemDto: BaseItemDto {
        BaseItemDto.offlineItem(
            id: itemId,
            name: name,
            type: itemType,
            seriesName: seriesName,
            seriesId: seriesId,
            seasonId: seasonId,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            overview: overview,
            runTimeTicks: runTimeTicks,
            productionYear: productionYear,
            positionTicks: lastPlaybackPositionTicks
        )
    }
}

// MARK: - Episode navigation for local playback

/// Feeds the shared player the downloaded episodes around the one playing,
/// so a download rolls into the next downloaded episode of its show.
@MainActor
final class DownloadedEpisodeSource: OfflineEpisodeSource {
    private let serverID: String?
    private let userID: String?

    init(serverID: String?, userID: String?) {
        self.serverID = serverID ?? SessionManager.shared.activeServerId
        self.userID = userID
    }

    func adjacentEpisodes(to item: BaseItemDto) -> (previous: BaseItemDto?, next: BaseItemDto?) {
        let show = showEpisodes(for: item)
        let adjacent = OfflineEpisodeOrder.adjacent(to: item.id, in: show.map(\.episodeKey))
        func entry(_ key: OfflineEpisodeKey?) -> BaseItemDto? {
            guard let key else { return nil }
            return show.first { $0.itemId == key.id }?.item
        }
        return (entry(adjacent.previous), entry(adjacent.next))
    }

    func media(for item: BaseItemDto) -> OfflinePlaybackMedia? {
        guard let record = DownloadManager.shared.downloadStatus(for: item.id, serverID: serverID),
              record.isComplete,
              let fileURL = record.videoFileURL else { return nil }
        let timeline = DownloadManager.shared.offlineTimeline(for: record.asBaseItemDto, serverID: serverID)
        return OfflinePlaybackMedia(
            item: timeline.item,
            fileURL: fileURL,
            subtitles: DownloadManager.shared.offlineSubtitles(for: item.id, serverID: serverID),
            pictures: timeline.pictures
        )
    }

    func recordPosition(_ positionTicks: Int64, for item: BaseItemDto, playID: String, finished: Bool) {
        DownloadManager.shared.savePlaybackPosition(
            itemId: item.id, serverID: serverID, userID: userID, playID: playID,
            positionTicks: positionTicks, finished: finished)
    }

    /// The completed downloads of `item`'s show on this server.
    private func showEpisodes(for item: BaseItemDto) -> [OfflineEntry] {
        guard let container = DownloadManager.shared.modelContainer else { return [] }
        let context = ModelContext(container)
        let descriptor = FetchDescriptor<DownloadedItem>(predicate: #Predicate { $0.statusRaw == "completed" })
        let records = (try? context.fetch(descriptor)) ?? []
        return records
            .filter { record in
                record.serverID == serverID
                    && record.itemType == .episode
                    && (item.seriesId.map { record.seriesId == $0 } ?? (record.seriesName == item.seriesName))
            }
            .map(OfflineEntry.init)
    }
}

// MARK: - A show's downloads on a detail page

/// Which downloaded episodes an offline series page shows. It used to take
/// every completed download with the series id OR the same series name, on
/// any server, so two servers' copies of a show, or two shows sharing a
/// name, were mixed into one season list.
enum OfflineSeriesEpisodes {
    /// `serverID` is the page's (nil: the active server's). Legacy records
    /// (no server) still count; the series name only matters for old records
    /// saved without a series id.
    static func episodes(
        in records: [DownloadedItem],
        seriesId: String,
        seriesName: String?,
        serverID: String?
    ) -> [DownloadedItem] {
        records
            .filter { record in
                guard record.serverID == nil || record.serverID == serverID else { return false }
                if let recordSeriesId = record.seriesId { return recordSeriesId == seriesId }
                return seriesName != nil && record.seriesName == seriesName
            }
            .sorted {
                ($0.seasonNumber ?? 0, $0.episodeNumber ?? 0) <
                    ($1.seasonNumber ?? 0, $1.episodeNumber ?? 0)
            }
    }
}
