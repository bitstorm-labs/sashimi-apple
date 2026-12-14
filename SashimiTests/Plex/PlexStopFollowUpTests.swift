import XCTest
@testable import Sashimi

// The check after a stopped timeline (the resume point short of the watched
// threshold, the play count past it) is durable: the stopped report stays
// queued until it lands, and a retry sends only the check, never the stopped
// timeline again (#942, review m2/n3).
extension PlexProgressTests {
    func stopReport(ticks: Int64, session: String = "session-1", createdAt: Date = Date()) -> PendingPlaybackReport {
        PendingPlaybackReport(
            serverID: "server-machine-1", itemID: movie, playSessionID: session,
            kind: .stopped, positionTicks: ticks, createdAt: createdAt
        )
    }

    func movieRead(viewCount: Int?, viewOffset: Int?) throws -> (Int, String) {
        (200, try metadataBody("metadata-movie", ["viewCount": viewCount, "viewOffset": viewOffset]))
    }

    private var progressTimes: [String?] { JellyfinRouteStub.requests("GET", "/:/progress").map { $0.query["time"] } }

    /// A stop at 10 min whose resume-point read fails stays queued; the next
    /// delivery reads again and writes the point once.
    @MainActor
    func testFailedResumeReadIsRetriedOnTheNextDelivery() async throws {
        JellyfinRouteStub.sequences["GET /library/metadata/\(movie)"] = [
            try movieRead(viewCount: 0, viewOffset: nil), (500, ""), try movieRead(viewCount: 0, viewOffset: nil)
        ]
        let client = try await makeClient()
        let store = PlaybackReportStore(defaults: defaults)
        let delivery = PlaybackReportDelivery(store: store)

        let accepted = await delivery.sendStopped(stopReport(ticks: 6_000_000_000), client: client)
        XCTAssertTrue(accepted, "the stopped timeline itself was accepted")
        XCTAssertEqual(store.reports.count, 1, "kept until the resume point is confirmed")
        XCTAssertEqual(progressTimes, [])

        await delivery.deliver(try XCTUnwrap(store.reports.first), using: client)
        XCTAssertTrue(store.reports.isEmpty)
        XCTAssertEqual(timelines().count, 1, "the stopped timeline isn't sent again")
        XCTAssertEqual(progressTimes, ["600000"])
    }

    /// A failed `/:/progress` stays queued and lands on the next delivery,
    /// also through a client made after a relaunch (nothing cached).
    @MainActor
    func testFailedResumeWriteIsRetriedOnceByAFreshClient() async throws {
        JellyfinRouteStub.routes["GET /library/metadata/\(movie)"] = try movieRead(viewCount: 0, viewOffset: nil)
        JellyfinRouteStub.sequences["GET /:/progress"] = [(500, ""), (200, "")]
        let store = PlaybackReportStore(defaults: defaults)
        let delivery = PlaybackReportDelivery(store: store)

        await delivery.sendStopped(stopReport(ticks: 6_000_000_000), client: try await makeClient())
        XCTAssertEqual(store.reports.count, 1)

        let relaunched = PlaybackReportDelivery(store: PlaybackReportStore(defaults: defaults))
        let queued = try XCTUnwrap(relaunched.store.reports.first)
        await relaunched.deliver(queued, using: try await makeClient())
        XCTAssertTrue(relaunched.store.reports.isEmpty)
        XCTAssertEqual(timelines().count, 1, "the stopped timeline isn't sent again")
        XCTAssertEqual(progressTimes, ["600000", "600000"], "one failed write, then one that landed")
    }

    /// A credits stop whose scrobble fails stays queued and counts the play
    /// once on the next delivery.
    @MainActor
    func testFailedCreditsScrobbleIsRetriedOnce() async throws {
        JellyfinRouteStub.routes["GET /library/metadata/\(movie)"] = try movieRead(viewCount: 0, viewOffset: nil)
        JellyfinRouteStub.sequences["GET /:/scrobble"] = [(500, ""), (200, "")]
        let client = try await makeClient()
        try await client.reportPlaybackStart(itemId: movie, positionTicks: 0, playSessionId: "session-1", playMethod: "Transcode")
        let store = PlaybackReportStore(defaults: defaults)
        let delivery = PlaybackReportDelivery(store: store)

        await delivery.sendStopped(stopReport(ticks: 80_000_000_000), client: client)
        XCTAssertEqual(store.reports.count, 1, "kept until the play is counted")

        await delivery.deliver(try XCTUnwrap(store.reports.first), using: client)
        await delivery.flushQueued(using: client)
        XCTAssertTrue(store.reports.isEmpty)
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/:/scrobble").count, 2, "one failed, one counted the play")
        XCTAssertEqual(timelines().map { $0.query["state"] }, ["playing", "stopped"])
    }
}

extension PlaybackReportDelivery {
    /// Test helper: delivers every queued report with one client, as `flush`
    /// does with the session's clients.
    func flushQueued(using client: any PlaybackReportingClient) async {
        for report in store.reports { await deliver(report, using: client) }
    }
}

extension PlexProgressTests {
    /// A stopped report as the delivery sends it: the timeline, then its check.
    func stopAndConfirm(_ client: PlexClient, ticks: Int64, session: String) async throws {
        try await client.reportPlaybackStopped(itemId: movie, positionTicks: ticks, playSessionId: session)
        try await client.confirmPlaybackStopped(itemId: movie, positionTicks: ticks, playSessionId: session, reportedAt: Date(), superseded: false)
    }
}

// MARK: - A resume point never lands after the natural end (#942, review m3)

extension PlexProgressTests {
    private func completion(session: String) -> PendingPlaybackReport {
        PendingPlaybackReport(
            serverID: "server-machine-1", itemID: movie, playSessionID: session,
            kind: .completion, positionTicks: 85_800_000_000
        )
    }

    /// A rebuild's stop at 10 min whose check is still queued, then the
    /// natural end: the queued check must not write the old point back after
    /// the end's scrobble (the watched item would return to Continue Watching).
    @MainActor
    func testQueuedStopCheckWritesNoResumePointAfterTheEnd() async throws {
        JellyfinRouteStub.sequences["GET /library/metadata/\(movie)"] = [
            try movieRead(viewCount: 0, viewOffset: nil), (500, ""), try movieRead(viewCount: 0, viewOffset: nil)
        ]
        let client = try await makeClient()
        try await client.reportPlaybackStart(itemId: movie, positionTicks: 0, playSessionId: "session-1", playMethod: "Transcode")
        let store = PlaybackReportStore(defaults: defaults)
        let delivery = PlaybackReportDelivery(store: store)
        await delivery.sendStopped(stopReport(ticks: 6_000_000_000), client: client)
        XCTAssertEqual(store.reports.count, 1)

        await delivery.sendCompletion(completion(session: "session-2"), client: client)
        await delivery.flushQueued(using: try await makeClient())
        XCTAssertTrue(store.reports.isEmpty)
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/:/scrobble").count, 1)
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/:/progress").count, 0, "no resume point after the end")
    }

    /// The same race in flight: the check is in its read when the end starts.
    /// Its write would land after the end's scrobble, so it's dropped.
    @MainActor
    func testInFlightStopCheckWritesNoResumePointOnceTheEndStarts() async throws {
        JellyfinRouteStub.routes["GET /library/metadata/\(movie)"] = try movieRead(viewCount: 0, viewOffset: nil)
        let client = try await makeClient()
        try await client.reportPlaybackStart(itemId: movie, positionTicks: 0, playSessionId: "session-1", playMethod: "Transcode")
        try await client.reportPlaybackStopped(itemId: movie, positionTicks: 6_000_000_000, playSessionId: "session-1")
        let reads = JellyfinRouteStub.requests("GET", "/library/metadata/\(movie)").count
        JellyfinRouteStub.delays["GET /library/metadata/\(movie)"] = 0.5

        let check = Task { try await client.confirmPlaybackStopped(itemId: movie, positionTicks: 6_000_000_000, playSessionId: "session-1", reportedAt: Date(), superseded: false) }
        while JellyfinRouteStub.requests("GET", "/library/metadata/\(movie)").count == reads { await Task.yield() }
        let end = Task { @MainActor in
            await PlaybackReportDelivery(store: PlaybackReportStore(defaults: self.defaults))
                .sendCompletion(self.completion(session: "session-2"), client: client)
        }
        try await check.value
        await end.value
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/:/scrobble").count, 1)
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/:/progress").count, 0, "no resume point after the end")
    }
}

// MARK: - An old queued stop never rewinds a newer resume point (#942, review m4)

extension PlexProgressTests {
    /// A stop at 20 min whose check is queued, then a replay of the item that
    /// reported 5 min: the old check must not write 20 min back over it.
    @MainActor
    func testQueuedStopCheckDoesNotRewindALaterReport() async throws {
        JellyfinRouteStub.sequences["GET /library/metadata/\(movie)"] = [
            try movieRead(viewCount: 0, viewOffset: nil), (500, ""), try movieRead(viewCount: 0, viewOffset: 300_000)
        ]
        let client = try await makeClient()
        let store = PlaybackReportStore(defaults: defaults)
        let delivery = PlaybackReportDelivery(store: store)
        await delivery.sendStopped(stopReport(ticks: 12_000_000_000, session: "play-1"), client: client)
        XCTAssertEqual(store.reports.count, 1)

        await delivery.sendProgress(
            PendingPlaybackReport(
                serverID: "server-machine-1", itemID: movie, playSessionID: "play-2",
                kind: .progress, positionTicks: 3_000_000_000
            ),
            client: client
        )
        // A relaunch in between: the mark is persisted with the report.
        let relaunched = PlaybackReportDelivery(store: PlaybackReportStore(defaults: defaults))
        await relaunched.flushQueued(using: try await makeClient())
        XCTAssertTrue(relaunched.store.reports.isEmpty)
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/:/progress").count, 0, "20 min is no longer the latest position")
    }

    /// The item was watched on another device after the stop (the server's
    /// last-viewed time is later): its resume point is newer, so it stays.
    @MainActor
    func testQueuedStopCheckDoesNotRewindAPointSavedAfterIt() async throws {
        let stoppedAt = Date(timeIntervalSince1970: 1_800_000_000)
        JellyfinRouteStub.routes["GET /library/metadata/\(movie)"] = (200, try metadataBody("metadata-movie", [
            "viewCount": 0, "viewOffset": 1_500_000, "lastViewedAt": 1_800_000_600
        ]))
        let store = PlaybackReportStore(defaults: defaults)
        await PlaybackReportDelivery(store: store)
            .sendStopped(stopReport(ticks: 6_000_000_000, createdAt: stoppedAt), client: try await makeClient())
        XCTAssertTrue(store.reports.isEmpty)
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/:/progress").count, 0, "the later point is kept")
    }

    /// Control: a point saved before the stop is older, so the stop's wins.
    @MainActor
    func testStopCheckReplacesAPointSavedBeforeIt() async throws {
        let stoppedAt = Date(timeIntervalSince1970: 1_800_000_000)
        JellyfinRouteStub.routes["GET /library/metadata/\(movie)"] = (200, try metadataBody("metadata-movie", [
            "viewCount": 0, "viewOffset": 1_500_000, "lastViewedAt": 1_799_999_000
        ]))
        await PlaybackReportDelivery(store: PlaybackReportStore(defaults: defaults))
            .sendStopped(stopReport(ticks: 6_000_000_000, createdAt: stoppedAt), client: try await makeClient())
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/:/progress").map { $0.query["time"] }, ["600000"])
    }
}

// MARK: - "Already counted" belongs to one play (#942, review n2)

extension PlexProgressTests {
    /// On the LAN: play 1 is left during the credits and its stop fails, so
    /// it's queued. The item is played again, and the queued stop is flushed
    /// during the replay: it counts play 1 (one scrobble). The replay's
    /// natural end must still count play 2 (a second scrobble), not take
    /// play 1's count as its own.
    @MainActor
    func testQueuedCreditsStopFlushedDuringAReplayDoesNotSwallowItsCount() async throws {
        JellyfinRouteStub.sequences["GET /library/metadata/\(movie)"] = [
            try movieRead(viewCount: 0, viewOffset: nil), // play 1's start
            try movieRead(viewCount: 0, viewOffset: nil), // play 2's load
            try movieRead(viewCount: 0, viewOffset: nil), // play 1's check: not counted
            try movieRead(viewCount: 1, viewOffset: nil) // play 2's end: only play 1's scrobble
        ]
        let client = try await makeClient()
        let store = PlaybackReportStore(defaults: defaults)
        let delivery = PlaybackReportDelivery(store: store)
        try await client.reportPlaybackStart(itemId: movie, positionTicks: 0, playSessionId: "play-1", playMethod: "Transcode")
        JellyfinRouteStub.routes["GET /:/timeline"] = (500, "")
        await delivery.sendStopped(stopReport(ticks: 80_000_000_000, session: "play-1"), client: client)
        JellyfinRouteStub.routes["GET /:/timeline"] = (200, "")
        XCTAssertEqual(store.reports.count, 1)

        _ = try await client.getItem(itemId: movie)
        try await client.reportPlaybackStart(itemId: movie, positionTicks: 0, playSessionId: "play-2", playMethod: "Transcode")
        await delivery.flushQueued(using: client)
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/:/scrobble").count, 1, "play 1 counted")

        await delivery.sendCompletion(
            PendingPlaybackReport(
                serverID: "server-machine-1", itemID: movie, playSessionID: "play-2",
                kind: .completion, positionTicks: 85_800_000_000
            ),
            client: client
        )
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/:/scrobble").count, 2, "play 2 counted too")
        XCTAssertTrue(store.reports.isEmpty)
    }
}

// MARK: - A flush's stale copy never resends a stop (#942, review I1)

extension PlexProgressTests {
    /// Waits for `condition` without a fixed sleep (fails after `timeout`).
    @MainActor
    func waitUntil(timeout: TimeInterval = 5, _ condition: @escaping @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        var met = condition()
        while !met, Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
            met = condition()
        }
        XCTAssertTrue(met, "condition not met in time")
    }

    /// A flush copies the queue, then a live stop it holds a copy of
    /// finishes first. Delivering the copy must not send the stopped
    /// timeline again, whether the live send removed the report or left it
    /// queued with its check pending.
    @MainActor
    private func liveStopThenStaleFlush(checkFails: Bool) async throws -> PlaybackReportStore {
        JellyfinRouteStub.routes["GET /library/metadata/\(movie)"] = try movieRead(viewCount: 0, viewOffset: nil)
        if checkFails { JellyfinRouteStub.sequences["GET /:/progress"] = [(500, ""), (200, "")] }
        JellyfinRouteStub.delays["GET /:/timeline"] = 0.3
        let client = try await makeClient()
        let store = PlaybackReportStore(defaults: defaults)
        let delivery = PlaybackReportDelivery(store: store)

        let live = Task { @MainActor in await delivery.sendStopped(self.stopReport(ticks: 6_000_000_000), client: client) }
        try await waitUntil { !store.reports.isEmpty && !self.timelines().isEmpty }
        let flushCopy = try XCTUnwrap(store.reports.first) // the flush's snapshot, taken mid-send
        _ = await live.value
        JellyfinRouteStub.delays = [:]

        await delivery.deliver(flushCopy, using: client)
        XCTAssertEqual(timelines().count, 1, "the stopped timeline is sent once")
        return store
    }

    @MainActor
    func testStaleFlushCopyOfADeliveredStopSendsNothing() async throws {
        let store = try await liveStopThenStaleFlush(checkFails: false)
        XCTAssertTrue(store.reports.isEmpty)
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/:/progress").count, 1)
    }

    @MainActor
    func testStaleFlushCopyOfAStopAwaitingItsCheckRunsOnlyTheCheck() async throws {
        let store = try await liveStopThenStaleFlush(checkFails: true)
        XCTAssertTrue(store.reports.isEmpty, "the check landed on the retry")
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/:/progress").count, 2)
    }
}
