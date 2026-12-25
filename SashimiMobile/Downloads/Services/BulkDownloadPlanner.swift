import Foundation

/// Which episodes a bulk download action covers. The titles are shared
/// wording with the Android client, so keep them in step.
enum BulkDownloadScope: Equatable {
    /// Every episode of the series, specials included.
    case series
    /// Every unwatched regular episode of the series (specials excluded).
    case seriesUnwatched
    /// Every episode of the selected season.
    case season
    /// Every unwatched episode of the selected season.
    case seasonUnwatched
    /// The next `n` unwatched episodes of the selected season.
    case nextUnwatched(Int)

    var title: String {
        switch self {
        case .series: return String(localized: "Download Series")
        case .seriesUnwatched: return String(localized: "Download Unwatched")
        case .season: return String(localized: "Download Season")
        case .seasonUnwatched: return String(localized: "Download Unwatched in Season")
        case .nextUnwatched: return String(localized: "Custom...")
        }
    }

    /// The scope as the quality dialog names it ("Custom..." is only a menu label).
    var dialogTitle: String {
        if case .nextUnwatched(let count) = self { return String(localized: "Next \(count) Unwatched") }
        return title
    }

    /// Series scopes span every season, so their episodes must be fetched;
    /// season scopes use the episodes the page already shows.
    var isUnwatchedOnly: Bool {
        switch self {
        case .seriesUnwatched, .seasonUnwatched, .nextUnwatched: return true
        case .series, .season: return false
        }
    }

    var spansSeries: Bool {
        switch self {
        case .series, .seriesUnwatched: return true
        case .season, .seasonUnwatched, .nextUnwatched: return false
        }
    }
}

/// Pure rules behind the series/season bulk download actions: which episodes
/// a scope selects, which of those still need queueing, when to confirm and
/// how big the batch is likely to be.
enum BulkDownloadPlanner {
    /// Batches larger than this ask for confirmation before queueing.
    static let confirmationThreshold = 10

    static func isSpecial(_ episode: BaseItemDto) -> Bool {
        episode.parentIndexNumber == 0
    }

    static func isUnwatched(_ episode: BaseItemDto) -> Bool {
        !(episode.userData?.played ?? false)
    }

    /// Unwatched regular episodes across the whole series: specials (season 0)
    /// are left out, as is anything the user has already played.
    static func unwatchedRegularEpisodes(_ episodes: [BaseItemDto]) -> [BaseItemDto] {
        episodes.filter { !isSpecial($0) && isUnwatched($0) }
    }

    /// The episodes `scope` selects from `episodes`, in their original order.
    static func select(_ scope: BulkDownloadScope, from episodes: [BaseItemDto]) -> [BaseItemDto] {
        switch scope {
        case .series, .season:
            return episodes
        case .seriesUnwatched:
            return unwatchedRegularEpisodes(episodes)
        case .seasonUnwatched:
            return episodes.filter(isUnwatched)
        case .nextUnwatched(let count):
            return Array(episodes.filter(isUnwatched).prefix(max(count, 0)))
        }
    }

    /// True when an existing record means the item must not be queued again.
    /// Failed records are re-queued, as the manager already allows.
    static func isAlreadyTracked(_ status: DownloadStatus?) -> Bool {
        switch status {
        case .completed, .queued, .preparing, .downloading: return true
        case .failed, nil: return false
        }
    }

    /// Drops episodes already downloaded, queued or downloading, and any
    /// duplicate IDs, keeping the original order.
    static func pending(
        _ episodes: [BaseItemDto],
        status: (String) -> DownloadStatus?
    ) -> [BaseItemDto] {
        var seen = Set<String>()
        return episodes.filter { episode in
            guard seen.insert(episode.id).inserted else { return false }
            return !isAlreadyTracked(status(episode.id))
        }
    }

    /// The quality dialog's line: "Download Series · 15 episodes".
    static func qualityMessage(title: String, count: Int) -> String {
        let episodes = count == 1 ? String(localized: "1 episode") : String(localized: "\(count) episodes")
        return title.isEmpty ? episodes : "\(title) \u{00B7} \(episodes)"
    }

    static func needsConfirmation(count: Int) -> Bool {
        count > confirmationThreshold
    }

    /// Size estimate from runtime x the quality's bitrate (the same rule the
    /// progress indicator uses, DownloadSizeEstimate). Nil for Original (no
    /// bitrate to estimate from here) or when no episode has a runtime.
    static func estimatedBytes(for episodes: [BaseItemDto], quality: DownloadQuality) -> Int64? {
        let sizes = episodes.compactMap {
            DownloadSizeEstimate.expectedBytes(quality: quality, runTimeTicks: $0.runTimeTicks)
        }
        return sizes.isEmpty ? nil : sizes.reduce(0, +)
    }

    /// "Download 24 episodes (~18 GB)?", or without the size when unknown.
    static func confirmationTitle(count: Int, estimatedBytes: Int64?) -> String {
        guard let estimatedBytes, estimatedBytes > 0 else {
            return count == 1 ? String(localized: "Download 1 episode?") : String(localized: "Download \(count) episodes?")
        }
        let size = ByteCountFormatter.string(fromByteCount: estimatedBytes, countStyle: .file)
        return count == 1 ? String(localized: "Download 1 episode (~\(size))?")
            : String(localized: "Download \(count) episodes (~\(size))?")
    }
}

/// Where a bulk scope's episodes come from. Always the server: the page's own
/// list keeps the watched state it was loaded with, so after marking episodes
/// watched "Download Unwatched in Season" picked them anyway (#750).
enum BulkDownloadSource {
    static func episodes(
        for scope: BulkDownloadScope,
        seasonEpisodes: [BaseItemDto],
        seriesId: String?,
        client: any MediaServerClient = JellyfinClient.shared
    ) async -> [BaseItemDto]? {
        if scope.spansSeries {
            guard let seriesId else { return nil }
            return try? await client.getEpisodes(seriesId: seriesId)
        }
        // A season built from downloads (offline) has no server ids to ask with.
        guard let first = seasonEpisodes.first,
              let series = first.seriesId ?? seriesId,
              let season = first.seasonId else { return seasonEpisodes }
        return try? await client.getEpisodes(seriesId: series, seasonId: season)
    }
}
