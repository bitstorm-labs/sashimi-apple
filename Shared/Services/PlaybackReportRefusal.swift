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

extension PlaybackReportDelivery {
    /// A stopped report in two phases, like a completion: the stopped request,
    /// then the server's own check of what it saved (`confirmPlaybackStopped`).
    /// The report stays queued until both land, and the first phase is
    /// recorded as it succeeds, so suspending the app or a failed check never
    /// loses a resume point or a play, and a retry doesn't send the stopped
    /// report twice.
    /// - Returns: whether the server accepted the stopped request (now or on
    ///   an earlier attempt).
    func deliverStopped(_ report: PendingPlaybackReport, using client: any PlaybackReportingClient) async -> Bool {
        if !report.completionStoppedDelivered {
            do {
                try await client.reportPlaybackStopped(
                    itemId: report.itemID, positionTicks: report.positionTicks, playSessionId: report.playSessionID
                )
            } catch {
                settleFailed(report, error: error)
                return false
            }
            store.markCompletionPhase(id: report.id, stoppedDelivered: true)
            store.dropOlderPositions(than: report)
        }
        // Read from the store, not the snapshot: a later report may have
        // superseded this one while its stopped request was in flight, or been
        // delivered first, which drops this one (`dropOlderPositions`).
        let superseded = store.reports.first { $0.id == report.id }.map { $0.superseded == true } ?? true
        do {
            try await client.confirmPlaybackStopped(
                itemId: report.itemID, positionTicks: report.positionTicks, playSessionId: report.playSessionID,
                reportedAt: report.createdAt, superseded: superseded
            )
            removeCurrent(report)
        } catch {
            settleFailed(report, error: error)
        }
        return true
    }

    /// No server identity, so nothing to queue: both phases, best effort.
    func sendStoppedWithoutServer(_ report: PendingPlaybackReport, client: any PlaybackReportingClient) async -> Bool {
        do {
            try await client.reportPlaybackStopped(
                itemId: report.itemID, positionTicks: report.positionTicks, playSessionId: report.playSessionID
            )
        } catch {
            refusalLogger.error("Online stopped report failed without a server identity: \(error.localizedDescription, privacy: .public)")
            return false
        }
        do {
            try await client.confirmPlaybackStopped(
                itemId: report.itemID, positionTicks: report.positionTicks, playSessionId: report.playSessionID,
                reportedAt: report.createdAt, superseded: false
            )
        } catch {
            refusalLogger.error("Check after a stopped report failed without a server identity: \(error.localizedDescription, privacy: .public)")
        }
        return true
    }

    /// A refusal no retry can change drops the report; anything else keeps it.
    private func settleFailed(_ report: PendingPlaybackReport, error: Error) {
        if Self.isPermanentRejection(error) {
            Self.logRefused(report, error: error)
            removeCurrent(report)
        } else {
            refusalLogger.error(
                "Playback \(report.kind.rawValue, privacy: .public) report queued for retry: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    private func removeCurrent(_ report: PendingPlaybackReport) {
        if let current = store.reports.first(where: { $0.id == report.id }) { store.remove(current) }
    }
}
