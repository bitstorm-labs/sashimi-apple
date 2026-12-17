import Foundation

/// On a Plex server, search covers that server only, through its own client
/// (cross-server search is Jellyfin-only). Otherwise every saved Jellyfin
/// server, as before.
enum ActiveServerSearch {
    struct Outcome {
        let results: [ServerMediaResult]
        /// The Plex server didn't answer. The client has already reported it
        /// (one re-resolve); the screen shows an error, not "No results".
        let failed: Bool
    }

    @MainActor
    static func search(query: String, session: SessionManager = .shared) async -> Outcome {
        guard let server = session.activeServer, server.kind == .plex else {
            return Outcome(results: await MultiServerSearchService.search(query: query), failed: false)
        }
        do {
            let items = try await session.currentClient.search(query: query)
            return Outcome(results: items.map {
                ServerMediaResult(item: $0, serverID: server.id, serverName: server.displayName, serverURL: server.url)
            }, failed: false)
        } catch {
            return Outcome(results: [], failed: !(error is CancellationError) && !Task.isCancelled)
        }
    }
}
