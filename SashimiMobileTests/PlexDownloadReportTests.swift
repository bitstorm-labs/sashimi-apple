import XCTest
@testable import SashimiMobile

/// #1221: a download from a Plex server, watched to its end.
final class PlexDownloadReportTests: ProgressReportTestCase {
    private var plexServer: ServerConfig?

    override func setUp() async throws {
        try await super.setUp()
        JellyfinRouteStub.reset()
        JellyfinRouteStub.routes["GET /library/metadata/ep"] = (200, #"{"MediaContainer":{"Metadata":[{"ratingKey":"ep","type":"episode","title":"Pilot","duration":60000}]}}"#)
        for path in ["timeline", "scrobble"] { JellyfinRouteStub.routes["GET /:/\(path)"] = (200, "{}") }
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

    /// What the server prepared for this device is taken off it while the app
    /// still can.
    func testRemovingTheServerTakesPreparedVideosOffIt() async throws {
        let server = try XCTUnwrap(plexServer)
        let recordID = DownloadRecordKey.make(itemId: "ep", serverID: server.id)
        PlexDownloadEntries.keep(
            .init(entry: PlexDownloadEntry(queue: 4, item: 9), quality: .low, added: Date()), subtitle: nil, recordID: recordID)
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: PlexDownloadEntries.key) }
        await sessions.removeServer(id: server.id)
        try await wait("it is off the server") {
            JellyfinRouteStub.recorded.contains { $0.method == "DELETE" && $0.path == "/downloadQueue/4/items/9" }
        }
    }

    /// Not only when the app next opens or the network returns.
    func testTheServerIsToldRightAway() async throws {
        let server = try XCTUnwrap(plexServer)
        XCTAssertEqual(server.kind, .plex)
        try insertDownload(on: server.id)
        manager.savePlaybackPosition(
            itemId: "ep", serverID: server.id, userID: server.userId, playID: "first", positionTicks: 1_000, finished: true)
        await manager.handleOfflinePlaybackFinished(itemId: "ep", serverID: server.id, userID: server.userId)
        try await wait("the server counts it as watched") {
            JellyfinRouteStub.requests("GET", "/:/scrobble").contains { $0.query["key"] == "ep" }
        }
    }
}
