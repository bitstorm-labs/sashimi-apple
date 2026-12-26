import Foundation

/// Where the downloads on this device were left (iPhone, iPad and Mac). What
/// the server is still to be told is in the report queue.
@MainActor
protocol OfflinePositionKeeping: AnyObject {
    /// Positions an earlier version noted as unsent on the downloads go to
    /// the queue.
    func queueNotedPositions()
    /// `server` is about to be signed in as someone else: its positions leave
    /// the downloads.
    func handOverPositions(of server: ServerConfig)
    /// A server is about to be removed or signed out of; its token still works.
    func willRemoveServer(_ serverID: String)
    /// The server got the position of a download, or never will.
    func unsentPositionsChanged()
    /// The server keeps refusing this position of a download.
    func gaveUp(on report: PendingPlaybackReport)
}

/// Edit Server signs a saved server in as someone else (#1150).
extension SessionManager {
    /// How long an edit waits for the previous user's reports.
    private static let reportLimit: Duration = .seconds(3)

    func isSignedIn(as userID: String?, toServer serverID: String) -> Bool {
        servers.contains { $0.id == serverID && $0.userId == userID }
    }

    /// Sends what is still unsent for `server`'s user, with that user's
    /// `client`. Past the limit it goes on in the background, for as long as
    /// it can.
    func sendUnsentReports(of server: ServerConfig, using client: JellyfinClient?) async {
        guard let client else { return }
        await waitAtMost(Self.reportLimit) { @MainActor in
            self.offlinePositions?.queueNotedPositions()
            await PlaybackReportDelivery.shared.sendReports(of: server, using: client)
        }
    }

    /// `server` was just signed in as this user, perhaps again: what was kept
    /// for them goes out now, before they watch any further.
    func sendReportsKept(for server: ServerConfig) {
        guard let client = makeClient(for: server.id) else { return }
        Task { await PlaybackReportDelivery.shared.sendReports(of: server, using: client) }
    }

    /// What is still unsent stays for `server`'s user until it is signed in as
    /// them again.
    func keepUnsentReports(of server: ServerConfig, nowSignedInAs newUserID: String) {
        guard newUserID != server.userId else { return }
        PlaybackReportDelivery.shared.store.claimReports(ofServer: server.id, for: server.userId)
        offlinePositions?.handOverPositions(of: server)
    }
}

/// Returns once `work` is done, or after `limit`; the work then goes on.
func waitAtMost(_ limit: Duration, for work: @escaping @Sendable () async -> Void) async {
    let (ended, end) = AsyncStream.makeStream(of: Void.self)
    Task {
        await work()
        end.yield()
    }
    let timer = Task {
        try? await Task.sleep(for: limit)
        end.yield()
    }
    for await _ in ended { break }
    timer.cancel()
}
