import Foundation

/// The last timeline report sent: which item, session and state, and when.
struct PlexTimelineMark: Sendable, Equatable {
    let itemId: String
    let sessionId: String?
    let state: String
    let sentAt: Date
}

/// One play of an item, from its start report to its end. A rebuild's new
/// session belongs to the same play; playing the item again starts a new one.
/// The "already counted" mark lives here, so a stop of an earlier play (a
/// queued report flushed during a replay) can't mark the replay counted.
struct PlexPlay: Sendable {
    /// Wall-clock time, to compare with report times (`PendingPlaybackReport.createdAt`).
    let startedAt: Date
    /// The play count when the play started; nil: not looked up yet.
    var viewCount: Int?
    var counted = false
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

    /// Also notes the item's play count as playback starts (from the lookup
    /// that set it up), for `completionNeedsMarkPlayed` and
    /// `confirmPlayCounted` to compare with. Noted before the timeline is
    /// sent, so a start report that fails can't leave an earlier play's
    /// count in place. With nothing cached yet (playback set up without a
    /// lookup of this item), the lookup the timeline itself makes fills it.
    func reportPlaybackStart(itemId: String, positionTicks: Int64, playSessionId: String?, playMethod: String) async throws {
        let play = PlexPlay(startedAt: Date(), viewCount: viewCounts[itemId])
        plays[itemId] = play
        try await sendTimeline(itemId: itemId, ticks: positionTicks, state: "playing", sessionId: playSessionId, throttled: false)
        if plays[itemId]?.startedAt == play.startedAt, plays[itemId]?.viewCount == nil {
            plays[itemId]?.viewCount = viewCounts[itemId]
        }
    }

    /// Dropped (and counted as delivered) when it repeats the last report's
    /// item, session and state within `timelineInterval`.
    func reportPlaybackProgress(itemId: String, positionTicks: Int64, isPaused: Bool, playSessionId: String?) async throws {
        try await sendTimeline(
            itemId: itemId, ticks: positionTicks, state: isPaused ? "paused" : "playing",
            sessionId: playSessionId, throttled: true
        )
    }

    /// The stopped timeline. What it changed on the server is checked by
    /// `confirmPlaybackStopped`, which the delivery runs (and retries) after it.
    func reportPlaybackStopped(itemId: String, positionTicks: Int64, playSessionId: String?) async throws {
        if let playSessionId { endCurrentPlay(playSessionId) }
        try await sendTimeline(itemId: itemId, ticks: positionTicks, state: "stopped", sessionId: playSessionId, throttled: false)
    }

    /// After an accepted stopped timeline: the play count past the watched
    /// threshold, the resume point short of it (`confirmPlayCounted`,
    /// `ensureResumePoint`). Throws when the check or its write fails, so the
    /// stopped report stays queued and this is retried; it is safe to repeat
    /// (each part reads the server first). A `superseded` stop writes no
    /// resume point: a later report (a replay, the natural end) says where
    /// the item is.
    func confirmPlaybackStopped(
        itemId: String, positionTicks: Int64, playSessionId: String?, reportedAt: Date, superseded: Bool
    ) async throws {
        let ms = Self.milliseconds(positionTicks)
        if let duration = try await duration(of: itemId), duration > 0,
           Double(ms) >= Double(duration) * Self.watchedThreshold {
            try await confirmPlayCounted(itemId, reportedAt: reportedAt)
        } else if !superseded {
            try await ensureResumePoint(itemId, ms: ms)
        }
    }

    /// A stop past the watched threshold that isn't a natural end (leaving
    /// during the credits, Next Episode before the end, a rebuild there) is
    /// a play. Whether the stopped timeline counted it depends on the
    /// connection (see `ensureResumePoint`), so the play count is read again
    /// and compared with the one at playback start, by the same rule as a
    /// natural end: scrobble if it didn't go up or if that's unsure. The
    /// result is noted on the play, so the natural end that may follow
    /// (after a rebuild there) doesn't count it a second time. A failed
    /// scrobble throws, so the check is retried.
    ///
    /// A stop reported before the current play started belongs to an earlier
    /// play (a queued report flushed during a replay). It is compared with the
    /// replay's start count, which can't include it yet, and once counted it
    /// raises that start count by one rather than marking the replay counted,
    /// so the replay's own end still counts the replay.
    private func confirmPlayCounted(_ itemId: String, reportedAt: Date) async throws {
        let play = plays[itemId]
        let earlierPlay = play.map { reportedAt < $0.startedAt } ?? false
        if !earlierPlay, play?.counted == true { return }
        let before = play?.viewCount
        let current = try? await metadata(itemId).0
        let countedAlready = before.flatMap { before in current.map { ($0.viewCount ?? 0) > before } } ?? false
        if !countedAlready {
            try await sendExpectingSuccess("/:/scrobble", query: libraryQuery(itemId))
        }
        guard let play, var latest = plays[itemId], latest.startedAt == play.startedAt else { return }
        if earlierPlay {
            latest.viewCount = latest.viewCount.map { $0 + 1 }
        } else {
            latest.counted = true
        }
        plays[itemId] = latest
    }

    /// Whether a timeline changes play state depends on the server and the
    /// connection. On a real server, over its LAN address, playing timelines
    /// between about 60 s and 90% saved the resume point, but near the end
    /// timelines neither saved one nor counted a play (while answering 200);
    /// over its public address they counted. So after a stopped timeline
    /// short of the threshold the resume point is read back, and written
    /// with `/:/progress` if it isn't within 10 s of the position. Not under
    /// 60 s (Plex ignores progress there). A failed read or write throws.
    /// Nothing is written once the item has been marked played since the
    /// check began (its natural end, during the read): the write would land
    /// after that scrobble and bring the watched item back to Continue
    /// Watching. The server's last-viewed time is no guide here: on a real
    /// server every playing timeline and plain stop moves it to its arrival
    /// time, whether or not the offset was saved. A newer position from this
    /// device is handled by `superseded` instead.
    private func ensureResumePoint(_ itemId: String, ms: Int64) async throws {
        guard ms >= 60_000 else { return }
        let marks = playedMarks[itemId, default: 0]
        let (current, _) = try await metadata(itemId)
        guard playedMarks[itemId, default: 0] == marks else { return }
        guard abs(Int64(current.viewOffset ?? 0) - ms) > 10_000 else { return }
        try await sendExpectingSuccess("/:/progress", query: libraryQuery(itemId) + progressQuery(ms: ms))
    }

    // MARK: - Watched state and resume point

    func playState(of itemId: String) async throws -> ServerPlayState? {
        ServerPlayState(try await getItem(itemId: itemId))
    }

    func markPlayed(itemId: String) async throws {
        playedMarks[itemId, default: 0] += 1
        try await libraryWrite("/:/scrobble", itemId: itemId)
    }

    /// Whether a natural end still needs a `/:/scrobble` after its stopped
    /// timeline. Plex counts such a timeline on some connections and not
    /// others (see `ensureResumePoint`), so nothing is assumed: the play
    /// count is read again and compared with the one at playback start.
    /// - It went up: Plex counted the play. No scrobble.
    /// - It didn't: scrobble.
    /// - Unsure (no count from the start, as for a queued completion sent by
    ///   a client created after a relaunch, or the read fails): scrobble. A
    ///   rare double count beats a lost play; the owner treats Plex watch
    ///   history as disposable.
    ///
    /// A play already counted by the completion's own stopped report (or a
    /// stop past the threshold before it) needs nothing more.
    func completionNeedsMarkPlayed(itemId: String, positionTicks: Int64) async throws -> Bool {
        playedMarks[itemId, default: 0] += 1
        let play = plays.removeValue(forKey: itemId)
        if play?.counted == true { return false }
        guard let before = play?.viewCount, let (current, _) = try? await metadata(itemId) else { return true }
        return (current.viewCount ?? 0) <= before
    }

    /// Plex's default "video played threshold": past it, no resume point is
    /// written back.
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
