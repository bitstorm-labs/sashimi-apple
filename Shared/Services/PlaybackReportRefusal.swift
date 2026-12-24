import Foundation
import os

private let refusalLogger = Logger(subsystem: "com.mondominator.sashimi", category: "PlaybackReportStore")

/// What sending a report means for the ones behind it.
enum ReportOutcome {
    /// It needs nothing more: accepted, or given up.
    case done
    /// The server answered, but doesn't take it. Kept.
    case refused
    /// No answer, or none for now (signed out, too many requests, a proxy
    /// without its server): the others would fail alike. Kept.
    case unreachable
    /// The same so often that it may be this report alone: kept, but the
    /// title's newer ones are tried.
    case passedOver
}

extension PlaybackReportDelivery {
    /// A position a server refuses this often is given up (#1148). An account
    /// may be shut out overnight, and a proxy answers 404 while the server
    /// restarts, so at most one refusal a day counts.
    static let refusalLimit = 3
    static let refusalInterval: TimeInterval = 24 * 60 * 60
    /// From this many tries without an answer, a report no longer holds up
    /// the title's newer ones.
    static let unansweredLimit = 3

    /// A refusal no retry can change: a 4xx other than 401 (sign-in, handled
    /// by its own path), 408 (timeout) and 429 (rate limit). Plex's 400 "Time
    /// value greater than duration" used to sit in the queue and be resent
    /// with the same answer forever. A Jellyfin's is retried, as before.
    nonisolated static func isPermanentRejection(_ error: Error) -> Bool {
        guard case PlexError.httpStatus(let status) = error else { return false }
        return isRefusal(status)
    }

    nonisolated private static func isRefusal(_ status: Int) -> Bool {
        (400..<500).contains(status) && ![401, 408, 429].contains(status)
    }

    /// The server doesn't have the title.
    nonisolated static func isGone(_ error: Error) -> Bool {
        switch error {
        case JellyfinError.httpError(let status), JellyfinError.serverMessage(let status, _), PlexError.httpStatus(let status):
            return status == 404
        default:
            return false
        }
    }

    /// Whether the server took a look at the report and said no, rather than
    /// not answering, or not for now.
    nonisolated static func isAnswer(_ error: Error) -> Bool {
        switch error {
        case JellyfinError.httpError(let status), JellyfinError.serverMessage(let status, _), PlexError.httpStatus(let status):
            return isRefusal(status) || (status >= 500 && ![502, 503, 504].contains(status))
        case JellyfinError.invalidResponse, JellyfinError.decodingError, PlexError.decoding, is DecodingError:
            return true
        default:
            return false
        }
    }

    static func logRefused(_ report: PendingPlaybackReport, error: Error) {
        refusalLogger.error(
            "Playback \(report.kind.rawValue, privacy: .public) report refused, not retried: \(error.localizedDescription, privacy: .public)"
        )
    }

    static func logKept(_ report: PendingPlaybackReport, error: Error) {
        refusalLogger.error(
            "Playback \(report.kind.rawValue, privacy: .public) report queued for retry: \(error.localizedDescription, privacy: .public)"
        )
    }

    /// A refusal no retry can change drops the report; anything else keeps it.
    func settleFailed(_ report: PendingPlaybackReport, error: Error) -> ReportOutcome {
        if Self.isPermanentRejection(error) || countRefusal(of: report, error: error) {
            Self.logRefused(report, error: error)
            drop(report)
            return .done
        }
        store.markDurable(id: report.id)
        Self.logKept(report, error: error)
        if Self.isAnswer(error) { return .refused }
        let tries = (store.reports.first { $0.id == report.id }?.unansweredTries ?? 0) + 1
        store.update(id: report.id) { $0.unansweredTries = tries }
        return tries < Self.unansweredLimit ? .unreachable : .passedOver
    }

    /// Whether a download's position is to be given up after this error: at
    /// the last of `refusalLimit` refusals.
    func countRefusal(of report: PendingPlaybackReport, error: Error, now: Date = Date()) -> Bool {
        guard report.playID != nil, case JellyfinError.httpError(let status) = error, Self.isRefusal(status),
              let current = store.reports.first(where: { $0.id == report.id }) else { return false }
        if let last = current.lastRefusal, abs(now.timeIntervalSince(last)) < Self.refusalInterval { return false }
        let count = (current.refusals ?? 0) + 1
        store.update(id: report.id) {
            $0.refusals = count
            $0.lastRefusal = now
        }
        guard count >= Self.refusalLimit else { return false }
        sessionManager.offlinePositions?.gaveUp(on: current)
        return true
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

    // MARK: - A stopped report
    // In two phases, like a completion: the stopped request, then the
    // server's own check of what it saved (`confirmPlaybackStopped`). The
    // report stays queued until both land, and the first phase is recorded as
    // it succeeds, so suspending the app or a failed check never loses a
    // resume point or a play, and a retry doesn't send the stopped report
    // twice.

    func deliverStop(_ report: PendingPlaybackReport, using client: any PlaybackReportingClient) async throws {
        guard !report.completionStoppedDelivered else { return }
        try await client.reportPlaybackStopped(
            itemId: report.itemID, positionTicks: report.positionTicks, playSessionId: report.playSessionID
        )
        store.markStopDelivered(report)
    }

    func confirmStop(_ report: PendingPlaybackReport, using client: any PlaybackReportingClient) async throws {
        // Read from the store, not the snapshot: a later report may have
        // superseded this one while its stopped request was in flight.
        let current = store.reports.first { $0.id == report.id } ?? report
        try await client.confirmPlaybackStopped(
            itemId: report.itemID, positionTicks: report.positionTicks, playSessionId: report.playSessionID,
            reportedAt: report.createdAt, superseded: current.superseded == true
        )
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
}
