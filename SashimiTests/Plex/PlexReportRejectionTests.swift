import XCTest
@testable import Sashimi

/// Answers every stopped report with `stoppedError`; records the rest.
private actor RejectingClient: PlaybackReportingClient {
    let stoppedError: Error
    private(set) var calls: [String] = []
    init(stoppedError: Error) { self.stoppedError = stoppedError }
    func reportPlaybackStart(itemId: String, positionTicks: Int64, playSessionId: String?, playMethod: String) async throws {
        calls.append("start")
    }
    func reportPlaybackProgress(itemId: String, positionTicks: Int64, isPaused: Bool, playSessionId: String?) async throws {
        calls.append("progress")
    }
    func reportPlaybackStopped(itemId: String, positionTicks: Int64, playSessionId: String?) async throws {
        calls.append("stopped")
        throw stoppedError
    }
    func markPlayed(itemId: String) async throws { calls.append("markPlayed") }
    /// Past Plex's watched threshold: the stopped report would have counted it.
    func completionNeedsMarkPlayed(itemId: String, positionTicks: Int64) async throws -> Bool { false }
}

/// Task 20d: a report Plex refuses for good (400 "Time value greater than
/// duration") sat in the retry queue and was resent with the same answer
/// forever. A 4xx other than 401, 408 and 429 is dropped and logged.
@MainActor
final class PlexReportRejectionTests: XCTestCase {
    private let suite = "PlexReportRejectionTests-\(UUID().uuidString)"

    override func tearDown() {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func store() throws -> PlaybackReportStore {
        PlaybackReportStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    }

    private func report(_ kind: PlaybackReportKind) -> PendingPlaybackReport {
        PendingPlaybackReport(serverID: "server-1", itemID: "47673", playSessionID: "s", kind: kind, positionTicks: 1)
    }

    func testRefusedStoppedReportIsNotQueued() async throws {
        let store = try store()
        let delivered = await PlaybackReportDelivery(store: store).sendStopped(
            report(.stopped), client: RejectingClient(stoppedError: PlexError.httpStatus(400))
        )
        XCTAssertFalse(delivered)
        XCTAssertTrue(store.reports.isEmpty, "a 400 never succeeds on retry")
    }

    /// The completion's stopped timeline was refused, so Plex counted
    /// nothing: the play is marked with a scrobble even past 90%, and
    /// nothing is left to retry.
    func testRefusedCompletionStopStillMarksThePlay() async throws {
        let store = try store()
        let client = RejectingClient(stoppedError: PlexError.httpStatus(400))
        await PlaybackReportDelivery(store: store).sendCompletion(report(.completion), client: client)
        let calls = await client.calls
        XCTAssertEqual(calls, ["stopped", "markPlayed"])
        XCTAssertTrue(store.reports.isEmpty)
    }

    func testRetryableFailuresStayQueued() async throws {
        for error in [PlexError.httpStatus(503), .httpStatus(408), .httpStatus(429), .unauthorized, .network] {
            let store = try store()
            store.removeReports(forServer: "server-1")
            _ = await PlaybackReportDelivery(store: store).sendStopped(report(.stopped), client: RejectingClient(stoppedError: error))
            XCTAssertEqual(store.reports.count, 1, "\(error) is retried")
        }
    }
}
