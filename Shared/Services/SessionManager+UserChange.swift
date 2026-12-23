import Foundation

/// Watched positions this device keeps for finished downloads, outside the
/// report queue (iPhone, iPad and Mac).
@MainActor
protocol OfflinePositionKeeping: AnyObject {
    /// Sends the ones still to be sent, each as the user its server is signed in as.
    func syncPendingProgress() async
    /// `server` is about to be signed in as someone else: its positions leave
    /// the downloads, and the unsent ones go to the report queue for its user.
    func handOverPositions(of server: ServerConfig)
    /// A newer play of `itemID` by the current user is saved or sent: an
    /// unsent position from before it is not to be sent any more.
    func dropPosition(itemID: String, serverID: String)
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
            async let queued: Void = PlaybackReportDelivery.shared.sendReports(of: server, using: client)
            async let positions: Void? = self.offlinePositions?.syncPendingProgress()
            _ = await (queued, positions)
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
