import Combine
import SwiftData
import XCTest
@testable import SashimiMobile

/// A Plex server at `plex-queue.stub/base`: one episode, whose library allows
/// downloads or not.
private final class PlexQueueServer: URLProtocol {
    @Locked private static var asked: [URLRequest] = []
    @Locked static var allowsDownloads = true
    @Locked static var container = "mp4"
    @Locked static var status = 200
    @Locked static var isReachable = true

    static func reset() {
        asked = []
        allowsDownloads = true
        container = "mp4"
        status = 200
        isReachable = true
    }

    static func requests(_ suffix: String) -> [URLRequest] { asked.filter { $0.url?.path.hasSuffix(suffix) == true } }

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "plex-queue.stub" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        Self.asked.append(request)
        guard Self.isReachable else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let body = switch url.path {
        case "/base/library/sections":
            #"{"MediaContainer":{"allowSync":false,"Directory":[{"key":"2","type":"show","title":"Shows","allowSync":\#(Self.allowsDownloads)}]}}"#
        case "/base/library/metadata/77": """
            {"MediaContainer":{"librarySectionID":2,"Metadata":[{"ratingKey":"77","type":"episode","title":"Pilot","viewCount":1,
              "Media":[{"id":1,"container":"\(Self.container)","bitrate":4000,"Part":[{"id":5,
                "key":"/library/parts/5/1700/file.\(Self.container)","container":"\(Self.container)","Stream":[
                  {"id":10,"streamType":1,"codec":"h264"},{"id":11,"streamType":2,"codec":"aac"},
                  {"id":12,"streamType":3,"codec":"srt","languageCode":"eng"},
                  {"id":13,"streamType":3,"codec":"srt","languageCode":"spa","key":"/library/streams/13"}]}]}]}]}}
            """
        case "/base/library/streams/13": "1\n00:00:01,000 --> 00:00:02,500\nHola\n"
        default: "DATA"
        }
        if let response = HTTPURLResponse(url: url, statusCode: Self.status, httpVersion: "HTTP/1.1", headerFields: nil) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// #1221: a download from a Plex server, from the tap to its request.
@MainActor
final class PlexDownloadQueueTests: XCTestCase {
    private let serverID = "plex-queue-server"
    private let base = "http://plex-queue.stub/base"
    private var sandbox = FileManager.default.temporaryDirectory
    private var previousContainer: ModelContainer?
    private var previousCellular: Any?
    private var previousPath = (true, false, false)
    private var container: ModelContainer?
    private var observation: AnyCancellable?
    /// What the background session was given, by task. Noted at each change of
    /// state: a task that finds no server is soon gone, and its request with it.
    private var handedOver: [Int: URLRequest] = [:]
    private var manager: DownloadManager { .shared }
    private var key: String { DownloadRecordKey.make(itemId: "77", serverID: serverID) }

    override func setUp() async throws {
        try await super.setUp()
        PlexQueueServer.reset()
        DownloadSubtitleCompletion.forget(recordID: key)
        DownloadArtworkCompletion.forget(recordID: key)
        PlexHTTP.testURLProtocolClasses = [PlexQueueServer.self]
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PlexQueueServer.self]
        DownloadAssetFetcher.sessionForTesting = URLSession(configuration: configuration)
        sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("plex-queue-\(UUID().uuidString)", isDirectory: true)
        DownloadFileManager.rootOverrideForTests = sandbox
        previousContainer = manager.modelContainer
        let container = try ModelContainer(
            for: DownloadedItem.self, DownloadedSubtitle.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        self.container = container
        manager.setModelContainer(container)
        let server = ServerConfig(
            id: serverID, name: "Stub", url: try XCTUnwrap(URL(string: base)), username: "me", userId: "u1", kind: .plex)
        manager.signInForTesting = { _ in (server, "tok") }
        manager.plexPassForTesting = .active
        observation = manager.$stateVersion.sink { [weak self] _ in self?.noteHandOvers() }
        let monitor = NetworkMonitor.shared
        previousPath = (monitor.isConnected, monitor.isExpensive, monitor.isConstrained)
        previousCellular = UserDefaults.standard.object(forKey: DownloadNetworkPolicy.allowCellularKey)
        UserDefaults.standard.set(false, forKey: DownloadNetworkPolicy.allowCellularKey)
        // Acted on before the test starts: the change starts a pass of its own.
        let wifi = DownloadNetworkStatus(isConnected: true, isExpensive: false, isConstrained: false)
        let isNoChange = manager.settledNetwork == nil && DownloadNetworkStatus.current == wifi
        monitor.pathDidChange(satisfied: true, expensive: false, constrained: false)
        try await wait("the downloads see Wi-Fi") { isNoChange || self.manager.settledNetwork == wifi }
    }

    override func tearDown() async throws {
        observation = nil
        await manager.deleteDownload(itemId: "77", serverID: serverID, userInitiated: false)
        NetworkMonitor.shared.pathDidChange(satisfied: previousPath.0, expensive: previousPath.1, constrained: previousPath.2)
        UserDefaults.standard.set(previousCellular, forKey: DownloadNetworkPolicy.allowCellularKey)
        manager.signInForTesting = nil
        manager.plexPassForTesting = nil
        if let previousContainer { manager.setModelContainer(previousContainer) }
        DownloadFileManager.rootOverrideForTests = nil
        DownloadAssetFetcher.sessionForTesting = nil
        PlexHTTP.testURLProtocolClasses = []
        try? FileManager.default.removeItem(at: sandbox)
        try await super.tearDown()
    }

    func testAnAllowedDownloadAsksForTheFile() async throws {
        try enqueue()
        try await wait("it is handed over") { !self.handedOver.isEmpty }
        XCTAssertEqual(PlexQueueServer.requests("/library/sections").count, 1, "asked once")
        let request = try XCTUnwrap(handedOver.values.first)
        XCTAssertEqual(request.url?.absoluteString, base + "/library/parts/5/1700/file.mp4?download=1")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "tok")
        XCTAssertFalse(request.allowsCellularAccess, "the network rules count here too")
        XCTAssertFalse(request.allowsExpensiveNetworkAccess)
    }

    func testARefusalEndsTheDownloadWithItsReason() async throws {
        PlexQueueServer.allowsDownloads = false
        try enqueue()
        try await waitForFailure(PlexDownloadRefusal.ownerForbids)

        PlexQueueServer.allowsDownloads = true
        manager.plexPassForTesting = PlexPass.none
        await manager.retryDownload(itemId: "77", serverID: serverID)
        try await waitForFailure(PlexDownloadRefusal.needsPlexPass)

        manager.plexPassForTesting = .unknown
        await manager.retryDownload(itemId: "77", serverID: serverID)
        try await waitForFailure(PlexDownloadRefusal.unclear)
        XCTAssertTrue(handedOver.isEmpty)
        XCTAssertTrue(PlexQueueServer.requests("/file.mp4").isEmpty)
    }

    /// The owner may have turned downloads off since: a retry asks again.
    func testEveryStartAsksAgain() async throws {
        try enqueue()
        try await wait("it is handed over") { !self.handedOver.isEmpty }
        await manager.deleteDownload(itemId: "77", serverID: serverID, userInitiated: false)
        PlexQueueServer.allowsDownloads = false
        try enqueue()
        try await waitForFailure(PlexDownloadRefusal.ownerForbids)
    }

    /// No answer is not a no.
    func testAnUnreachableServerIsAskedAgainLater() async throws {
        PlexQueueServer.isReachable = false
        try enqueue()
        try await wait("the server is asked") { !PlexQueueServer.requests("/library/metadata/77").isEmpty }
        // Asked again until it answers, as when the network comes back.
        PlexQueueServer.isReachable = true
        try await wait("it goes on") {
            if !self.handedOver.isEmpty { return true }
            XCTAssertEqual(self.manager.downloadStatus(for: "77", serverID: self.serverID)?.status, .queued)
            self.manager.downloadNetworkSettingChanged()
            return false
        }
    }

    func testAFileThisDeviceCannotOpenIsNotFetched() async throws {
        PlexQueueServer.container = "mkv"
        try enqueue()
        try await waitForFailure(PlexError.unsupported)
        XCTAssertTrue(handedOver.isEmpty)
    }

    func testArtworkAndTheSubtitlesThatAreFilesOfTheirOwn() async throws {
        try insertFinished()
        // Returns at once if a pass is under way: that one then goes round again.
        await manager.backfillAssets()
        try await wait("everything is there") {
            DownloadSubtitleCompletion.isComplete(recordID: self.key) && PlexQueueServer.requests("/photo/:/transcode").count >= 3
        }

        let pictures = PlexQueueServer.requests("/photo/:/transcode")
        XCTAssertEqual(pictures.count, 3, "the episode's two and the show's poster")
        let subtitles = PlexQueueServer.requests("/library/streams/13")
        XCTAssertEqual(subtitles.count, 1)
        let question = PlexQueueServer.requests("/library/metadata/77")
        XCTAssertFalse(question.isEmpty)
        for request in pictures + subtitles + question {
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "tok")
            XCTAssertFalse(request.url?.query?.contains("tok") ?? false)
            XCTAssertFalse(request.allowsCellularAccess)
        }
        XCTAssertTrue(DownloadSubtitleCompletion.isComplete(recordID: key))

        // The server sends the file as it is: SRT.
        let file = DownloadFileManager.subtitlePath(for: "77", index: 13, language: "spa", serverID: serverID)
        let shown = SubtitleManager()
        let isLoaded = await shown.loadSubtitles(fileURL: file)
        XCTAssertTrue(isLoaded)
        XCTAssertEqual(shown.cues.map(\.text), ["Hola"])
        XCTAssertEqual(shown.cues.first?.startTime, 1)
        XCTAssertEqual(shown.cues.first?.endTime, 2.5)
    }

    /// From before there was any other kind of server.
    func testADownloadWithoutAServerIsNeverAPlexServers() {
        XCTAssertFalse(DownloadManager.mayHold(nil, .plex))
        XCTAssertTrue(DownloadManager.mayHold(nil, .jellyfin))
        XCTAssertTrue(DownloadManager.mayHold("server", .plex))
    }

    // MARK: - Helpers

    private func noteHandOvers() {
        guard let scheduled = Mirror(reflecting: manager).descendant("scheduledTasks") else { return }
        for (_, entry) in Mirror(reflecting: scheduled).children
        where Mirror(reflecting: entry).descendant("value", "recordID") as? String == key {
            guard let task = Mirror(reflecting: entry).descendant("value", "task") as? URLSessionTask else { continue }
            handedOver[task.taskIdentifier] = task.originalRequest
        }
    }

    private func enqueue() throws {
        let item = try JSONDecoder().decode(
            BaseItemDto.self, from: Data(#"{"Id":"77","Name":"Pilot","Type":"Episode","SeriesId":"70"}"#.utf8))
        manager.enqueueDownload(item: item, quality: .original, serverID: serverID)
    }

    private func insertFinished() throws {
        let context = try XCTUnwrap(container).mainContext
        let item = DownloadedItem(itemId: "77", name: "Pilot", itemType: .episode, quality: .original, serverID: serverID, seriesId: "70")
        item.status = .completed
        context.insert(item)
        try context.save()
        DownloadOwner.set("u1", recordID: item.recordID)
    }

    private func waitForFailure(_ reason: Error) async throws {
        try await wait("it fails: \(reason.localizedDescription)") {
            let record = self.manager.downloadStatus(for: "77", serverID: self.serverID)
            return record?.status == .failed && record?.errorMessage == reason.localizedDescription
        }
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Timed out: \(what)")
    }
}
