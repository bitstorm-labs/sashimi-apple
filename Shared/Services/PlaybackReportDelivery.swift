import Foundation
import os

private let logger = Logger(subsystem: "com.mondominator.sashimi", category: "PlaybackReportStore")

/// Sends reports immediately and retains failed events until a later active,
/// connected lifecycle. A report is written before its network attempt, so a
/// process termination during the attempt cannot discard the latest state.
///
/// The reports of one title go to the server in the order they were watched
/// in, one at a time (`send(_:using:)`): the last position it hears is the
/// newest one. Only a start and the samples of a running play don't wait for
/// their turn, so that the server shows what is playing.
@MainActor
final class PlaybackReportDelivery {
    static let shared = PlaybackReportDelivery()

    let store: PlaybackReportStore
    private let injectedSessionManager: SessionManager?
    var sessionManager: SessionManager { injectedSessionManager ?? .shared }
    private var runningFlush: Task<Void, Never>?
    private var nextFlush: Task<Void, Never>?
    private var senders: [PlaybackReportLine: Task<LineResult, Never>] = [:]
    /// Starts and samples on their way outside their line, by report ID.
    private var live: [UUID: PendingPlaybackReport] = [:]
    private var liveWaiters: [CheckedContinuation<Void, Never>] = []
    /// How long the end of a play waits for them.
    private static let liveLimit: Duration = .seconds(2)

    typealias ClientProvider = @MainActor () -> (any PlaybackReportingClient)?

    struct LineResult {
        /// The reports whose start, stop… the server has accepted.
        var accepted = Set<UUID>()
        /// It didn't answer, or takes nothing for now.
        var isUnreachable = false
        /// A report got no answer again, so that the line went on without it.
        var isUnanswered = false
    }

    init(store: PlaybackReportStore? = nil, sessionManager: SessionManager? = nil) {
        self.store = store ?? PlaybackReportStore.shared
        self.injectedSessionManager = sessionManager
    }

    @discardableResult
    func enqueue(_ report: PendingPlaybackReport) -> PendingPlaybackReport {
        guard !report.serverID.isEmpty else { return report }
        return store.enqueue(report)
    }

    // MARK: - A running play

    func sendStart(_ report: PendingPlaybackReport, playMethod: String, client: any PlaybackReportingClient) async {
        var report = report
        report.playMethod = playMethod
        await sendNow(report, durable: true, client: client)
    }

    func sendProgress(_ report: PendingPlaybackReport, client: any PlaybackReportingClient) async {
        await sendNow(report, durable: false, client: client)
    }

    /// Without waiting for the title's older reports. A position the server
    /// takes meanwhile stays queued behind them: they will move it back.
    private func sendNow(_ report: PendingPlaybackReport, durable: Bool, client: any PlaybackReportingClient) async {
        guard !report.serverID.isEmpty else {
            do {
                try await request(for: report, client: client)
            } catch {
                logger.error(
                    "Online \(report.kind.rawValue, privacy: .public) report failed without a server identity: \(error.localizedDescription, privacy: .public)"
                )
            }
            return
        }
        let stored = store.enqueue(report, durable: durable)
        guard live[stored.id] == nil else { return }
        live[stored.id] = stored
        defer {
            live[stored.id] = nil
            liveWaiters.forEach { $0.resume() }
            liveWaiters = []
        }
        let olderWaits = stored.kind == .progress && store.hasOlderPosition(than: stored)
        do {
            try await request(for: stored, client: reporting(through: client, for: stored.line))
            if olderWaits { store.markSentAhead(stored) } else { store.remove(stored) }
        } catch where Self.isPermanentRejection(error) {
            Self.logRefused(stored, error: error)
            store.remove(stored)
        } catch {
            store.markDurable(id: stored.id)
            Self.logKept(stored, error: error)
        }
    }

    /// The one request a start or a sample is.
    private func request(for report: PendingPlaybackReport, client: any PlaybackReportingClient) async throws {
        if report.kind == .start {
            try await client.reportPlaybackStart(
                itemId: report.itemID,
                positionTicks: report.positionTicks,
                playSessionId: report.playSessionID,
                playMethod: report.playMethod ?? "DirectStream"
            )
        } else {
            try await client.reportPlaybackProgress(
                itemId: report.itemID,
                positionTicks: report.positionTicks,
                isPaused: report.isPaused,
                playSessionId: report.playSessionID
            )
        }
    }

    // MARK: - The end of a play

    /// - Returns: whether the server accepted the stopped report. Its
    /// follow-up check (`confirmPlaybackStopped`) may still be queued.
    @discardableResult
    func sendStopped(_ report: PendingPlaybackReport, client: any PlaybackReportingClient) async -> Bool {
        guard !report.serverID.isEmpty else {
            return await sendStoppedWithoutServer(report, client: client)
        }
        // Queued earlier (`prepareStopped`) and gone since: a flush sent it.
        // Queued again, it would come after whatever was watched next.
        if report.number != nil, !store.reports.contains(where: { $0.id == report.id }) { return false }
        return await deliver(store.enqueue(report), using: client)
    }

    func sendCompletion(_ report: PendingPlaybackReport, client: any PlaybackReportingClient) async {
        guard report.serverID.isEmpty else {
            await deliver(store.enqueue(report), using: client)
            return
        }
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
            logger.error(
                "Online completion report failed without a server identity: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    // MARK: - What waits

    /// Sends everything queued through the clients bound to each report's
    /// saved server: one per server per flush (it used to build one per
    /// queued report, #999). It never repoints JellyfinClient.shared.
    ///
    /// One at a time: a call during another's flush waits for it, then sends
    /// what is left. Any further call joins the one already waiting.
    func flush() async {
        if let nextFlush { return await nextFlush.value }
        let running = runningFlush
        let flush = Task {
            if let running {
                await running.value
                nextFlush = nil
            }
            await sendEverything()
        }
        if running != nil { nextFlush = flush }
        runningFlush = flush
        await flush.value
        if runningFlush == flush { runningFlush = nil }
    }

    private func sendEverything() async {
        await sessionManager.restoreSession()
        for server in sessionManager.servers { store.claimReports(ofServer: server.id, for: server.userId) }

        // Jellyfin's are shared already, by address, token and user.
        var plexClients: [PlaybackReportLine: any MediaServerClient] = [:]
        var unreachable = Set<String>()
        for line in store.lines where !line.serverID.isEmpty && !unreachable.contains(line.serverID) {
            let key = PlaybackReportLine(serverID: line.serverID, userID: line.userID, itemID: "")
            // The report's own server: a scoped JellyfinClient, or that Plex
            // server's PlexClient (ratingKeys repeat across Plex servers).
            // Another user's waits until the server is signed in as them again.
            // Both asked for each report, with nothing awaited in between: an
            // edit can change the user while one is being sent.
            let result = await send(line) { [sessionManager] in
                guard sessionManager.isSignedIn(as: line.userID, toServer: line.serverID),
                      let client = plexClients[key] ?? sessionManager.makeMediaClient(for: line.serverID) else { return nil }
                if !(client is JellyfinClient) { plexClients[key] = client }
                return client
            }
            // Its other reports would fail alike, each after a time-out. If
            // it was only this title, the others come first the next time.
            if result.isUnreachable || (result.isUnanswered && result.accepted.isEmpty) {
                unreachable.insert(line.serverID)
            }
        }
    }

    /// Sends what is queued for the user `server` is signed in as, once each.
    func sendReports(of server: ServerConfig, using client: any PlaybackReportingClient) async {
        store.claimReports(ofServer: server.id, for: server.userId)
        for line in store.lines where line.serverID == server.id && line.userID == server.userId {
            if await send(line, using: { client }).isUnreachable { return }
        }
    }

    /// Sends the line `report` stands in, with the report as it is now.
    /// - Returns: whether the server accepted it during this.
    @discardableResult
    func deliver(_ report: PendingPlaybackReport, using client: any PlaybackReportingClient) async -> Bool {
        await send(report.line, using: { client }).accepted.contains(report.id)
    }

    // MARK: - One line

    /// Sends what waits of one title, the oldest first. One sender at a time:
    /// another call waits for its turn, then sends what is left.
    @discardableResult
    func send(_ line: PlaybackReportLine, using client: @escaping ClientProvider) async -> LineResult {
        while let sender = senders[line] { _ = await sender.value }
        let sender = Task {
            defer { senders[line] = nil }
            return await sendInOrder(line) { client().map { self.reporting(through: $0, for: line) } }
        }
        senders[line] = sender
        return await sender.value
    }

    /// An older report the server doesn't answer for now holds up the newer
    /// ones, though only for a few tries: it may be this report alone, say a
    /// proxy that gives up on it. One it refuses doesn't, or it would hold up
    /// the title for weeks. The newer ones then stay queued as well, to go
    /// again once it is through.
    private func sendInOrder(_ line: PlaybackReportLine, using client: ClientProvider) async -> LineResult {
        var result = LineResult()
        var tried = Set<Int?>()
        var olderWaits = false
        switch await settleOutdated(in: line, using: client) {
        case .settled(let kept, let unanswered):
            tried = Set(kept)
            olderWaits = !kept.isEmpty
            result.isUnanswered = unanswered
        case .unreachable:
            result.isUnreachable = true
            return result
        }
        // Read afresh each time: a live report may have been added.
        var hasWaited = false
        while let report = store.reports.first(where: { $0.line == line && !tried.contains($0.number) }) {
            // Arriving after this one, it would be the last word.
            if !hasWaited, hasLive(before: report) {
                await waitAtMost(Self.liveLimit) { await self.liveEnds(before: report) }
                hasWaited = true
                continue
            }
            tried.insert(report.number)
            guard live[report.id] == nil, !(olderWaits && report.sentAhead == true) else { continue }
            guard let client = client() else { break }
            store.noteAttempt(of: report)
            let attempt = await attempt(report, olderWaits: olderWaits || hasLive(before: report), client: client)
            if attempt.isAccepted { result.accepted.insert(report.id) }
            switch attempt.outcome {
            case .done: break
            case .refused: olderWaits = true
            case .passedOver:
                olderWaits = true
                result.isUnanswered = true
            case .unreachable:
                result.isUnreachable = true
                return result
            }
        }
        return result
    }

    /// Keeps every sender of these titles waiting until `work` is done.
    func holding(_ lines: ArraySlice<PlaybackReportLine>, for work: () async throws -> Void) async throws {
        guard let line = lines.first else { return try await work() }
        while let sender = senders[line] { _ = await sender.value }
        let (held, end) = AsyncStream.makeStream(of: Never.self)
        senders[line] = Task {
            for await _ in held {}
            return LineResult()
        }
        defer {
            senders[line] = nil
            end.finish()
        }
        try await holding(lines.dropFirst(), for: work)
    }

    /// Waits a moment for the starts and samples of these titles on their way.
    func liveEnds(in lines: [PlaybackReportLine]) async {
        guard live.values.contains(where: { lines.contains($0.line) }) else { return }
        await waitAtMost(Self.liveLimit) { @MainActor in
            while self.live.values.contains(where: { lines.contains($0.line) }) {
                await withCheckedContinuation { self.liveWaiters.append($0) }
            }
        }
    }

    private func hasLive(before report: PendingPlaybackReport) -> Bool {
        live.values.contains { $0.line == report.line && $0.isOlder(than: report) }
    }

    private func liveEnds(before report: PendingPlaybackReport) async {
        while hasLive(before: report) {
            await withCheckedContinuation { liveWaiters.append($0) }
        }
    }

    private func attempt(
        _ report: PendingPlaybackReport, olderWaits: Bool, client: any PlaybackReportingClient
    ) async -> (outcome: ReportOutcome, isAccepted: Bool) {
        var isAccepted = false
        do {
            switch report.kind {
            case .start, .progress:
                try await request(for: report, client: client)
            case .stopped:
                try await deliverStop(report, using: client)
                isAccepted = true
                try await confirmStop(report, using: client)
            case .completion:
                try await deliverCompletion(report, using: client)
            }
            if olderWaits { store.markSentAhead(report) } else { drop(report) }
            return (.done, true)
        } catch {
            return (settleFailed(report, error: error), isAccepted)
        }
    }

    /// `report` needs nothing more.
    func drop(_ report: PendingPlaybackReport) {
        // A completion says the same however often it is queued.
        if report.kind == .completion { store.remove(id: report.id) } else { store.removeUnlessReplaced(report) }
        noteDropped(report)
    }

    /// `report` doesn't count any more. One that replaced it does.
    func forget(_ report: PendingPlaybackReport) {
        store.removeUnlessReplaced(report)
        noteDropped(report)
    }

    private func noteDropped(_ report: PendingPlaybackReport) {
        if report.playID != nil { sessionManager.offlinePositions?.unsentPositionsChanged() }
    }
}
