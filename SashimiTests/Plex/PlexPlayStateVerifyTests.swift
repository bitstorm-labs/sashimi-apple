import XCTest
@testable import Sashimi

// Timeline edge cases found on a real server (task 20e, review round 4).
// Over the LAN connection Plex answered 200 to every timeline but none
// changed play state (no count at a natural end, no resume point); over the
// public connection the same timelines did. The client can't assume either
// way, so it checks and falls back.
extension PlexProgressTests {
    /// `fixture`'s metadata with fields replaced (nil removes one).
    func metadataBody(_ fixture: String, _ edits: [String: Int?]) throws -> String {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: PlexFixture.load(fixture)) as? [String: Any])
        var container = try XCTUnwrap(json["MediaContainer"] as? [String: Any])
        var metadata = try XCTUnwrap(container["Metadata"] as? [[String: Any]])
        for (key, value) in edits { metadata[0][key] = value }
        container["Metadata"] = metadata
        json["MediaContainer"] = container
        return try XCTUnwrap(String(bytes: JSONSerialization.data(withJSONObject: json), encoding: .utf8))
    }

    /// The movie's metadata reads in turn: `viewCounts[0]` first, then the rest.
    private func routeMovieReads(viewCounts: [Int?], viewOffsets: [Int?] = []) throws {
        let reads = try viewCounts.enumerated().map { index, count in
            (200, try metadataBody("metadata-movie", [
                "viewCount": count, "viewOffset": viewOffsets.indices.contains(index) ? viewOffsets[index] : nil
            ]))
        }
        JellyfinRouteStub.sequences["GET /library/metadata/\(movie)"] = reads
    }

    @MainActor
    private func playToTheEnd(_ client: PlexClient) async throws {
        try await client.reportPlaybackStart(itemId: movie, positionTicks: 0, playSessionId: "session-1", playMethod: "Transcode")
        let store = PlaybackReportStore(defaults: defaults)
        await PlaybackReportDelivery(store: store).sendCompletion(
            PendingPlaybackReport(
                serverID: "server-machine-1", itemID: movie, playSessionID: "session-1",
                kind: .completion, positionTicks: 85_800_000_000
            ),
            client: client
        )
        XCTAssertTrue(store.reports.isEmpty)
    }

    private var scrobbles: Int { JellyfinRouteStub.requests("GET", "/:/scrobble").count }

    /// The stopped timeline counted the play (public connection): no scrobble.
    @MainActor
    func testCountedEndSendsNoScrobble() async throws {
        try routeMovieReads(viewCounts: [0, 1])
        try await playToTheEnd(try await makeClient())
        XCTAssertEqual(scrobbles, 0)
    }

    /// It didn't (LAN connection): one scrobble counts it.
    @MainActor
    func testUncountedEndScrobblesOnce() async throws {
        try routeMovieReads(viewCounts: [0, 0])
        try await playToTheEnd(try await makeClient())
        XCTAssertEqual(scrobbles, 1)
    }

    /// A completion delivered by a client that never saw the start (a queued
    /// retry after relaunch) can't compare: it scrobbles, because a rare
    /// double count beats a lost play.
    @MainActor
    func testQueuedCompletionWithoutAStartScrobbles() async throws {
        try routeMovieReads(viewCounts: [1, 1])
        let store = PlaybackReportStore(defaults: defaults)
        await PlaybackReportDelivery(store: store).sendCompletion(
            PendingPlaybackReport(
                serverID: "server-machine-1", itemID: movie, playSessionID: "session-1",
                kind: .completion, positionTicks: 85_800_000_000
            ),
            client: try await makeClient()
        )
        XCTAssertEqual(scrobbles, 1)
    }

    private var progressWrites: [String?] { JellyfinRouteStub.requests("GET", "/:/progress").map { $0.query["time"] } }

    /// A stop at 10 min whose resume point the server didn't save gets it
    /// written with /:/progress.
    func testUnsavedResumePointIsWritten() async throws {
        try routeMovieReads(viewCounts: [1, 1], viewOffsets: [nil, nil])
        let client = try await makeClient()
        try await client.reportPlaybackStopped(itemId: movie, positionTicks: 6_000_000_000, playSessionId: "session-1")
        XCTAssertEqual(progressWrites, ["600000"])
    }

    func testSavedResumePointNeedsNothingMore() async throws {
        try routeMovieReads(viewCounts: [1, 1], viewOffsets: [nil, 595_000])
        let client = try await makeClient()
        try await client.reportPlaybackStopped(itemId: movie, positionTicks: 6_000_000_000, playSessionId: "session-1")
        XCTAssertEqual(progressWrites, [])
    }

    /// Plex ignores /:/progress under about 60 s, and past its watched
    /// threshold a resume point is not wanted: neither checks.
    func testShortOrNearlyFinishedStopsWriteNoResumePoint() async throws {
        try routeMovieReads(viewCounts: [1, 1, 1], viewOffsets: [nil, nil, nil])
        let client = try await makeClient()
        try await client.reportPlaybackStopped(itemId: movie, positionTicks: 300_000_000, playSessionId: "session-1")
        try await client.reportPlaybackStopped(itemId: movie, positionTicks: 80_000_000_000, playSessionId: "session-2")
        XCTAssertEqual(progressWrites, [])
    }

    // MARK: Duration 0 (review round 4, I1)

    /// Plex metadata with duration 0 (not analysed yet): the time is sent
    /// as is and no duration goes with it, so the resume point isn't reset.
    func testZeroDurationSendsTheRealTimeAndNoDuration() async throws {
        JellyfinRouteStub.routes["GET /library/metadata/\(movie)"] = (200, try metadataBody("metadata-movie", ["duration": 0]))
        let client = try await makeClient()
        try await client.reportPlaybackStopped(itemId: movie, positionTicks: 24_000_000_000, playSessionId: "session-1")
        let sent = try XCTUnwrap(timelines().last)
        XCTAssertEqual(sent.query["time"], "2400000")
        XCTAssertNil(sent.query["duration"])
    }
}

// MARK: - A stop past the watched threshold (review round 5, I1)

extension PlexProgressTests {
    private var scrobbleCount: Int { JellyfinRouteStub.requests("GET", "/:/scrobble").count }

    /// The movie's metadata reads in turn (the start read, then re-reads).
    private func routeMovieCounts(_ counts: [Int?]) throws {
        JellyfinRouteStub.sequences["GET /library/metadata/\(movie)"] = try counts.map {
            (200, try metadataBody("metadata-movie", ["viewCount": $0, "viewOffset": nil]))
        }
    }

    private func startThenStop(at ticks: Int64) async throws -> PlexClient {
        let client = try await makeClient()
        try await client.reportPlaybackStart(itemId: movie, positionTicks: 0, playSessionId: "session-1", playMethod: "Transcode")
        try await client.reportPlaybackStopped(itemId: movie, positionTicks: ticks, playSessionId: "session-1")
        return client
    }

    /// Leaving during the credits (93%), which isn't a natural end: on the
    /// LAN the stopped timeline counted nothing, so one scrobble counts it.
    func testCreditsStopNotCountedScrobblesOnce() async throws {
        try routeMovieCounts([0, 0])
        _ = try await startThenStop(at: 80_000_000_000)
        XCTAssertEqual(scrobbleCount, 1)
    }

    /// Over the public connection the timeline counted it: nothing more.
    func testCreditsStopCountedSendsNoScrobble() async throws {
        try routeMovieCounts([0, 1])
        _ = try await startThenStop(at: 80_000_000_000)
        XCTAssertEqual(scrobbleCount, 0)
    }

    /// Under 90% a stop never scrobbles (it only checks the resume point).
    func testStopUnderTheThresholdNeverScrobbles() async throws {
        try routeMovieCounts([0, 0])
        _ = try await startThenStop(at: 6_000_000_000)
        XCTAssertEqual(scrobbleCount, 0)
    }

    /// A rebuild's stop past 90% followed by the natural end counts once.
    @MainActor
    func testStopPastTheThresholdThenNaturalEndCountsOnce() async throws {
        try routeMovieCounts([0, 0])
        let client = try await startThenStop(at: 80_000_000_000)
        await PlaybackReportDelivery(store: PlaybackReportStore(defaults: defaults)).sendCompletion(
            PendingPlaybackReport(
                serverID: "server-machine-1", itemID: movie, playSessionID: "session-2",
                kind: .completion, positionTicks: 85_800_000_000
            ),
            client: client
        )
        XCTAssertEqual(scrobbleCount, 1)
    }
}

// MARK: - The start count is noted even if the start report fails (review m1)

extension PlexProgressTests {
    /// Play 1 noted a count of 0. The item was then finished elsewhere (1).
    /// Play 2's start report fails: the count it noted must be 1, not the
    /// stale 0, or a LAN end (count still 1) reads as counted and the play is
    /// lost.
    func testFailedStartStillNotesTheCurrentCount() async throws {
        JellyfinRouteStub.sequences["GET /library/metadata/\(movie)"] = try [0, 1].map {
            (200, try metadataBody("metadata-movie", ["viewCount": $0, "viewOffset": nil]))
        }
        let client = try await makeClient()
        try await client.reportPlaybackStart(itemId: movie, positionTicks: 0, playSessionId: "play-1", playMethod: "Transcode")
        _ = try await client.getItem(itemId: movie) // play 2's load reads the new count

        JellyfinRouteStub.routes["GET /:/timeline"] = (500, "")
        _ = try? await client.reportPlaybackStart(itemId: movie, positionTicks: 0, playSessionId: "play-2", playMethod: "Transcode")
        JellyfinRouteStub.routes["GET /:/timeline"] = (200, "")

        try await client.reportPlaybackStopped(itemId: movie, positionTicks: 85_800_000_000, playSessionId: "play-2")
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/:/scrobble").count, 1, "count unchanged since play 2's load")
    }
}
