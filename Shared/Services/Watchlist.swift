import Foundation

enum Watchlist {
    static func kind(for type: ItemType?) -> WatchlistKind? {
        switch type {
        case .movie: return .movie
        case .series: return .series
        default: return nil
        }
    }

    /// Movies and shows only, and only with at least one external id.
    static func ids(for item: BaseItemDto) -> WatchlistIds? {
        guard kind(for: item.type) != nil else { return nil }
        let ids = WatchlistIds(providerIds: item.providerIds)
        return ids.isEmpty ? nil : ids
    }

    /// No poster: the plugin fills it from Jellyfin's remote images.
    /// `ids` as `WatchlistService` resolved them (a thin item is fetched in full
    /// first). Nil for anything but a movie or a show.
    static func newEntry(for item: BaseItemDto, ids: WatchlistIds) -> NewWatchlistEntry? {
        guard let kind = kind(for: item.type), !ids.isEmpty else { return nil }
        return NewWatchlistEntry(type: kind, title: item.name, year: item.productionYear, posterUrl: nil,
                                 tmdbId: ids.tmdb, tvdbId: ids.tvdb, imdbId: ids.imdb)
    }

    static func newEntry(for target: SeerrTarget, year: Int?) -> NewWatchlistEntry {
        NewWatchlistEntry(
            type: target.kind == .movie ? .movie : .series,
            title: target.title, year: year,
            posterUrl: SeerrImages.poster(target.posterPath)?.absoluteString,
            tmdbId: String(target.tmdbId), tvdbId: nil, imdbId: nil)
    }

    /// TMDB numbers are separate for movies and shows, so the kind must match too.
    static func contains(_ entries: [WatchlistEntry], kind: WatchlistKind, ids: WatchlistIds) -> Bool {
        entries.contains { $0.kind == kind && $0.ids.agrees(with: ids) }
    }

    enum MissingTag: Equatable {
        case notOnServer, requested

        var label: String {
            switch self {
            case .notOnServer: return WatchlistText.notOnServer
            case .requested: return WatchlistText.requested
            }
        }
    }

    /// A nil badge (no Seerr session, or the lookup failed) reads as not on server.
    static func missingTag(badge: SeerrBadge?) -> MissingTag {
        switch badge {
        case .pending, .coming: return .requested
        default: return .notOnServer
        }
    }

    static func seerrTarget(for entry: WatchlistEntry) -> SeerrTarget? {
        guard let raw = entry.ids.tmdb, let tmdbId = Int(raw) else { return nil }
        return SeerrTarget(kind: entry.kind == .movie ? .movie : .tv, tmdbId: tmdbId, title: entry.title)
    }
}

enum WatchlistText {
    static let name = String(localized: "Watchlist")
    static let cardTitle = String(localized: "Use Plex too?")
    static let cardBody = String(localized: "Connect it and your Plex watchlist and this one stay the same.")
    static let connect = String(localized: "Connect Plex")
    static let notNow = String(localized: "Not now")
    static let synced = String(localized: "Synced with Plex")
    static let disconnect = String(localized: "Disconnect Plex")
    static let reconnect = String(localized: "Reconnect Plex")
    static let notOnServer = String(localized: "Not on server")
    static let requested = String(localized: "Requested")
    static let signIntoRequests = String(localized: "Sign into Requests to ask for this")
    static let nowSyncs = String(localized: "Your Watchlist now syncs with Plex")
    static let plexRowTitle = String(localized: "Plex")
    static let notConnected = String(localized: "Not connected")
    static let plexRowFooter = String(localized: "Keeps your Watchlist in sync with your Plex watchlist.")
    static let couldntReachPlex = String(localized: "Couldn't reach Plex. Try again.")
    static let couldntReachServer = String(localized: "Couldn't reach your server. Try again.")
    static let codeExpired = String(localized: "The Plex code expired. Try again.")
    static let plexRejected = String(localized: "Plex didn't accept that sign-in. Try again.")
    static let waitingForPlex = String(localized: "Waiting for Plex…")
    static let connecting = String(localized: "Connecting…")
    static let gettingCode = String(localized: "Getting a code…")
    static let couldntDisconnect = String(localized: "Couldn't disconnect Plex. Try again.")
    static let couldntChange = String(localized: "Couldn't change the Watchlist")
    static let couldntLoad = String(localized: "Couldn't load your Watchlist.")
    static let removeATitle = String(localized: "Remove a Title")
    static let tapToRemove = String(localized: "Tap a title to remove it.")
    static let selectToRemove = String(localized: "Select a title to remove it. Press Menu when you're done.")
    static let onlyWatchlist = String(localized: "Only the Watchlist takes this title")
    static let onlyWatchlistTakesIt = String(localized: "Only the Watchlist takes this title, and this server doesn't have one.")
    static let cantLookUp = String(localized: "Requests can't look this title up.")
    static let added = String(localized: "Added to Watchlist")
    static let alreadyOn = String(localized: "Already on your Watchlist")
    static let couldntAdd = String(localized: "Couldn't add to Watchlist")

    static let stoppedSyncing = String(localized: "Plex stopped syncing.")
    static let disconnectQuestion = String(localized: "Disconnect Plex?")
    static let disconnectMessage = String(localized: "Your Watchlist stays as it is and stops syncing.")
    static let empty = String(localized: "Nothing on your Watchlist yet. Use Add to List on any movie or show.")
    static let nothingAvailable = String(localized: "Nothing on your Watchlist is on this server yet.")
    static let remove = String(localized: "Remove from Watchlist")
    static let addToList = String(localized: "Add to List")
    static let switchButton = String(localized: "Switch")

    static func connectedAs(_ username: String) -> String { String(localized: "Connected as \(AccountName.shown(username))") }

    static func summary(count: Int) -> String { String(localized: "Private · \(ListText.titles(count))") }

    static func switchMessage(currentUsername: String) -> String { String(localized: "It syncs with \(AccountName.shown(currentUsername)) now.") }

    static func keep(_ currentUsername: String) -> String { String(localized: "Keep \(AccountName.shown(currentUsername))") }

    static func switchQuestion(newUsername: String?) -> String {
        guard let newUsername else { return String(localized: "Sync your Watchlist with this Plex account instead?") }
        return String(localized: "Sync your Watchlist with Plex account \(AccountName.shown(newUsername)) instead?")
    }
}
