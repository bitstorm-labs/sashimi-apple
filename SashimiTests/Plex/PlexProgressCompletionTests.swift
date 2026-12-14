import XCTest
@testable import Sashimi

// The end of playback and clearing a resume point on Plex (task 20), split
// from PlexProgressTests.swift for length; same fixtures and stubs.

// MARK: - End of playback

extension PlexProgressTests {
    /// Plex scrobbles on its own when the stopped timeline is past its
    /// watched threshold (90%), so the completion must not scrobble again:
    /// one natural end is one play.
    @MainActor
    func testNaturalEndCountsOnePlay() async throws {
        try routeMetadata()
        let client = try await makeClient()
        let store = PlaybackReportStore(defaults: defaults)
        // 8_577_000 of 8_580_000 ms: the very end of the movie.
        await PlaybackReportDelivery(store: store).sendCompletion(
            PendingPlaybackReport(
                serverID: "server-machine-1", itemID: movie, playSessionID: "session-1",
                kind: .completion, positionTicks: 85_770_000_000
            ),
            client: client
        )
        XCTAssertEqual(timelines().map { $0.query["state"] }, ["stopped"])
        XCTAssertTrue(JellyfinRouteStub.requests("GET", "/:/scrobble").isEmpty, "the stopped timeline already scrobbled")
        XCTAssertTrue(store.reports.isEmpty)
    }

    /// A completion short of Plex's threshold (credits skipped early) still
    /// marks the item watched with one explicit scrobble.
    @MainActor
    func testCompletionShortOfThresholdScrobblesOnce() async throws {
        try routeMetadata()
        let client = try await makeClient()
        let store = PlaybackReportStore(defaults: defaults)
        // 6_000_000 of 8_580_000 ms: 70%.
        await PlaybackReportDelivery(store: store).sendCompletion(
            PendingPlaybackReport(
                serverID: "server-machine-1", itemID: movie, playSessionID: "session-1",
                kind: .completion, positionTicks: 60_000_000_000
            ),
            client: client
        )
        XCTAssertEqual(timelines().map { $0.query["state"] }, ["stopped"])
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/:/scrobble").count, 1)
        XCTAssertTrue(store.reports.isEmpty)
    }
}

// MARK: - Clearing a resume point when a write fails (review round 1)

extension PlexProgressTests {
    /// `id`'s metadata with its watch state replaced.
    private func routeState(_ id: String, fixture: String, viewCount: Int, viewOffset: Int) throws {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: PlexFixture.load(fixture)) as? [String: Any])
        var container = try XCTUnwrap(json["MediaContainer"] as? [String: Any])
        var metadata = try XCTUnwrap(container["Metadata"] as? [[String: Any]])
        metadata[0]["viewCount"] = viewCount
        metadata[0]["viewOffset"] = viewOffset
        container["Metadata"] = metadata
        json["MediaContainer"] = container
        let body = try XCTUnwrap(String(bytes: JSONSerialization.data(withJSONObject: json), encoding: .utf8))
        JellyfinRouteStub.routes["GET /library/metadata/\(id)"] = (200, body)
    }

    /// The server's (viewCount, viewOffset) after the recorded writes, each
    /// path answering `answers[path]` in turn (200 once they run out). An
    /// unscrobble is not assumed to clear the resume point.
    private func replay(from start: (count: Int, offset: Int), answers: [String: [Int]]) -> [Int] {
        var state = start
        var remaining = answers
        for request in JellyfinRouteStub.recorded where ["/:/scrobble", "/:/unscrobble", "/:/progress"].contains(request.path) {
            var queue = remaining[request.path] ?? []
            let status = queue.isEmpty ? 200 : queue.removeFirst()
            remaining[request.path] = queue
            guard (200..<300).contains(status) else { continue }
            switch request.path {
            case "/:/scrobble": state = (state.count + 1, 0)
            case "/:/unscrobble": state.count = 0
            default:
                let time = Int(request.query["time"] ?? "") ?? 0
                if time >= 60_000 { state.offset = time }
            }
        }
        return [state.count, state.offset]
    }

    private func answer(_ path: String, _ statuses: [Int]) {
        JellyfinRouteStub.sequences["GET \(path)"] = statuses.map { ($0, "") }
    }

    /// Watched twice, resume point at 209 s. The scrobble after the
    /// unscrobble fails, and so does its retry: the item is put back (two
    /// scrobbles, the resume point) and the error reaches the caller, whose
    /// "nothing was cleared" is then true.
    func testWatchedItemIsPutBackWhenTheScrobbleFails() async throws {
        try routeState(movie, fixture: "metadata-movie", viewCount: 2, viewOffset: 209_000)
        let answers = ["/:/scrobble": [500, 500, 200, 200]]
        answer("/:/scrobble", answers["/:/scrobble"] ?? [])
        let client = try await makeClient()
        do {
            try await client.setPlaybackPosition(itemId: movie, ticks: 0)
            XCTFail("a clear that didn't happen must throw")
        } catch {}
        XCTAssertEqual(replay(from: (2, 209_000), answers: answers), [2, 209_000], "back where it started")
        XCTAssertEqual(libraryWrites().first, "/:/unscrobble \(movie)")
    }

    /// Unwatched, resume point at 209 s. The unscrobble after the scrobble
    /// fails twice: the item is unscrobbled again and its point put back.
    func testUnwatchedItemIsPutBackWhenTheUnscrobbleFails() async throws {
        try routeState(episode, fixture: "metadata-episode-dv", viewCount: 0, viewOffset: 209_000)
        let answers = ["/:/unscrobble": [500, 500, 200]]
        answer("/:/unscrobble", answers["/:/unscrobble"] ?? [])
        let client = try await makeClient()
        do {
            try await client.setPlaybackPosition(itemId: episode, ticks: 0)
            XCTFail("a clear that didn't happen must throw")
        } catch {}
        XCTAssertEqual(replay(from: (0, 209_000), answers: answers), [0, 209_000], "back where it started")
    }

    /// One failed second write is retried, and the clear completes.
    func testSecondWriteIsRetriedOnce() async throws {
        try routeState(episode, fixture: "metadata-episode-dv", viewCount: 0, viewOffset: 209_000)
        answer("/:/unscrobble", [500, 200])
        let client = try await makeClient()
        try await client.setPlaybackPosition(itemId: episode, ticks: 0)
        XCTAssertEqual(replay(from: (0, 209_000), answers: ["/:/unscrobble": [500, 200]]), [0, 0], "cleared, still unwatched")
        XCTAssertEqual(libraryWrites(), ["/:/scrobble \(episode)", "/:/unscrobble \(episode)", "/:/unscrobble \(episode)"])
    }
}

// MARK: - Timeline time never past the duration (task 20d)

extension PlexProgressTests {
    /// AVPlayer's end can be a second past Plex's duration; Plex answers 400
    /// "Time value greater than duration" and counts nothing. The time sent
    /// is clamped to the duration sent with it.
    func testStoppedTimelinePastTheDurationSendsTheDuration() async throws {
        try routeMetadata()
        let client = try await makeClient()
        // 8_581_344 ms against the movie's 8_580_000.
        try await client.reportPlaybackStopped(itemId: movie, positionTicks: 85_813_440_000, playSessionId: "session-1")
        let sent = try XCTUnwrap(timelines().last)
        XCTAssertEqual(sent.query["duration"], "8580000")
        XCTAssertEqual(sent.query["time"], "8580000")
    }
}
