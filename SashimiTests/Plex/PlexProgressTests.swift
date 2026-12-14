import XCTest
@testable import Sashimi

/// `PlexClient`'s writes (timeline, scrobble, progress) and, in DEBUG, the
/// progress journal that records each item's watch state before the first
/// write so `scripts/plex-progress-journal` can put it back.
///
/// Fixtures: the movie (47673) is watched once (viewCount 1, lastViewedAt
/// 1700000000, no resume point, duration 8580000 ms); the episode (47783) is
/// unwatched (duration 2460000 ms).
final class PlexProgressTests: XCTestCase {
    private let suite = "PlexProgressTests-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite) ?? .standard
    private let token = "server-token"
    private let movie = "47673"
    private let episode = "47783"
    private let timeline = "/:/timeline"
    private let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    private let journalDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("PlexProgressTests-\(UUID().uuidString)", isDirectory: true)

    override func setUp() {
        super.setUp()
        JellyfinRouteStub.reset()
        PlexHTTP.testURLProtocolClasses = [JellyfinRouteStub.self]
        JellyfinRouteStub.routes["GET \(timeline)"] = (200, "")
        JellyfinRouteStub.routes["GET /:/scrobble"] = (200, "")
        JellyfinRouteStub.routes["GET /:/unscrobble"] = (200, "")
        JellyfinRouteStub.routes["GET /:/progress"] = (200, "")
    }

    override func tearDown() {
        PlexHTTP.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: journalDirectory)
        super.tearDown()
    }

    private func makeClient(machine: String = "machine-1", account: String = "account-uuid") async throws -> PlexClient {
        let clock = self.clock
        let client = PlexClient(
            serverID: "server-\(machine)", baseURL: try XCTUnwrap(URL(string: "https://plex.example:32400")),
            token: token, accountUUID: account, machineIdentifier: machine, defaults: defaults,
            now: { clock.now }
        )
        #if DEBUG
        await client.setProgressJournal(sharedTestJournal)
        #endif
        return client
    }

    #if DEBUG
    private lazy var sharedTestJournal = PlexProgressJournal(directory: journalDirectory, now: { [clock] in clock.now })
    #endif

    private func routeMetadata() throws {
        for (id, fixture) in [(movie, "metadata-movie"), (episode, "metadata-episode-dv")] {
            JellyfinRouteStub.routes["GET /library/metadata/\(id)"] =
                (200, try XCTUnwrap(String(bytes: PlexFixture.load(fixture), encoding: .utf8)))
        }
    }

    private func timelines() -> [JellyfinRouteStub.Recorded] {
        JellyfinRouteStub.requests("GET", timeline)
    }

    // MARK: Timeline

    func testStartSendsPlayingTimelineWithMs() async throws {
        try routeMetadata()
        let client = try await makeClient()
        try await client.reportPlaybackStart(
            itemId: movie, positionTicks: 6_000_000_000, playSessionId: "session-1", playMethod: "DirectPlay"
        )

        let sent = try XCTUnwrap(timelines().first)
        XCTAssertEqual(timelines().count, 1)
        XCTAssertEqual(sent.query["ratingKey"], movie)
        XCTAssertEqual(sent.query["key"], "/library/metadata/\(movie)")
        XCTAssertEqual(sent.query["state"], "playing")
        XCTAssertEqual(sent.query["time"], "600000")
        XCTAssertEqual(sent.query["duration"], "8580000", "duration comes from the item's metadata")
        XCTAssertEqual(sent.headers["X-Plex-Session-Identifier"], "session-1")
        XCTAssertEqual(sent.headers["X-Plex-Token"], token)
        XCTAssertFalse(sent.url.contains(token), "the token travels in a header, never the URL")
    }

    func testDurationIsFetchedOnceAndReusedFromGetItem() async throws {
        try routeMetadata()
        let client = try await makeClient()
        _ = try await client.getItem(itemId: movie)
        let lookups = JellyfinRouteStub.requests("GET", "/library/metadata/\(movie)").count
        try await client.reportPlaybackStart(itemId: movie, positionTicks: 0, playSessionId: "s", playMethod: "DirectPlay")
        clock.advance(by: 11)
        try await client.reportPlaybackProgress(itemId: movie, positionTicks: 10, isPaused: false, playSessionId: "s")

        XCTAssertEqual(timelines().map { $0.query["duration"] }, ["8580000", "8580000"])
        #if DEBUG
        // The journal's own lookup (before the first write) is the only extra one.
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/library/metadata/\(movie)").count, lookups + 1)
        #else
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/library/metadata/\(movie)").count, lookups)
        #endif
    }

    func testProgressThrottledToTenSeconds() async throws {
        try routeMetadata()
        let client = try await makeClient()
        try await client.reportPlaybackProgress(itemId: movie, positionTicks: 10_000_000, isPaused: false, playSessionId: "s")
        clock.advance(by: 3)
        try await client.reportPlaybackProgress(itemId: movie, positionTicks: 40_000_000, isPaused: false, playSessionId: "s")
        XCTAssertEqual(timelines().count, 1, "a second playing report within 10 s is dropped")

        clock.advance(by: 1)
        try await client.reportPlaybackProgress(itemId: movie, positionTicks: 50_000_000, isPaused: true, playSessionId: "s")
        XCTAssertEqual(timelines().map { $0.query["state"] }, ["playing", "paused"], "a state change is always sent")

        clock.advance(by: 10)
        try await client.reportPlaybackProgress(itemId: movie, positionTicks: 50_000_000, isPaused: true, playSessionId: "s")
        XCTAssertEqual(timelines().count, 3, "the same state is sent again once 10 s have passed")
        XCTAssertEqual(PlexClient.timelineInterval, .seconds(10))
    }

    func testOverlappingSameStateReportsSendOnce() async throws {
        try routeMetadata()
        JellyfinRouteStub.delays["GET \(timeline)"] = 0.3
        let client = try await makeClient()
        async let live: Void = client.reportPlaybackProgress(itemId: movie, positionTicks: 1, isPaused: false, playSessionId: "s")
        async let flush: Void = client.reportPlaybackProgress(itemId: movie, positionTicks: 2, isPaused: false, playSessionId: "s")
        _ = try await (live, flush)
        XCTAssertEqual(timelines().count, 1, "the second report overlapped the first and is dropped")
    }

    func testFailedTimelineIsNotCountedForTheThrottle() async throws {
        try routeMetadata()
        let client = try await makeClient()
        JellyfinRouteStub.routes["GET \(timeline)"] = (500, "")
        do {
            try await client.reportPlaybackProgress(itemId: movie, positionTicks: 1, isPaused: false, playSessionId: "s")
            XCTFail("a 500 must throw so the durable store retries")
        } catch {}
        JellyfinRouteStub.routes["GET \(timeline)"] = (200, "")
        clock.advance(by: 2)
        try await client.reportPlaybackProgress(itemId: movie, positionTicks: 2, isPaused: false, playSessionId: "s")
        XCTAssertEqual(timelines().count, 2, "the retry is sent, not dropped by the throttle")
    }

    func testStoppedAlwaysSent() async throws {
        try routeMetadata()
        let client = try await makeClient()
        try await client.reportPlaybackStart(itemId: movie, positionTicks: 0, playSessionId: "s", playMethod: "Transcode")
        clock.advance(by: 1)
        try await client.reportPlaybackStart(itemId: movie, positionTicks: 0, playSessionId: "s", playMethod: "Transcode")
        clock.advance(by: 1)
        try await client.reportPlaybackStopped(itemId: movie, positionTicks: 30_000_000, playSessionId: "s")
        clock.advance(by: 1)
        try await client.reportPlaybackStopped(itemId: movie, positionTicks: 30_000_000, playSessionId: "s")

        XCTAssertEqual(timelines().map { $0.query["state"] }, ["playing", "playing", "stopped", "stopped"])
        XCTAssertEqual(timelines().last?.query["time"], "3000")
    }

    func testSectionIdIsNeverWrittenTo() async throws {
        let client = try await makeClient()
        do {
            try await client.reportPlaybackStart(
                itemId: PlexTranslator.sectionIdPrefix + "1", positionTicks: 0, playSessionId: nil, playMethod: "DirectPlay"
            )
            XCTFail("a section id is not an item")
        } catch {
            XCTAssertEqual(error as? PlexError, .unsupported)
        }
        XCTAssertTrue(JellyfinRouteStub.recorded.isEmpty)
    }

    // MARK: Watched state

    func testMarkPlayedScrobbles() async throws {
        try routeMetadata()
        let client = try await makeClient()
        try await client.markPlayed(itemId: episode)
        let scrobble = try XCTUnwrap(JellyfinRouteStub.requests("GET", "/:/scrobble").first)
        XCTAssertEqual(scrobble.query["key"], episode)
        XCTAssertEqual(scrobble.query["identifier"], "com.plexapp.plugins.library")

        try await client.markUnplayed(itemId: episode)
        let unscrobble = try XCTUnwrap(JellyfinRouteStub.requests("GET", "/:/unscrobble").first)
        XCTAssertEqual(unscrobble.query["key"], episode)
        XCTAssertEqual(unscrobble.query["identifier"], "com.plexapp.plugins.library")
    }

    func testRefusedScrobbleThrows() async throws {
        try routeMetadata()
        JellyfinRouteStub.routes["GET /:/scrobble"] = (403, "")
        let client = try await makeClient()
        do {
            try await client.markPlayed(itemId: episode)
            XCTFail("a refused write must not count as done")
        } catch {
            XCTAssertEqual(error as? PlexError, .httpStatus(403))
        }
    }

    func testSetPositionUsesProgressEndpoint() async throws {
        try routeMetadata()
        let client = try await makeClient()
        try await client.setPlaybackPosition(itemId: movie, ticks: 1_200_000_000)
        let progress = try XCTUnwrap(JellyfinRouteStub.requests("GET", "/:/progress").first)
        XCTAssertEqual(progress.query["key"], movie)
        XCTAssertEqual(progress.query["identifier"], "com.plexapp.plugins.library")
        XCTAssertEqual(progress.query["time"], "120000")
        XCTAssertEqual(progress.query["state"], "stopped")
    }

    /// The library writes sent, in order, as "path key".
    private func libraryWrites() -> [String] {
        JellyfinRouteStub.recorded
            .filter { ["/:/scrobble", "/:/unscrobble", "/:/progress"].contains($0.path) }
            .map { "\($0.path) \($0.query["key"] ?? "")" }
    }

    /// Plex ignores `/:/progress` below about 60 s, so `time=0` never cleared
    /// a resume point (task 20, B5). A scrobble does; on a watched item an
    /// unscrobble first keeps the result at one watched play.
    func testClearingPositionOfWatchedItemKeepsItWatched() async throws {
        try routeMetadata()
        let client = try await makeClient()
        try await client.setPlaybackPosition(itemId: movie, ticks: 0)
        XCTAssertEqual(libraryWrites(), ["/:/unscrobble \(movie)", "/:/scrobble \(movie)"], "ends watched, no resume point")
    }

    /// An unwatched item: the scrobble clears the resume point, the
    /// unscrobble after it puts it back to unwatched.
    func testClearingPositionOfUnwatchedItemKeepsItUnwatched() async throws {
        try routeMetadata()
        let client = try await makeClient()
        try await client.setPlaybackPosition(itemId: episode, ticks: 0)
        XCTAssertEqual(libraryWrites(), ["/:/scrobble \(episode)", "/:/unscrobble \(episode)"], "ends unwatched, no resume point")
    }

    // MARK: Forwarding

    func testNextUpEpisodeForwardsToNextUp() async throws {
        JellyfinRouteStub.routes["GET /library/metadata/100/allLeaves"] =
            (200, try XCTUnwrap(String(bytes: PlexFixture.load("children-episodes"), encoding: .utf8)))
        let client = try await makeClient()
        let next = try await client.nextUpEpisode(seriesId: "100")
        XCTAssertNotNil(next)
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/library/metadata/100/allLeaves").first?.query["unwatched"], "1")
    }
}

// MARK: - Journal (DEBUG only)

#if DEBUG
extension PlexProgressTests {
    func testJournalRecordsBeforeFirstWriteOnly() async throws {
        try routeMetadata()
        let client = try await makeClient()
        try await client.reportPlaybackStart(itemId: movie, positionTicks: 0, playSessionId: "s", playMethod: "DirectPlay")
        clock.advance(by: 11)
        try await client.reportPlaybackProgress(itemId: movie, positionTicks: 1, isPaused: true, playSessionId: "s")
        try await client.markPlayed(itemId: movie)

        let order = JellyfinRouteStub.recorded.map(\.path)
        XCTAssertEqual(order, ["/library/metadata/\(movie)", timeline, timeline, "/:/scrobble"],
                       "one lookup, before the first write and never again")

        let journalFile = await sharedTestJournal.contents(serverMachineIdentifier: "machine-1")
        let file = try XCTUnwrap(journalFile)
        XCTAssertEqual(file.entries[movie], PlexProgressJournal.Entry(
            ratingKey: movie, title: "Title 6", type: "movie", viewCount: 1, viewOffsetMs: nil, lastViewedAt: 1_700_000_000
        ))
        XCTAssertEqual(file.serverMachineIdentifier, "machine-1")
        XCTAssertEqual(file.accountUUID, "account-uuid")
    }

    func testJournalKeepsSessionStartAcrossItems() async throws {
        try routeMetadata()
        let client = try await makeClient()
        let start = clock.now
        try await client.markPlayed(itemId: episode)
        clock.advance(by: 600)
        try await client.setPlaybackPosition(itemId: movie, ticks: 1_200_000_000)

        let journalFile = await sharedTestJournal.contents(serverMachineIdentifier: "machine-1")
        let file = try XCTUnwrap(journalFile)
        XCTAssertEqual(file.sessionStart, Int(start.timeIntervalSince1970))
        XCTAssertEqual(Set(file.entries.keys), [movie, episode])
        XCTAssertEqual(file.entries[episode]?.viewCount, 0, "an unwatched item records zero plays")
    }

    func testJournalIsOneFilePerServer() async throws {
        try routeMetadata()
        let first = try await makeClient(machine: "machine-1")
        let second = try await makeClient(machine: "machine-2")
        try await first.markPlayed(itemId: movie)
        try await second.markPlayed(itemId: movie)

        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/library/metadata/\(movie)").count, 2,
                       "the same ratingKey on another server is another item")
        let files = try FileManager.default.contentsOfDirectory(atPath: journalDirectory.path).sorted()
        XCTAssertEqual(files, ["plex-progress-journal-machine-1.json", "plex-progress-journal-machine-2.json"])
        let secondFile = await sharedTestJournal.contents(serverMachineIdentifier: "machine-2")
        XCTAssertEqual(secondFile?.serverMachineIdentifier, "machine-2")
    }

    func testJournalFileSurvivesANewJournalInstance() async throws {
        try routeMetadata()
        let client = try await makeClient()
        try await client.markPlayed(itemId: movie)
        // A relaunch: a fresh journal reads the file and does not record again.
        let relaunched = PlexProgressJournal(directory: journalDirectory, now: { [clock] in clock.now })
        await client.setProgressJournal(relaunched)
        try await client.markUnplayed(itemId: movie)
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/library/metadata/\(movie)").count, 1)
    }

    func testWriteIsNotSentWhenTheBeforeStateCannotBeRead() async throws {
        JellyfinRouteStub.routes["GET /library/metadata/\(movie)"] = (500, "")
        let client = try await makeClient()
        do {
            try await client.markPlayed(itemId: movie)
            XCTFail("without a journal entry the write must not go out")
        } catch {}
        XCTAssertTrue(JellyfinRouteStub.requests("GET", "/:/scrobble").isEmpty)
        let contents = await sharedTestJournal.contents(serverMachineIdentifier: "machine-1")
        XCTAssertNil(contents)
    }

    func testUnreadableJournalIsNeverOverwritten() async throws {
        try routeMetadata()
        try FileManager.default.createDirectory(at: journalDirectory, withIntermediateDirectories: true)
        let path = journalDirectory.appendingPathComponent("plex-progress-journal-machine-1.json")
        try Data("not json".utf8).write(to: path)
        let client = try await makeClient()
        do {
            try await client.markPlayed(itemId: movie)
            XCTFail("an unreadable journal blocks writes")
        } catch {}
        XCTAssertTrue(JellyfinRouteStub.requests("GET", "/:/scrobble").isEmpty)
        XCTAssertEqual(try Data(contentsOf: path), Data("not json".utf8))
    }

    func testJournalOfAnotherAccountBlocksWrites() async throws {
        try routeMetadata()
        let owner = try await makeClient(account: "owner-uuid")
        try await owner.markPlayed(itemId: movie)
        let friend = try await makeClient(account: "friend-uuid")
        do {
            try await friend.markPlayed(itemId: episode)
            XCTFail("one journal file holds one account's state")
        } catch {}
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/:/scrobble").count, 1)
    }

    func testEmptyMachineIdentifierBlocksWrites() async throws {
        try routeMetadata()
        let client = try await makeClient(machine: "")
        do {
            try await client.markPlayed(itemId: movie)
            XCTFail("no machine id means no journal file to restore from")
        } catch {}
        XCTAssertTrue(JellyfinRouteStub.requests("GET", "/:/scrobble").isEmpty)
    }

    func testConcurrentFirstWritesFetchOnce() async throws {
        let journal = PlexProgressJournal(directory: journalDirectory, now: { [clock] in clock.now })
        let fetches = Counter()
        let metadata = try XCTUnwrap(
            JSONDecoder().decode(PlexResponse<PlexMediaContainer>.self, from: PlexFixture.load("metadata-movie"))
                .mediaContainer.metadata?.first
        )
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<5 {
                group.addTask {
                    try await journal.recordIfNeeded(
                        PlexProgressJournal.Owner(
                            serverMachineIdentifier: "machine-1", accountUUID: "account-uuid", clientIdentifier: "device"
                        ),
                        ratingKey: "47673"
                    ) {
                        fetches.increment()
                        try await Task.sleep(for: .milliseconds(50))
                        return metadata
                    }
                }
            }
            try await group.waitForAll()
        }
        XCTAssertEqual(fetches.value, 1)
        let file = await journal.contents(serverMachineIdentifier: "machine-1")
        XCTAssertEqual(file?.entries.count, 1)
    }
}
#endif

/// A settable clock for the timeline throttle and the journal's session start.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) { current = start }

    var now: Date { lock.withLock { current } }

    func advance(by seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

// MARK: - Journal: containers and device (DEBUG only)

#if DEBUG
extension PlexProgressTests {
    private var season: String { "47782" }

    /// The season's episodes, with the first one already watched twice and resumed.
    private func routeSeason() throws {
        JellyfinRouteStub.routes["GET /library/metadata/\(season)"] = (200, """
        {"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"\(season)","type":"season","title":"Season 1"}]}}
        """)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: PlexFixture.load("children-episodes")) as? [String: Any])
        var container = try XCTUnwrap(json["MediaContainer"] as? [String: Any])
        var episodes = try XCTUnwrap(container["Metadata"] as? [[String: Any]])
        episodes[0]["viewCount"] = 2
        episodes[0]["viewOffset"] = 1234
        episodes[0]["lastViewedAt"] = 1_690_000_000
        container["Metadata"] = episodes
        json["MediaContainer"] = container
        let body = try XCTUnwrap(String(bytes: JSONSerialization.data(withJSONObject: json), encoding: .utf8))
        JellyfinRouteStub.routes["GET /library/metadata/\(season)/children"] = (200, body)
        JellyfinRouteStub.routes["GET /library/metadata/47781/allLeaves"] = (200, body)
    }

    func testScrobblingASeasonJournalsEveryEpisodeBeforeTheWrite() async throws {
        try routeSeason()
        JellyfinRouteStub.delays["GET /:/scrobble"] = 0.5
        let client = try await makeClient()
        let write = Task { try await client.markPlayed(itemId: season) }
        // Read the journal while the scrobble is still in flight.
        let deadline = Date().addingTimeInterval(5)
        while JellyfinRouteStub.requests("GET", "/:/scrobble").isEmpty, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/:/scrobble").first?.query["key"], season)
        let inFlight = await sharedTestJournal.contents(serverMachineIdentifier: "machine-1")
        try await write.value

        let file = try XCTUnwrap(inFlight)
        let episodes = ["47783", "47785", "47786", "47787", "47788", "47789"]
        XCTAssertEqual(Set(file.entries.keys), Set(episodes + [season]))
        XCTAssertEqual(file.entries[season]?.isContainer, true, "restore skips the season itself")
        XCTAssertEqual(file.entries["47783"], PlexProgressJournal.Entry(
            ratingKey: "47783", title: try XCTUnwrap(file.entries["47783"]?.title), type: "episode",
            viewCount: 2, viewOffsetMs: 1234, lastViewedAt: 1_690_000_000
        ))
        XCTAssertEqual(file.entries["47785"]?.viewCount, 0)
        XCTAssertEqual(file.entries.values.filter { !$0.isContainer }.count, episodes.count)
        XCTAssertEqual(JellyfinRouteStub.recorded.map(\.path),
                       ["/library/metadata/\(season)", "/library/metadata/\(season)/children", "/:/scrobble"])
    }

    func testUnscrobblingAShowJournalsItsLeaves() async throws {
        try routeSeason()
        JellyfinRouteStub.routes["GET /library/metadata/47781"] =
            (200, try XCTUnwrap(String(bytes: PlexFixture.load("metadata-show"), encoding: .utf8)))
        let client = try await makeClient()
        try await client.markUnplayed(itemId: "47781")
        let file = await sharedTestJournal.contents(serverMachineIdentifier: "machine-1")
        XCTAssertEqual(file?.entries["47781"]?.type, "show")
        XCTAssertEqual(file?.entries["47783"]?.viewCount, 2)
        XCTAssertEqual(file?.entries.count, 7)
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/library/metadata/47781/allLeaves").count, 1)
    }

    func testContainerWriteIsNotSentWhenItsEpisodesCannotBeListed() async throws {
        try routeSeason()
        JellyfinRouteStub.routes["GET /library/metadata/\(season)/children"] = (500, "")
        let client = try await makeClient()
        do {
            try await client.markPlayed(itemId: season)
            XCTFail("the episodes' state must be recorded before the season is scrobbled")
        } catch {}
        XCTAssertTrue(JellyfinRouteStub.requests("GET", "/:/scrobble").isEmpty)
    }

    func testJournalRecordsTheDeviceClientIdentifier() async throws {
        try routeMetadata()
        let client = try await makeClient()
        try await client.markPlayed(itemId: movie)
        let file = await sharedTestJournal.contents(serverMachineIdentifier: "machine-1")
        XCTAssertEqual(file?.clientIdentifier, PlexClientIdentity.identifier(defaults: defaults))
        XCTAssertFalse(file?.clientIdentifier.isEmpty ?? true)
    }
}
#endif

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
