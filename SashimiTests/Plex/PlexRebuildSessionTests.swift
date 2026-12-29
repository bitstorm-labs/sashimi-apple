import AVFoundation
import XCTest
@testable import Sashimi

/// Records each report as "kind session".
private actor SessionRecordingClient: PlaybackReportingClient {
    private(set) var events: [String] = []
    func reportPlaybackStart(itemId: String, positionTicks: Int64, playSessionId: String?, playMethod: String) async throws {
        events.append("start \(playSessionId ?? "-")")
    }
    func reportPlaybackProgress(itemId: String, positionTicks: Int64, isPaused: Bool, playSessionId: String?) async throws {
        events.append("progress \(playSessionId ?? "-")")
    }
    func reportPlaybackStopped(itemId: String, positionTicks: Int64, playSessionId: String?) async throws {
        events.append("stopped \(playSessionId ?? "-") \(positionTicks)")
    }
    func markPlayed(itemId: String) async throws {
        events.append("markPlayed")
    }
}

/// Task 20c (Bedroom device check): a mid-play stream rebuild on Plex left
/// the outgoing play session "paused" on the server forever. Plex keys
/// sessions by session identifier, so the old one must get a stopped
/// timeline; Jellyfin keys them by device and is left as it was.
@MainActor
final class PlexRebuildSessionTests: XCTestCase {
    private let suite = "PlexRebuildSessionTests-\(UUID().uuidString)"

    override func tearDown() {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func rebuild(kind: ServerKind) async throws -> (events: [String], reporter: PlaybackSessionReporter) {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let recorder = SessionRecordingClient()
        let reporter = PlaybackSessionReporter(
            serverID: "server-1", client: recorder,
            delivery: PlaybackReportDelivery(store: PlaybackReportStore(defaults: defaults))
        )
        let fake = FakeMediaServerClient(kind: kind)
        let item = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"47673","Name":"m","Type":"Movie"}"#.utf8))
        let source = try JSONDecoder().decode(
            MediaSourceInfo.self, from: Data(#"{"Id":"83566","TranscodingUrl":"/video/x.m3u8","MediaStreams":[]}"#.utf8)
        )
        let stream = try XCTUnwrap(URL(string: "http://127.0.0.1:9/x.m3u8"))
        await fake.configure {
            $0.items = ["47673": item]
            $0.playbackInfo = PlaybackInfoResponse(mediaSources: [source], playSessionId: "new-session")
            $0.hlsResolution = JellyfinClient.HLSStreamResolution(url: stream, pinnedVariant: false, pinnedMultivariantPlaylist: nil)
        }
        let viewModel = PlayerViewModel(serverID: "server-1", client: fake, reporter: reporter)
        viewModel.currentItem = item
        viewModel.currentMediaSource = source
        viewModel.playSessionId = "old-session"
        viewModel.player = AVPlayer()
        viewModel.pendingResumeTicks = 60_000_000
        await reporter.start(itemID: item.id, positionTicks: 0, playSessionID: "old-session", playMethod: "Transcode")

        _ = await viewModel.rebuildStream(for: .streamSubtitle(name: "English"))
        XCTAssertEqual(viewModel.playSessionId, "new-session")
        await viewModel.outgoingSessionEndTask?.value
        return (await recorder.events, reporter)
    }

    func testPlexRebuildStopsTheOldSessionOnce() async throws {
        let (events, reporter) = try await rebuild(kind: .plex)
        XCTAssertEqual(events.filter { $0.hasPrefix("stopped") }, ["stopped old-session 60000000"])

        // The item's own lifecycle goes on: leaving still stops the new session.
        await reporter.stopped(itemID: "47673", positionTicks: 70_000_000, playSessionID: "new-session")
        XCTAssertTrue(reporter.lastStoppedReportEndedSession)
    }

    func testJellyfinRebuildSendsNoExtraStop() async throws {
        let (events, _) = try await rebuild(kind: .jellyfin)
        XCTAssertTrue(events.filter { $0.hasPrefix("stopped") }.isEmpty, "\(events)")
    }

    /// Recovery rebuilds the same way and ends the outgoing session too.
    func testPlexRecoveryStopsTheOldSession() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let recorder = SessionRecordingClient()
        let reporter = PlaybackSessionReporter(
            serverID: "server-1", client: recorder,
            delivery: PlaybackReportDelivery(store: PlaybackReportStore(defaults: defaults))
        )
        let item = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"47673","Name":"m","Type":"Movie"}"#.utf8))
        var viewModel: PlayerViewModel?
        viewModel = PlayerViewModel(
            serverID: "server-1", client: FakeMediaServerClient(kind: .plex), reporter: reporter,
            recoverySetup: { _, _, _, _ in viewModel?.playSessionId = "new-session" }
        )
        let model = try XCTUnwrap(viewModel)
        model.currentItem = item
        model.playSessionId = "old-session"
        model.player = AVPlayer()
        model.pendingResumeTicks = 60_000_000
        await reporter.start(itemID: item.id, positionTicks: 0, playSessionID: "old-session", playMethod: "Transcode")

        await model.attemptPlaybackRecovery(reason: "item-failed", itemID: item.id, attempt: model.playbackAttempt)
        await model.outgoingSessionEndTask?.value

        let stops = await recorder.events.filter { $0.hasPrefix("stopped") }
        XCTAssertEqual(stops, ["stopped old-session 60000000"])
    }

    /// Review I1: the old session's stopped report must not hold up the
    /// rebuild (Plex allows 20 s a request). Its call hangs here; the new
    /// stream is set up anyway.
    func testRebuildDoesNotWaitForTheOldSessionsStop() async throws {
        let reporter = HangingEndSessionReporter()
        let fake = FakeMediaServerClient(kind: .plex)
        let item = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"47673","Name":"m","Type":"Movie"}"#.utf8))
        let source = try JSONDecoder().decode(
            MediaSourceInfo.self, from: Data(#"{"Id":"83566","TranscodingUrl":"/video/x.m3u8","MediaStreams":[]}"#.utf8)
        )
        let stream = try XCTUnwrap(URL(string: "http://127.0.0.1:9/x.m3u8"))
        await fake.configure {
            $0.items = ["47673": item]
            $0.playbackInfo = PlaybackInfoResponse(mediaSources: [source], playSessionId: "new-session")
            $0.hlsResolution = JellyfinClient.HLSStreamResolution(url: stream, pinnedVariant: false, pinnedMultivariantPlaylist: nil)
        }
        let viewModel = PlayerViewModel(serverID: "server-1", client: fake, reporter: reporter)
        viewModel.currentItem = item
        viewModel.currentMediaSource = source
        viewModel.playSessionId = "old-session"
        viewModel.player = AVPlayer()

        // Released after 6 s, so a rebuild that waits for it ends (and fails).
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            reporter.release()
        }
        let started = Date()
        _ = await viewModel.rebuildStream(for: .streamSubtitle(name: "English"))

        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "the rebuild didn't wait out the hanging report")
        XCTAssertEqual(viewModel.playSessionId, "new-session")
        XCTAssertEqual(reporter.endedSessions, ["old-session"], "the old session's stop was still sent")
        reporter.release()
    }
}

/// After a rebuild the stopped timeline has already ended the session, so
/// the transcode stop finds nothing (404 on a real server, every time).
/// That is the goal state, not a failure. Other errors still throw.
@MainActor
final class PlexTranscodeStopTests: XCTestCase {
    override func setUp() {
        super.setUp()
        JellyfinRouteStub.reset()
        PlexHTTP.testURLProtocolClasses = [JellyfinRouteStub.self]
    }

    override func tearDown() {
        PlexHTTP.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
        super.tearDown()
    }

    func testStoppingAnAlreadyEndedSessionIsNotAFailure() async throws {
        let client = PlexClient(
            serverID: "server-1", baseURL: try XCTUnwrap(URL(string: "https://plex.example:32400")), token: "server-token",
            accountUUID: "account-uuid", machineIdentifier: "machine-1"
        )
        JellyfinRouteStub.routes["GET /video/:/transcode/universal/stop"] = (404, "")
        try await client.stopActiveEncoding(playSessionId: "ended-session")
        JellyfinRouteStub.routes["GET /video/:/transcode/universal/stop"] = (500, "")
        do {
            try await client.stopActiveEncoding(playSessionId: "ended-session")
            XCTFail("a 500 is still an error")
        } catch {
            XCTAssertEqual(error as? PlexError, .httpStatus(500))
        }
    }
}

/// `endSession` that doesn't return until `release()`.
@MainActor
private final class HangingEndSessionReporter: PlayerPlaybackReporting {
    private(set) var endedSessions: [String] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func reset() {}
    func prepareStopped(itemID: String, positionTicks: Int64, playSessionID: String?) {}
    func start(itemID: String, positionTicks: Int64, playSessionID: String?, playMethod: String) async {}
    func progress(itemID: String, positionTicks: Int64, isPaused: Bool, playSessionID: String?) async {}
    func stopped(itemID: String, positionTicks: Int64, playSessionID: String?) async {}
    func completed(itemID: String, positionTicks: Int64, playSessionID: String?) async {}
    func endSession(itemID: String, positionTicks: Int64, playSessionID: String) async {
        endedSessions.append(playSessionID)
        await withCheckedContinuation { waiting.append($0) }
    }
    func release() {
        waiting.forEach { $0.resume() }
        waiting = []
    }
}
