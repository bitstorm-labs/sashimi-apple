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
        try await wait("it goes out") { ReportServer.reportTokens == ["token-u1"] }
        try await sendEverything()
        XCTAssertEqual(ReportServer.reports, 1, "sent twice")
    }

    /// The new user neither resumes there nor has watched it.
    func testTheNewUserStartsWithoutThePosition() async throws {
        try insertWatched()
        ReportServer.answer(500)
        try await edit(to: "u2")
        try await waitForNoPosition()
        XCTAssertFalse(try isPending())
    }

    /// A position the server already has goes from the download too.
    func testTheNewUserStartsWithoutASentPosition() async throws {
        try insertWatched()
        await manager.syncPendingProgress()
        XCTAssertFalse(try isPending())
        XCTAssertNotNil(manager.offlinePlaybackPosition(for: "ep", serverID: try serverID()))
        try await edit(to: "u2")
        try await waitForNoPosition()
    }

    /// The store refuses to clear a position: it is still not sent as the new
    /// user, and goes once the store works again.
    func testAPositionThatCannotBeClearedIsNotSentAsTheNewUser() async throws {
        let saveForgotten = manager.persistence.saveForgotten
        defer { manager.persistence.saveForgotten = saveForgotten }
        manager.persistence.saveForgotten = { _ in throw CocoaError(.fileWriteUnknown) }
        try insertWatched()
        ReportServer.answer(500)
        try await edit(to: "u2")
        ReportServer.answer(204)
        try await sendEverything()
        XCTAssertEqual(ReportServer.reportTokens, [])
        XCTAssertTrue(try isPending())
        // Another edit must not take it for the second user's.
        try await edit(to: "u3")
        let id = try serverID()
        XCTAssertEqual(PlaybackReportStore.shared.reports.filter { $0.serverID == id }.map(\.userID), ["u1"])

        manager.persistence.saveForgotten = saveForgotten
        try await sendEverything()
        XCTAssertEqual(ReportServer.reportTokens, [])
        XCTAssertFalse(try isPending())
    }

    /// The old user's position can't be cleared, and the new user plays the
    /// download to its end too: that is theirs, though it is the same position.
    func testTheNewUsersOwnEndIsNotTakenForTheOldOnes() async throws {
        let saveForgotten = manager.persistence.saveForgotten
        defer { manager.persistence.saveForgotten = saveForgotten }
        manager.persistence.saveForgotten = { _ in throw CocoaError(.fileWriteUnknown) }
        try insertWatched()
        ReportServer.answer(500)
        try await edit(to: "u2")
        manager.persistence.saveForgotten = saveForgotten

        ReportServer.answer(204)
        manager.savePlaybackPosition(itemId: "ep", serverID: try serverID(), userID: "u2", positionTicks: 1_000)
        try await sendEverything()
        XCTAssertEqual(ReportServer.reportTokens, ["token-u2"])
        XCTAssertNotNil(manager.offlinePlaybackPosition(for: "ep", serverID: try serverID()))
    }

    /// Delete after watching, from a player opened before the edit: the play
    /// waits for its user, the download goes.
    func testAWatchedDownloadIsReportedForThePlayersUser() async throws {
        let key = DownloadWatchPolicy.deleteAfterWatchingKey
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        UserDefaults.standard.set(true, forKey: key)
        try insertWatched()
        await manager.syncPendingProgress()
        ReportServer.answer(204)
        try await edit(to: "u2")

        await manager.handleOfflinePlaybackFinished(itemId: "ep", serverID: try serverID(), userID: "u1")
        try await sendEverything()
        let id = try serverID()
        XCTAssertEqual(PlaybackReportStore.shared.reports.filter { $0.serverID == id }.map(\.userID), ["u1"])
        XCTAssertEqual(ReportServer.reports, 0)
        XCTAssertTrue(try items().isEmpty)
    }

    /// Signed in as whoever watched it, the play goes out with the delete, not
    /// when the app next opens or the network returns (#1070).
    func testAWatchedDownloadIsReportedRightAway() async throws {
        let key = DownloadWatchPolicy.deleteAfterWatchingKey
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        UserDefaults.standard.set(true, forKey: key)
        try insertWatched()
        await manager.syncPendingProgress()
        ReportServer.answer(204)

        await manager.handleOfflinePlaybackFinished(itemId: "ep", serverID: try serverID(), userID: "u1")

        XCTAssertTrue(try items().isEmpty)
        try await wait("the play goes out") { ReportServer.reportTokens == ["token"] }
        let id = try serverID()
        try await wait("and is done with") { !PlaybackReportStore.shared.reports.contains { $0.serverID == id } }
        try await sendEverything()
        XCTAssertEqual(ReportServer.reports, 1, "sent twice")
    }

    /// The watched marks kept for the Downloads screen, and an answer about
    /// them still on its way.
    func testTheOldUsersWatchedMarksGo() async throws {
        try insertWatched()
        await manager.syncPendingProgress()
        let store = DownloadWatchStateStore.shared
        let record = try XCTUnwrap(items().first)
        let refs = [DownloadWatchStateStore.ItemRef(recordID: record.recordID, itemID: "ep", serverID: try serverID())]
        ReportServer.markWatched(by: "token")
        await store.refresh(refs)
        XCTAssertEqual(store.serverStates[record.recordID]?.played, true)

        ReportServer.answer(204)
        ReportServer.holdEpisodes()
        let refresh = Task { await store.refresh(refs) }
        try await wait("the marks are asked for") { ReportServer.episodeTokens == ["token"] }
        try await edit(to: "u2")
        XCTAssertNil(store.serverStates[record.recordID])
        ReportServer.releaseEpisodes()
        await refresh.value
        XCTAssertNil(store.serverStates[record.recordID], "the old user's answer was saved")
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

    /// The user changes while Keep Next waits for the episodes: what the old
    /// one has watched decides nothing for the new one, and Keep Next starts
    /// over by itself.
    func testKeepNextStartsOverWhenTheUserChanges() async throws {
        try insertWatched()
        await manager.syncPendingProgress()
        ReportServer.answer(204)
        KeepNextEpisodesService.shared.start()
        KeepNextEpisodesStore.shared.set(count: 1, serverID: try serverID(), seriesId: "show")
        ReportServer.markWatched(by: "token")
        ReportServer.holdEpisodes()
        KeepNextEpisodesService.shared.scheduleSync(after: .zero)
        try await wait("Keep Next asks as the old user") { ReportServer.episodeTokens == ["token"] }

        try await edit(to: "u2")
        ReportServer.releaseEpisodes()
        try await wait("Keep Next asks as the new user") { ReportServer.episodeTokens.last == "token-u2" }
        XCTAssertEqual(try items().count, 1, "deleted by what the old user has watched")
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
        try await wait("it goes out") { ReportServer.reportTokens == ["token-u1"] }
    }

    // MARK: - Helpers

    private func waitForNoPosition() async throws {
        try await wait("the position is gone") {
            self.manager.offlinePlaybackPosition(for: "ep", serverID: self.sessions.activeServerId) == nil
        }
    }

    private func edit(to user: String) async throws {
        let server = try XCTUnwrap(sessions.servers.first)
        try await sessions.updateServer(
            id: server.id, nameOverride: nil, serverURL: server.url, username: user, password: "pw"
        ) { _, _, _ in
            ServerEditAuthentication(accessToken: "token-\(user)", deviceId: "edit-id", username: user, userId: user, serverName: "Stub")
        }
    }

    /// As when the app opens or the network returns.
    private func sendEverything() async throws {
        await PlaybackReportDelivery.shared.flush()
        await manager.syncPendingProgress()
    }
}
