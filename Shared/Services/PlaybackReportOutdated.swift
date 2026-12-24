import Foundation

/// A report that waited may tell of a play that isn't the title's last one:
/// it was watched on another device since. Its position is then not sent. That
/// it was watched to the end still counts.
extension PlaybackReportDelivery {
    /// Reports younger than this are sent without asking.
    static let waitingTime: TimeInterval = 5 * 60
    /// The server's clock and this device's may differ.
    static let clockMargin: TimeInterval = 2 * 60

    enum Settlement {
        /// With the numbers of the waiting reports that must stay, because
        /// the server refused to say or to change where the title stands.
        case settled(kept: [Int?], unanswered: Bool)
        case unreachable
    }

    /// Asks the server where the title stands, once and before anything is
    /// sent: this device's reports move its last played date too.
    func settleOutdated(in line: PlaybackReportLine, using client: ClientProvider, now: Date = Date()) async -> Settlement {
        var waiting = store.reports.filter {
            $0.line == line && ($0.undecidedMarks != nil || now.timeIntervalSince($0.createdAt) > Self.waitingTime)
        }
        guard !waiting.isEmpty, let client = client() else { return .settled(kept: [], unanswered: false) }
        var failures = Failures()
        do {
            guard var state = try await client.playState(of: line.itemID) else { return .settled(kept: [], unanswered: false) }
            settleMarks(in: line, state: state)
            guard let lastPlayed = state.lastPlayed else { return .settled(kept: [], unanswered: false) }
            waiting = waiting.filter { report in
                store.reports.contains { $0.id == report.id } && now.timeIntervalSince(report.createdAt) > Self.waitingTime
            }
            for report in waiting where isOutdated(report, lastPlayed: lastPlayed) {
                do {
                    try await settle(report, state: &state, lastPlayed: lastPlayed, using: client)
                } catch {
                    failures.add(report, settleFailed(report, error: error))
                    if failures.isUnreachable { return .unreachable }
                }
            }
        } catch {
            // One question for all of them, so it counts for all.
            for report in waiting { failures.add(report, settleFailed(report, error: error)) }
            if failures.isUnreachable { return .unreachable }
        }
        return .settled(kept: failures.kept, unanswered: failures.isUnanswered)
    }

    private struct Failures {
        var kept: [Int?] = []
        var isUnreachable = false
        var isUnanswered = false

        mutating func add(_ report: PendingPlaybackReport, _ outcome: ReportOutcome) {
            if outcome != .done { kept.append(report.number) }
            if outcome == .unreachable { isUnreachable = true }
            if outcome == .passedOver { isUnanswered = true }
        }
    }

    private func isOutdated(_ report: PendingPlaybackReport, lastPlayed: Date) -> Bool {
        // Half settled before: finish it.
        report.positionToRestore != nil || isPlayedSince(report, lastPlayed: lastPlayed)
    }

    private func isPlayedSince(_ report: PendingPlaybackReport, lastPlayed: Date) -> Bool {
        let known = max(report.createdAt, report.comparedFrom ?? .distantPast)
        return lastPlayed > known.addingTimeInterval(Self.clockMargin)
    }

    /// Marks the title watched if `report` says so and the server doesn't
    /// know. That clears the resume point, so the server's own is put back.
    private func settle(
        _ report: PendingPlaybackReport, state: inout ServerPlayState, lastPlayed: Date, using client: any PlaybackReportingClient
    ) async throws {
        // Watched elsewhere since: the title stands where that left it.
        if report.positionToRestore != nil, state.isPlayed, isPlayedSince(report, lastPlayed: lastPlayed) { return drop(report) }
        let position = state.positionTicks > 0 ? state.positionTicks : report.positionToRestore ?? 0
        if Self.isWatched(report, runTimeTicks: state.runTimeTicks), !state.isPlayed || report.positionToRestore != nil {
            if position > 0 {
                store.update(id: report.id) {
                    $0.positionToRestore = position
                    $0.comparedFrom = Date()
                }
            }
            store.noteChange(after: report)
            if !state.isPlayed { try await client.markPlayed(itemId: report.itemID) }
            state.isPlayed = true
            if position > 0 { try await client.setPlaybackPosition(itemId: report.itemID, ticks: position) }
            state.positionTicks = position
        }
        drop(report)
    }

    /// Past the point where a server takes a title for watched.
    private static func isWatched(_ report: PendingPlaybackReport, runTimeTicks: Int64?) -> Bool {
        switch report.kind {
        case .completion: true
        case .start: false
        case .progress, .stopped:
            OfflinePlaybackRules.isPlayed(positionTicks: report.positionTicks, runTimeTicks: runTimeTicks)
        }
    }
}
