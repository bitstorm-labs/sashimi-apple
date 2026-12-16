import XCTest
@testable import Sashimi

/// Task 15 ruling: the Plex detail page draws its quality badges from the
/// loaded metadata and never makes a decision call for them. Jellyfin keeps
/// asking PlaybackInfo.
final class PlexDetailBadgeTests: XCTestCase {
    private let suite = "PlexDetailBadgeTests-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite) ?? .standard
    private let decisionPath = "/video/:/transcode/universal/decision"

    override func setUp() {
        super.setUp()
        JellyfinRouteStub.reset()
        PlexHTTP.testURLProtocolClasses = [JellyfinRouteStub.self]
    }

    override func tearDown() {
        PlexHTTP.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func route(_ key: String, fixture: String) throws {
        JellyfinRouteStub.routes[key] = (200, try XCTUnwrap(String(bytes: PlexFixture.load(fixture), encoding: .utf8)))
    }

    func testDetailBadgesOnPlexSendNoDecisionRequest() async throws {
        try route("GET /library/metadata/47673", fixture: "metadata-movie")
        try route("GET \(decisionPath)", fixture: "decision-directplay")
        let client = PlexClient(
            serverID: "server-1", baseURL: try XCTUnwrap(URL(string: "https://plex.example:32400")), token: "server-token",
            accountUUID: "account-uuid", machineIdentifier: "machine-1", defaults: defaults
        )
        let item = try await client.getItem(itemId: "47673")
        let source = try await MediaDetailView.badgeSource(for: item, client: client, engine: .avFoundation)
        XCTAssertTrue(JellyfinRouteStub.requests("GET", decisionPath).isEmpty, "no decision call")
        XCTAssertNotNil(source?.videoResolution)
        XCTAssertNotNil(source?.audioCodec)
        XCTAssertEqual(source?.mediaStreams?.map(\.index), item.mediaStreams?.map(\.index))
    }

    func testDetailBadgesOnJellyfinAskPlaybackInfo() async throws {
        let fake = FakeMediaServerClient(kind: .jellyfin)
        let source = try JSONDecoder().decode(MediaSourceInfo.self, from: Data(#"{"Id":"s"}"#.utf8))
        await fake.configure { $0.playbackInfo = PlaybackInfoResponse(mediaSources: [source], playSessionId: "ps") }
        let item = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"i","Name":"m","Type":"Movie"}"#.utf8))
        let badges = try await MediaDetailView.badgeSource(for: item, client: fake, engine: .avFoundation)
        XCTAssertEqual(badges?.id, "s")
        let calls = await fake.calls
        XCTAssertTrue(calls.contains { $0.hasPrefix("getPlaybackInfo(") })
    }

    /// File Info asks with the engine playback would use (mpv plan 1).
    func testDetailBadgesAskWithThePlaybackEngine() async throws {
        let fake = FakeMediaServerClient(kind: .jellyfin)
        let item = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"i","Name":"m","Type":"Movie"}"#.utf8))
        _ = try await MediaDetailView.badgeSource(for: item, client: fake, engine: .mpv)
        let calls = await fake.calls
        XCTAssertTrue(calls.contains { $0.hasPrefix("getPlaybackInfo(") && $0.contains("engine:mpv") }, "\(calls)")
    }

    @MainActor
    func testPlaybackEngineFollowsThePlayerSetting() throws {
        let item = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"i","Name":"m","Type":"Movie"}"#.utf8))
        setPlayerEngine(.apple)
        XCTAssertEqual(MediaDetailView.playbackEngine(for: item), .avFoundation)
        PlaybackSettings.shared.playerEngine = .mpv
        XCTAssertEqual(MediaDetailView.playbackEngine(for: item), PlaybackEngineFactory.isMPVAvailable ? .mpv : .avFoundation)
        // Hidden row: the stored mpv choice no longer counts.
        UserDefaults.standard.set(false, forKey: PlaybackSettings.playerEngineSettingKey)
        XCTAssertEqual(MediaDetailView.playbackEngine(for: item), .avFoundation)
    }
}
