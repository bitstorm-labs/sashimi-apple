import SwiftData
import XCTest
@testable import SashimiMobile

/// Answers for `pinned.stub/base`, and what each request looked like.
private final class PinnedServer: URLProtocol {
    @Locked private static var asked: [URLRequest] = []

    static func reset() { asked = [] }
    static func requests(_ suffix: String) -> [URLRequest] { asked.filter { $0.url?.path.hasSuffix(suffix) == true } }

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "pinned.stub" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        Self.asked.append(request)
        let body = switch url.lastPathComponent {
        case "PlaybackInfo": """
            {"MediaSources":[{"Id":"m1","Container":"mkv","MediaStreams":[{"Type":"Video","Codec":"h264"},
              {"Type":"Audio","Codec":"aac"},{"Type":"Subtitle","Index":2,"Codec":"subrip","Language":"eng"}]}]}
            """
        case "ep": #"{"Id":"ep","Name":"Filled in","Type":"Episode"}"#
        default: "DATA"
        }
        if let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// #1221: every request a Jellyfin download makes, written out as the app sent
/// it before downloads could come from another kind of server. The server has a
/// path of its own, as behind a reverse proxy. What a refused token leads to is
/// in `DownloadReplacedTokenTests`.
@MainActor
final class DownloadRequestsPinnedTests: XCTestCase {
    private let serverID = "pinned-server"
    private let base = "http://pinned.stub/base"
    private let header = #"MediaBrowser Token="tok""#
    private var sandbox = FileManager.default.temporaryDirectory
    private var previousContainer: ModelContainer?
    private var previousCellular: Any?
    private var previousPath = (true, false, false)
    private var container: ModelContainer?
    private var manager: DownloadManager { .shared }
    private var key: String { DownloadRecordKey.make(itemId: "ep", serverID: serverID) }

    override func setUp() async throws {
        try await super.setUp()
        PinnedServer.reset()
        DownloadSubtitleCompletion.forget(recordID: key)
        DownloadArtworkCompletion.forget(recordID: key)
        JellyfinClient.testURLProtocolClasses = [PinnedServer.self]
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PinnedServer.self]
        DownloadAssetFetcher.sessionForTesting = URLSession(configuration: configuration)
        sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("pinned-requests-\(UUID().uuidString)", isDirectory: true)
        DownloadFileManager.rootOverrideForTests = sandbox
        previousContainer = manager.modelContainer
        let container = try ModelContainer(
            for: DownloadedItem.self, DownloadedSubtitle.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        self.container = container
        manager.setModelContainer(container)
        let server = ServerConfig(
            id: serverID, name: "Stub", url: try XCTUnwrap(URL(string: base + "/")), username: "me", userId: "u1")
        manager.signInForTesting = { _ in (server, "tok") }
        let deviceKey = ServerDeviceID.keyPrefix + serverID
        XCTAssertTrue(KeychainHelper.save("device", forKey: deviceKey))
        addTeardownBlock { KeychainHelper.delete(forKey: deviceKey) }
        let monitor = NetworkMonitor.shared
        previousPath = (monitor.isConnected, monitor.isExpensive, monitor.isConstrained)
        previousCellular = UserDefaults.standard.object(forKey: DownloadNetworkPolicy.allowCellularKey)
        UserDefaults.standard.set(false, forKey: DownloadNetworkPolicy.allowCellularKey)
        // Acted on before the test starts: the change starts a pass of its own
        // over the artwork, and `backfillAssets` returns at once while one runs.
        let wifi = DownloadNetworkStatus(isConnected: true, isExpensive: false, isConstrained: false)
        let isNoChange = manager.settledNetwork == nil && DownloadNetworkStatus.current == wifi
        monitor.pathDidChange(satisfied: true, expensive: false, constrained: false)
        try await wait("the downloads see Wi-Fi") { isNoChange || self.manager.settledNetwork == wifi }
    }

    override func tearDown() async throws {
        await manager.deleteDownload(itemId: "ep", serverID: serverID, userInitiated: false)
        NetworkMonitor.shared.pathDidChange(satisfied: previousPath.0, expensive: previousPath.1, constrained: previousPath.2)
        UserDefaults.standard.set(previousCellular, forKey: DownloadNetworkPolicy.allowCellularKey)
        manager.signInForTesting = nil
        if let previousContainer { manager.setModelContainer(previousContainer) }
        DownloadFileManager.rootOverrideForTests = nil
        DownloadAssetFetcher.sessionForTesting = nil
        JellyfinClient.testURLProtocolClasses = []
        try? FileManager.default.removeItem(at: sandbox)
        try await super.tearDown()
    }

    func testTheVideoOfEachQuality() async throws {
        let converted = "/Videos/ep/stream.mp4?MediaSourceId=ep&VideoCodec=h264&AudioCodec=aac&Container=mp4"
        let links: [DownloadQuality: String] = [
            .high: converted + "&VideoBitRate=19616000&AudioBitRate=384000&DeviceId=device"
                + "&MaxWidth=1920&MaxHeight=1080&AudioChannels=6&MaxAudioChannels=6",
            .medium: converted + "&VideoBitRate=7808000&AudioBitRate=192000&DeviceId=device"
                + "&MaxWidth=1280&MaxHeight=720&AudioChannels=2&MaxAudioChannels=2",
            .low: converted + "&VideoBitRate=3872000&AudioBitRate=128000&DeviceId=device"
                + "&MaxWidth=854&MaxHeight=480&AudioChannels=2&MaxAudioChannels=2"
        ]
        for (quality, link) in links {
            manager.enqueueDownload(item: try episode(), quality: quality, serverID: serverID)
            try assertAsset(try XCTUnwrap(videoRequest, "\(quality)"), link, overCellular: false)
            await manager.deleteDownload(itemId: "ep", serverID: serverID, userInitiated: false)
        }
    }

    /// Asks about the title first, on any network, then for the copy.
    func testTheOriginalAndTheQuestionBeforeIt() async throws {
        let check = try await manager.checkOriginal(itemID: "ep", itemType: .episode, serverID: serverID)
        XCTAssertTrue(check.isAllowed)
        let question = try XCTUnwrap(PinnedServer.requests("/PlaybackInfo").first)
        try assertCall(question, "POST", "/Items/ep/PlaybackInfo", overCellular: true)

        manager.enqueueDownload(item: try episode(), quality: .original, serverID: serverID, originalCheck: check)
        try assertAsset(
            try XCTUnwrap(videoRequest),
            "/Videos/ep/stream.mp4?MediaSourceId=ep&VideoCodec=h264,hevc&AudioCodec=aac,ac3,eac3&Container=mp4"
                + "&AllowVideoStreamCopy=true&AllowAudioStreamCopy=true&DeviceId=device",
            overCellular: false
        )
    }

    /// A video is bound to Wi-Fi unless the user says otherwise.
    func testTheVideoMayUseCellularOnceAllowed() throws {
        UserDefaults.standard.set(true, forKey: DownloadNetworkPolicy.allowCellularKey)
        manager.enqueueDownload(item: try episode(), quality: .low, serverID: serverID)
        try assertNetwork(try XCTUnwrap(videoRequest), overCellular: true)
    }

    func testArtworkAndSubtitles() async throws {
        try insertFinished()
        await manager.backfillAssets()

        try assertCall(only("/PlaybackInfo"), "POST", "/Items/ep/PlaybackInfo", overCellular: false)
        try assertAsset(only("/Items/ep/Images/Primary"), "/Items/ep/Images/Primary?maxWidth=400&quality=90", overCellular: false)
        try assertAsset(only("/Items/ep/Images/Backdrop"), "/Items/ep/Images/Backdrop?maxWidth=1280&quality=80", overCellular: false)
        try assertAsset(only("/Items/show/Images/Primary"), "/Items/show/Images/Primary?maxWidth=400&quality=90", overCellular: false)
        try assertAsset(only(".vtt"), "/Videos/ep/ep/Subtitles/2/Stream.vtt", overCellular: false)
        XCTAssertEqual(PinnedServer.requests("").count, 5)
    }

    /// Rebuilt from its file, a download asks for its name.
    func testTheDetailsOfARebuiltDownload() async throws {
        let waiting = UserDefaults.standard.object(forKey: DownloadLibraryRebuilder.needsMetadataKey)
        addTeardownBlock { UserDefaults.standard.set(waiting, forKey: DownloadLibraryRebuilder.needsMetadataKey) }
        try insertFinished()
        UserDefaults.standard.set([key], forKey: DownloadLibraryRebuilder.needsMetadataKey)
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await wait("the title is asked for") { !PinnedServer.requests("/Items/ep").isEmpty }
        try assertCall(only("/Items/ep"), "GET", "/Users/u1/Items/ep", overCellular: true)
    }

    // MARK: - Helpers

    /// What the app's own session was given for the download.
    private var videoRequest: URLRequest? {
        guard let scheduled = Mirror(reflecting: manager).descendant("scheduledTasks") else { return nil }
        for (_, entry) in Mirror(reflecting: scheduled).children
        where Mirror(reflecting: entry).descendant("value", "recordID") as? String == key {
            return (Mirror(reflecting: entry).descendant("value", "task") as? URLSessionTask)?.originalRequest
        }
        return nil
    }

    private func only(_ suffix: String) throws -> URLRequest {
        let found = PinnedServer.requests(suffix)
        XCTAssertEqual(found.count, 1, suffix)
        return try XCTUnwrap(found.first, suffix)
    }

    /// The video, a picture or a subtitle: its whole address, and the token in
    /// a header of its own.
    private func assertAsset(_ request: URLRequest, _ link: String, overCellular: Bool, line: UInt = #line) throws {
        XCTAssertEqual(request.httpMethod, "GET", line: line)
        XCTAssertEqual(request.url?.absoluteString, base + link, line: line)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), header, line: line)
        try assertNetwork(request, overCellular: overCellular, line: line)
    }

    /// A call of the API client's, which adds parameters and says who asks.
    private func assertCall(
        _ request: URLRequest, _ method: String, _ path: String, overCellular: Bool, line: UInt = #line
    ) throws {
        XCTAssertEqual(request.httpMethod, method, line: line)
        XCTAssertEqual(request.url?.path, "/base" + path, line: line)
        let sent = try XCTUnwrap(request.value(forHTTPHeaderField: "Authorization"), line: line)
        XCTAssertTrue(sent.contains(#"Token="tok""#) && sent.contains(#"DeviceId="device""#), line: line)
        try assertNetwork(request, overCellular: overCellular, line: line)
    }

    private func assertNetwork(_ request: URLRequest, overCellular: Bool, line: UInt = #line) throws {
        XCTAssertEqual(request.allowsCellularAccess, overCellular, line: line)
        XCTAssertEqual(request.allowsExpensiveNetworkAccess, overCellular, line: line)
        XCTAssertEqual(request.allowsConstrainedNetworkAccess, overCellular, line: line)
    }

    private func episode() throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"ep","Name":"Pilot","Type":"Episode","SeriesId":"show"}"#.utf8))
    }

    private func insertFinished() throws {
        let context = try XCTUnwrap(container).mainContext
        let item = DownloadedItem(itemId: "ep", name: "Pilot", itemType: .episode, quality: .high, serverID: serverID, seriesId: "show")
        item.status = .completed
        context.insert(item)
        try context.save()
        DownloadOwner.set("u1", recordID: item.recordID)
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Timed out: \(what)")
    }
}
