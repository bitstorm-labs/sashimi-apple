import Foundation

/// What a server kind supports. Screens ask the active client's capabilities
/// before offering a feature, so a Plex server never shows a Jellyfin-only
/// control. Jellyfin supports everything; Plex only adaptive quality.
struct ServerCapabilities: Equatable, Sendable {
    var channels: Bool
    var wrapped: Bool
    var lists: Bool
    var watchlist: Bool
    var dashboard: Bool
    var quickConnect: Bool
    var downloads: Bool
    var deleteItem: Bool
    var refreshMetadata: Bool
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
        deleteItem = value
        refreshMetadata = value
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
    /// (PlexClient+Bandwidth.swift); everything else stays off.
    static let plex: ServerCapabilities = {
        var plex = ServerCapabilities(all: false)
        plex.adaptiveQuality = true
        return plex
    }()
}
