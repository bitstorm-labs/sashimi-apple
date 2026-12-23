import XCTest
@testable import SashimiMobile

/// #1150: a download's position stays with who watched it when Edit Server
/// signs the server in as someone else.
final class OfflinePositionUserTests: ProgressReportTestCase {
    override func tearDown() async throws {
        PlaybackReportStore.shared.removeReports(forServer: try serverID())
        try await super.tearDown()
    }

    func testThePositionIsSentAsItsUserBeforeTheEdit() async throws {
        try insertWatched()
        try await edit(to: "u2")
        XCTAssertEqual(ReportServer.reportTokens, ["token"])
        try await sendEverything()
        XCTAssertEqual(ReportServer.reports, 1)
    }

    func testAnUnsentPositionWaitsForItsUser() async throws {
        try insertWatched()
        ReportServer.answer(500)
        try await edit(to: "u2")

        ReportServer.answer(204)
        try await sendEverything()
        XCTAssertEqual(ReportServer.reportTokens, [], "sent as the new user")

        try await edit(to: "u1")
        try await sendEverything()
        XCTAssertEqual(ReportServer.reportTokens, ["token-u1"])
        try await sendEverything()
        XCTAssertEqual(ReportServer.reports, 1, "sent twice")
    }

    /// The new user neither resumes there nor has watched it.
    func testTheNewUserStartsWithoutThePosition() async throws {
        try insertWatched()
        ReportServer.answer(500)
        try await edit(to: "u2")
        try await wait("the position is gone") {
            self.manager.offlinePlaybackPosition(for: "ep", serverID: self.sessions.activeServerId) == nil
        }
        XCTAssertFalse(try isPending())
    }

    /// The other user's position can't be sent. That must not hold up Keep
    /// Next: the episode stays for the new user, and goes once they have
    /// watched it.
    func testKeepNextGoesByTheNewUser() async throws {
        try insertWatched()
        KeepNextEpisodesStore.shared.set(count: 1, serverID: try serverID(), seriesId: "show")
        ReportServer.answer(500)
        try await edit(to: "u2")
        ReportServer.answer(204)

        KeepNextEpisodesService.shared.scheduleSync(after: .zero)
        try await wait("Keep Next has asked for the episodes") { ReportServer.episodeRequestCount > 0 }
        XCTAssertEqual(ReportServer.reportTokens, [], "sent as the new user")
        XCTAssertEqual(try items().count, 1)

        manager.savePlaybackPosition(itemId: "ep", serverID: try serverID(), positionTicks: 1_000)
        KeepNextEpisodesService.shared.scheduleSync(after: .zero)
        try await wait("the watched episode goes") { (try? self.items().isEmpty) == true }
        XCTAssertEqual(ReportServer.reportTokens, ["token-u2"])
    }

    /// Nothing answers: the edit goes on, and what is under way is still the
    /// old user's.
    func testASilentServerDoesNotHoldUpTheEdit() async throws {
        try insertWatched()
        ReportServer.hold()
        try await edit(to: "u2")
        XCTAssertEqual(sessions.activeServer?.userId, "u2")

        ReportServer.release()
        await manager.syncPendingProgress()
        XCTAssertEqual(ReportServer.reportTokens, ["token"])
        let id = try serverID()
        XCTAssertFalse(PlaybackReportStore.shared.reports.contains { $0.serverID == id }, "it would be sent again")
    }

    /// Picture in Picture may outlive the edit.
    func testAPlayerOpenedBeforeTheEditSavesForItsUser() async throws {
        try insertWatched()
        await manager.syncPendingProgress()
        ReportServer.answer(204)
        try await edit(to: "u2")

        manager.savePlaybackPosition(itemId: "ep", serverID: try serverID(), userID: "u1", positionTicks: 500)
        try await sendEverything()
        XCTAssertEqual(ReportServer.reports, 0)
        XCTAssertFalse(try isPending())

        try await edit(to: "u1")
        try await sendEverything()
        XCTAssertEqual(ReportServer.reportTokens, ["token-u1"])
    }

    // MARK: - Helpers

    private func edit(to user: String) async throws {
        let server = try XCTUnwrap(sessions.servers.first)
        try await sessions.updateServer(
            id: server.id, nameOverride: nil, serverURL: server.url, username: user, password: "pw"
        ) { _, _, _ in
            ServerEditAuthentication(accessToken: "token-\(user)", username: user, userId: user, serverName: "Stub")
        }
    }

    /// As when the app opens or the network returns.
    private func sendEverything() async throws {
        await PlaybackReportDelivery.shared.flush()
        await manager.syncPendingProgress()
    }
}
