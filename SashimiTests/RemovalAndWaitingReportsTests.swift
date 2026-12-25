import XCTest
@testable import Sashimi

/// #1188: what is removed from Continue Watching stays away, whatever of it
/// still waits to be sent. The film is 1000 ticks long.
final class RemovalAndWaitingReportsTests: ReportOrderTestCase {
    private let library = FakeMediaServerClient(kind: .jellyfin)

    override func setUp() async throws {
        try await super.setUp()
        await library.configure { [server] in
            $0.positionSet = { try await server.setPlaybackPosition(itemId: "film", ticks: $0) }
        }
    }

    private func home() -> HomeViewModel {
        HomeViewModel(client: library, hideStore: ContinueWatchingHideStore(defaults: defaults), reportDelivery: delivery)
    }

    private func film(at ticks: Int64, played: String = "2026-01-01T00:00:00Z") throws -> BaseItemDto {
        let json = #"{"Id":"film","Name":"Film","Type":"Movie","RunTimeTicks":1000,"UserData":{"LastPlayedDate":"\#(played)","PlaybackPositionTicks":\#(ticks),"PlayCount":0,"IsFavorite":false,"Played":false}}"#
        return try JSONDecoder().decode(BaseItemDto.self, from: Data(json.utf8))
    }

    func testAWaitingPositionDoesNotBringItBack() async throws {
        await server.set(position: 300, isPlayed: false, lastPlayed: Date())
        store.enqueue(report(400, session: "a"))
        await home().removeFromContinueWatching(try film(at: 300))
        XCTAssertEqual(store.reports, [])
        try await sendAll()
        await assertServer(at: 0, played: false)
    }

    /// The server has no position yet, so the card shows none.
    func testNorDoesTheFirstPosition() async throws {
        store.enqueue(report(400, session: "a"))
        await home().removeFromContinueWatching(try film(at: 0))
        try await sendAll()
        await assertServer(at: 0, played: false)
    }

    func testItComesAfterAReportOnItsWay() async throws {
        await server.hold()
        let stop = Task { await delivery.sendStopped(report(400, session: "a", user: "u"), client: server) }
        try await waitFor("the stop is on its way") { await !server.tried.isEmpty }
        let home = home()
        let film = try film(at: 300)
        let removal = Task { await home.removeFromContinueWatching(film) }
        // Long enough for a removal that doesn't wait to get there first.
        try await Task.sleep(for: .milliseconds(100))
        await server.release()
        _ = await stop.value
        _ = await removal.value
        await assertServer(at: 0, played: false)
    }

    /// Removing a title leaves the watched mark alone.
    func testThatItWasWatchedStillCounts() async throws {
        for end in [report(1_000, .completion, session: "b"), report(950, session: "b")] {
            await server.set(position: 300, isPlayed: false, lastPlayed: Date())
            store.enqueue(report(400, session: "a"))
            store.enqueue(end)
            store.enqueue(report(200, session: "c"))
            await home().removeFromContinueWatching(try film(at: 300))
            XCTAssertEqual(store.reports.map(\.positionTicks), [end.positionTicks])
            try await sendAll()
            await assertServer(at: 0, played: true)
        }
    }

    /// Marked watched for an old play, but the server's own position could
    /// not be put back then. After the removal it must not be.
    func testAPositionStillToBePutBackIsNot() async throws {
        await server.set(position: 500, isPlayed: false, lastPlayed: Date())
        await server.failRestoring(.status(500))
        store.enqueue(report(1_000, .completion, session: "a", minutesAgo: 60))
        try await sendAll()
        XCTAssertEqual(store.reports.map(\.positionToRestore), [500])

        await server.failRestoring(nil)
        await home().removeFromContinueWatching(try film(at: 500))
        try await sendAll()
        await assertServer(at: 0, played: true)
        XCTAssertEqual(store.reports, [])
    }

    func testARemovalTheServerRefusesChangesNothing() async throws {
        store.enqueue(report(400, session: "a"))
        await server.failRestoring(.status(500))
        let home = home()
        let receipt = await home.removeFromContinueWatching(try film(at: 300))
        XCTAssertNil(receipt)
        XCTAssertEqual(home.removalNotice, .failed(try film(at: 300)))
        XCTAssertEqual(store.reports.map(\.positionTicks), [400])
        try await sendAll()
        await assertServer(at: 400, played: false)
    }

    /// The last position watched to, which the server hadn't heard of.
    func testUndoBringsBackThePositionThatWaited() async throws {
        store.enqueue(report(350, session: "a"))
        store.enqueue(report(400, session: "b"))
        let home = home()
        let removed = await home.removeFromContinueWatching(try film(at: 300))
        await home.undoRemoval(try XCTUnwrap(removed))
        try await sendAll()
        await assertServer(at: 400, played: false)
    }

    func testUndoBringsBackALaterPositionFromAnotherDevice() async throws {
        store.enqueue(report(400, session: "a", minutesAgo: 60))
        let home = home()
        let removed = await home.removeFromContinueWatching(try film(at: 300, played: ISO8601DateFormatter().string(from: Date())))
        await home.undoRemoval(try XCTUnwrap(removed))
        try await sendAll()
        await assertServer(at: 300, played: false)
    }

    func testAPlayAfterTheRemovalCounts() async throws {
        await home().removeFromContinueWatching(try film(at: 300))
        await delivery.sendStopped(report(500, session: "b"), client: server)
        await assertServer(at: 500, played: false)
    }
}
