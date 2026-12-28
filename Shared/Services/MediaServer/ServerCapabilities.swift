import Foundation

/// What a server kind supports. Screens ask the active client's capabilities
/// before offering a feature, so a Plex server never shows a Jellyfin-only
/// control. Jellyfin supports everything; Plex only adaptive quality,
/// downloads and keeping a show's next episodes downloaded.
struct ServerCapabilities: Equatable, Sendable {
    var channels: Bool
    var wrapped: Bool
    var lists: Bool
    var watchlist: Bool
    var dashboard: Bool
    var quickConnect: Bool
    var downloads: Bool
    /// "Keep Next Episodes Downloaded".
    var keepNextEpisodes: Bool
    var deleteItem: Bool
    var refreshMetadata: Bool
    /// Edit Metadata and Edit Artwork.
    var editItem: Bool
    var favorites: Bool
    var settingsSync: Bool
    var remoteControl: Bool
    var continueWatchingPlugin: Bool
    var crossServerDiscovery: Bool
    var adaptiveQuality: Bool
    var personFilmography: Bool
    var topShelf: Bool

    /// Every flag set to `value`.
    private init(all value: Bool) {
        channels = value
        wrapped = value
        lists = value
        watchlist = value
        dashboard = value
        quickConnect = value
        downloads = value
        keepNextEpisodes = value
        deleteItem = value
        refreshMetadata = value
        editItem = value
        favorites = value
        settingsSync = value
        remoteControl = value
        continueWatchingPlugin = value
        crossServerDiscovery = value
        adaptiveQuality = value
        personFilmography = value
        topShelf = value
    }

    static let jellyfin = ServerCapabilities(all: true)
    /// Plex measures its link and adapts Auto like Jellyfin
    /// (PlexClient+Bandwidth.swift), and has downloads of its own
    /// (PlexClient+Downloads.swift); everything else stays off.
    static let plex: ServerCapabilities = {
        var plex = ServerCapabilities(all: false)
        plex.adaptiveQuality = true
        plex.downloads = true
        plex.keepNextEpisodes = true
        return plex
    }()
}

/// Which of a title page's server actions (More › Refresh Metadata, Delete)
/// the signed-in person may use. Same rule as Roku's `DetailActions`:
/// - Refresh Metadata: Jellyfin's `/Items/{id}/Refresh` requires an
///   administrator, so only administrators see it.
/// - Delete: the item's own `CanDelete`, the server's answer for this user
///   (content deletion is a per-user and per-library policy; being an
///   administrator is not enough on its own).
/// - Edit Metadata and Edit Artwork (not on Apple TV): administrators, on
///   the kinds of titles Jellyfin's own editor is for.
/// All go through the active server's client, and administrator rights are
/// known only for the active server, so a page pinned to another saved
/// server offers none. Showing them to everyone used to end in a 403,
/// after a destructive confirmation in Delete's case.
struct ItemServerActions: Equatable {
    let refreshMetadata: Bool
    let delete: Bool
    let edit: Bool

    /// Not people, channels or the libraries themselves.
    private static let editable: Set<ItemType> = [.movie, .series, .season, .episode, .video, .boxSet]

    static func resolve(
        for item: BaseItemDto,
        capabilities: ServerCapabilities,
        isAdministrator: Bool,
        onActiveServer: Bool
    ) -> ItemServerActions {
        ItemServerActions(
            refreshMetadata: onActiveServer && capabilities.refreshMetadata && isAdministrator,
            delete: onActiveServer && capabilities.deleteItem && item.canDelete == true,
            edit: onActiveServer && capabilities.editItem && isAdministrator
                && item.type.map(editable.contains) == true
        )
    }
}
