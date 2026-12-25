import Foundation
import os

struct PlexAccount: Codable, Equatable, Sendable {
    let uuid: String
    let username: String
    let thumb: URL?
}

/// A Plex server the account can reach, as plex.tv lists it.
struct PlexServerChoice: Equatable, Sendable, Identifiable {
    /// The server's machine identifier.
    let id: String
    let name: String
    let isOwned: Bool
    let sourceTitle: String?
    /// The per-server token. Never logged.
    let accessToken: String
    let connections: [PlexConnectionInfo]
    /// plex.tv's `presence`: false while the server is offline. A resource
    /// without it counts as online, so nothing is marked offline on a guess.
    var presence: Bool = true
}

/// plex.tv's account endpoints, called with the one shared account token.
struct PlexTVClient: Sendable {
    private static let userURL = URL(string: "https://plex.tv/api/v2/user")
    private static let resourcesURL = URL(string: "https://clients.plex.tv/api/v2/resources?includeHttps=1&includeRelay=1")

    /// Plex's headers with the account token, built once: holding them
    /// rather than the (non-Sendable) `UserDefaults` keeps this Sendable.
    private let headers: [String: String]
    private let logger = Logger(subsystem: "com.mondominator.sashimi", category: "PlexTV")

    init(accountToken: String, defaults: UserDefaults = .standard) {
        self.headers = PlexHTTP.headers(token: accountToken, defaults: defaults)
    }

    /// `PlexHTTP.session`, read per request so a test's stub classes apply.
    var session: URLSession { PlexHTTP.session }

    func user() async throws -> PlexAccount {
        let user = try await userDetails()
        guard let uuid = user.uuid else { throw PlexError.decoding }
        // A managed user may have only a title.
        return PlexAccount(uuid: uuid, username: AccountName.first(of: user.username, user.title), thumb: user.thumb.flatMap(URL.init(string:)))
    }

    func userDetails() async throws -> PlexUser {
        let data = try await get(Self.userURL)
        guard let user = try? JSONDecoder().decode(PlexUser.self, from: data) else { throw PlexError.decoding }
        return user
    }

    func servers() async throws -> [PlexServerChoice] {
        let data = try await get(Self.resourcesURL)
        guard let resources = try? JSONDecoder().decode([PlexResource].self, from: data) else {
            throw PlexError.decoding
        }
        return resources.compactMap { resource in
            guard resource.provides?.split(separator: ",").contains("server") == true,
                  let id = resource.clientIdentifier, let name = resource.name,
                  let token = resource.accessToken, !token.isEmpty else { return nil }
            let connections = (resource.connections ?? []).compactMap { connection -> PlexConnectionInfo? in
                guard let uri = connection.uri else { return nil }
                return PlexConnectionInfo(uri: uri, isLocal: connection.local ?? false, isRelay: connection.relay ?? false)
            }
            return PlexServerChoice(id: id, name: name, isOwned: resource.owned ?? false,
                                    sourceTitle: resource.sourceTitle, accessToken: token, connections: connections,
                                    presence: resource.presence ?? true)
        }
    }

    private func get(_ url: URL?) async throws -> Data {
        guard let url else { throw PlexError.decoding }
        var request = URLRequest(url: url)
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        do {
            return try await PlexHTTP.data(for: request, session: session)
        } catch {
            // The endpoint path only: never the URL, query or token.
            logger.error("plex.tv \(url.path, privacy: .public) failed")
            throw error
        }
    }
}
