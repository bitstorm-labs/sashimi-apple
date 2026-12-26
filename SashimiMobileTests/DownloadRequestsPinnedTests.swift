import Combine
import SwiftData
import XCTest
@testable import SashimiMobile

/// Answers for `pinned.stub/base`, and what each request looked like.
private final class PinnedServer: URLProtocol {
    @Locked private static var asked: [URLRequest] = []

    /// Where it sends whoever asks for a video, if not nil.
    @Locked static var sendsVideosTo: String?
    @Locked static var isReachable = true

    static func reset() { asked = []; sendsVideosTo = nil; isReachable = true }
    static func requests(_ suffix: String) -> [URLRequest] { asked.filter { $0.url?.path.hasSuffix(suffix) == true } }

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix("pinned.stub") == true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        var kept = request
        kept.httpBody = request.httpBody ?? request.httpBodyStream.map(Self.read)
        Self.asked.append(kept)
        guard Self.isReachable else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        if url.lastPathComponent == "stream.mp4", let target = Self.sendsVideosTo.flatMap(URL.init(string:)),
           let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString]) {
            var next = request
            next.url = target
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let body = switch url.lastPathComponent {
        case "PlaybackInfo": """
            {"MediaSources":[{"Id":"m1","Container":"mkv","MediaStreams":[{"Type":"Video","Codec":"h264"},
              {"Type":"Audio","Codec":"aac"},{"Type":"Subtitle","Index":2,"Codec":"subrip","Language":"eng"}]}]}
            """
        case "u1": #"{"Id":"u1","Name":"me"}"#
        case "ep": #"{"Id":"ep","Name":"Filled in","Type":"Episode"}"#
        default: "DATA"
        }
        if let response = HTTPURLResponse(url: url, statusCode: url.lastPathComponent == "refused" ? 401 : 200, httpVersion: "HTTP/1.1", headerFields: nil) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(buffer, count: count) }
        return data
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
    private var observation: AnyCancellable?
    /// What the app's own session was given for the download. Noted at each
    /// change of state: a task that finds no server is soon gone.
    private var videoRequest: URLRequest?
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
        observation = manager.$stateVersion.sink { [weak self] _ in self?.noteHandOver() }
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
        observation = nil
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

    /// Making the request reads the Keychain: only for the download that
    /// starts, not for each one that waits, every time the queue is looked at.
    func testADownloadThatWaitsMakesNoRequest() async throws {
        DownloadDiskBudget.admitsForTesting = false
        defer { DownloadDiskBudget.admitsForTesting = true }
        let made = JellyfinDownloadSource.videosForTesting
        manager.enqueueDownload(item: try episode(), quality: .medium, serverID: serverID)
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        XCTAssertEqual(manager.downloadStatus(for: "ep", serverID: serverID)?.status, .queued)
        XCTAssertEqual(JellyfinDownloadSource.videosForTesting, made)

        DownloadDiskBudget.admitsForTesting = true
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await wait("it is handed over") { self.videoRequest != nil }
        XCTAssertEqual(JellyfinDownloadSource.videosForTesting, made + 1)

        // Its pictures are on their way now: not into the next test.
        try await wait("its pictures are in") {
            (Mirror(reflecting: self.manager).descendant("assetClaims") as? [String: UUID])?.isEmpty == true
        }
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
            videoRequest = nil
            manager.enqueueDownload(item: try episode(), quality: quality, serverID: serverID)
            try await wait("\(quality) is handed over") { self.videoRequest != nil }
            try assertAsset(try XCTUnwrap(videoRequest), link, overCellular: false)
            await manager.deleteDownload(itemId: "ep", serverID: serverID, userInitiated: false)
        }
    }

    /// Asks about the title first, on any network, then for the copy.
    func testTheOriginalAndTheQuestionBeforeIt() async throws {
        let check = try await manager.checkOriginal(itemID: "ep", itemType: .episode, serverID: serverID)
        XCTAssertTrue(check.isAllowed)
        let question = try XCTUnwrap(PinnedServer.requests("/PlaybackInfo").first)
        try assertCall(question, "POST", "/Items/ep/PlaybackInfo", overCellular: true)
        try await assertAsksForAVPlayer(question)

        manager.enqueueDownload(item: try episode(), quality: .original, serverID: serverID, originalCheck: check)
        try await wait("it is handed over") { self.videoRequest != nil }
        try assertAsset(
            try XCTUnwrap(videoRequest),
            "/Videos/ep/stream.mp4?MediaSourceId=ep&VideoCodec=h264,hevc&AudioCodec=aac,ac3,eac3&Container=mp4"
                + "&AllowVideoStreamCopy=true&AllowAudioStreamCopy=true&DeviceId=device",
            overCellular: false
        )
    }

    /// A video is bound to Wi-Fi unless the user says otherwise.
    func testTheVideoMayUseCellularOnceAllowed() async throws {
        UserDefaults.standard.set(true, forKey: DownloadNetworkPolicy.allowCellularKey)
        manager.enqueueDownload(item: try episode(), quality: .low, serverID: serverID)
        try await wait("it is handed over") { self.videoRequest != nil }
        try assertNetwork(try XCTUnwrap(videoRequest), overCellular: true)
    }

    /// Asked for once, without its content, before iOS gets it.
    func testTheVideoIsAskedForAtItsServersOwnAddress() async throws {
        PinnedServer.sendsVideosTo = base + "/files/ep.mp4"
        manager.enqueueDownload(item: try episode(), quality: .low, serverID: serverID)
        try await wait("it is handed over") { self.videoRequest != nil }
        XCTAssertEqual(PinnedServer.requests("/stream.mp4").map(\.httpMethod), ["HEAD"])
        let request = try XCTUnwrap(videoRequest)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/base/Videos/ep/stream.mp4")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), header)
    }

    func testAVideoKeptElsewhereIsFetchedFromThere() async throws {
        PinnedServer.sendsVideosTo = "http://files.pinned.stub/ep.mp4?key=1"
        manager.enqueueDownload(item: try episode(), quality: .low, serverID: serverID)
        try await wait("it is handed over") { self.videoRequest != nil }
        let request = try XCTUnwrap(videoRequest)
        XCTAssertEqual(request.url?.absoluteString, "http://files.pinned.stub/ep.mp4?key=1")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(PinnedServer.requests("/ep.mp4").count, 0)
        try assertNetwork(request, overCellular: false)
    }

    func testAVideoWaitsWhileItsServerDoesNotAnswer() async throws {
        PinnedServer.isReachable = false
        manager.enqueueDownload(item: try episode(), quality: .low, serverID: serverID)
        try await wait("it is asked for") {
            !PinnedServer.requests("/stream.mp4").isEmpty
                && (Mirror(reflecting: self.manager).descendant("askingServer") as? Set<String>)?.isEmpty == true
        }
        XCTAssertNil(videoRequest)
        XCTAssertEqual(manager.downloadStatus(for: "ep", serverID: serverID)?.status, .queued)

        PinnedServer.isReachable = true
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await wait("it goes on") { self.videoRequest != nil }
    }

    func testArtworkAndSubtitles() async throws {
        try insert()
        // Returns at once if a pass is under way: that one then goes round again.
        await manager.backfillAssets()
        try await wait("everything is asked for") { PinnedServer.requests("").count >= 5 }

        try assertCall(only("/PlaybackInfo"), "POST", "/Items/ep/PlaybackInfo", overCellular: false)
        try await assertAsksForAVPlayer(only("/PlaybackInfo"))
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
        try insert()
        UserDefaults.standard.set([key], forKey: DownloadLibraryRebuilder.needsMetadataKey)
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await wait("the title is asked for") { !PinnedServer.requests("/Items/ep").isEmpty }
        let details = try only("/Items/ep")
        try assertCall(details, "GET", "/Users/u1/Items/ep", overCellular: true)
        XCTAssertEqual(query(details), [
            "Fields": "Overview,PrimaryImageAspectRatio,CommunityRating,OfficialRating,Genres,Taglines,"
                + "People,UserData,Chapters,ParentBackdropImageTags,RemoteTrailers,LocalTrailerCount,"
                + "SeriesName,SeriesId,SeasonId,ParentId,IndexNumber,ParentIndexNumber,RunTimeTicks,"
                + "ProductionYear,PremiereDate,LibraryName,MediaStreams,ProviderIds,Trickplay,CanDelete",
            "EnableImageTypes": "Primary,Backdrop,Thumb,Logo"
        ])
    }

    /// Refused with the token the app still has: the server is asked whether
    /// it takes that at all, on the networks the download may use.
    func testTheQuestionAboutARefusedToken() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PinnedServer.self]
        let session = URLSession(configuration: configuration, delegate: manager, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let item = try insert(.downloading)
        for overCellular in [false, true] {
            UserDefaults.standard.set(overCellular, forKey: DownloadNetworkPolicy.allowCellularKey)
            PinnedServer.reset()
            item.status = .downloading
            var request = URLRequest(url: try XCTUnwrap(URL(string: base + "/refused")))
            request.setValue(header, forHTTPHeaderField: "Authorization")
            // Well past the background session's own task numbers.
            let task = try XCTUnwrap((0..<500).map { _ in session.downloadTask(with: request) }.last)
            DownloadTaskMap.add(task.taskIdentifier, itemId: "ep", serverID: serverID)
            task.resume()
            try await wait("it fails") { item.status == .failed }

            let question = try only("/Users/u1")
            try assertCall(question, "GET", "/Users/u1", overCellular: overCellular)
            XCTAssertEqual(query(question), [:])
        }
    }

    // MARK: - Helpers

    private func noteHandOver() {
        guard let scheduled = Mirror(reflecting: manager).descendant("scheduledTasks") else { return }
        for (_, entry) in Mirror(reflecting: scheduled).children
        where Mirror(reflecting: entry).descendant("value", "recordID") as? String == key {
            videoRequest = (Mirror(reflecting: entry).descendant("value", "task") as? URLSessionTask)?.originalRequest
        }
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

    /// The copy is played by AVPlayer, whichever engine the viewer has chosen,
    /// and no limit is set: that would add a width.
    private func assertAsksForAVPlayer(_ request: URLRequest, line: UInt = #line) async throws {
        XCTAssertEqual(query(request), ["UserId": "u1"], line: line)
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any], line: line)
        // Measured, so not the same each time.
        let bitrate = try XCTUnwrap(body["MaxStreamingBitrate"] as? Int, line: line)
        let profile = await JellyfinClient.shared.videoDeviceProfile(engine: .avFoundation, streamingBitrate: bitrate, maxWidth: nil)
        XCTAssertEqual(body as NSDictionary, [
            "UserId": "u1", "MaxStreamingBitrate": bitrate, "DeviceProfile": profile, "EnableDirectPlay": true,
            "EnableDirectStream": true, "EnableTranscoding": true, "AllowVideoStreamCopy": true, "AllowAudioStreamCopy": true,
            "AutoOpenLiveStream": true, "MediaSourceId": "ep", "SubtitleStreamIndex": -1
        ] as NSDictionary, line: line)
    }

    private func query(_ request: URLRequest) -> [String: String] {
        let items = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }) { first, _ in first }
    }

    private func assertNetwork(_ request: URLRequest, overCellular: Bool, line: UInt = #line) throws {
        XCTAssertEqual(request.allowsCellularAccess, overCellular, line: line)
        XCTAssertEqual(request.allowsExpensiveNetworkAccess, overCellular, line: line)
        XCTAssertEqual(request.allowsConstrainedNetworkAccess, overCellular, line: line)
    }

    private func episode() throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"ep","Name":"Pilot","Type":"Episode","SeriesId":"show"}"#.utf8))
    }

    @discardableResult
    private func insert(_ status: DownloadStatus = .completed) throws -> DownloadedItem {
        let context = try XCTUnwrap(container).mainContext
        let item = DownloadedItem(itemId: "ep", name: "Pilot", itemType: .episode, quality: .high, serverID: serverID, seriesId: "show")
        item.status = status
        context.insert(item)
        try context.save()
        DownloadOwner.set("u1", recordID: item.recordID)
        return item
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Timed out: \(what)")
    }
}
