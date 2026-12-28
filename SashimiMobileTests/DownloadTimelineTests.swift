import SwiftData
import XCTest
@testable import SashimiMobile

/// Answers for `timeline.stub`, by path; 404 for the rest.
private final class TimelineStub: URLProtocol {
    @Locked static var routes: [String: Data] = [:]
    @Locked static var statuses: [String: Int] = [:]
    @Locked private(set) static var asked: [URLRequest] = []
    static var paths: [String] { asked.compactMap { $0.url?.path } }

    static func reset() {
        routes = [:]
        statuses = [:]
        asked = []
    }

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "timeline.stub" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        Self.asked.append(request)
        let body = Self.routes[url.path]
        let status = Self.statuses[url.path] ?? (body == nil ? 404 : 200)
        if let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: body ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// #1223: a download's chapters and scrubbing pictures, kept for playing it
/// without its server.
@MainActor
final class DownloadTimelineTests: XCTestCase {
    private var serverID = ""
    private var sandbox = FileManager.default.temporaryDirectory
    private var previousContainer: ModelContainer?
    private var previousCellular: Any?
    private var previousPath = (true, false, false)
    private var container: ModelContainer?
    private var manager: DownloadManager { .shared }

    override func setUp() async throws {
        try await super.setUp()
        serverID = "timeline-\(UUID().uuidString)"
        TimelineStub.reset()
        JellyfinClient.testURLProtocolClasses = [TimelineStub.self]
        PlexHTTP.testURLProtocolClasses = [TimelineStub.self]
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TimelineStub.self]
        DownloadAssetFetcher.sessionForTesting = URLSession(configuration: configuration)
        sandbox = FileManager.default.temporaryDirectory.appendingPathComponent(serverID, isDirectory: true)
        DownloadFileManager.rootOverrideForTests = sandbox
        previousContainer = manager.modelContainer
        let container = try ModelContainer(
            for: DownloadedItem.self, DownloadedSubtitle.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        self.container = container
        manager.setModelContainer(container)
        let monitor = NetworkMonitor.shared
        previousPath = (monitor.isConnected, monitor.isExpensive, monitor.isConstrained)
        previousCellular = UserDefaults.standard.object(forKey: DownloadNetworkPolicy.allowCellularKey)
        UserDefaults.standard.set(false, forKey: DownloadNetworkPolicy.allowCellularKey)
        // The change starts a pass of its own: let it go by first.
        try await goOn(expensive: false)
    }

    override func tearDown() async throws {
        await manager.deleteDownload(itemId: "77", serverID: serverID, userInitiated: false)
        NetworkMonitor.shared.pathDidChange(satisfied: previousPath.0, expensive: previousPath.1, constrained: previousPath.2)
        UserDefaults.standard.set(previousCellular, forKey: DownloadNetworkPolicy.allowCellularKey)
        manager.signInForTesting = nil
        if let previousContainer { manager.setModelContainer(previousContainer) }
        DownloadFileManager.rootOverrideForTests = nil
        DownloadAssetFetcher.sessionForTesting = nil
        JellyfinClient.testURLProtocolClasses = []
        PlexHTTP.testURLProtocolClasses = []
        try? FileManager.default.removeItem(at: sandbox)
        try await super.tearDown()
    }

    // MARK: - From the server to the player

    func testAJellyfinDownloadPlaysWithItsChapters() async throws {
        try jellyfin()
        try insertDownload()
        await manager.backfillAssets()
        XCTAssertEqual(try played().playerChapters.map(\.title), ["Opening", "The Storm"])
        XCTAssertEqual(try played().playerChapters.map(\.startSeconds), [0, 600])
    }

    func testAPlexDownloadPlaysWithItsChapters() async throws {
        try plex()
        try insertDownload()
        await manager.backfillAssets()
        XCTAssertEqual(try played().playerChapters.map(\.title), ["Harbour", "The Storm"])
    }

    /// Two sheets, a hundred pictures on each.
    func testTheServersPicturesAreFetched() async throws {
        try jellyfin()
        try insertDownload()
        await manager.backfillAssets()
        XCTAssertEqual(
            Set(TimelineStub.paths.filter { $0.contains("/Trickplay/") }),
            ["/Videos/77/Trickplay/320/0.jpg", "/Videos/77/Trickplay/320/1.jpg"])
    }

    // MARK: - Helpers

    private func jellyfin() throws {
        let server = ServerConfig(
            id: serverID, name: "Stub", url: try XCTUnwrap(URL(string: "http://timeline.stub")), username: "me", userId: "u1")
        manager.signInForTesting = { _ in (server, "token") }
        TimelineStub.routes["/Items/77/PlaybackInfo"] = Data(#"{"MediaSources":[{"Id":"77"}]}"#.utf8)
        TimelineStub.routes["/Users/u1/Items/77"] = Data(#"""
            {"Id":"77","Name":"Pilot","Type":"Movie",
             "Chapters":[{"StartPositionTicks":0,"Name":"Opening"},{"StartPositionTicks":6000000000,"Name":"The Storm"}],
             "Trickplay":{"77":{"320":{"Width":320,"Height":180,"TileWidth":10,"TileHeight":10,"ThumbnailCount":120,"Interval":10000},
                                "640":{"Width":640,"Height":360,"TileWidth":10,"TileHeight":10,"ThumbnailCount":120,"Interval":10000}}}}
            """#.utf8)
        for sheet in 0...1 { TimelineStub.routes["/Videos/77/Trickplay/320/\(sheet).jpg"] = Data("sheet \(sheet)".utf8) }
    }

    private func plex() throws {
        let server = ServerConfig(
            id: serverID, name: "Stub", url: try XCTUnwrap(URL(string: "https://timeline.stub")), username: "me", userId: "u1",
            kind: .plex)
        manager.signInForTesting = { _ in (server, "tok") }
        TimelineStub.routes["/library/metadata/77"] = Data(#"""
            {"MediaContainer":{"librarySectionID":2,"Metadata":[{"ratingKey":"77","type":"movie","title":"Lighthouse","duration":1200000,
              "Chapter":[{"tag":"Harbour","startTimeOffset":0},{"tag":"The Storm","startTimeOffset":600000}],
              "Media":[{"id":1,"container":"mp4","width":1280,"height":720,"Part":[{"id":5,"duration":1200000,"indexes":"sd",
                "key":"/library/parts/5/1700/file.mp4"}]}]}]}}
            """#.utf8)
    }

    @discardableResult
    private func insertDownload() throws -> DownloadedItem {
        let context = try XCTUnwrap(container).mainContext
        let item = DownloadedItem(
            itemId: "77", name: "Lighthouse", itemType: .movie, quality: .high, serverID: serverID, runTimeTicks: 12_000_000_000)
        item.status = .completed
        item.videoFileName = "video.mp4"
        context.insert(item)
        try context.save()
        let folder = DownloadFileManager.itemDirectory(for: "77", serverID: serverID)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("video".utf8).write(to: folder.appendingPathComponent("video.mp4"))
        return item
    }

    /// The download as the player gets it.
    private func played() throws -> BaseItemDto { try media().item }

    private func media() throws -> OfflinePlaybackMedia {
        let item = try XCTUnwrap(manager.downloadStatus(for: "77", serverID: serverID)).asBaseItemDto
        return try XCTUnwrap(DownloadedEpisodeSource(serverID: serverID, userID: nil).media(for: item))
    }

    /// Returns once the downloads have acted on it.
    private func goOn(expensive: Bool) async throws {
        let network = DownloadNetworkStatus(isConnected: true, isExpensive: expensive, isConstrained: false)
        let isNoChange = manager.settledNetwork == nil && DownloadNetworkStatus.current == network
        NetworkMonitor.shared.pathDidChange(satisfied: true, expensive: expensive, constrained: false)
        for _ in 0..<400 where !(isNoChange || manager.settledNetwork == network) { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(isNoChange || manager.settledNetwork == network)
    }
}
