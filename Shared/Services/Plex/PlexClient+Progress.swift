import Foundation

/// The last timeline report sent: which item, session and state, and when.
struct PlexTimelineMark: Sendable {
    let itemId: String
    let sessionId: String?
    let state: String
    let sentAt: Date
}

/// Writes to a Plex server: playback timeline, watched state and resume
/// points, through `PlaybackReportingClient` and `PlayedStateMarking`.
///
/// - Timeline: `GET /:/timeline` with `ratingKey`, `key`, `state`, `time` and
///   `duration` in ms, and the play session in `X-Plex-Session-Identifier`. At
///   most one report per `timelineInterval` while the state stays the same;
///   start, stop and every state change are always sent.
/// - Watched: `/:/scrobble` and `/:/unscrobble`. Resume point: `/:/progress`.
///
/// In debug builds every write first records the item's watch state in
/// `PlexProgressJournal`; if that fails the write is not sent. Release builds
/// compile no journal code.
extension PlexClient {
    static let timelineInterval: Duration = .seconds(10)
    static let libraryIdentifier = "com.plexapp.plugins.library"

    #if DEBUG
    func setProgressJournal(_ journal: PlexProgressJournal) { progressJournal = journal }
    #endif

    // MARK: - PlaybackReportingClient

    func reportPlaybackStart(itemId: String, positionTicks: Int64, playSessionId: String?, playMethod: String) async throws {
        try await sendTimeline(itemId: itemId, ticks: positionTicks, state: "playing", sessionId: playSessionId, throttled: false)
    }

    /// Dropped (and counted as delivered) when it repeats the last report's
    /// item, session and state within `timelineInterval`.
    func reportPlaybackProgress(itemId: String, positionTicks: Int64, isPaused: Bool, playSessionId: String?) async throws {
        try await sendTimeline(
            itemId: itemId, ticks: positionTicks, state: isPaused ? "paused" : "playing",
            sessionId: playSessionId, throttled: true
        )
    }

    func reportPlaybackStopped(itemId: String, positionTicks: Int64, playSessionId: String?) async throws {
        try await sendTimeline(itemId: itemId, ticks: positionTicks, state: "stopped", sessionId: playSessionId, throttled: false)
    }

    // MARK: - Watched state and resume point

    func markPlayed(itemId: String) async throws {
        try await libraryWrite("/:/scrobble", itemId: itemId)
    }

    func markUnplayed(itemId: String) async throws {
        try await libraryWrite("/:/unscrobble", itemId: itemId)
    }

    /// `/:/progress?…&state=stopped`. Clearing (`ticks == 0`, Continue
    /// Watching's "remove") unscrobbles an unwatched item, which drops its
    /// resume point; a watched item gets `time=0` instead, so it stays watched.
    func setPlaybackPosition(itemId: String, ticks: Int64) async throws {
        _ = try metadataPath(itemId)
        try await journalBeforeWrite(itemId)
        if ticks == 0 {
            let (current, _) = try await metadata(itemId)
            if (current.viewCount ?? 0) == 0 {
                try await sendExpectingSuccess("/:/unscrobble", query: libraryQuery(itemId))
                return
            }
        }
        try await sendExpectingSuccess(
            "/:/progress",
            query: libraryQuery(itemId) + [("time", String(Self.milliseconds(ticks))), ("state", "stopped")]
        )
    }

    // MARK: - Private

    private func libraryQuery(_ itemId: String) -> [(String, String)] {
        [("key", itemId), ("identifier", Self.libraryIdentifier)]
    }

    /// A scrobble-style write: `{path}?key={id}&identifier=…`.
    private func libraryWrite(_ path: String, itemId: String) async throws {
        _ = try metadataPath(itemId)
        try await journalBeforeWrite(itemId)
        try await sendExpectingSuccess(path, query: libraryQuery(itemId))
    }

    private func sendTimeline(itemId: String, ticks: Int64, state: String, sessionId: String?, throttled: Bool) async throws {
        let itemKey = try metadataPath(itemId)
        let reportedAt = now()
        if throttled, let last = lastTimeline, last.itemId == itemId, last.sessionId == sessionId,
           last.state == state, reportedAt.timeIntervalSince(last.sentAt) < Self.timelineSeconds {
            return
        }

        try await journalBeforeWrite(itemId)
        var query: [(String, String)] = [
            ("ratingKey", itemId), ("key", itemKey), ("state", state), ("time", String(Self.milliseconds(ticks)))
        ]
        if let duration = try await duration(of: itemId) { query.append(("duration", String(duration))) }
        let headers = sessionId.map { ["X-Plex-Session-Identifier": $0] } ?? [:]
        try await sendExpectingSuccess("/:/timeline", query: query, headers: headers)
        // Only a delivered report counts for the throttle, so a failed one is retried.
        lastTimeline = PlexTimelineMark(itemId: itemId, sessionId: sessionId, state: state, sentAt: reportedAt)
    }

    /// The item's duration in ms from its last lookup; looked up once if missing.
    private func duration(of itemId: String) async throws -> Int? {
        if let known = durations[itemId] { return known }
        _ = try await metadata(itemId)
        return durations[itemId].flatMap { $0 }
    }

    /// Debug builds: records the item's watch state before its first write.
    /// Throws, so the write is not sent, when it can't be recorded.
    private func journalBeforeWrite(_ itemId: String) async throws {
        #if DEBUG
        try await progressJournal.recordIfNeeded(
            serverMachineIdentifier: machineIdentifier, accountUUID: accountUUID, ratingKey: itemId
        ) { [self] in
            try await self.metadata(itemId).0
        }
        #endif
    }

    private static var timelineSeconds: TimeInterval {
        let parts = timelineInterval.components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }

    /// Jellyfin ticks (100 ns) to Plex milliseconds.
    static func milliseconds(_ ticks: Int64) -> Int64 {
        max(0, ticks / 10_000)
    }
}
