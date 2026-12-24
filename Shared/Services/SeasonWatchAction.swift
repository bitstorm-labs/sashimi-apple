import Foundation

/// The server calls needed to flip a whole season. Jellyfin treats a season id
/// on `/Users/{uid}/PlayedItems/{id}` exactly like an item id: POST marks every
/// episode in the season played, DELETE marks them all unplayed.
protocol PlayedStateMarking: Sendable {
    func markPlayed(itemId: String) async throws
    func markUnplayed(itemId: String) async throws
}

extension JellyfinClient: PlayedStateMarking {}

/// "Mark Season Watched" / "Mark Season Unwatched" on a series detail screen.
enum SeasonWatchAction: Equatable {
    case markWatched
    case markUnwatched

    /// Offer Unwatched only when every episode in the season is already played.
    ///
    /// `loadedEpisodes` must be the episodes of `season` (pass nil when the
    /// list on screen belongs to another season or is still loading). Without
    /// them, fall back to the season's own `Played` flag, which Jellyfin sets
    /// once all of its episodes are played.
    static func resolve(season: BaseItemDto, loadedEpisodes: [BaseItemDto]?) -> SeasonWatchAction {
        if let episodes = loadedEpisodes, !episodes.isEmpty {
            let allPlayed = episodes.allSatisfy { $0.userData?.played == true }
            return allPlayed ? .markUnwatched : .markWatched
        }
        return season.userData?.played == true ? .markUnwatched : .markWatched
    }

    var title: String {
        switch self {
        case .markWatched: return String(localized: "Mark Season Watched")
        case .markUnwatched: return String(localized: "Mark Season Unwatched")
        }
    }

    var systemImage: String {
        switch self {
        case .markWatched: return "eye"
        case .markUnwatched: return "eye.slash"
        }
    }

    func confirmationMessage(seasonName: String) -> String {
        switch self {
        case .markWatched: return String(localized: "Mark every episode of \(seasonName) as watched?")
        case .markUnwatched: return String(localized: "Mark every episode of \(seasonName) as unwatched?")
        }
    }

    var successMessage: String {
        switch self {
        case .markWatched: return String(localized: "Season marked as watched")
        case .markUnwatched: return String(localized: "Season marked as unwatched")
        }
    }

    /// Seasons synthesised from offline downloads ("offline-season-N") are not
    /// server items, and nothing can be marked without a connection.
    static func canApply(to season: BaseItemDto, isConnected: Bool) -> Bool {
        isConnected && !season.id.hasPrefix("offline-season-")
    }

    static let failureMessage = String(localized: "Failed to update season watched status")

    /// One request for the whole season; safe to repeat (the server call is idempotent).
    /// - Parameters:
    ///   - client: the client to write through; nil uses the active server's
    ///     (`sessionManager.currentClient`, which is `JellyfinClient.shared` on
    ///     Jellyfin).
    ///   - serverID: the season's server; nil means the active one.
    ///   - sessionManager: nil means `SessionManager.shared`.
    func apply(
        seasonId: String,
        on serverID: String? = nil,
        using client: (any PlayedStateMarking)? = nil,
        sessionManager: SessionManager? = nil
    ) async throws {
        let client = if let client { client } else { await Self.currentClient(sessionManager) }
        try await PlaybackReportDelivery.shared.mark(
            seasonId, played: self == .markWatched, hasEpisodes: true, on: serverID, through: client)
    }

    @MainActor
    private static func currentClient(_ sessionManager: SessionManager?) -> any PlayedStateMarking {
        (sessionManager ?? .shared).currentClient
    }
}
