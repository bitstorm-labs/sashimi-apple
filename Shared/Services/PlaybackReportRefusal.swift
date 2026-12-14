import Foundation
import os

private let refusalLogger = Logger(subsystem: "com.mondominator.sashimi", category: "PlaybackReportStore")

extension PlaybackReportDelivery {
    /// A refusal no retry can change: a 4xx other than 401 (sign-in, handled
    /// by its own path), 408 (timeout) and 429 (rate limit). Plex's 400 "Time
    /// value greater than duration" used to sit in the queue and be resent
    /// with the same answer forever. Only Plex reports a status the delivery
    /// can read; Jellyfin's failures are all retried, as before.
    nonisolated static func isPermanentRejection(_ error: Error) -> Bool {
        guard case PlexError.httpStatus(let status) = error else { return false }
        return (400..<500).contains(status) && ![401, 408, 429].contains(status)
    }

    static func logRefused(_ report: PendingPlaybackReport, error: Error) {
        refusalLogger.error(
            "Playback \(report.kind.rawValue, privacy: .public) report refused, not retried: \(error.localizedDescription, privacy: .public)"
        )
    }

    /// Both phases of a completion, each recorded as it succeeds so a retry
    /// resumes where the last attempt stopped. A stopped report the server
    /// refuses for good counted nothing there, so the play is then marked
    /// explicitly whatever the position.
    func deliverCompletion(_ report: PendingPlaybackReport, using client: any PlaybackReportingClient) async throws {
        var updated = report
        if !updated.completionStoppedDelivered {
            do {
                try await client.reportPlaybackStopped(
                    itemId: updated.itemID,
                    positionTicks: updated.positionTicks,
                    playSessionId: updated.playSessionID
                )
            } catch where Self.isPermanentRejection(error) {
                Self.logRefused(report, error: error)
                updated.completionStopRefused = true
            }
            updated.completionStoppedDelivered = true
            store.markCompletionPhase(
                id: updated.id, stoppedDelivered: true, stopRefused: updated.completionStopRefused == true
            )
        }
        guard !updated.completionMarkedPlayed else { return }
        let needsMarkPlayed = updated.completionStopRefused == true
            ? true
            : try await client.completionNeedsMarkPlayed(itemId: updated.itemID, positionTicks: updated.positionTicks)
        if needsMarkPlayed {
            try await client.markPlayed(itemId: updated.itemID)
        }
        store.markCompletionPhase(id: updated.id, markedPlayed: true)
    }
}
