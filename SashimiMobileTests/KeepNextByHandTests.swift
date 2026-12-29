import XCTest
@testable import SashimiMobile

/// #1243: on a Jellyfin server too, Keep Next deletes what it queued itself
/// and leaves what the user downloaded.
final class KeepNextByHandTests: ProgressReportTestCase {
    // MARK: - Stays

    func testAnEpisodeDownloadedByHandStays() async throws {
        manager.enqueueDownload(item: try episode(), quality: .low, serverID: try serverID())
        try await syncOnceWatched()
        XCTAssertEqual(try downloads(), ["ep"])
    }

    func testAnEpisodeOfASeasonDownloadedByHandStays() async throws {
        manager.downloadSeason(episodes: [try episode()], quality: .low, serverID: try serverID())
        try await syncOnceWatched()
        XCTAssertEqual(try downloads(), ["ep"])
    }

    func testAnEpisodeDownloadedByHandStaysAfterARetry() async throws {
        manager.enqueueDownload(item: try episode(), quality: .low, serverID: try serverID())
        await manager.retryDownload(itemId: "ep", serverID: try serverID(), userInitiated: false)
        await manager.retryDownload(itemId: "ep", serverID: try serverID())
        try await syncOnceWatched()
        XCTAssertEqual(try downloads(), ["ep"])
    }

    func testOneKeepNextQueuedStaysOnceTheUserDownloadsItToo() async throws {
        try await letKeepNextQueueIt()
        manager.enqueueDownload(item: try episode(), quality: .low, serverID: try serverID())
        try await syncOnceWatched()
        XCTAssertEqual(try downloads(), ["ep"])
    }

    /// The menu only queues what isn't here yet, but the user asked for all of it.
    func testOneKeepNextQueuedStaysOnceTheUserDownloadsTheSeason() async throws {
        try await letKeepNextQueueIt()
        let flow = BulkDownloadFlow(serverID: try serverID())
        let (here, other) = (try episode(), try episode("ep2"))
        flow.begin(title: "Season", unwatchedOnly: false) { [here, other] } choose: { ($0, [other]) }
        try await wait("the quality is asked for") { flow.showingQuality }
        flow.enqueue(.low)
        try await syncOnceWatched()
        XCTAssertEqual(try downloads(), ["ep", "ep2"])
    }

    func testOneKeepNextQueuedStaysWhenTheWholeSeasonIsHereAlready() async throws {
        try await letKeepNextQueueIt()
        let flow = BulkDownloadFlow(serverID: try serverID())
        let here = try episode()
        flow.begin(title: "Season", unwatchedOnly: false) { [here] } choose: { ($0, []) }
        try await wait("the user is told") { flow.notice != nil }
        try await syncOnceWatched()
        XCTAssertEqual(try downloads(), ["ep"])
    }

    // MARK: - Goes

    func testOneKeepNextQueuedGoes() async throws {
        try await letKeepNextQueueIt()
        ReportServer.markWatched(by: "token")
        sync()
        try await wait("the watched episode goes") { (try? self.downloads()) == [] }
    }

    /// Asked for in the menu but not confirmed.
    func testOneKeepNextQueuedGoesWhenTheUserCancels() async throws {
        try await letKeepNextQueueIt()
        let flow = BulkDownloadFlow(serverID: try serverID())
        let (here, other) = (try episode(), try episode("ep2"))
        flow.begin(title: "Season", unwatchedOnly: false) { [here, other] } choose: { ($0, [other]) }
        try await wait("the quality is asked for") { flow.showingQuality }
        flow.cancel()
        ReportServer.markWatched(by: "token")
        sync()
        try await wait("the watched episode goes") { (try? self.downloads()) == [] }
    }

    /// Nothing of an earlier download by hand is left once it is deleted.
    func testOneKeepNextQueuedAfterTheUsersOwnWasDeletedGoes() async throws {
        manager.enqueueDownload(item: try episode(), quality: .low, serverID: try serverID())
        await manager.deleteDownload(itemId: "ep", serverID: try serverID(), userInitiated: false)
        try await testOneKeepNextQueuedGoes()
    }

    /// From before it was noted who queued what: as it always was.
    func testAnEpisodeFromBeforeThisWasNotedGoes() async throws {
        try insertDownload()
        KeepNextEpisodesStore.shared.set(count: 1, serverID: try serverID(), seriesId: "show")
        ReportServer.markWatched(by: "token")
        sync()
        try await wait("the watched episode goes") { (try? self.downloads()) == [] }
    }

    // MARK: - Helpers

    private func downloads() throws -> Set<String> { Set(try items().map(\.itemId)) }

    private func sync() { KeepNextEpisodesService.shared.scheduleSync(after: .zero) }

    private func letKeepNextQueueIt() async throws {
        KeepNextEpisodesStore.shared.set(count: 1, quality: .low, serverID: try serverID(), seriesId: "show")
        sync()
        try await wait("Keep Next queues it") { (try? self.downloads()) == ["ep"] }
    }

    /// The episode is watched, on the server, after it was downloaded.
    private func syncOnceWatched() async throws {
        KeepNextEpisodesStore.shared.set(count: 1, quality: .low, serverID: try serverID(), seriesId: "show")
        ReportServer.markWatched(by: "token")
        let asked = ReportServer.episodeTokens.count
        sync()
        try await wait("a sync") { ReportServer.episodeTokens.count > asked }
        try await Task.sleep(for: .seconds(1))
    }

    private func episode(_ id: String = "ep") throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data(
            #"{"Id":"\#(id)","Name":"\#(id)","Type":"Episode","SeriesId":"show","ParentIndexNumber":1}"#.utf8))
    }
}
