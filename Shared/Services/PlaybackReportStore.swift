import Foundation
import os

/// The four server-side events that make up an online playback session.
///
/// The store deliberately contains only server/item identifiers and playback
/// state. It never persists access tokens, URLs, or any other credential-bearing
/// value.
enum PlaybackReportKind: String, Codable, Hashable, Sendable {
    case start
    case progress
    case stopped
    case completion
}

struct PendingPlaybackReport: Codable, Hashable, Identifiable, Sendable {
    var id: UUID
    let serverID: String
    /// Who watched: Edit Server can sign the same server in as someone else,
    /// and a report is only sent as its own user (#1150). Nil in a report
    /// queued before this was kept, until `claimReports`.
    var userID: String?
    let itemID: String
    let playSessionID: String?
    let kind: PlaybackReportKind
    var playMethod: String?
    var positionTicks: Int64
    var isPaused: Bool
    var createdAt: Date
    /// Completion is a two-request Jellyfin operation. Persisting the first
    /// phase prevents a retry from sending the stopped event again after it
    /// already succeeded but the mark-played request failed. A `.stopped`
    /// report uses it the same way: its stopped request was accepted and only
    /// `confirmPlaybackStopped` is left.
    var completionStoppedDelivered: Bool
    var completionMarkedPlayed: Bool
    /// The server refused the completion's stopped report for good, so it
    /// counted nothing and the play must be marked explicitly. Optional so
    /// reports persisted before it decode (nil = not refused).
    var completionStopRefused: Bool? // swiftlint:disable:this discouraged_optional_boolean
    /// A `.stopped` report whose position is no longer the item's latest: a
    /// later report for the same item was queued after it (a replay, a
    /// rebuild's new session, the natural end).
    /// Its check then writes no resume point from that position. Optional so
    /// reports persisted before it decode (nil = not superseded).
    var superseded: Bool? // swiftlint:disable:this discouraged_optional_boolean
    /// Its place among the reports of one title: the order they were watched
    /// in, whatever the clock says. Given by the store (nil until then, and
    /// in a report queued before this was kept).
    var number: Int?
    /// One play of a download on this device, never sent. Two plays of it
    /// would otherwise be one report, and the first one's watched mark lost.
    /// Nil for a stream, which has its play session.
    let playID: String?
    /// The server has it, but an older report of the title still waits: it
    /// goes again after that one, or the older position would be the last.
    var sentAhead: Bool? // swiftlint:disable:this discouraged_optional_boolean
    /// When this device last tried to send this report or an older one of the
    /// title. That may have moved the server's last played date, so only a
    /// later one tells of another device.
    var comparedFrom: Date?
    /// The server's own position, to be written back once the title is marked
    /// watched for this report (that clears it). From before `comparedFrom`.
    var positionToRestore: Int64?
    /// How often the server refused it, counted once a day (`countRefusal`).
    var refusals: Int?
    var lastRefusal: Date?
    /// Seasons and series the user marked watched or unwatched after this was
    /// made, while the server didn't say whether the title belongs to them:
    /// it is only sent once that is known (`settleMarks`).
    var undecidedMarks: [String]?
    /// How often it was sent without an answer.
    var unansweredTries: Int?

    init(
        id: UUID = UUID(),
        serverID: String,
        userID: String? = nil,
        itemID: String,
        playSessionID: String?,
        playID: String? = nil,
        kind: PlaybackReportKind,
        playMethod: String? = nil,
        positionTicks: Int64,
        isPaused: Bool = false,
        createdAt: Date = Date(),
        completionStoppedDelivered: Bool = false,
        completionMarkedPlayed: Bool = false
    ) {
        self.id = id
        self.serverID = serverID
        self.userID = userID
        self.itemID = itemID
        self.playSessionID = playSessionID
        self.playID = playID
        self.kind = kind
        self.playMethod = playMethod
        self.positionTicks = positionTicks
        self.isPaused = isPaused
        self.createdAt = createdAt
        self.completionStoppedDelivered = completionStoppedDelivered
        self.completionMarkedPlayed = completionMarkedPlayed
    }

    /// The reports of one title are sent in one line.
    var line: PlaybackReportLine {
        PlaybackReportLine(serverID: serverID, userID: userID, itemID: itemID)
    }

    private func isSamePlay(as other: PendingPlaybackReport) -> Bool {
        line == other.line && playSessionID == other.playSessionID && playID == other.playID
    }

    func isOlder(than other: PendingPlaybackReport) -> Bool {
        (number ?? 0) < (other.number ?? 0)
    }

    /// Nothing left to say once `end`, a stop or completion, is queued: a
    /// start, or a sample of the same play. Another play's last sample (the
    /// app was killed) stays, it may be what marks the title watched.
    func isEnded(by end: PendingPlaybackReport) -> Bool {
        guard line == end.line, isOlder(than: end) else { return false }
        return kind == .start || (kind == .progress && isSamePlay(as: end))
    }

    /// Events of one kind for one server-local item/session coalesce. This is
    /// what keeps a reconnect from replaying every five-second progress sample.
    var deduplicationKey: String {
        [serverID, userID ?? "", itemID, playSessionID ?? "", playID ?? "", kind.rawValue].joined(separator: "|")
    }
}

/// One user's reports of one title on one server.
struct PlaybackReportLine: Hashable, Sendable {
    let serverID: String
    let userID: String?
    let itemID: String
}

/// Kept in the order the reports are numbered in, which is the order they
/// were made in.
@MainActor
final class PlaybackReportStore {
    static let shared = PlaybackReportStore()

    private static let storageKey = "pendingPlaybackReports.v1"
    /// Reports that cannot be delivered after this window are no longer
    /// useful. Keep the boundary inclusive so a report exactly this old still
    /// gets one chance to deliver.
    static let staleReportInterval: TimeInterval = 30 * 24 * 60 * 60
    private let defaults: UserDefaults
    private(set) var reports: [PendingPlaybackReport]

    /// Reports held in memory only: a live progress sample while its send is
    /// in flight. Every five-second tick used to JSON-encode the whole queue
    /// into UserDefaults twice (enqueue, then remove) on the main actor
    /// (#999). A sample only needs to survive a relaunch once its send has
    /// failed (`markDurable`); one lost to a kill mid-send is replaced by the
    /// next tick or the stop, which is durable from the moment it is queued.
    private var volatileIDs = Set<UUID>()
    /// The bytes last written, so a change that leaves the durable queue as
    /// it was writes nothing.
    private var persistedData: Data?
    /// A newer sample replacing a durable one (a send that keeps failing)
    /// is written at most once per `coalescingDelay`.
    private var coalescedPersist: Task<Void, Never>?
    private let coalescingDelay: Duration
    private var nextNumber = 1

    init(defaults: UserDefaults = .standard, now: Date = Date(), coalescingDelay: Duration = .seconds(30)) {
        self.defaults = defaults
        self.coalescingDelay = coalescingDelay
        persistedData = defaults.data(forKey: Self.storageKey)
        reports = Self.loadReports(from: defaults)
        numberReports()
        pruneExpiredReports(now: now)
    }

    /// Reports queued by an earlier version have only their date to go by.
    private func numberReports() {
        nextNumber = (reports.compactMap(\.number).max() ?? 0) + 1
        for index in reports.indices where reports[index].number == nil {
            reports[index].number = nextNumber
            nextNumber += 1
        }
    }

    /// Pruning on load prevents a permanently unreachable server from
    /// accumulating report data in UserDefaults forever. The store remains
    /// independent of SessionManager, so this is based only on report age.
    /// A download's position stays: it may have been watched on a long
    /// journey, and Keep Next goes by whether the server knows.
    private func pruneExpiredReports(now: Date) {
        let cutoff = now.addingTimeInterval(-Self.staleReportInterval)
        let retainedReports = reports.filter { $0.playID != nil || $0.createdAt >= cutoff }
        guard retainedReports.count != reports.count else { return }
        reports = retainedReports
        persist()
    }

    /// Adds a report or replaces the older sample for the same logical event.
    /// Completion phase flags are preserved when a duplicate completion is
    /// received from a repeated end callback.
    ///
    /// `durable: false` (live progress samples) keeps a new report in memory
    /// until `markDurable`; a stop, completion or start is written before its
    /// network attempt, so a kill during the attempt cannot lose it.
    @discardableResult
    func enqueue(_ report: PendingPlaybackReport, durable: Bool = true) -> PendingPlaybackReport {
        var stored = report
        if stored.number == nil {
            stored.number = nextNumber
            nextNumber += 1
        }
        var replacedDurable = false
        if let index = reports.firstIndex(where: { $0.deduplicationKey == report.deduplicationKey }) {
            let existing = reports[index]
            stored.id = existing.id
            // The server took a stop at its own position, not at this one.
            stored.completionStoppedDelivered = existing.completionStoppedDelivered
                && (stored.kind != .stopped || stored.positionTicks == existing.positionTicks)
            stored.completionMarkedPlayed = existing.completionMarkedPlayed
            stored.completionStopRefused = existing.completionStopRefused
            stored.superseded = existing.superseded
            // Only the same report: a newer one was made after the mark.
            stored.undecidedMarks = stored.number == existing.number ? existing.undecidedMarks : nil
            reports[index] = stored
            replacedDurable = !volatileIDs.contains(existing.id)
            if durable { volatileIDs.remove(existing.id) }
        } else {
            reports.append(stored)
            if !durable { volatileIDs.insert(stored.id) }
        }
        let supersededStops = markSupersededStops(by: stored)
        let droppedProgress = dropProgressEnded(by: stored)
        let changedOthers = supersededStops || droppedProgress
        reports.sort { $0.isOlder(than: $1) }
        if !durable, replacedDurable, !changedOthers {
            schedulePersist()
        } else {
            persist()
        }
        return stored
    }

    /// The send of `id` failed: from now on it survives a relaunch.
    func markDurable(id: UUID) {
        guard volatileIDs.remove(id) != nil else { return }
        persist()
    }

    /// Flags the queued stops of `report`'s item that came before it, so their
    /// checks don't write an older resume point over what came after. Any
    /// later report counts: its position (or the natural end) is newer.
    /// Returns whether it changed anything.
    private func markSupersededStops(by report: PendingPlaybackReport) -> Bool {
        var changed = false
        for index in reports.indices {
            let queued = reports[index]
            guard queued.kind == .stopped, queued.line == report.line, queued.isOlder(than: report),
                  queued.superseded != true else { continue }
            reports[index].superseded = true
            changed = true
        }
        return changed
    }

    /// A stop or completion ends the item's play: its samples queued before
    /// it (sends that failed on a flaky link) are dropped. A flush replaying
    /// them after the stop would show the title playing again and overwrite
    /// the resume point with an older position.
    /// Returns whether it dropped anything.
    private func dropProgressEnded(by report: PendingPlaybackReport) -> Bool {
        guard report.kind == .stopped || report.kind == .completion else { return false }
        let ended = reports.filter { $0.isEnded(by: report) }.map(\.id)
        guard !ended.isEmpty else { return false }
        reports.removeAll { ended.contains($0.id) }
        volatileIDs.subtract(ended)
        return true
    }

    /// One for each title something waits for, the oldest report's first.
    /// But one that got no answer comes after those tried less often: were it
    /// always first, a title the server never answers for would hold up all.
    var lines: [PlaybackReportLine] {
        var tries: [PlaybackReportLine: Int] = [:]
        var inOrder: [PlaybackReportLine] = []
        for report in reports {
            if tries[report.line] == nil { inOrder.append(report.line) }
            tries[report.line] = max(tries[report.line] ?? 0, report.unansweredTries ?? 0)
        }
        return inOrder.enumerated()
            .sorted { (tries[$0.element] ?? 0, $0.offset) < (tries[$1.element] ?? 0, $1.offset) }
            .map(\.element)
    }

    /// Whether an older position of the title still waits.
    func hasOlderPosition(than report: PendingPlaybackReport) -> Bool {
        reports.contains { $0.line == report.line && $0.kind != .start && $0.isOlder(than: report) }
    }

    /// Whose plays of the download are still to be sent.
    func usersOfUnsentDownload(itemID: String, serverID: String) -> [String?] {
        unsentDownloadReports(itemID: itemID, serverID: serverID).map(\.userID)
    }

    func unsentDownloadReports(itemID: String, serverID: String) -> [PendingPlaybackReport] {
        reports.filter { $0.playID != nil && $0.itemID == itemID && $0.serverID == serverID }
    }

    /// Changes the report as it is now, if it still waits.
    func update(id: UUID, _ change: (inout PendingPlaybackReport) -> Void) {
        guard let index = reports.firstIndex(where: { $0.id == id }) else { return }
        change(&reports[index])
        persist()
    }

    /// See `undecidedMarks`. Not for one that replaced `report` meanwhile.
    func noteMark(on container: String, for report: PendingPlaybackReport) {
        guard reports.contains(where: { $0.id == report.id && $0.number == report.number }) else { return }
        update(id: report.id) { $0.undecidedMarks = ($0.undecidedMarks ?? []) + [container] }
    }

    /// `report` starts on its way, and may move the server's last played date
    /// (see `comparedFrom`). A report just made needs no note: the next ones
    /// are no older than it.
    func noteAttempt(of report: PendingPlaybackReport, now: Date = Date()) {
        guard abs(now.timeIntervalSince(report.createdAt)) > 60 else { return }
        noteChange(after: report, now: now)
        update(id: report.id) { $0.comparedFrom = now }
    }

    /// The same for the reports after `report`, which itself isn't sent.
    func noteChange(after report: PendingPlaybackReport, now: Date = Date()) {
        for index in reports.indices where reports[index].line == report.line && report.isOlder(than: reports[index]) {
            reports[index].comparedFrom = now
        }
        persist()
    }

    /// The server has `report`, but an older one still waits: it stays, to go
    /// again after that. Unless it was replaced by a newer one meanwhile.
    func markSentAhead(_ report: PendingPlaybackReport) {
        guard let index = reports.firstIndex(where: { $0.id == report.id && $0.number == report.number }) else { return }
        reports[index].sentAhead = true
        reports[index].completionStoppedDelivered = false
        reports[index].completionMarkedPlayed = false
        if volatileIDs.remove(report.id) == nil, report.kind == .progress {
            schedulePersist()
        } else {
            persist()
        }
    }

    func remove(id: UUID) {
        reports.removeAll { $0.id == id }
        volatileIDs.remove(id)
        persist()
    }

    /// Removes the report unless it was replaced by a newer one meanwhile.
    func removeUnlessReplaced(_ report: PendingPlaybackReport) {
        guard reports.contains(where: { $0.id == report.id && $0.number == report.number }) else { return }
        remove(id: report.id)
    }

    /// Removes a report only if it is still the snapshot that was delivered.
    /// A newer progress sample may reuse the same UUID while the older
    /// request is suspended on the network.
    func remove(_ report: PendingPlaybackReport) {
        guard reports.first(where: { $0.id == report.id }) == report else { return }
        remove(id: report.id)
    }

    /// Completion delivery can be suspended between Jellyfin's stopped and
    /// mark-played requests. Merge each successful phase into the current
    /// snapshot so a newer duplicate cannot be overwritten by an older one.
    func markCompletionPhase(
        id: UUID,
        stoppedDelivered: Bool = false,
        stopRefused: Bool = false,
        markedPlayed: Bool = false
    ) {
        guard let index = reports.firstIndex(where: { $0.id == id }) else { return }
        if stoppedDelivered {
            reports[index].completionStoppedDelivered = true
        }
        if stopRefused {
            reports[index].completionStopRefused = true
        }
        if markedPlayed {
            reports[index].completionMarkedPlayed = true
        }
        persist()
    }

    /// The server took the stop at this position. A newer one that replaced
    /// it meanwhile is still to be sent.
    func markStopDelivered(_ report: PendingPlaybackReport) {
        guard reports.contains(where: { $0.id == report.id && $0.number == report.number }) else { return }
        markCompletionPhase(id: report.id, stoppedDelivered: true)
    }

    /// Reports for `serverID` that an earlier version queued without a user
    /// are this one's.
    func claimReports(ofServer serverID: String, for userID: String) {
        var claimed = false
        for index in reports.indices where reports[index].serverID == serverID && reports[index].userID == nil {
            reports[index].userID = userID
            claimed = true
        }
        if claimed { persist() }
    }

    /// Drops every queued report for `serverID`: the server was removed or
    /// signed out, so they could never be delivered.
    func removeReports(forServer serverID: String) {
        let removed = reports.filter { $0.serverID == serverID }.map(\.id)
        guard !removed.isEmpty else { return }
        reports.removeAll { $0.serverID == serverID }
        volatileIDs.subtract(removed)
        persist()
    }

    /// Nil for an entry that can't be read, so that only that one is lost.
    private struct Entry: Decodable {
        let report: PendingPlaybackReport?

        init(from decoder: Decoder) {
            do {
                report = try PendingPlaybackReport(from: decoder)
            } catch {
                playbackReportLogger.error("Discarding an unreadable playback report: \(error.localizedDescription, privacy: .public)")
                report = nil
            }
        }
    }

    /// What can't be read is dropped, so it must not be silent: the server
    /// would simply never learn about those sessions.
    private static func loadReports(from defaults: UserDefaults) -> [PendingPlaybackReport] {
        guard let data = defaults.data(forKey: storageKey) else { return [] }
        do {
            return try JSONDecoder().decode([Entry].self, from: data).compactMap(\.report)
                .sorted {
                    guard let first = $0.number, let second = $1.number else { return $0.createdAt < $1.createdAt }
                    return first < second
                }
        } catch {
            playbackReportLogger.error(
                "Discarding unreadable pending playback reports: \(error.localizedDescription, privacy: .public)"
            )
            return []
        }
    }

    private func schedulePersist() {
        guard coalescedPersist == nil else { return }
        let delay = coalescingDelay
        coalescedPersist = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self else { return }
            self.coalescedPersist = nil
            self.persist()
        }
    }

    /// Writes the durable reports, unless that is what is already on disk.
    private func persist() {
        do {
            let durable = reports.filter { !volatileIDs.contains($0.id) }
            // Nothing stored and nothing to store: no write either.
            if durable.isEmpty, persistedData == nil { return }
            let data = try JSONEncoder().encode(durable)
            guard data != persistedData else { return }
            defaults.set(data, forKey: Self.storageKey)
            persistedData = data
        } catch {
            playbackReportLogger.error(
                "Could not persist pending playback reports: \(error.localizedDescription, privacy: .public)"
            )
        }
    }
}

/// The small client surface used by the durable playback layer. Keeping this
/// seam separate from the large REST client makes server routing and retry
/// behavior testable without a network or real Jellyfin credentials.
protocol PlaybackReportingClient: Sendable {
    func reportPlaybackStart(
        itemId: String,
        positionTicks: Int64,
        playSessionId: String?,
        playMethod: String
    ) async throws
    func reportPlaybackProgress(
        itemId: String,
        positionTicks: Int64,
        isPaused: Bool,
        playSessionId: String?
    ) async throws
    func reportPlaybackStopped(
        itemId: String,
        positionTicks: Int64,
        playSessionId: String?
    ) async throws
    func markPlayed(itemId: String) async throws
    /// Whether a completion at `positionTicks` still needs `markPlayed` after
    /// its stopped report. A server that can confirm the play was already
    /// counted (Plex reads its play count back and compares it with the one
    /// at playback start) answers false, so one natural end is one play
    /// rather than two; one that can't tell answers true.
    func completionNeedsMarkPlayed(itemId: String, positionTicks: Int64) async throws -> Bool
    /// What a server needs once it has accepted a stopped report: Plex checks
    /// that the resume point (short of the watched threshold) or the play
    /// (past it) landed, since its stopped timeline doesn't always save them.
    /// Throws to keep the report queued; the next delivery retries only this,
    /// never the stopped report itself.
    ///
    /// `superseded`: a later report for the item exists, so no resume point
    /// may be written from this one's position. `reportedAt`: when the stop
    /// happened, so a server can tell a resume point saved after it.
    func confirmPlaybackStopped(
        itemId: String, positionTicks: Int64, playSessionId: String?, reportedAt: Date, superseded: Bool
    ) async throws
    /// What the server has for the title now. Nil if it can't tell.
    func playState(of itemId: String) async throws -> ServerPlayState?
    /// Sets the resume point alone; the watched mark stays.
    func setPlaybackPosition(itemId: String, ticks: Int64) async throws
}

/// Where a title stands on the server, for the signed-in user.
struct ServerPlayState: Equatable, Sendable {
    var positionTicks: Int64
    var isPlayed: Bool
    var lastPlayed: Date?
    var runTimeTicks: Int64?
    var seriesID: String?
    var seasonID: String?
}

extension ServerPlayState {
    init(_ item: BaseItemDto) {
        positionTicks = item.userData?.playbackPositionTicks ?? 0
        isPlayed = item.userData?.played ?? false
        lastPlayed = DateFormatting.parseDate(item.userData?.lastPlayedDate)
        runTimeTicks = item.runTimeTicks
        seriesID = item.seriesId
        seasonID = item.seasonId
    }
}

extension PlaybackReportingClient {
    /// Test fakes.
    func playState(of itemId: String) async throws -> ServerPlayState? { nil }
    func setPlaybackPosition(itemId: String, ticks: Int64) async throws {}

    /// Jellyfin and test fakes: the stopped report never marks the item
    /// played, so a completion always sends `markPlayed`.
    func completionNeedsMarkPlayed(itemId: String, positionTicks: Int64) async throws -> Bool { true }

    /// Jellyfin and test fakes: the stopped report is all there is.
    func confirmPlaybackStopped(
        itemId: String, positionTicks: Int64, playSessionId: String?, reportedAt: Date, superseded: Bool
    ) async throws {}
}

extension JellyfinClient: PlaybackReportingClient {
    func playState(of itemId: String) async throws -> ServerPlayState? {
        try await getItemsWithUserData(itemIds: [itemId]).first.map(ServerPlayState.init)
    }
}

/// The view model only needs the lifecycle operations, not the persistence
/// details. Keeping this small seam lets transition tests drive the real view
/// model decisions with a deterministic reporter.
@MainActor
protocol PlayerPlaybackReporting: AnyObject {
    func reset()
    func prepareStopped(itemID: String, positionTicks: Int64, playSessionID: String?)
    func start(itemID: String, positionTicks: Int64, playSessionID: String?, playMethod: String) async
    func progress(itemID: String, positionTicks: Int64, isPaused: Bool, playSessionID: String?) async
    func stopped(itemID: String, positionTicks: Int64, playSessionID: String?) async
    func completed(itemID: String, positionTicks: Int64, playSessionID: String?) async
    /// Ends one play session of the item that is still playing, as a stream
    /// rebuild replaces it with a new one. The item's own lifecycle goes on:
    /// later progress, and the final stop or completion, are still sent.
    func endSession(itemID: String, positionTicks: Int64, playSessionID: String) async
    /// True when the most recent `stopped` call delivered a report that named
    /// a play session. The server ends that session's transcode on such a
    /// report, so the player skips its own DELETE /Videos/ActiveEncodings.
    var lastStoppedReportEndedSession: Bool { get }
}

extension PlayerPlaybackReporting {
    /// Reporters that send nothing (channels) or do not track delivery leave
    /// the transcode cleanup to the explicit DELETE.
    var lastStoppedReportEndedSession: Bool { false }

    /// Reporters that send nothing (channels) have no session to end.
    func endSession(itemID: String, positionTicks: Int64, playSessionID: String) async {}
}
private let playbackReportLogger = Logger(
    subsystem: "com.mondominator.sashimi",
    category: "PlaybackReportStore"
)
