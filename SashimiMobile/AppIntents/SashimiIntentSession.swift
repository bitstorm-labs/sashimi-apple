import Foundation

/// What an App Intent reads from the app's session, taken once per request
/// after the intent restore (#412).
///
/// The intents used to read `SessionManager.shared` piecemeal. Reading one
/// snapshot keeps a request on one view of the saved servers, and lets the
/// unit tests run the production `perform()` paths against stub servers:
/// the hosted test process never signs the app's singleton in.
struct SashimiIntentSessionState: Sendable {
    let isAuthenticated: Bool
    /// The device has a network path. Says nothing about any one server.
    let isConnected: Bool
    /// Every saved server, Plex included, in saved order.
    let servers: [ServerConfig]
    /// Saved credentials by server id. A server with none is signed out.
    let tokens: [String: String]
    let activeServerID: String?
    let defaultServerID: String?

    /// The Jellyfin servers an intent may ask: a Plex server's address and
    /// token stay out of Jellyfin requests.
    var jellyfinServers: [ServerConfig] {
        servers.filter { $0.kind == .jellyfin }
    }

    func token(for server: ServerConfig) -> String? {
        tokens[server.id]
    }

    /// The server Siri reads by default: the default server, or the first
    /// Jellyfin server while the default is a Plex one.
    var defaultJellyfinServer: ServerConfig? {
        if let server = servers.first(where: { $0.id == defaultServerID }), server.kind == .jellyfin {
            return server
        }
        return jellyfinServers.first
    }

    /// Title search across the Jellyfin servers in this snapshot.
    func search(query: String, limit: Int = 50) async -> MultiServerSearchService.SearchResult {
        let tokens = tokens
        return await MultiServerSearchService.searchWithStatus(
            query: query,
            limit: limit,
            servers: servers,
            tokenProvider: { tokens[$0.id] }
        )
    }
}

enum SashimiIntentSession {
    /// Unit tests set this for the duration of one call
    /// (`SashimiIntentSession.$override.withValue(...)`); the app never does.
    @TaskLocal static var override: SashimiIntentSessionState?

    /// Waits for the intent restore, then reads the session.
    static func current() async -> SashimiIntentSessionState {
        if let override { return override }
        await SessionManager.shared.restoreSessionForIntent()
        return await MainActor.run { live() }
    }

    @MainActor
    private static func live() -> SashimiIntentSessionState {
        let session = SessionManager.shared
        var tokens: [String: String] = [:]
        for server in session.servers {
            tokens[server.id] = session.token(for: server, allowLegacyFallback: true)
        }
        return SashimiIntentSessionState(
            isAuthenticated: session.isAuthenticated,
            isConnected: NetworkMonitor.shared.isConnected,
            servers: session.servers,
            tokens: tokens,
            activeServerID: session.activeServerId,
            defaultServerID: session.defaultServerId
        )
    }
}
