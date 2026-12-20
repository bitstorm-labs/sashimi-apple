import XCTest
@testable import Sashimi

/// The player's stream info chip on Plex (#955): `PlexClient.getOwnSession()`
/// answers for the current play, from the live `/status/sessions` entry when
/// the token may read it, else from the decision `getPlaybackInfo` received.
///
/// The `/status/sessions` bodies are hand-built in the shape Plex documents
/// (`Metadata[]` with `Session`, `Player` and `TranscodeSession`); there is no
/// recorded fixture of that endpoint.
@MainActor
final class PlexStreamInfoTests: XCTestCase {
    private let suite = "PlexStreamInfoTests-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite) ?? .standard
    private let base = "https://plex.example:32400"
    private let itemId = "47673"
    private let partId = "83566"
    private let sessionsPath = "/status/sessions"
    private let journalDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("PlexStreamInfoTests-\(UUID().uuidString)", isDirectory: true)

    override func setUp() {
        super.setUp()
        JellyfinRouteStub.reset()
        PlexHTTP.testURLProtocolClasses = [JellyfinRouteStub.self]
    }

    override func tearDown() {
        PlexHTTP.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: journalDirectory)
        super.tearDown()
    }

    private func makeClient() async throws -> PlexClient {
        // A measured fast link, so Auto's cap never stands between the
        // fixture's source and direct play.
        let baseURL = try XCTUnwrap(URL(string: base))
        let fastLink = BandwidthMeasurementStore(defaults: defaults)
        fastLink.record(bitsPerSecond: 500_000_000, for: baseURL)
        let client = PlexClient(
            serverID: "server-1", baseURL: baseURL, token: "server-token",
            accountUUID: "account-uuid", machineIdentifier: "machine-1", defaults: defaults, bandwidthStore: fastLink
        )
        #if DEBUG
        await client.setProgressJournal(PlexProgressJournal(directory: journalDirectory))
        #endif
        return client
    }

    private func routeMovie(decision: String) throws {
        let metadata = try XCTUnwrap(String(bytes: PlexFixture.load("metadata-movie"), encoding: .utf8))
        let decisionBody = try XCTUnwrap(String(bytes: PlexFixture.load(decision), encoding: .utf8))
        JellyfinRouteStub.routes["GET /library/metadata/\(itemId)"] = (200, metadata)
        JellyfinRouteStub.routes["GET /video/:/transcode/universal/decision"] = (200, decisionBody)
    }

    /// Plays the movie; the fixture is an MKV, so `.mpv` is the engine that
    /// can ask for direct play.
    @discardableResult
    private func play(_ client: PlexClient, engine: PlaybackEngineKind = .mpv) async throws -> String {
        let response = try await client.getPlaybackInfo(
            itemId: itemId, itemType: .movie, engine: engine, maxBitrate: nil, maxWidth: nil,
            forceDirectPlay: false, forceTranscode: false,
            allowVideoStreamCopy: true, allowAudioStreamCopy: true, tracks: nil
        )
        return try XCTUnwrap(response.playSessionId)
    }

    private struct Transcode {
        let key: String
        let video: String
        let audio: String
        let width: Int
        let height: Int
        let codec: String
    }

    /// One `/status/sessions` entry. `transcode` nil = a direct play.
    private func sessionEntry(
        ratingKey: String, sessionId: String, machineIdentifier: String,
        transcode: Transcode?,
        bitrateKbps: Int = 8000
    ) -> String {
        let transcodeJSON = transcode.map { t in
            """
            , "TranscodeSession": {"key": "\(t.key)", "videoDecision": "\(t.video)", "audioDecision": "\(t.audio)",
              "videoCodec": "\(t.codec)", "audioCodec": "aac", "width": \(t.width), "height": \(t.height),
              "protocol": "hls", "container": "mpegts"}
            """
        } ?? ""
        return """
        {"ratingKey": "\(ratingKey)", "type": "movie", "sessionKey": "12",
         "Media": [{"bitrate": \(bitrateKbps), "videoCodec": "h264", "width": 1920, "height": 1080,
                    "Part": [{"decision": "\(transcode == nil ? "directplay" : "transcode")"}]}],
         "Session": {"id": "\(sessionId)", "bandwidth": 9000, "location": "lan"},
         "Player": {"machineIdentifier": "\(machineIdentifier)", "product": "Sashimi", "state": "playing"}
         \(transcodeJSON)}
        """
    }

    private func routeSessions(_ entries: [String]) {
        JellyfinRouteStub.routes["GET \(sessionsPath)"] =
            (200, #"{"MediaContainer": {"size": \#(entries.count), "Metadata": [\#(entries.joined(separator: ","))]}}"#)
    }

    private var ourClientIdentifier: String { PlexClientIdentity.identifier(defaults: defaults) }

    // MARK: - Fallback: the remembered decision

    func testDirectPlayWithoutSessionsAccessShowsDirectPlay() async throws {
        try routeMovie(decision: "decision-directplay")
        JellyfinRouteStub.routes["GET \(sessionsPath)"] = (401, "")
        let client = try await makeClient()
        let failures = FailureRecorder()
        await client.setOnFailure { await failures.record($0) }
        try await play(client)

        let session = try await client.getOwnSession()
        XCTAssertEqual(session?.playState?.playMethod, "DirectPlay")
        XCTAssertEqual(session?.nowPlayingItemId?.id, itemId)

        // End to end through the player's chip.
        let viewModel = PlayerViewModel(serverID: "server-1", client: client)
        await viewModel.refreshStreamInfo()
        XCTAssertEqual(viewModel.streamInfo?.method, .directPlay)

        let reported = await failures.all
        XCTAssertTrue(reported.isEmpty, "a non-admin 401 on /status/sessions is no sign-in failure")
        XCTAssertFalse(JellyfinRouteStub.requests("GET", sessionsPath).isEmpty, "the live view is asked first")
    }

    func testTranscodeWithoutSessionsAccessFallsBackToTheDecision() async throws {
        try routeMovie(decision: "decision-transcode")
        JellyfinRouteStub.routes["GET \(sessionsPath)"] = (401, "")
        let client = try await makeClient()
        try await play(client)

        let viewModel = PlayerViewModel(serverID: "server-1", client: client)
        await viewModel.refreshStreamInfo()
        // decision-transcode: Media 1280×536 h264 at 3762 kbps.
        XCTAssertEqual(viewModel.streamInfo?.method, .transcode)
        XCTAssertEqual(viewModel.streamInfo?.detail, "720p H264 3.8 Mbps")
    }

    // MARK: - Live: /status/sessions

    func testLiveTranscodeIsReadFromOurOwnSession() async throws {
        try routeMovie(decision: "decision-transcode")
        let client = try await makeClient()
        let playSessionId = try await play(client)
        routeSessions([
            // Another device transcoding the same title comes first.
            sessionEntry(
                ratingKey: itemId, sessionId: "someone-else", machineIdentifier: "other-device",
                transcode: Transcode(key: "/transcode/sessions/other", video: "transcode", audio: "transcode", width: 854, height: 480, codec: "h264"), bitrateKbps: 2000
            ),
            sessionEntry(
                ratingKey: itemId, sessionId: "server-made-id", machineIdentifier: ourClientIdentifier,
                transcode: Transcode(key: "/transcode/sessions/\(playSessionId)", video: "transcode", audio: "copy", width: 1920, height: 1080, codec: "hevc")
            )
        ])

        let session = try await client.getOwnSession()
        XCTAssertEqual(session?.playState?.playMethod, "Transcode")
        XCTAssertEqual(session?.transcodingInfo?.isVideoDirect, false)
        XCTAssertEqual(session?.transcodingInfo?.bitrate, 8_000_000, "Plex's kbps become bps")

        let viewModel = PlayerViewModel(serverID: "server-1", client: client)
        await viewModel.refreshStreamInfo()
        XCTAssertEqual(viewModel.streamInfo?.method, .transcode)
        XCTAssertEqual(viewModel.streamInfo?.detail, "1080p HEVC 8 Mbps")
        XCTAssertEqual(
            JellyfinRouteStub.requests("GET", sessionsPath).first?.headers["X-Plex-Token"], "server-token",
            "the token travels in the header"
        )
    }

    func testLiveVideoCopyIsDirectStream() async throws {
        try routeMovie(decision: "decision-transcode")
        let client = try await makeClient()
        let playSessionId = try await play(client)
        routeSessions([
            sessionEntry(
                ratingKey: itemId, sessionId: "server-made-id", machineIdentifier: ourClientIdentifier,
                transcode: Transcode(key: "/transcode/sessions/\(playSessionId)", video: "copy", audio: "transcode", width: 3840, height: 1608, codec: "hevc")
            )
        ])

        let session = try await client.getOwnSession()
        XCTAssertEqual(session?.playState?.playMethod, "Transcode")
        XCTAssertEqual(session?.transcodingInfo?.isVideoDirect, true)

        let viewModel = PlayerViewModel(serverID: "server-1", client: client)
        await viewModel.refreshStreamInfo()
        XCTAssertEqual(viewModel.streamInfo?.method, .directStream)
    }

    func testLiveDirectPlayIsMatchedByThisDevice() async throws {
        // The decision said transcode, but the live session (no
        // TranscodeSession, on this device and title) says direct play.
        try routeMovie(decision: "decision-transcode")
        let client = try await makeClient()
        try await play(client)
        routeSessions([
            sessionEntry(ratingKey: itemId, sessionId: "server-made-id", machineIdentifier: ourClientIdentifier, transcode: nil)
        ])

        let session = try await client.getOwnSession()
        XCTAssertEqual(session?.playState?.playMethod, "DirectPlay")
        XCTAssertNil(session?.transcodingInfo)
    }

    func testAnotherDevicesSessionIsNotOurs() async throws {
        try routeMovie(decision: "decision-transcode")
        let client = try await makeClient()
        try await play(client)
        routeSessions([
            sessionEntry(ratingKey: itemId, sessionId: "someone-else", machineIdentifier: "other-device", transcode: nil)
        ])

        // No match: the remembered decision answers (transcode, not the
        // other device's direct play).
        let session = try await client.getOwnSession()
        XCTAssertEqual(session?.playState?.playMethod, "Transcode")
        XCTAssertEqual(session?.transcodingInfo?.width, 1280)
    }

    // MARK: - Stop

    func testNothingAfterTheTranscodeStops() async throws {
        try routeMovie(decision: "decision-transcode")
        JellyfinRouteStub.routes["GET /video/:/transcode/universal/stop"] = (200, "")
        let client = try await makeClient()
        let playSessionId = try await play(client)
        let playing = try await client.getOwnSession()
        XCTAssertNotNil(playing)

        try await client.stopActiveEncoding(playSessionId: playSessionId)
        let stopped = try await client.getOwnSession()
        XCTAssertNil(stopped)
    }

    func testNothingAfterTheStoppedTimeline() async throws {
        try routeMovie(decision: "decision-directplay")
        JellyfinRouteStub.routes["GET /:/timeline"] = (200, "")
        let client = try await makeClient()
        let playSessionId = try await play(client)
        let playing = try await client.getOwnSession()
        XCTAssertNotNil(playing)

        try await client.reportPlaybackStopped(itemId: itemId, positionTicks: 0, playSessionId: playSessionId)
        let stopped = try await client.getOwnSession()
        XCTAssertNil(stopped)
    }

    func testStoppingTheOutgoingSessionOfARebuildKeepsTheNewOne() async throws {
        try routeMovie(decision: "decision-transcode")
        JellyfinRouteStub.routes["GET /video/:/transcode/universal/stop"] = (200, "")
        let client = try await makeClient()
        let outgoing = try await play(client)
        try await play(client)

        try await client.stopActiveEncoding(playSessionId: outgoing)
        let session = try await client.getOwnSession()
        XCTAssertEqual(session?.playState?.playMethod, "Transcode", "the rebuilt play is still current")
    }
}

private actor FailureRecorder {
    private(set) var all: [PlexClientFailure] = []
    func record(_ failure: PlexClientFailure) { all.append(failure) }
}
