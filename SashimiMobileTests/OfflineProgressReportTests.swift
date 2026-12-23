import XCTest
@testable import SashimiMobile

/// #1148: a position the server never takes is given up, any other one kept.
final class OfflineProgressReportTests: ProgressReportTestCase {
    /// A server that never answers must not hold up everything else.
    func testWaitingForTheReportsHasALimit() async throws {
        try insertWatched()
        ReportServer.hold()

        await manager.syncPendingProgress(waitingAtMost: .milliseconds(100))
        XCTAssertTrue(try isPending())

        try await wait("the report is on its way") { ReportServer.reports == 1 }
        ReportServer.release()
        await manager.syncPendingProgress()
        XCTAssertFalse(try isPending())
        XCTAssertEqual(ReportServer.reports, 1, "sent twice")
    }

    /// A proxy may answer 404 while the server restarts.
    func testATitleTheServerDoesNotHaveIsGivenUpOnTheThirdDay() async throws {
        try insertWatched()
        ReportServer.answer(404)
        for _ in 0..<4 { await manager.syncPendingProgress() }
        XCTAssertTrue(try isPending())

        // As if the first refusals had been on the days before.
        let key = DownloadRecordKey.make(itemId: "ep", serverID: try serverID())
        OfflineProgressRefusals.forget(recordID: key)
        for daysAgo in [2.0, 1.0] {
            XCTAssertFalse(OfflineProgressRefusals.isFinal(
                JellyfinError.httpError(statusCode: 404), recordID: key, positionTicks: 1_000,
                now: Date().addingTimeInterval(-daysAgo * OfflineProgressRefusals.interval)))
        }
        await manager.syncPendingProgress()
        XCTAssertFalse(try isPending())
    }

    func testAServerErrorKeepsThePosition() async throws {
        try insertWatched()
        ReportServer.answer(500)
        for _ in 0..<4 { await manager.syncPendingProgress() }
        XCTAssertTrue(try isPending())
        XCTAssertEqual(ReportServer.reports, 4)
    }

    func testAPositionForARemovedServerIsDropped() async throws {
        try insertWatched()
        await sessions.removeServer(id: try serverID())
        await manager.syncPendingProgress()
        XCTAssertFalse(try isPending())
        XCTAssertEqual(ReportServer.reports, 0)
        XCTAssertEqual(try items().count, 1, "the finished download stays")
    }

    /// Three refusals, at least a day apart: the account may only be shut out
    /// for now.
    func testARefusedPositionIsGivenUpAfterThreeDays() {
        let id = "refusal-test"
        let start = Date(timeIntervalSince1970: 1_000_000)
        defer { OfflineProgressRefusals.forget(recordID: id) }
        func isFinal(_ status: Int, hours: Double, ticks: Int64 = 1) -> Bool {
            OfflineProgressRefusals.isFinal(
                JellyfinError.httpError(statusCode: status), recordID: id, positionTicks: ticks,
                now: start.addingTimeInterval(hours * 3_600))
        }
        XCTAssertFalse(isFinal(403, hours: 0))
        for hours in [1.0, 8, 23] { XCTAssertFalse(isFinal(403, hours: hours), "the same day") }
        XCTAssertFalse(isFinal(404, hours: 24))
        XCTAssertTrue(isFinal(403, hours: 48))
        XCTAssertFalse(isFinal(403, hours: 72, ticks: 2), "another position starts over")

        for status in [401, 408, 429, 500, 503] { XCTAssertFalse(isFinal(status, hours: 200), "\(status)") }
        XCTAssertFalse(OfflineProgressRefusals.isFinal(
            JellyfinError.networkError(URLError(.timedOut)), recordID: id, positionTicks: 1))
        XCTAssertFalse(OfflineProgressRefusals.isFinal(JellyfinError.sessionExpired, recordID: id, positionTicks: 1))
    }
}
