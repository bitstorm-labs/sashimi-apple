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
        let store = PlaybackReportStore.shared
        let id = try serverID()
        let report = try XCTUnwrap(store.reports.first { $0.serverID == id })
        store.update(id: report.id) {
            $0.refusals = 2
            $0.lastRefusal = Date().addingTimeInterval(-86_400)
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

    /// Watched offline to the end, then marked by hand before the server heard
    /// of it, also when an earlier version of the app left it (#1181).
    func testAMarkByHandWinsOverADownloadsUnsentPosition() async throws {
        try insertDownload(noted: true)
        try await markUnwatched()
        XCTAssertFalse(try isPending())

        ReportServer.answer(500)
        try play("second", to: 1_000)
        await manager.syncPendingProgress()
        XCTAssertTrue(try isPending())
        ReportServer.answer(204)
        try await markUnwatched()
        await PlaybackReportDelivery.shared.flush()
        await manager.syncPendingProgress()
        XCTAssertFalse(ReportServer.isPlayed)
        XCTAssertEqual(ReportServer.reports, 0)
        XCTAssertFalse(try isPending())
    }

    private func markUnwatched() async throws {
        try await PlaybackReportDelivery.shared.mark(
            "ep", played: false, hasEpisodes: false, on: nil, through: sessions.currentClient)
    }

    // MARK: - The order they were watched in (#1152)

    /// Offline: to the end, then from the start again. Both have to arrive.
    func testTwoPlaysOfOneDownloadBothCount() async throws {
        try insertDownload()
        try play("first", to: 950)
        try play("second", to: 100)
        await manager.syncPendingProgress()
        XCTAssertTrue(ReportServer.isPlayed)
        XCTAssertEqual(ReportServer.position, 100)
        XCTAssertFalse(try isPending())
    }

    /// Until then it is shown as watched here too, and Keep Next counts it.
    func testADownloadOpenedAgainStaysWatched() async throws {
        try insertDownload()
        try play("first", to: 950)
        try play("second", to: 100)
        manager.persistence.flush()
        XCTAssertTrue(try stored(manager.isWatchedUnsent))
        let entry = try stored { OfflineEntry($0) }
        XCTAssertTrue(entry.isPlayed)
        XCTAssertTrue(entry.isInProgress, "and still goes on from there")

        await manager.syncPendingProgress()
        XCTAssertTrue(ReportServer.isPlayed)
        XCTAssertFalse(try stored(manager.isWatchedUnsent), "the server says so from now on")
    }

    func testADownloadLeftInTheMiddleIsNotWatched() async throws {
        try insertDownload()
        try play("first", to: 400)
        XCTAssertFalse(try stored(manager.isWatchedUnsent))
    }

    /// Its end is its runtime then: it counts as watched, and starts over.
    func testAFinishedDownloadWithoutARuntimeIsWatched() async throws {
        try insertDownload()
        let item = try XCTUnwrap(items().first)
        item.runTimeTicks = nil
        try item.modelContext?.save()
        manager.savePlaybackPosition(
            itemId: "ep", serverID: try serverID(), playID: "first", positionTicks: 600, finished: true)
        await manager.syncPendingProgress()
        let entry = try stored { OfflineEntry($0) }
        XCTAssertTrue(entry.isPlayed)
        XCTAssertEqual(entry.item.userData?.playbackPositionTicks, 0)
    }

    /// The other way round: a stream's stop still waits as the download plays.
    func testAStreamBeforeTheDownloadIsSentFirst() async throws {
        try insertDownload()
        PlaybackReportDelivery.shared.enqueue(PendingPlaybackReport(
            serverID: try serverID(), userID: "u1", itemID: "ep", playSessionID: "s", kind: .stopped, positionTicks: 950))
        try play("first", to: 100)
        await manager.syncPendingProgress()
        XCTAssertTrue(ReportServer.isPlayed)
        XCTAssertEqual(ReportServer.position, 100)
    }

    /// Finished, then streamed on another day. The file may run shorter than
    /// the title: its end is the end all the same.
    func testAFinishedDownloadIsWatchedWhateverItsLength() async throws {
        try insertDownload()
        manager.savePlaybackPosition(
            itemId: "ep", serverID: try serverID(), playID: "first", positionTicks: 600, finished: true)
        PlaybackReportDelivery.shared.enqueue(PendingPlaybackReport(
            serverID: try serverID(), userID: "u1", itemID: "ep", playSessionID: "s", kind: .stopped, positionTicks: 200))
        await manager.syncPendingProgress()
        XCTAssertTrue(ReportServer.isPlayed)
        XCTAssertEqual(ReportServer.position, 200)
    }

    /// The close button saves, then the player's end does.
    func testOnePlaySavedTwiceIsOneReport() async throws {
        try insertDownload()
        try play("first", to: 400)
        try play("first", to: 410)
        await manager.syncPendingProgress()
        XCTAssertEqual(ReportServer.reports, 1)
        XCTAssertEqual(ReportServer.position, 410)
    }

    /// Without waiting for the app to be opened again.
    func testThePositionGoesOutAsThePlayerCloses() async throws {
        try insertDownload()
        try play("first", to: 400)
        await manager.handleOfflinePlaybackFinished(
            itemId: "ep", serverID: try serverID(), userID: "u1",
            stopped: StoppedDownload(itemID: "ep", playID: "first", positionTicks: 400))
        try await wait("the server knows") { ReportServer.position == 400 }
        XCTAssertEqual(try items().count, 1)
    }

    // MARK: - From an earlier version

    /// It noted what is unsent on the download itself.
    func testANotedPositionIsSentOnce() async throws {
        try insertDownload(noted: true)
        XCTAssertTrue(try isPending())
        await manager.syncPendingProgress()
        await manager.syncPendingProgress()
        XCTAssertEqual(ReportServer.reports, 1)
        XCTAssertTrue(ReportServer.isPlayed)
        XCTAssertFalse(try isPending())
    }

    func testANotedPositionComesBeforeTheNextPlay() async throws {
        try insertDownload(noted: true)
        try play("first", to: 100)
        await manager.syncPendingProgress()
        XCTAssertTrue(ReportServer.isPlayed)
        XCTAssertEqual(ReportServer.position, 100)
    }

    /// Killed after it was queued, before the note was cleared.
    func testANotedPositionQueuedTwiceIsOneReport() async throws {
        try insertDownload(noted: true)
        manager.queueNotedPositions()
        XCTAssertTrue(manager.persistence.notedPositions().isEmpty)
        try noteAgain()
        XCTAssertEqual(manager.persistence.notedPositions().count, 1)
        manager.queueNotedPositions()
        let id = try serverID()
        XCTAssertEqual(PlaybackReportStore.shared.reports.filter { $0.serverID == id }.count, 1)
        await manager.syncPendingProgress()
        XCTAssertEqual(ReportServer.reports, 1)
    }

    /// The server is signed in as someone else before anything was sent.
    func testANotedPositionIsItsUsers() async throws {
        try insertDownload(noted: true)
        let server = try XCTUnwrap(sessions.servers.first)
        manager.handOverPositions(of: server)
        let id = server.id
        XCTAssertEqual(PlaybackReportStore.shared.reports.filter { $0.serverID == id }.map(\.userID), ["u1"])
    }
}
