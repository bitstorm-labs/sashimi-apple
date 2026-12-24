import XCTest
@testable import Sashimi

/// Keeps one title the way Jellyfin does: the last position it was told, and
/// the watched mark. The title is 1000 ticks long.
actor TitleServer: PlaybackReportingClient, PlayedStateMarking {
    enum Failure { case offline, status(Int) }

    private(set) var position: Int64 = 0
    private(set) var isPlayed = false
    private(set) var lastPlayed: Date?
    /// Every stop and sample that arrived, refused ones too.
    private(set) var tried: [Int64] = []
    private(set) var reads = 0
    private(set) var plays = 0
    private var failures: [Int64: Failure] = [:]
    private var readFailure: Failure?
    private var restoreFailure: Failure?
    private var markFailure: Failure?
    private var held: [CheckedContinuation<Void, Never>]?

    /// Reports of this position fail from now on, or no longer.
    func fail(at position: Int64, _ failure: Failure?) { failures[position] = failure }
    func failReads(_ failure: Failure?) { readFailure = failure }
    func failRestoring(_ failure: Failure?) { restoreFailure = failure }
    func failMarks(_ failure: Failure?) { markFailure = failure }
    func hold() { held = [] }
    func release() {
        held?.forEach { $0.resume() }
        held = nil
    }
    /// As if watched on another device.
    func set(position: Int64, isPlayed: Bool, lastPlayed: Date) {
        (self.position, self.isPlayed, self.lastPlayed) = (position, isPlayed, lastPlayed)
    }

    private func check(_ failure: Failure?) throws {
        switch failure {
        case .offline: throw JellyfinError.networkError(URLError(.notConnectedToInternet))
        case .status(let code): throw JellyfinError.httpError(statusCode: code)
        case nil: break
        }
    }

    private func watched(to ticks: Int64) async throws {
        tried.append(ticks)
        if held != nil { await withCheckedContinuation { held?.append($0) } }
        try check(failures[ticks])
        lastPlayed = Date()
        if ticks >= 900 { isPlayed = true }
        position = ticks >= 900 ? 0 : ticks
    }

    func reportPlaybackStart(itemId: String, positionTicks: Int64, playSessionId: String?, playMethod: String) async throws {}
    func reportPlaybackProgress(itemId: String, positionTicks: Int64, isPaused: Bool, playSessionId: String?) async throws {
        try await watched(to: positionTicks)
    }
    func reportPlaybackStopped(itemId: String, positionTicks: Int64, playSessionId: String?) async throws {
        try await watched(to: positionTicks)
    }
    func markPlayed(itemId: String) async throws {
        try check(markFailure)
        plays += 1
        (position, isPlayed, lastPlayed) = (0, true, Date())
    }
    func markUnplayed(itemId: String) async throws {
        try check(markFailure)
        (position, isPlayed, lastPlayed) = (0, false, nil)
    }
    func playState(of itemId: String) async throws -> ServerPlayState? {
        reads += 1
        try check(readFailure)
        return ServerPlayState(positionTicks: position, isPlayed: isPlayed, lastPlayed: lastPlayed, runTimeTicks: 1_000)
    }
    func setPlaybackPosition(itemId: String, ticks: Int64) async throws {
        try check(restoreFailure)
        position = ticks
    }
}

/// #1152: what the server ends up with is what was watched last.
@MainActor
class ReportOrderTestCase: XCTestCase {
    private let suite = "ReportOrderTests.\(UUID().uuidString)"
    let server = TitleServer()
    private(set) var store = PlaybackReportStore()
    private(set) var delivery = PlaybackReportDelivery()
    let sessions = SessionManager(
        restoreOnLaunch: false,
        initialServers: [ServerConfig(id: "s", name: "Home", url: URL(fileURLWithPath: "/"), username: "me", userId: "u")],
        initialActiveServerId: "s", initialDefaultServerId: "s")
    var defaults: UserDefaults { UserDefaults(suiteName: suite) ?? .standard }

    override func setUp() async throws {
        try await super.setUp()
        relaunch()
    }

    override func tearDown() async throws {
        await server.release()
        defaults.removePersistentDomain(forName: suite)
        try await super.tearDown()
    }

    func relaunch() {
        store = PlaybackReportStore(defaults: defaults)
        delivery = PlaybackReportDelivery(store: store, sessionManager: sessions)
    }

    func report(
        _ ticks: Int64, _ kind: PlaybackReportKind = .stopped, session: String, user: String? = nil, minutesAgo: Double = 0
    ) -> PendingPlaybackReport {
        PendingPlaybackReport(
            serverID: "s", userID: user, itemID: "film", playSessionID: session, kind: kind, positionTicks: ticks,
            createdAt: Date().addingTimeInterval(-minutesAgo * 60))
    }

    /// Everything queued, as when the network returns.
    func sendAll() async throws {
        guard let first = store.reports.first else { return }
        await delivery.deliver(first, using: server)
    }

    func assertServer(at position: Int64, played: Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let now = await (server.position, server.isPlayed)
        XCTAssertEqual(now.0, position, "position", file: file, line: line)
        XCTAssertEqual(now.1, played, "watched", file: file, line: line)
    }

    func waitFor(_ what: String, _ done: () async -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(10)
        while await !done() {
            guard ContinuousClock.now < end else { return XCTFail("never: \(what)") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

final class ReportOrderTests: ReportOrderTestCase {
    /// The stop of the first play is still queued when the second one ends.
    func testAnOldCompletionComesBeforeTheNewPosition() async throws {
        store.enqueue(report(1_000, .completion, session: "a"))
        await delivery.sendStopped(report(200, session: "b"), client: server)
        await assertServer(at: 200, played: true)
        XCTAssertEqual(store.reports, [])
    }

    func testAnOldPositionComesBeforeTheNewOne() async throws {
        store.enqueue(report(700, session: "a"))
        await delivery.sendStopped(report(200, session: "b"), client: server)
        try await sendAll()
        await assertServer(at: 200, played: false)
    }

    func testTheClockSetBackChangesNothing() async throws {
        store.enqueue(report(950, session: "a"))
        store.enqueue(report(100, session: "b", minutesAgo: 60))
        relaunch()
        try await sendAll()
        try await sendAll()
        await assertServer(at: 100, played: true)
    }

    /// It might get through a moment later and be the last word.
    func testNothingGoesAheadOfOneThatFoundNoConnection() async throws {
        await server.fail(at: 700, .offline)
        store.enqueue(report(700, session: "a"))
        let accepted = await delivery.sendStopped(report(200, session: "b"), client: server)
        XCTAssertFalse(accepted)
        let tried = await server.tried
        XCTAssertEqual(tried, [700])
        XCTAssertEqual(store.reports.map(\.positionTicks), [700, 200])

        await server.fail(at: 700, nil)
        try await sendAll()
        await assertServer(at: 200, played: false)
        XCTAssertEqual(store.reports, [])
    }

    func testARefusedOneLetsTheNewOneGoAndIsFollowedByItAgain() async throws {
        await server.fail(at: 700, .status(500))
        store.enqueue(report(700, session: "a"))
        let accepted = await delivery.sendStopped(report(200, session: "b"), client: server)
        XCTAssertTrue(accepted)
        await assertServer(at: 200, played: false)
        XCTAssertEqual(store.reports.map(\.positionTicks), [700, 200])

        // Still refused: the server has the new one already.
        relaunch()
        try await sendAll()
        var tried = await server.tried
        XCTAssertEqual(tried, [700, 200, 700])

        await server.fail(at: 700, nil)
        try await sendAll()
        tried = await server.tried
        XCTAssertEqual(tried.suffix(2), [700, 200])
        await assertServer(at: 200, played: false)
        XCTAssertEqual(store.reports, [])
    }

    /// The network returns as the player closes.
    func testTwoSendersAtOnceSendEachReportOnce() async throws {
        await server.hold()
        let old = store.enqueue(report(700, session: "a"))
        let flush = Task { await delivery.deliver(old, using: server) }
        try await waitFor("the old one is on its way") { await self.server.tried == [700] }
        let stop = Task { await delivery.sendStopped(report(200, session: "b"), client: server) }
        try await waitFor("the new one is queued") { self.store.reports.count == 2 }
        for _ in 0..<20 { await Task.yield() }
        var tried = await server.tried
        XCTAssertEqual(tried, [700], "the new one waits for the old one")

        await server.release()
        _ = await (flush.value, stop.value)
        tried = await server.tried
        XCTAssertEqual(tried, [700, 200])
        await assertServer(at: 200, played: false)
        XCTAssertEqual(store.reports, [])
    }

    /// What is playing shows at once. The old position then goes out during
    /// the play, and the app is killed before another sample.
    func testASampleGoesAtOnceAndAgainAfterTheOldOne() async throws {
        await server.fail(at: 700, .offline)
        store.enqueue(report(700, session: "a"))
        await delivery.sendProgress(report(200, .progress, session: "b"), client: server)
        await assertServer(at: 200, played: false)

        relaunch()
        await server.fail(at: 700, nil)
        try await sendAll()
        await assertServer(at: 200, played: false)
        XCTAssertEqual(store.reports, [])
    }

    /// The app was killed near the end; then it is watched again from the
    /// start. The stop doesn't take the first play's sample with it.
    func testTheLastSampleOfAKilledPlayIsKept() async throws {
        await server.fail(at: 950, .offline)
        await delivery.sendProgress(report(950, .progress, session: "a"), client: server)
        relaunch()
        await server.fail(at: 950, nil)
        await delivery.sendStopped(report(100, session: "b"), client: server)
        try await sendAll()
        await assertServer(at: 100, played: true)
    }

    /// Killed at 400, then watched again from the start to 100.
    func testAKilledPlaysSampleNeverComesAfterTheNextPlay() async throws {
        await server.fail(at: 400, .offline)
        await delivery.sendProgress(report(400, .progress, session: "a"), client: server)
        relaunch()
        await server.fail(at: 400, nil)
        await delivery.sendStopped(report(100, session: "b"), client: server)
        try await sendAll()
        let tried = await server.tried
        XCTAssertEqual(tried, [400, 400, 100])
        await assertServer(at: 100, played: false)
        XCTAssertEqual(store.reports, [])
    }

    /// The same, but the sample is refused as the next play ends, and taken later.
    func testAKilledPlaysSampleTakenLaterIsFollowedByTheNextPlay() async throws {
        await server.fail(at: 400, .status(500))
        await delivery.sendProgress(report(400, .progress, session: "a"), client: server)
        relaunch()
        await delivery.sendStopped(report(100, session: "b"), client: server)
        await assertServer(at: 100, played: false)
        await server.fail(at: 400, nil)
        try await sendAll()
        await assertServer(at: 100, played: false)
        XCTAssertEqual(store.reports, [])
    }

    /// It waited for an hour, and the next play is already running as the
    /// server is asked: only its watched mark counts.
    func testAKilledPlaysLateSampleOnlyMarksItWatched() async throws {
        store.enqueue(report(950, .progress, session: "a", minutesAgo: 60))
        relaunch()
        await delivery.sendProgress(report(90, .progress, session: "b"), client: server)
        await delivery.sendStopped(report(100, session: "b"), client: server)
        await assertServer(at: 100, played: true)
        let tried = await server.tried
        XCTAssertEqual(tried, [90, 100])
        XCTAssertEqual(store.reports, [])
    }

    /// The last sample is still on its way as the player closes.
    func testAStopWaitsForTheSampleOnItsWay() async throws {
        await server.hold()
        let sample = Task { await delivery.sendProgress(report(400, .progress, session: "a"), client: server) }
        try await waitFor("the sample is on its way") { await self.server.tried == [400] }
        let stop = Task { await delivery.sendStopped(report(100, session: "a"), client: server) }
        try await waitFor("the stop is queued") { self.store.reports.contains { $0.kind == .stopped } }
        for _ in 0..<20 { await Task.yield() }
        var tried = await server.tried
        XCTAssertEqual(tried, [400])

        await server.release()
        _ = await (sample.value, stop.value)
        tried = await server.tried
        XCTAssertEqual(tried, [400, 100])
        await assertServer(at: 100, played: false)
        XCTAssertEqual(store.reports, [])
    }

    /// A proxy gives up on this one report every time.
    func testOneThatNeverGetsAnAnswerHoldsUpTheNextOnlyForAWhile() async throws {
        for failure in [TitleServer.Failure.status(504), .offline] {
            await server.fail(at: 700, failure)
            store.enqueue(report(700, session: "a"))
            let accepted = await delivery.sendStopped(report(200, session: "b"), client: server)
            XCTAssertFalse(accepted)
            relaunch()
            try await sendAll()
            await assertServer(at: 0, played: false)
            try await sendAll()
            await assertServer(at: 200, played: false)
            XCTAssertEqual(store.reports.map(\.positionTicks), [700, 200], "neither is lost")

            await server.fail(at: 700, nil)
            try await sendAll()
            await assertServer(at: 200, played: false)
            XCTAssertEqual(store.reports, [])
            await server.set(position: 0, isPlayed: false, lastPlayed: Date())
        }
    }

    /// A flush stops at a server that doesn't answer. The next one starts
    /// with another title.
    func testATitleWithoutAnAnswerComesLastTheNextTime() async throws {
        await server.fail(at: 700, .status(504))
        let stuck = store.enqueue(report(700, session: "a"))
        store.enqueue(PendingPlaybackReport(
            serverID: "s", itemID: "show", playSessionID: "c", kind: .stopped, positionTicks: 5))
        XCTAssertEqual(store.lines.map(\.itemID), ["film", "show"])
        await delivery.deliver(stuck, using: server)
        relaunch()
        XCTAssertEqual(store.lines.map(\.itemID), ["show", "film"])
    }

    /// `prepareStopped` queued it, and a flush sent it before the player got
    /// to. Meanwhile the title was watched further.
    func testAStopAFlushHasSentIsNotSentAgain() async throws {
        let stop = delivery.enqueue(report(200, session: "a"))
        try await sendAll()
        await delivery.sendStopped(report(300, session: "b"), client: server)
        await delivery.sendStopped(stop, client: server)
        await assertServer(at: 300, played: false)
    }

    /// The server has the first position, and its report is about to go: the
    /// newer one that takes its place is still to be sent.
    func testAStopThatReplacesADeliveredOneIsSent() async throws {
        let first = store.enqueue(report(200, session: "a"))
        store.markStopDelivered(first)
        store.enqueue(report(300, session: "a"))
        store.removeUnlessReplaced(first)
        try await sendAll()
        await assertServer(at: 300, played: false)
    }

    func testOneUnreadableEntryLosesOnlyItself() throws {
        store.enqueue(report(700, session: "a"))
        store.enqueue(report(300, session: "b"))
        let data = try XCTUnwrap(defaults.data(forKey: "pendingPlaybackReports.v1"))
        var entries = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [Any])
        entries.insert(["kind": "something new"], at: 1)
        entries.append("nothing like it")
        defaults.set(try JSONSerialization.data(withJSONObject: entries), forKey: "pendingPlaybackReports.v1")
        relaunch()
        XCTAssertEqual(store.reports.map(\.positionTicks), [700, 300])
    }

    func testAnEarlierVersionsReportsAreNumberedByDate() async throws {
        func entry(_ ticks: Int, _ session: String, minutesAgo: Double) -> String {
            """
            {"id":"\(UUID().uuidString)","serverID":"s","itemID":"film","playSessionID":"\(session)","kind":"stopped",
            "positionTicks":\(ticks),"isPaused":false,
            "createdAt":\(Date().addingTimeInterval(-minutesAgo * 60).timeIntervalSinceReferenceDate),
            "completionStoppedDelivered":false,"completionMarkedPlayed":false}
            """
        }
        let queue = "[\(entry(300, "b", minutesAgo: 1)),\(entry(700, "a", minutesAgo: 2))]"
        defaults.set(Data(queue.utf8), forKey: "pendingPlaybackReports.v1")
        relaunch()
        XCTAssertEqual(store.reports.map(\.positionTicks), [700, 300])
        store.enqueue(report(100, session: "c", minutesAgo: 3))
        XCTAssertEqual(store.reports.map(\.positionTicks), [700, 300, 100])
        relaunch()
        try await sendAll()
        await assertServer(at: 100, played: false)
    }
}

/// #1181: what the user marks by hand stays.
final class UserMarkTests: ReportOrderTestCase {
    private func mark(played: Bool) async throws {
        try await delivery.mark("film", played: played, hasEpisodes: false, on: nil, through: server)
    }

    /// The second play has reached the server, but goes again after the
    /// first, which is refused for now.
    func testUnwatchedStays() async throws {
        await server.fail(at: 700, .status(500))
        store.enqueue(report(700, session: "a"))
        await delivery.sendCompletion(report(1_000, .completion, session: "b"), client: server)
        await assertServer(at: 0, played: true)
        XCTAssertEqual(store.reports.count, 2)

        try await mark(played: false)
        await server.fail(at: 700, nil)
        try await sendAll()
        await assertServer(at: 0, played: false)
        XCTAssertEqual(store.reports, [])
    }

    func testWatchedStays() async throws {
        store.enqueue(report(200, session: "a"))
        try await mark(played: true)
        try await sendAll()
        await assertServer(at: 0, played: true)
    }

    func testTheMarkComesAfterAReportOnItsWay() async throws {
        await server.hold()
        // With its user, as a player's always is.
        let stop = Task { await delivery.sendStopped(report(950, session: "a", user: "u"), client: server) }
        try await waitFor("the stop is on its way") { await !server.tried.isEmpty }
        let marking = Task { try await mark(played: false) }
        // Long enough for a mark that doesn't wait to get there first.
        try await Task.sleep(for: .milliseconds(100))
        await server.release()
        _ = await stop.value
        try await marking.value
        await assertServer(at: 0, played: false)
    }

    func testAMarkTheServerRefusesChangesNothing() async throws {
        store.enqueue(report(200, session: "a"))
        await server.failMarks(.status(500))
        do {
            try await mark(played: true)
            XCTFail("the server refused it")
        } catch {
            XCTAssertEqual(store.reports.map(\.positionTicks), [200])
        }
        try await sendAll()
        await assertServer(at: 200, played: false)
    }

    func testWatchedAgainAfterTheMarkCounts() async throws {
        try await mark(played: true)
        await delivery.sendStopped(report(300, session: "b"), client: server)
        await assertServer(at: 300, played: true)
    }

    /// A season's or series' mark is one on each of its episodes.
    func testASeriesMarkCountsForItsEpisodes() async throws {
        let library = FakeMediaServerClient()
        func item(_ id: String, series: String) throws -> BaseItemDto {
            try JSONDecoder().decode(BaseItemDto.self, from: Data(
                #"{"Id":"\#(id)","Name":"\#(id)","Type":"Episode","SeriesId":"\#(series)","SeasonId":"\#(series)-1"}"#.utf8))
        }
        let items = try ["e1": item("e1", series: "show"), "e2": item("e2", series: "other")]
        await library.configure { $0.items = items }
        for marked in ["show", "show-1"] {
            for id in ["e1", "e2"] {
                store.enqueue(PendingPlaybackReport(
                    serverID: "s", userID: "u", itemID: id, playSessionID: "a", kind: .stopped, positionTicks: 5))
            }
            try await delivery.mark(marked, played: false, hasEpisodes: true, on: "s", through: library)
            XCTAssertEqual(store.reports.map(\.itemID), ["e2"], marked)
        }
    }

    // MARK: - The server doesn't say what a title belongs to

    private func episode(_ id: String, _ ticks: Int64 = 5, session: String = "a") -> PendingPlaybackReport {
        PendingPlaybackReport(serverID: "s", userID: "u", itemID: id, playSessionID: session, kind: .stopped, positionTicks: ticks)
    }

    /// Marks the show watched while asking for an episode fails.
    private func markShow(failing error: Error) async throws {
        let library = FakeMediaServerClient()
        await library.configure { $0.missingItemError = error }
        try await delivery.mark("show", played: true, hasEpisodes: true, on: "s", through: library)
    }

    private func send(to shows: ShowServer) async {
        for line in store.lines { await delivery.send(line) { shows } }
    }

    func testAMarkCountsForAnEpisodeTheServerSaysLaterIsOne() async throws {
        for error in [JellyfinError.httpError(statusCode: 500), .networkError(URLError(.timedOut))] {
            let shows = ShowServer()
            store.enqueue(episode("e1"))
            store.enqueue(episode("e2"))
            try await markShow(failing: error)
            XCTAssertEqual(store.reports.map(\.itemID), ["e1", "e2"])

            relaunch()
            await send(to: shows)
            let sent = await shows.sent
            XCTAssertEqual(sent, ["e2 5"], "\(error)")
            XCTAssertEqual(store.reports, [])
        }
    }

    /// Until then the old report waits. One made after the mark doesn't.
    func testAnUndecidedReportIsNotSent() async throws {
        let shows = ShowServer()
        store.enqueue(episode("e1"))
        try await markShow(failing: JellyfinError.httpError(statusCode: 500))
        await shows.fail(true)
        await send(to: shows)
        var sent = await shows.sent
        XCTAssertEqual(sent, [])

        await delivery.sendStopped(episode("e1", 7, session: "b"), client: shows)
        sent = await shows.sent
        XCTAssertEqual(sent, ["e1 7"])
        XCTAssertEqual(store.reports.map(\.positionTicks), [5, 7])

        await shows.fail(false)
        await send(to: shows)
        sent = await shows.sent
        XCTAssertEqual(Set(sent), ["e1 7"])
        XCTAssertEqual(store.reports, [])
    }

    /// The player queues its stop, and sends it once more as it closes.
    func testAStopQueuedBeforeTheMarkStaysUndecided() async throws {
        let shows = ShowServer()
        let stop = store.enqueue(episode("e1"))
        try await markShow(failing: JellyfinError.httpError(statusCode: 500))
        await delivery.sendStopped(stop, client: shows)
        let sent = await shows.sent
        XCTAssertEqual(sent, [])
        XCTAssertEqual(store.reports, [])
    }

    func testAReportThatReplacesAnUndecidedOneIsFromAfterTheMark() async throws {
        store.enqueue(episode("e1"))
        try await markShow(failing: JellyfinError.httpError(statusCode: 500))
        XCTAssertEqual(store.reports.map(\.undecidedMarks), [["show"]])
        store.enqueue(episode("e1", 7))
        XCTAssertEqual(store.reports.map(\.undecidedMarks), [nil])
    }

    func testARefusedMarkLeavesNothingUndecided() async throws {
        store.enqueue(episode("e1"))
        let library = FakeMediaServerClient()
        await library.configure { $0.error = JellyfinError.httpError(statusCode: 500) }
        do {
            try await delivery.mark("show", played: true, hasEpisodes: true, on: "s", through: library)
            XCTFail("the server refused it")
        } catch {
            XCTAssertEqual(store.reports.map(\.undecidedMarks), [nil])
        }
    }
}

/// Knows that "e1" is of "show" and any other title of "other".
private actor ShowServer: PlaybackReportingClient {
    private(set) var sent: [String] = []
    private var isFailing = false

    func fail(_ fails: Bool) { isFailing = fails }

    func playState(of itemId: String) async throws -> ServerPlayState? {
        if isFailing { throw JellyfinError.httpError(statusCode: 500) }
        return ServerPlayState(positionTicks: 0, isPlayed: true, seriesID: itemId == "e1" ? "show" : "other")
    }
    func reportPlaybackStart(itemId: String, positionTicks: Int64, playSessionId: String?, playMethod: String) async throws {}
    func reportPlaybackProgress(itemId: String, positionTicks: Int64, isPaused: Bool, playSessionId: String?) async throws {}
    func reportPlaybackStopped(itemId: String, positionTicks: Int64, playSessionId: String?) async throws {
        sent.append("\(itemId) \(positionTicks)")
    }
    func markPlayed(itemId: String) async throws {}
}

/// A report that waited, and a title that may have been watched elsewhere.
final class OutdatedReportTests: ReportOrderTestCase {
    private func ago(_ minutes: Double) -> Date { Date().addingTimeInterval(-minutes * 60) }

    func testAPositionFromBeforeTheServersIsNotSent() async throws {
        store.enqueue(report(700, session: "a", minutesAgo: 60))
        await server.set(position: 400, isPlayed: false, lastPlayed: ago(30))
        try await sendAll()
        await assertServer(at: 400, played: false)
        let tried = await server.tried
        XCTAssertEqual(tried, [])
        XCTAssertEqual(store.reports, [])
    }

    func testWatchedBeforeStillCountsAndTheServersPositionStays() async throws {
        for old in [report(950, session: "a", minutesAgo: 60), report(1_000, .completion, session: "a", minutesAgo: 60)] {
            store.enqueue(old)
            await server.set(position: 400, isPlayed: false, lastPlayed: ago(30))
            try await sendAll()
            await assertServer(at: 400, played: true)
            XCTAssertEqual(store.reports, [])
        }
    }

    func testNothingIsSentIfTheServerHasItWatched() async throws {
        store.enqueue(report(1_000, .completion, session: "a", minutesAgo: 60))
        await server.set(position: 400, isPlayed: true, lastPlayed: ago(30))
        try await sendAll()
        await assertServer(at: 400, played: true)
        let plays = await server.plays
        XCTAssertEqual(plays, 0)
    }

    /// Marked watched, then the connection is lost: the server has no
    /// position any more, only this device knows it.
    func testThePositionIsPutBackLater() async throws {
        store.enqueue(report(1_000, .completion, session: "a", minutesAgo: 60))
        await server.set(position: 400, isPlayed: false, lastPlayed: ago(30))
        await server.failRestoring(.offline)
        try await sendAll()
        await assertServer(at: 0, played: true)

        relaunch()
        await server.failRestoring(nil)
        try await sendAll()
        await assertServer(at: 400, played: true)
        XCTAssertEqual(store.reports, [])
    }

    /// Before it could be put back, another device played the title to its
    /// end: it has no position to go back to.
    func testThePositionIsNotPutBackOnATitleFinishedSince() async throws {
        store.enqueue(report(1_000, .completion, session: "a", minutesAgo: 60))
        await server.set(position: 400, isPlayed: false, lastPlayed: ago(30))
        await server.failRestoring(.offline)
        try await sendAll()

        await server.set(position: 0, isPlayed: true, lastPlayed: ago(-10))
        await server.failRestoring(nil)
        try await sendAll()
        await assertServer(at: 0, played: true)
        XCTAssertEqual(store.reports, [])
    }

    func testTheLatestPlayIsSentAfterOneRead() async throws {
        await server.set(position: 400, isPlayed: false, lastPlayed: ago(90))
        store.enqueue(report(950, session: "a", minutesAgo: 60))
        store.enqueue(report(100, session: "b", minutesAgo: 50))
        try await sendAll()
        await assertServer(at: 100, played: true)
        let reads = await server.reads
        XCTAssertEqual(reads, 1)
    }

    /// The first report moves the server's date itself. The connection is
    /// lost behind it, so the second is judged anew.
    func testOurOwnReportDoesNotOutdateTheNext() async throws {
        await server.set(position: 400, isPlayed: false, lastPlayed: ago(90))
        store.enqueue(report(950, session: "a", minutesAgo: 60))
        store.enqueue(report(100, session: "b", minutesAgo: 50))
        await server.fail(at: 100, .offline)
        try await sendAll()
        await assertServer(at: 0, played: true)

        relaunch()
        await server.fail(at: 100, nil)
        try await sendAll()
        await assertServer(at: 100, played: true)
    }

    /// The same after marking an outdated one watched.
    func testMarkingItWatchedDoesNotOutdateTheNext() async throws {
        store.enqueue(report(1_000, .completion, session: "a", minutesAgo: 60))
        await server.set(position: 400, isPlayed: false, lastPlayed: ago(30))
        store.enqueue(report(100, session: "b", minutesAgo: 10))
        await server.fail(at: 100, .offline)
        try await sendAll()
        await assertServer(at: 400, played: true)

        relaunch()
        await server.fail(at: 100, nil)
        try await sendAll()
        await assertServer(at: 100, played: true)
    }

    func testAFreshReportIsSentWithoutAsking() async throws {
        await delivery.sendStopped(report(200, session: "a"), client: server)
        let reads = await server.reads
        XCTAssertEqual(reads, 0)
    }

    func testTheLineWaitsWhileTheServerCannotBeAsked() async throws {
        store.enqueue(report(700, session: "a", minutesAgo: 60))
        await server.failReads(.offline)
        await delivery.sendStopped(report(200, session: "b"), client: server)
        var tried = await server.tried
        XCTAssertEqual(tried, [])

        // It answers, but won't say: that holds up only the old one.
        await server.failReads(.status(500))
        try await sendAll()
        tried = await server.tried
        XCTAssertEqual(tried, [200])
        XCTAssertEqual(store.reports.map(\.positionTicks), [700, 200])
    }

    func testAServerWithoutADateGetsEverything() async throws {
        store.enqueue(report(700, session: "a", minutesAgo: 60))
        try await sendAll()
        await assertServer(at: 700, played: false)
    }
}

/// The reports of a download, which has no play session.
final class DownloadReportTests: ReportOrderTestCase {
    private func play(_ playID: String, _ ticks: Int64, _ kind: PlaybackReportKind = .stopped, daysAgo: Double = 0) -> PendingPlaybackReport {
        PendingPlaybackReport(
            serverID: "s", itemID: "film", playSessionID: nil, playID: playID, kind: kind, positionTicks: ticks,
            createdAt: Date().addingTimeInterval(-daysAgo * 86_400))
    }

    func testTwoPlaysAreTwoReports() async throws {
        store.enqueue(play("a", 950))
        store.enqueue(play("b", 100))
        store.enqueue(play("b", 120))
        XCTAssertEqual(store.reports.map(\.positionTicks), [950, 120])
        try await sendAll()
        await assertServer(at: 120, played: true)
    }

    /// The close button saved it, and it is on its way as the player saves
    /// where it really ended.
    func testAPositionSavedDuringTheReportIsSentToo() async throws {
        await server.hold()
        let first = store.enqueue(play("a", 400))
        let sending = Task { await delivery.deliver(first, using: server) }
        try await waitFor("it is on its way") { await self.server.tried == [400] }
        store.enqueue(play("a", 410))
        await server.release()
        _ = await sending.value
        let tried = await server.tried
        XCTAssertEqual(tried, [400, 410])
        await assertServer(at: 410, played: false)
        XCTAssertEqual(store.reports, [])
    }

    /// #1148: refused on three days, at least a day apart. The account may
    /// only be shut out for now.
    func testARefusedOneIsGivenUpOnTheThirdDay() throws {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let queued = store.enqueue(play("a", 100))
        func isFinal(_ status: Int, hours: Double, _ report: PendingPlaybackReport? = nil) -> Bool {
            delivery.countRefusal(
                of: report ?? queued, error: JellyfinError.httpError(statusCode: status),
                now: start.addingTimeInterval(hours * 3_600))
        }
        XCTAssertFalse(isFinal(403, hours: 0))
        for hours in [1.0, 8, 23] { XCTAssertFalse(isFinal(403, hours: hours), "the same day") }
        relaunch()
        XCTAssertFalse(isFinal(404, hours: 24))
        for status in [401, 408, 429, 500, 503] { XCTAssertFalse(isFinal(status, hours: 200), "\(status)") }
        let other = store.enqueue(play("b", 100))
        XCTAssertFalse(isFinal(403, hours: 48, other), "another play starts over")
        XCTAssertTrue(isFinal(403, hours: 48))
        let stream = store.enqueue(report(300, session: "s"))
        for day in 0..<5 { XCTAssertFalse(isFinal(403, hours: Double(day) * 24, stream), "a stream's") }
    }

    /// A long journey, or a server switched off for the summer.
    func testItIsNotTooOldAfterAMonth() {
        store.enqueue(play("a", 100, daysAgo: 40))
        store.enqueue(report(100, session: "s", minutesAgo: 40 * 24 * 60))
        relaunch()
        XCTAssertEqual(store.reports.map(\.playID), ["a"])
    }
}
