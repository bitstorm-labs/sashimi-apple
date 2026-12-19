import Foundation

/// Which server an item image view loads from.
enum ImageServerResolution: Equatable {
    /// No server named: the active one.
    case active
    case server(URL)
    /// The view names a saved server this device no longer has. Its item ids
    /// mean nothing to the active server, so there is no image to ask for;
    /// falling back to the active server asked it for another server's ids.
    case unknownServer

    /// `serverURL` wins; otherwise the saved server `serverID` names.
    static func resolve(serverURL: URL?, serverID: String?, servers: [ServerConfig]) -> ImageServerResolution {
        if let serverURL { return .server(serverURL) }
        guard let serverID else { return .active }
        guard let server = servers.first(where: { $0.id == serverID }) else { return .unknownServer }
        return .server(server.url)
    }

    /// The `serverURL` to build the image URL with (nil = the active
    /// server), or nil when there is none to ask.
    var urlArgument: URL?? {
        switch self {
        case .active: return .some(nil)
        case .server(let url): return .some(url)
        case .unknownServer: return nil
        }
    }
}
