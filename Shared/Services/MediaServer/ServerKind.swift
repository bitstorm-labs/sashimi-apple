import Foundation

/// Which media server software a saved server runs. Saved servers written
/// before Plex support carry no kind and decode as `.jellyfin`.
enum ServerKind: String, Codable, Sendable {
    case jellyfin
    case plex
}

/// One way to reach a Plex server, as plex.tv's resources list returns it.
struct PlexConnectionInfo: Codable, Equatable, Sendable {
    let uri: URL
    let isLocal: Bool
    let isRelay: Bool
}

/// Plex-only details of a saved server. `ServerConfig.url` holds the chosen
/// connection (`lastGoodURI`); the per-server token lives in the Keychain.
struct PlexServerInfo: Codable, Equatable, Sendable {
    let machineIdentifier: String
    /// Whose account added it (duplicate guard).
    let accountUUID: String
    let isOwned: Bool
    /// "Shared by ..." label; nil when owned.
    let sourceTitle: String?
    var connections: [PlexConnectionInfo]
    var lastGoodURI: URL?
}

/// Siri, Shortcuts and Spotlight read Jellyfin servers only. Their error
/// texts ask this from any isolation, so it reads the saved list itself.
enum SavedServers {
    static func areOnlyPlex(defaults: UserDefaults = .standard) -> Bool {
        guard let data = defaults.data(forKey: "servers"),
              let servers = try? JSONDecoder().decode([ServerConfig].self, from: data) else { return false }
        return !servers.isEmpty && servers.allSatisfy { $0.kind == .plex }
    }

    static let plexNotSupportedHere = String(localized: "Siri and Shortcuts work with your Jellyfin servers. Plex servers aren't supported yet.")
}
