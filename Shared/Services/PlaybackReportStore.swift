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

    init(
        id: UUID = UUID(),
        serverID: String,
        itemID: String,
        playSessionID: String?,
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
        self.itemID = itemID
        self.playSessionID = playSessionID
        self.kind = kind
        self.playMethod = playMethod
        self.positionTicks = positionTicks
        self.isPaused = isPaused
        self.createdAt = createdAt
        self.completionStoppedDelivered = completionStoppedDelivered
        self.completionMarkedPlayed = completionMarkedPlayed
    }

    /// Events of one kind for one server-local item/session coalesce. This is
    /// what keeps a reconnect from replaying every five-second progress sample.
    var deduplicationKey: String {
        [serverID, itemID, playSessionID ?? "", kind.rawValue].joined(separator: "|")
    }
}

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

    init(defaults: UserDefaults = .standard, now: Date = Date()) {
        self.defaults = defaults
        reports = Self.loadReports(from: defaults)
        pruneExpiredReports(now: now)
    }

    /// Pruning on load prevents a permanently unreachable server from
    /// accumulating report data in UserDefaults forever. The store remains
    /// independent of SessionManager, so this is based only on report age.
    private func pruneExpiredReports(now: Date) {
        let cutoff = now.addingTimeInterval(-Self.staleReportInterval)
        let retainedReports = reports.filter { $0.createdAt >= cutoff }
        guard retainedReports.count != reports.count else { return }
        reports = retainedReports
        persist()
    }

    /// Adds a report or replaces the older sample for the same logical event.
    /// Completion phase flags are preserved when a duplicate completion is
    /// received from a repeated end callback.
    @discardableResult
    func enqueue(_ report: PendingPlaybackReport) -> PendingPlaybackReport {
        var stored = report
        if let index = reports.firstIndex(where: { $0.deduplicationKey == report.deduplicationKey }) {
            let existing = reports[index]
            stored.id = existing.id
            stored.completionStoppedDelivered = existing.completionStoppedDelivered
            stored.completionMarkedPlayed = existing.completionMarkedPlayed
            stored.completionStopRefused = existing.completionStopRefused
            stored.superseded = existing.superseded
            reports[index] = stored
        } else {
            reports.append(stored)
        }
        markSupersededStops(by: stored)
        dropProgressEnded(by: stored)
        reports.sort { $0.createdAt < $1.createdAt }
        persist()
        return stored
    }

    /// Flags the queued stops of `report`'s item that came before it, so their
    /// checks don't write an older resume point over what came after. Any
    /// later report counts: its position (or the natural end) is newer.
    private func markSupersededStops(by report: PendingPlaybackReport) {
        for index in reports.indices {
            let queued = reports[index]
            guard queued.kind == .stopped, queued.serverID == report.serverID, queued.itemID == report.itemID,
                  queued.deduplicationKey != report.deduplicationKey, queued.createdAt < report.createdAt else { continue }
            reports[index].superseded = true
        }
    }

    /// A stop or completion ends the item's play: start and progress samples
    /// queued before it (sends that failed on a flaky link) are dropped. A
    /// flush replaying them after the stop would show the title playing again
    /// and overwrite the resume point with an older position.
    private func dropProgressEnded(by report: PendingPlaybackReport) {
        guard report.kind == .stopped || report.kind == .completion else { return }
        reports.removeAll { queued in
            (queued.kind == .start || queued.kind == .progress) && queued.serverID == report.serverID
                && queued.itemID == report.itemID && queued.createdAt <= report.createdAt
        }
    }

    func remove(id: UUID) {
        reports.removeAll { $0.id == id }
        persist()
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

    func removeAll() {
        reports.removeAll()
        persist()
    }

    /// A decode failure drops every queued report, so it must not be silent:
    /// the server would simply never learn about those sessions.
    private static func loadReports(from defaults: UserDefaults) -> [PendingPlaybackReport] {
        guard let data = defaults.data(forKey: storageKey) else { return [] }
        do {
            return try JSONDecoder().decode([PendingPlaybackReport].self, from: data)
                .sorted { $0.createdAt < $1.createdAt }
        } catch {
            playbackReportLogger.error(
                "Discarding unreadable pending playback reports: \(error.localizedDescription, privacy: .public)"
            )
            return []
        }
    }

    private func persist() {
        do {
            let data = try JSONEncoder().encode(reports)
            defaults.set(data, forKey: Self.storageKey)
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
}

extension PlaybackReportingClient {
    /// Jellyfin and test fakes: the stopped report never marks the item
    /// played, so a completion always sends `markPlayed`.
    func completionNeedsMarkPlayed(itemId: String, positionTicks: Int64) async throws -> Bool { true }

    /// Jellyfin and test fakes: the stopped report is all there is.
    func confirmPlaybackStopped(
        itemId: String, positionTicks: Int64, playSessionId: String?, reportedAt: Date, superseded: Bool
    ) async throws {}
}

extension JellyfinClient: PlaybackReportingClient {}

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

/// Sends reports immediately and retains failed events until a later active,
/// connected lifecycle. A report is written before its network attempt, so a
/// process termination during the attempt cannot discard the latest state.
@MainActor
final class PlaybackReportDelivery {
    static let shared = PlaybackReportDelivery()

    let store: PlaybackReportStore
    private let injectedSessionManager: SessionManager?
    private var sessionManager: SessionManager { injectedSessionManager ?? .shared }
    private var isFlushing = false
    private var inFlightReportIDs = Set<UUID>()

    init(store: PlaybackReportStore? = nil, sessionManager: SessionManager? = nil) {
        self.store = store ?? PlaybackReportStore.shared
        self.injectedSessionManager = sessionManager
    }

    @discardableResult
    func enqueue(_ report: PendingPlaybackReport) -> PendingPlaybackReport {
        guard !report.serverID.isEmpty else { return report }
        return store.enqueue(report)
    }
    func sendStart(
        _ report: PendingPlaybackReport,
        playMethod: String,
        client: any PlaybackReportingClient
    ) async {
        var report = report
        report.playMethod = playMethod
        await send(report, client: client, action: { client in
            try await client.reportPlaybackStart(
                itemId: report.itemID,
                positionTicks: report.positionTicks,
                playSessionId: report.playSessionID,
                playMethod: playMethod
            )
        })
    }

    func sendProgress(
        _ report: PendingPlaybackReport,
        client: any PlaybackReportingClient
    ) async {
        await send(report, client: client, action: { client in
            try await client.reportPlaybackProgress(
                itemId: report.itemID,
                positionTicks: report.positionTicks,
                isPaused: report.isPaused,
                playSessionId: report.playSessionID
            )
        })
    }

    /// - Returns: whether the server accepted the stopped report. Its
    /// follow-up check (`confirmPlaybackStopped`) may still be queued.
    @discardableResult
    func sendStopped(
        _ report: PendingPlaybackReport,
        client: any PlaybackReportingClient
    ) async -> Bool {
        guard !report.serverID.isEmpty else {
            return await sendStoppedWithoutServer(report, client: client)
        }
        let stored = store.enqueue(report)
        guard inFlightReportIDs.insert(stored.id).inserted else { return false }
        defer { inFlightReportIDs.remove(stored.id) }
        return await deliverStopped(stored, using: client)
    }

    func sendCompletion(
        _ report: PendingPlaybackReport,
        client: any PlaybackReportingClient
    ) async {
        if !report.serverID.isEmpty {
            let stored = store.enqueue(report)
            _ = await deliver(stored, using: client)
        } else {
            do {
                try await client.reportPlaybackStopped(
                    itemId: report.itemID,
                    positionTicks: report.positionTicks,
                    playSessionId: report.playSessionID
                )
                if try await client.completionNeedsMarkPlayed(itemId: report.itemID, positionTicks: report.positionTicks) {
                    try await client.markPlayed(itemId: report.itemID)
                }
            } catch {
                playbackReportLogger.error(
                    "Online completion report failed without a server identity: \(error.localizedDescription, privacy: .public)"
                )
            }
        }
    }

    /// Flushes all persisted reports through freshly constructed clients bound
    /// to the report's saved server. It never repoints JellyfinClient.shared.
    func flush() async {
        guard !isFlushing else { return }
        isFlushing = true
        defer { isFlushing = false }

        await sessionManager.restoreSession()

        for report in store.reports {
            // The report's own server: a scoped JellyfinClient, or that Plex
            // server's PlexClient (ratingKeys repeat across Plex servers).
            guard !report.serverID.isEmpty,
                  let client = sessionManager.makeMediaClient(for: report.serverID) else {
                continue
            }
            _ = await deliver(report, using: client)
        }
    }

    /// Delivers the queued report as the store holds it now. A flush works
    /// from a copy of the queue, and a live send may have delivered the
    /// report (or a phase of it) since the copy was taken: a report that is
    /// gone is skipped, and the stored phase flags are the ones that count.
    @discardableResult
    func deliver(
        _ snapshot: PendingPlaybackReport,
        using client: any PlaybackReportingClient
    ) async -> Bool {
        guard inFlightReportIDs.insert(snapshot.id).inserted else { return false }
        defer { inFlightReportIDs.remove(snapshot.id) }
        guard let report = store.reports.first(where: { $0.id == snapshot.id }) else { return false }

        do {
            switch report.kind {
            case .start:
                try await client.reportPlaybackStart(
                    itemId: report.itemID,
                    positionTicks: report.positionTicks,
                    playSessionId: report.playSessionID,
                    playMethod: report.playMethod ?? "DirectStream"
                )
            case .progress:
                try await client.reportPlaybackProgress(
                    itemId: report.itemID,
                    positionTicks: report.positionTicks,
                    isPaused: report.isPaused,
                    playSessionId: report.playSessionID
                )
            case .stopped:
                return await deliverStopped(report, using: client)
            case .completion:
                try await deliverCompletion(report, using: client)
            }
            if report.kind == .completion {
                if let current = store.reports.first(where: { $0.id == report.id }) {
                    store.remove(current)
                }
            } else {
                store.remove(report)
            }
            return true
        } catch where Self.isPermanentRejection(error) {
            Self.logRefused(report, error: error)
            if let current = store.reports.first(where: { $0.id == report.id }) { store.remove(current) }
            return false
        } catch {
            playbackReportLogger.error(
                "Playback \(report.kind.rawValue, privacy: .public) report queued for retry: \(error.localizedDescription, privacy: .public)"
            )
            return false
        }
    }

    @discardableResult
    private func send(
        _ report: PendingPlaybackReport,
        client: any PlaybackReportingClient,
        action: @escaping (any PlaybackReportingClient) async throws -> Void
    ) async -> Bool {
        if !report.serverID.isEmpty {
            let stored = store.enqueue(report)
            guard inFlightReportIDs.insert(stored.id).inserted else { return false }
            defer { inFlightReportIDs.remove(stored.id) }
            do {
                try await action(client)
                store.remove(stored)
                return true
            } catch where Self.isPermanentRejection(error) {
                Self.logRefused(report, error: error)
                store.remove(stored)
                return false
            } catch {
                playbackReportLogger.error(
                    "Playback \(report.kind.rawValue, privacy: .public) report queued for retry: \(error.localizedDescription, privacy: .public)"
                )
                return false
            }
        } else {
            do {
                try await action(client)
                return true
            } catch {
                playbackReportLogger.error(
                    "Online \(report.kind.rawValue, privacy: .public) report failed without a server identity: \(error.localizedDescription, privacy: .public)"
                )
                return false
            }
        }
    }
}

@MainActor
final class PlaybackSessionReporter: PlayerPlaybackReporting {
    private let serverID: String?
    private let client: any PlaybackReportingClient
    private let delivery: PlaybackReportDelivery
    private var hasStarted = false
    private var stopRequested = false
    private var completionRequested = false
    private var pendingStoppedReport: PendingPlaybackReport?
    private(set) var lastStoppedReportEndedSession = false

    init(
        serverID: String?,
        client: any PlaybackReportingClient,
        delivery: PlaybackReportDelivery? = nil
    ) {
        self.serverID = serverID
        self.client = client
        self.delivery = delivery ?? PlaybackReportDelivery.shared
    }

    func reset() {
        hasStarted = false
        stopRequested = false
        completionRequested = false
        pendingStoppedReport = nil
        lastStoppedReportEndedSession = false
    }

    func prepareStopped(itemID: String, positionTicks: Int64, playSessionID: String?) {
        guard hasStarted, !stopRequested, !completionRequested else { return }
        stopRequested = true
        let report = report(
            itemID: itemID,
            positionTicks: positionTicks,
            playSessionID: playSessionID,
            kind: .stopped
        )
        pendingStoppedReport = delivery.enqueue(report)
    }

    func start(itemID: String, positionTicks: Int64, playSessionID: String?, playMethod: String) async {
        guard !hasStarted else { return }
        hasStarted = true
        await delivery.sendStart(
            report(itemID: itemID, positionTicks: positionTicks, playSessionID: playSessionID, kind: .start),
            playMethod: playMethod,
            client: client
        )
    }

    func progress(itemID: String, positionTicks: Int64, isPaused: Bool, playSessionID: String?) async {
        guard hasStarted, !stopRequested, !completionRequested else { return }
        await delivery.sendProgress(
            report(
                itemID: itemID,
                positionTicks: positionTicks,
                playSessionID: playSessionID,
                kind: .progress,
                isPaused: isPaused
            ),
            client: client
        )
    }

    func endSession(itemID: String, positionTicks: Int64, playSessionID: String) async {
        guard hasStarted, !stopRequested, !completionRequested else { return }
        await delivery.sendStopped(
            report(itemID: itemID, positionTicks: positionTicks, playSessionID: playSessionID, kind: .stopped),
            client: client
        )
    }

    func stopped(itemID: String, positionTicks: Int64, playSessionID: String?) async {
        lastStoppedReportEndedSession = false
        if let pendingStoppedReport {
            self.pendingStoppedReport = nil
            let delivered = await delivery.sendStopped(pendingStoppedReport, client: client)
            lastStoppedReportEndedSession = delivered && pendingStoppedReport.playSessionID != nil
            return
        }
        guard hasStarted, !stopRequested, !completionRequested else { return }
        stopRequested = true
        let delivered = await delivery.sendStopped(
            report(itemID: itemID, positionTicks: positionTicks, playSessionID: playSessionID, kind: .stopped),
            client: client
        )
        lastStoppedReportEndedSession = delivered && playSessionID != nil
    }

    func completed(itemID: String, positionTicks: Int64, playSessionID: String?) async {
        guard hasStarted, !stopRequested, !completionRequested else { return }
        completionRequested = true
        await delivery.sendCompletion(
            report(itemID: itemID, positionTicks: positionTicks, playSessionID: playSessionID, kind: .completion),
            client: client
        )
    }

    private func report(
        itemID: String,
        positionTicks: Int64,
        playSessionID: String?,
        kind: PlaybackReportKind,
        playMethod: String? = nil,
        isPaused: Bool = false
    ) -> PendingPlaybackReport {
        PendingPlaybackReport(
            serverID: serverID ?? "",
            itemID: itemID,
            playSessionID: playSessionID,
            kind: kind,
            playMethod: playMethod,
            positionTicks: positionTicks,
            isPaused: isPaused
        )
    }
}
