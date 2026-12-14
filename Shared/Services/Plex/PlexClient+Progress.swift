import Foundation

/// The last timeline report sent: which item, session and state, and when.
struct PlexTimelineMark: Sendable, Equatable {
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

    /// Plex marks an item watched (one play, one history row) when a stopped
    /// timeline lands past its watched threshold, 90% by default. A completion
    /// that far in must not scrobble again, or one viewing counts twice; short
    /// of it (credits skipped early) the explicit scrobble is still needed.
    /// A server whose admin moved the threshold can still disagree; the
    /// default is the only value a client can't read without admin rights.
    func completionNeedsMarkPlayed(itemId: String, positionTicks: Int64) async throws -> Bool {
        guard let duration = try await duration(of: itemId), duration > 0 else { return true }
        return Double(Self.milliseconds(positionTicks)) < Double(duration) * Self.watchedThreshold
    }

    /// Plex's default "video played threshold".
    static let watchedThreshold = 0.9

    func markUnplayed(itemId: String) async throws {
        try await libraryWrite("/:/unscrobble", itemId: itemId)
    }

    /// `/:/progress?…&state=stopped`.
    ///
    /// Clearing (`ticks == 0`, Continue Watching's "remove") can't use
    /// `/:/progress`: Plex ignores a time below about 60 s (checked on a real
    /// server: 0, 1 s and 30 s left the resume point; 200 s applied). A
    /// `/:/scrobble` is what clears it, so the clear is a scrobble paired
    /// with an unscrobble that keeps the watched state the item had:
    /// - unwatched: scrobble (clears the point), then unscrobble (unwatched again);
    /// - watched: unscrobble, then scrobble (watched, no point).
    /// Chosen over hiding "remove" on Plex: the watched state survives,
    /// which is what the viewer sees. The cost is server-side detail: a
    /// watched item's play count becomes 1 and its last-viewed date is now.
    /// Whether an unscrobble also drops older history rows is unconfirmed.
    func setPlaybackPosition(itemId: String, ticks: Int64) async throws {
        _ = try metadataPath(itemId)
        try await journalBeforeWrite(itemId)
        let query = libraryQuery(itemId)
        guard ticks > 0 else {
            try await clearResumePoint(itemId, query: query)
            return
        }
        try await sendExpectingSuccess("/:/progress", query: query + progressQuery(ms: Self.milliseconds(ticks)))
    }

    /// The scrobble pair `setPlaybackPosition` documents, never left half
    /// done: the first write alone flips the watched state. A failed second
    /// write is retried once; if it fails again the item is put back as it
    /// was (best effort: its play count, then its resume point) and the error
    /// is rethrown, so a caller that treats a throw as "nothing was cleared"
    /// is right.
    private func clearResumePoint(_ itemId: String, query: [(String, String)]) async throws {
        let (current, _) = try await metadata(itemId)
        let count = current.viewCount ?? 0
        let offset = Int64(current.viewOffset ?? 0)
        let (first, second) = count > 0 ? ("/:/unscrobble", "/:/scrobble") : ("/:/scrobble", "/:/unscrobble")
        try await sendExpectingSuccess(first, query: query)
        do {
            try await sendExpectingSuccess(second, query: query)
        } catch {
            do {
                try await sendExpectingSuccess(second, query: query)
            } catch {
                await restoreWatchState(count: count, offsetMs: offset, query: query)
                throw error
            }
        }
    }

    /// Puts back `count` plays and the resume point after half a clear. Stops
    /// at the first failure: the server is unreachable and nothing more can
    /// be done from here.
    private func restoreWatchState(count: Int, offsetMs: Int64, query: [(String, String)]) async {
        let writes = (count > 0 ? Array(repeating: "/:/scrobble", count: min(count, Self.maxRestoredPlays)) : ["/:/unscrobble"])
        do {
            for path in writes { try await sendExpectingSuccess(path, query: query) }
            if offsetMs > 0 { try await sendExpectingSuccess("/:/progress", query: query + progressQuery(ms: offsetMs)) }
        } catch {
            logger.error("Plex: could not put an item's watch state back after a failed clear")
        }
    }

    /// More plays than this are put back as this many (a scrobble each).
    static let maxRestoredPlays = 25

    private func progressQuery(ms: Int64) -> [(String, String)] {
        [("time", String(ms)), ("state", "stopped")]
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
        let previous = lastTimeline
        if throttled, let last = previous, last.itemId == itemId, last.sessionId == sessionId,
           last.state == state, reportedAt.timeIntervalSince(last.sentAt) < Self.timelineSeconds {
            return
        }

        // Marked before the first await, so an overlapping same-state report
        // (the live one and a PlaybackReportStore flush) is dropped rather than
        // sent twice. A failed send puts the previous mark back, so it is retried.
        let mark = PlexTimelineMark(itemId: itemId, sessionId: sessionId, state: state, sentAt: reportedAt)
        lastTimeline = mark
        do {
            try await journalBeforeWrite(itemId)
            // Never past the duration sent with it: AVPlayer's end can be a
            // second or so past Plex's metadata duration, and Plex answers
            // 400 "Time value greater than duration" and counts nothing
            // (seen on a real Apple TV at a natural end).
            // A duration of 0 (metadata not analysed yet) is no bound: the
            // time goes out as is with no duration, or every report would
            // reset the resume point to 0.
            let duration = try await duration(of: itemId).flatMap { $0 > 0 ? $0 : nil }
            let time = duration.map { min(Self.milliseconds(ticks), Int64($0)) } ?? Self.milliseconds(ticks)
            var query: [(String, String)] = [
                ("ratingKey", itemId), ("key", itemKey), ("state", state), ("time", String(time))
            ]
            if let duration { query.append(("duration", String(duration))) }
            let headers = sessionId.map { ["X-Plex-Session-Identifier": $0] } ?? [:]
            try await sendExpectingSuccess("/:/timeline", query: query, headers: headers)
        } catch {
            if lastTimeline == mark { lastTimeline = previous }
            throw error
        }
    }

    /// The item's duration in ms from its last lookup; looked up once if missing.
    private func duration(of itemId: String) async throws -> Int? {
        if let known = durations[itemId] { return known }
        _ = try await metadata(itemId)
        return durations[itemId].flatMap { $0 }
    }

    /// Debug builds: records the item's watch state before its first write.
    /// A season or show write flips every episode under it, so the episodes
    /// (listed fresh) are recorded too. Throws, so the write is not sent, when
    /// anything can't be recorded.
    private func journalBeforeWrite(_ itemId: String) async throws {
        #if DEBUG
        let entry = try await progressJournal.recordIfNeeded(journalOwner, ratingKey: itemId) { [self] in
            try await self.metadata(itemId).0
        }
        let leavesSuffix: String?
        switch entry.type {
        case "season": leavesSuffix = "/children"
        case "show": leavesSuffix = "/allLeaves"
        default: leavesSuffix = nil
        }
        if let leavesSuffix {
            let leaves = try await fetch(try metadataPath(itemId, leavesSuffix)).metadata ?? []
            try await progressJournal.recordLeavesIfNeeded(journalOwner, leaves: leaves)
        }
        #endif
    }

    /// Debug builds: records a part's selected streams before the first
    /// track-pick PUT to it. Throws, so the PUT is not sent, when it can't.
    func journalBeforeTrackPick(itemId: String, partId: String, streams: [PlexStream]) async throws {
        #if DEBUG
        let selected = { (type: Int) in streams.first { $0.streamType == type && $0.selected == true }?.id ?? 0 }
        try await progressJournal.recordPartIfNeeded(journalOwner, part: PlexProgressJournal.PartEntry(
            partId: partId, ratingKey: itemId, audioStreamID: selected(2), subtitleStreamID: selected(3)
        ))
        #endif
    }

    #if DEBUG
    private var journalOwner: PlexProgressJournal.Owner {
        PlexProgressJournal.Owner(
            serverMachineIdentifier: machineIdentifier, accountUUID: accountUUID,
            clientIdentifier: PlexClientIdentity.identifier(defaults: defaults)
        )
    }
    #endif

    private static var timelineSeconds: TimeInterval {
        let parts = timelineInterval.components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }

    /// Jellyfin ticks (100 ns) to Plex milliseconds.
    static func milliseconds(_ ticks: Int64) -> Int64 {
        max(0, ticks / 10_000)
    }
}
