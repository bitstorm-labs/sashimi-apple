import XCTest
@testable import SashimiMobile

/// #1223: "Keep next episodes downloaded" for a show on a Plex server. The
/// server's owner has downloads off here, so nothing gets as far as a video.
@MainActor
final class PlexKeepNextTests: ProgressReportTestCase {
    private var plexID = ""
    private let show = "900"

    override func setUp() async throws {
        try await super.setUp()
        JellyfinRouteStub.reset()
        JellyfinRouteStub.routes["GET /library/sections"] = (200, #"{"MediaContainer":{"Directory":[{"key":"2","type":"show","title":"Shows","allowSync":false}]}}"#)
        for path in ["timeline", "scrobble"] { JellyfinRouteStub.routes["GET /:/\(path)"] = (200, "{}") }
        listEpisodes(watched: [])
        PlexHTTP.testURLProtocolClasses = [JellyfinRouteStub.self]
        sessions.plexConnectionPicker = PlexConnectionPicker { _ in true }
        let address = try XCTUnwrap(URL(string: "https://plex-keep-next.stub:32400"))
        let choice = PlexServerChoice(
            id: "machine", name: "Stub", isOwned: true, sourceTitle: nil, accessToken: "plex-token",
            connections: [PlexConnectionInfo(uri: address, isLocal: false, isRelay: false)])
        _ = try await sessions.addPlexServers([choice], account: PlexAccount(uuid: "plex-user", username: "me", thumb: nil))
        plexID = try XCTUnwrap(sessions.activeServer).id
    }

    override func tearDown() async throws {
        KeepNextEpisodesStore.shared.removeAll(serverID: plexID)
        try await super.tearDown()
        sessions.plexConnectionPicker = nil
        PlexHTTP.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
    }

    func testAPlexShowOffersIt() {
        XCTAssertEqual(BulkDownloadFlow(serverID: plexID).keepNextServerID, plexID)
    }

    /// Specials (season 0) are not among the next ones.
    func testTheNextEpisodesAreQueuedAndAWatchedOneMakesRoom() async throws {
        keepNext(2)
        try await wait("the next two are queued") { self.downloads == ["901", "902"] }

        listEpisodes(watched: ["901"])
        sync()
        try await wait("the watched one goes and the next one comes") { self.downloads == ["902", "903"] }
    }

    func testAnEpisodeDownloadedByHandIsNeverDeleted() async throws {
        manager.enqueueDownload(item: try episode("901"), quality: .high, serverID: plexID)
        XCTAssertEqual(downloads, ["901"])
        listEpisodes(watched: ["901"])
        keepNext(1)
        try await wait("the next one is queued") { self.downloads.contains("902") }
        XCTAssertEqual(downloads, ["901", "902"])
    }

    /// The owner's no holds here too, and isn't asked about at each sync.
    func testARefusedEpisodeIsNotQueuedAgain() async throws {
        keepNext(1)
        try await wait("the owner's answer") { self.message(of: "901") != nil }
        XCTAssertEqual(message(of: "901"), PlexDownloadRefusal.ownerForbids.localizedDescription)
        XCTAssertNil(DownloadTimeline.read(in: DownloadFileManager.itemDirectory(for: "901", serverID: plexID)))

        let lists = listings
        let questions = JellyfinRouteStub.requests("GET", "/library/metadata/901").count
        sync()
        try await wait("another sync") { self.listings > lists }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(downloads, ["901"])
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/library/metadata/901").count, questions)
    }

    // MARK: - Helpers

    private var downloads: Set<String> { Set((try? items().filter { $0.serverID == plexID }.map(\.itemId)) ?? []) }
    private var listings: Int { JellyfinRouteStub.requests("GET", "/library/metadata/\(show)/allLeaves").count }

    private func message(of id: String) -> String? {
        manager.downloadStatus(for: id, serverID: plexID)?.errorMessage
    }

    private func keepNext(_ count: Int) {
        KeepNextEpisodesStore.shared.set(count: count, quality: .low, serverID: plexID, seriesId: show)
        sync()
    }

    private func sync() { KeepNextEpisodesService.shared.scheduleSync(after: .zero) }

    /// One special and four episodes; the watched ones were seen long after
    /// anything here is downloaded.
    private func listEpisodes(watched: Set<String>) {
        let episodes = [("890", 0, 1), ("901", 1, 1), ("902", 1, 2), ("903", 1, 3), ("904", 1, 4)].map { id, season, number in
            let seen = watched.contains(id) ? #","viewCount":1,"lastViewedAt":4070908800"# : ""
            let json = #"{"ratingKey":"\#(id)","type":"episode","title":"E\#(id)","grandparentRatingKey":"\#(show)","parentIndex":\#(season),"index":\#(number),"duration":60000\#(seen)}"#
            JellyfinRouteStub.routes["GET /library/metadata/\(id)"] = (200, #"{"MediaContainer":{"librarySectionID":2,"Metadata":[\#(json)]}}"#)
            return json
        }
        JellyfinRouteStub.routes["GET /library/metadata/\(show)/allLeaves"] = (
            200, #"{"MediaContainer":{"Metadata":[\#(episodes.joined(separator: ","))]}}"#)
    }

    private func episode(_ id: String) throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data(
            #"{"Id":"\#(id)","Name":"E\#(id)","Type":"Episode","SeriesId":"\#(show)","ParentIndexNumber":1}"#.utf8))
    }
}
