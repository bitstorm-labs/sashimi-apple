import XCTest
@testable import SashimiMobile

/// #1221: a download from a Plex server, watched to its end.
final class PlexDownloadReportTests: ProgressReportTestCase {
    private var plexServer: ServerConfig?

    override func setUp() async throws {
        try await super.setUp()
        JellyfinRouteStub.reset()
        PlexHTTP.testURLProtocolClasses = [JellyfinRouteStub.self]
        sessions.plexConnectionPicker = PlexConnectionPicker { _ in true }
        let address = try XCTUnwrap(URL(string: "https://plex-report.stub:32400"))
        let choice = PlexServerChoice(
            id: "machine", name: "Stub", isOwned: true, sourceTitle: nil, accessToken: "plex-token",
            connections: [PlexConnectionInfo(uri: address, isLocal: false, isRelay: false)])
        _ = try await sessions.addPlexServers([choice], account: PlexAccount(uuid: "plex-user", username: "me", thumb: nil))
        plexServer = sessions.activeServer
    }

    override func tearDown() async throws {
        try await super.tearDown()
        sessions.plexConnectionPicker = nil
        PlexHTTP.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
    }

    /// Not only when the app next opens or the network returns.
    func testTheServerIsToldRightAway() async throws {
        let server = try XCTUnwrap(plexServer)
        XCTAssertEqual(server.kind, .plex)
        try insertDownload(on: server.id)
        manager.savePlaybackPosition(
            itemId: "ep", serverID: server.id, userID: server.userId, playID: "first", positionTicks: 1_000, finished: true)
        await manager.handleOfflinePlaybackFinished(itemId: "ep", serverID: server.id, userID: server.userId)
        try await wait("the play goes out") {
            JellyfinRouteStub.recorded.contains { $0.path.hasPrefix("/:/") && $0.query["ratingKey"] == "ep" || $0.query["key"] == "ep" }
        }
    }
}
