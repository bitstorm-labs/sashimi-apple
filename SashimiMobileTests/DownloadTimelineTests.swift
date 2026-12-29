import MediaPlayer
import SwiftData
import XCTest
@testable import SashimiMobile

/// Answers for `timeline.stub`, by path; 404 for the rest.
private final class TimelineStub: URLProtocol {
    @Locked static var routes: [String: Data] = [:]
    @Locked static var statuses: [String: Int] = [:]
    /// Paths that find no server.
    @Locked static var unreachable: Set<String> = []
    /// Paths whose answer never ends, with the length they state.
    @Locked static var endless: [String: Int?] = [:]
    @Locked private(set) static var asked: [URLRequest] = []
    static var paths: [String] { asked.compactMap { $0.url?.path } }

    static func reset() {
        routes = [:]
        statuses = [:]
        unreachable = []
        endless = [:]
        asked = []
    }

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "timeline.stub" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        Self.asked.append(request)
        if Self.unreachable.contains(url.path) {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        if let length = Self.endless[url.path] {
            var fields = ["Content-Type": "application/octet-stream"]
            if let length { fields["Content-Length"] = String(length) }
            if let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: fields) {
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            }
            if length == nil { client?.urlProtocol(self, didLoad: Data(count: 200_000)) }
            return
        }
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
        // A player of a test before this one may have left it.
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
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
        XCTAssertEqual(sheetsAsked, ["0.jpg", "1.jpg"])
        XCTAssertEqual(try pictures(), ["0.jpg": "sheet 0", "1.jpg": "sheet 1"])
        XCTAssertEqual(try media().pictures?.info.thumbnailCount, 120)

        let asked = TimelineStub.paths.count
        await manager.backfillAssets()
        XCTAssertEqual(TimelineStub.paths.count, asked, "nothing is asked for twice")
    }

    /// Plex sends one file with a picture every two seconds here; one every
    /// ten is kept.
    func testAPlexDownloadPlaysWithItsPictures() async throws {
        try plex()
        TimelineStub.routes[Self.index] = Self.bif(count: 12, unit: 1_000, step: 2)
        try insertDownload()
        await manager.backfillAssets()
        XCTAssertEqual(try pictures(), ["0.jpg": "picture 0", "1.jpg": "picture 5", "2.jpg": "picture 10"])
        let info = try XCTUnwrap(media().pictures?.info)
        XCTAssertEqual([info.thumbnailCount, info.interval, info.tileWidth, info.tileHeight], [3, 10_000, 1, 1])
        let request = try XCTUnwrap(TimelineStub.asked.first { $0.url?.path == Self.index })
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "tok")
        XCTAssertFalse(request.url?.absoluteString.contains("tok") ?? true)
        XCTAssertFalse(request.allowsCellularAccess)
    }

    /// Settled as far as its artwork goes, by an earlier version of the app.
    func testAnOlderDownloadGetsThemLater() async throws {
        try jellyfin()
        let item = try insertDownload()
        DownloadArtworkCompletion.markComplete(recordID: item.recordID)
        DownloadSubtitleCompletion.markComplete(recordID: item.recordID)
        XCTAssertNil(try media().pictures)
        await manager.backfillAssets()
        XCTAssertNotNil(try media().pictures)
        XCTAssertEqual(try played().playerChapters.count, 2)
    }

    // MARK: - What it keeps to

    func testNothingIsFetchedOverCellular() async throws {
        try jellyfin()
        try await goOn(expensive: true)
        try insertDownload()
        await manager.backfillAssets()
        XCTAssertEqual(TimelineStub.paths, [])
    }

    func testAPlexServerWithoutAnEncryptedAddressIsNotAsked() async throws {
        try plex(scheme: "http")
        try insertDownload()
        await manager.backfillAssets()
        XCTAssertFalse(TimelineStub.paths.contains(Self.index))
        XCTAssertNil(try media().pictures)
    }

    func testDeletingTheDownloadDeletesThem() async throws {
        try jellyfin()
        let key = try insertDownload().recordID
        await manager.backfillAssets()
        XCTAssertTrue(DownloadTimelineCompletion.completed().contains(key))
        await manager.deleteDownload(itemId: "77", serverID: serverID, userInitiated: false)
        XCTAssertFalse(DownloadFileManager.fileExists(at: DownloadFileManager.itemDirectory(for: "77", serverID: serverID)))
        XCTAssertFalse(DownloadTimelineCompletion.completed().contains(key))
    }

    /// Half the pictures are not shown, and not fetched again either.
    func testAnInterruptedFetchGoesOnWhereItWas() async throws {
        try jellyfin()
        TimelineStub.unreachable = ["/Videos/77/Trickplay/320/1.jpg"]
        try insertDownload()
        await manager.backfillAssets()
        XCTAssertNil(try media().pictures)
        XCTAssertEqual(try played().playerChapters.count, 2, "the chapters don't wait for them")

        TimelineStub.unreachable = []
        await manager.backfillAssets()
        XCTAssertNotNil(try media().pictures)
        XCTAssertEqual(sheetsAsked, ["0.jpg", "1.jpg", "1.jpg"])
    }

    /// A fault or a refusal is not asked about on every pass.
    func testAServerThatRefusesIsAskedOnceALaunch() async throws {
        for status in [403, 500] {
            try jellyfin()
            TimelineStub.statuses["/Videos/77/Trickplay/320/0.jpg"] = status
            let item = try insertDownload()
            await manager.backfillAssets()
            await manager.backfillAssets()
            XCTAssertEqual(sheetsAsked, ["0.jpg"], "HTTP \(status)")
            XCTAssertEqual(titlesAsked, 1, "HTTP \(status)")
            XCTAssertFalse(DownloadTimelineCompletion.completed().contains(item.recordID), "the next launch asks again")
            await manager.deleteDownload(itemId: "77", serverID: serverID, userInitiated: false)
            TimelineStub.reset()
        }
    }

    /// It may yet be refused: nothing of it is fetched until it is finished.
    func testAnUnfinishedDownloadWaitsForItsVideo() async throws {
        try jellyfin()
        let item = try insertDownload()
        item.status = .queued
        await manager.backfillAssets()
        XCTAssertEqual(titlesAsked, 0)
        XCTAssertNil(DownloadTimeline.read(in: DownloadFileManager.itemDirectory(for: "77", serverID: serverID)))
        item.status = .completed
        await manager.backfillAssets()
        XCTAssertNotNil(try media().pictures)
    }

    func testAVideoBeingDownloadedGoesFirst() async throws {
        try jellyfin()
        try insertDownload()
        let context = try XCTUnwrap(container).mainContext
        let other = DownloadedItem(itemId: "78", name: "Other", itemType: .movie, quality: .high, serverID: serverID)
        other.status = .downloading
        context.insert(other)
        try context.save()
        await manager.backfillAssets()
        XCTAssertEqual(titlesAsked, 0)
        await manager.deleteDownload(itemId: "78", serverID: serverID, userInitiated: false)
        await manager.backfillAssets()
        XCTAssertNotNil(try media().pictures)
    }

    func testAVideoBeingPlayedGoesFirst() async throws {
        try jellyfin()
        try insertDownload()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [MPMediaItemPropertyTitle: "Something"]
        await manager.backfillAssets()
        XCTAssertEqual(titlesAsked, 0)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        NotificationCenter.default.post(name: .playbackDidStop, object: nil)
        for _ in 0..<400 {
            if try media().pictures != nil { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("they never came")
    }

    /// The server knows of no chapters for a moment, as while it scans.
    func testNoChaptersDontReplaceTheSavedOnes() async throws {
        try jellyfin()
        let item = try insertDownload()
        await manager.backfillAssets()
        TimelineStub.routes["/Users/u1/Items/77"] = Data(#"{"Id":"77","Name":"Pilot","Type":"Movie"}"#.utf8)
        DownloadTimelineCompletion.set(false, recordID: item.recordID)
        await manager.backfillAssets()
        XCTAssertEqual(titlesAsked, 2)
        XCTAssertEqual(try played().playerChapters.map(\.title), ["Opening", "The Storm"])
        XCTAssertNotNil(try media().pictures)
    }

    /// It may make them later, for a new download; an old one is settled.
    func testAServerWithoutThePicturesIsNotAskedForever() async throws {
        try jellyfin()
        for sheet in 0...1 { TimelineStub.routes["/Videos/77/Trickplay/320/\(sheet).jpg"] = nil }
        let item = try insertDownload()
        await manager.backfillAssets()
        XCTAssertFalse(DownloadTimelineCompletion.completed().contains(item.recordID))
        await manager.backfillAssets()
        XCTAssertEqual(titlesAsked, 1, "once a launch")

        await manager.deleteDownload(itemId: "77", serverID: serverID, userInitiated: false)
        let old = try insertDownload(added: Date(timeIntervalSinceNow: -30 * 24 * 60 * 60))
        await manager.backfillAssets()
        XCTAssertTrue(DownloadTimelineCompletion.completed().contains(old.recordID))
        XCTAssertNil(try media().pictures)
        XCTAssertEqual(try played().playerChapters.count, 2)
    }

    /// Far more than a video's pictures should take: none are kept.
    func testPicturesThatTakeTooMuchRoomAreDropped() async throws {
        TimelineStub.routes[Self.index] = Self.bif(count: 12, unit: 1_000, step: 2)
        let link = try XCTUnwrap(URL(string: "https://timeline.stub\(Self.index)"))
        let layout = TrickplayInfo(width: 320, height: 180, tileWidth: 1, tileHeight: 1, thumbnailCount: 3, interval: 10_000)
        let folder = sandbox.appendingPathComponent("large")
        var saver = DownloadTimelineSaver(
            fetcher: await DownloadAssetFetcher.live(), folder: folder, mayFetch: { true }, prepared: { $0 })
        saver.maxBytes = 20
        let offer = DownloadTimelineOffer(chapters: [], layout: layout, pictures: .index(URLRequest(url: link)))
        let outcome = try await saver.save(offer)
        XCTAssertEqual(outcome, .complete, "not to be tried again")
        XCTAssertFalse(DownloadFileManager.fileExists(at: DownloadTimeline.picturesFolder(in: folder)))
        XCTAssertEqual(DownloadTimeline.read(in: folder)?.hasAllPictures, false)
    }

    /// These answers never end: waiting for all of one would time out.
    func testAFileThatIsTooLargeIsNotDownloaded() async throws {
        let link = try XCTUnwrap(URL(string: "https://timeline.stub\(Self.index)"))
        let file = sandbox.appendingPathComponent("index.bif")
        let fetcher = await DownloadAssetFetcher.live()
        for length in [50_000_000, nil] {
            TimelineStub.endless = [Self.index: length]
            do {
                try await fetcher.fetch(URLRequest(url: link), to: file, limit: 100_000)
                XCTFail("it was fetched")
            } catch {
                XCTAssertEqual(error as? DownloadAssetFetcher.FetchError, .tooLarge, "length \(length ?? -1)")
            }
            XCTAssertFalse(DownloadFileManager.fileExists(at: file))
        }
    }

    // MARK: - Plex's file

    func testAnIndexIsRead() throws {
        // A picture a second, with no unit written.
        let data = Self.bif(count: 25, unit: 0, step: 1)
        let found = try PlexPictureIndex.pictures(in: data, every: 10_000)
        XCTAssertEqual(found.map { String(decoding: data[$0], as: UTF8.self) }, ["picture 0", "picture 10", "picture 20"])
        // Fewer than are asked for: the last one stays.
        let few = Self.bif(count: 2, unit: 1_000, step: 25)
        XCTAssertEqual(
            try PlexPictureIndex.pictures(in: few, every: 10_000).map { String(decoding: few[$0], as: UTF8.self) },
            ["picture 0", "picture 0", "picture 0"])
    }

    /// Whatever the file says, nothing outside it is read.
    func testADamagedIndexIsRefused() {
        let good = Self.bif(count: 12, unit: 1_000, step: 2)
        var damaged = ["empty": Data(), "a page": Data("<html>".utf8), "cut short": good.prefix(100), "no pictures left": good.prefix(200)]
        for (name, place) in [("count", 12), ("unit", 16), ("first start", 68), ("second start", 76), ("time", 64 + 11 * 8)] {
            var data = good
            data.replaceSubrange(place..<(place + 4), with: [0xFF, 0xFF, 0xFF, 0xFF])
            damaged[name] = data
        }
        for (name, data) in damaged {
            XCTAssertThrowsError(try PlexPictureIndex.pictures(in: data, every: 2_000), name)
        }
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

    private static let index = "/library/parts/5/indexes/sd"

    /// A Plex index of pictures `step` units apart, the first at 0.
    private static func bif(count: Int, unit: UInt32, step: Int) -> Data {
        func bytes(_ number: UInt32) -> Data { withUnsafeBytes(of: number.littleEndian) { Data($0) } }
        let pictures = (0..<count).map { Data("picture \($0)".utf8) }
        var data = Data([0x89, 0x42, 0x49, 0x46, 0x0D, 0x0A, 0x1A, 0x0A])
        for number in [0, UInt32(count), unit] { data.append(bytes(number)) }
        data.append(Data(count: 64 - data.count))
        var start = 64 + (count + 1) * 8
        for (number, picture) in pictures.enumerated() {
            data.append(bytes(UInt32(number * step)))
            data.append(bytes(UInt32(start)))
            start += picture.count
        }
        data.append(bytes(.max))
        data.append(bytes(UInt32(start)))
        pictures.forEach { data.append($0) }
        return data
    }

    /// How many times the title was asked for its chapters and pictures.
    private var titlesAsked: Int { TimelineStub.paths.filter { $0 == "/Users/u1/Items/77" }.count }

    private var sheetsAsked: [String] {
        TimelineStub.asked.compactMap(\.url).filter { $0.path.contains("/Trickplay/") }.map(\.lastPathComponent)
    }

    /// What the player finds in the folder it is given.
    private func pictures() throws -> [String: String] {
        let folder = try XCTUnwrap(media().pictures).folder
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        return Dictionary(uniqueKeysWithValues: try files.map {
            ($0.lastPathComponent, String(decoding: try Data(contentsOf: $0), as: UTF8.self))
        })
    }

    private func plex(scheme: String = "https") throws {
        let server = ServerConfig(
            id: serverID, name: "Stub", url: try XCTUnwrap(URL(string: "\(scheme)://timeline.stub")), username: "me", userId: "u1",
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
    private func insertDownload(added: Date = Date()) throws -> DownloadedItem {
        let context = try XCTUnwrap(container).mainContext
        let item = DownloadedItem(
            itemId: "77", name: "Lighthouse", itemType: .movie, quality: .high, serverID: serverID, runTimeTicks: 12_000_000_000)
        item.status = .completed
        item.dateAdded = added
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
        for _ in 0..<400 {
            if isNoChange || manager.settledNetwork == network, !manager.isBackfillingAssets { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("the downloads never settled")
    }
}
