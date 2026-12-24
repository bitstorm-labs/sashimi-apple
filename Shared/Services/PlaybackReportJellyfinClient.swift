import Foundation

/// Sends a title's reports through a saved server's shared client, and goes
/// on with the next one if that is closed first. A server has one client at a
/// time (`ScopedJellyfinClients`): whoever still holds an earlier token of it,
/// such as a Spotlight refresh from before an edit, takes the place of the
/// client a report was about to use. Nothing would send that report again
/// until the next flush.
struct PlaybackReportJellyfinClient: PlaybackReportingClient {
    let client: JellyfinClient
    /// The server's client now, while it is signed in as the reports' user.
    let current: @MainActor @Sendable () -> JellyfinClient?

    /// A closed client refuses before it sends anything, so nothing is told
    /// to the server twice.
    private func ask<Answer: Sendable>(_ request: (JellyfinClient) async throws -> Answer) async throws -> Answer {
        var client = client
        while true {
            do {
                return try await request(client)
            } catch JellyfinError.notConfigured {
                guard await client.isClosed, let next = await current(), next !== client else { throw JellyfinError.notConfigured }
                client = next
            }
        }
    }

    func reportPlaybackStart(itemId: String, positionTicks: Int64, playSessionId: String?, playMethod: String) async throws {
        try await ask {
            try await $0.reportPlaybackStart(
                itemId: itemId, positionTicks: positionTicks, playSessionId: playSessionId, playMethod: playMethod)
        }
    }

    func reportPlaybackProgress(itemId: String, positionTicks: Int64, isPaused: Bool, playSessionId: String?) async throws {
        try await ask {
            try await $0.reportPlaybackProgress(
                itemId: itemId, positionTicks: positionTicks, isPaused: isPaused, playSessionId: playSessionId)
        }
    }

    func reportPlaybackStopped(itemId: String, positionTicks: Int64, playSessionId: String?) async throws {
        try await ask {
            try await $0.reportPlaybackStopped(itemId: itemId, positionTicks: positionTicks, playSessionId: playSessionId)
        }
    }

    func markPlayed(itemId: String) async throws {
        try await ask { try await $0.markPlayed(itemId: itemId) }
    }

    func playState(of itemId: String) async throws -> ServerPlayState? {
        try await ask { try await $0.playState(of: itemId) }
    }

    func setPlaybackPosition(itemId: String, ticks: Int64) async throws {
        try await ask { try await $0.setPlaybackPosition(itemId: itemId, ticks: ticks) }
    }
}

extension PlaybackReportDelivery {
    /// `client`, or what a Jellyfin server's reports go through.
    func reporting(through client: any PlaybackReportingClient, for line: PlaybackReportLine) -> any PlaybackReportingClient {
        guard let client = client as? JellyfinClient else { return client }
        return PlaybackReportJellyfinClient(client: client) { [sessionManager] in
            guard sessionManager.isSignedIn(as: line.userID, toServer: line.serverID) else { return nil }
            return sessionManager.makeClient(for: line.serverID)
        }
    }
}
