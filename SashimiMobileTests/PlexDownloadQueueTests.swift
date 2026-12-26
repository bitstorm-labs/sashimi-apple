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
    @Locked static var isInTwoParts = false
    /// Where the server sends whoever asks for a file, and whether they are
    /// sent back from there.
    @Locked static var redirectsTo: String?
    @Locked static var sendsBack = false
    @Locked static var hasChosenSubtitle = false
    /// What the server says of the video it prepares.
    @Locked static var preparing = "processing"
    @Locked static var mediaStatus = 503
    /// Answers to addresses that end like this wait.
    @Locked static var held: String?
    /// Something that isn't Plex answers these: "" for all of them.
    @Locked static var garbled: String?
    @Locked private static var added = 0

    static func reset() {
        preparing = "processing"
        mediaStatus = 503
        held = nil
        garbled = nil
        added = 0
        asked = []
        allowsDownloads = true
        container = "mp4"
        status = 200
        isReachable = true
        isInTwoParts = false
        redirectsTo = nil
        sendsBack = false
        hasChosenSubtitle = false
    }

    static func requests(_ suffix: String) -> [URLRequest] { asked.filter { $0.url?.path.hasSuffix(suffix) == true } }

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix("plex-queue.stub") == true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        Self.asked.append(request)
        guard Self.isReachable else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        var target = url.path.contains("/parts/") ? Self.redirectsTo : nil
        if Self.sendsBack, url.host != "plex-queue.stub" { target = "http://plex-queue.stub/base/back/file.mp4" }
        if let target = target.flatMap(URL.init(string:)),
           let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString]) {
            var next = request
            next.url = target
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let isGarbled = Self.garbled.map(url.path.hasSuffix) ?? false
        let body = switch isGarbled ? "" : url.path {
        case "": "<html>Welcome to our Wi-Fi</html>"
        case "/base/identity": #"{"MediaContainer":{"machineIdentifier":"stub"}}"#
        case "/base/library/sections":
            #"{"MediaContainer":{"allowSync":false,"Directory":[{"key":"2","type":"show","title":"Shows","allowSync":\#(Self.allowsDownloads)}]}}"#
        case "/base/library/metadata/77", "/base/library/metadata/78": """
            {"MediaContainer":{"librarySectionID":2,"Metadata":[{"ratingKey":"77","type":"episode","title":"Pilot","viewCount":1,
              "Media":[{"id":1,"container":"\(Self.container)","bitrate":4000,"Part":[{"id":5,
                "key":"/library/parts/5/1700/file.\(Self.container)","container":"\(Self.container)","Stream":[
                  {"id":10,"streamType":1,"codec":"h264"},{"id":11,"streamType":2,"codec":"aac"},
                  {"id":12,"streamType":3,"codec":"srt","languageCode":"eng","selected":\(Self.hasChosenSubtitle)},
                  {"id":13,"streamType":3,"codec":"srt","languageCode":"spa","key":"/library/streams/13"}]}\(Self.isInTwoParts ? #",{"id":6,"key":"/library/parts/6/1700/file.mp4"}"# : "")]}]}]}}
            """
        case "/base/downloadQueue": #"{"MediaContainer":{"DownloadQueue":[{"id":4,"itemCount":0}]}}"#
        case "/base/downloadQueue/4/add": nextEntry()
        case let path where path.hasPrefix("/base/downloadQueue/4/items/"):
            #"{"MediaContainer":{"DownloadQueueItem":[{"id":1,"status":"\#(Self.preparing)"}]}}"#
        case "/base/library/streams/13": "1\n00:00:01,000 --> 00:00:02,500\nHola\n"
        default: "DATA"
        }
        guard Self.holds(url) else { return answer(url, body) }
        // Not on the thread the other requests need.
        DispatchQueue.global().async { [self] in
            while Self.holds(url) { usleep(5_000) }
            answer(url, body)
        }
    }

    private static func holds(_ url: URL) -> Bool { held.map(url.path.hasSuffix) ?? false }

    private func answer(_ url: URL, _ body: String) {
        let status = url.path.hasSuffix("/media") ? Self.mediaStatus : Self.status
        if let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func nextEntry() -> String {
        Self.added += 1
        return #"{"MediaContainer":{"AddedQueueItems":[{"key":"/library/metadata/77","id":\#(Self.added)}]}}"#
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
    private var session: URLSession?
    private var observation: AnyCancellable?
    /// What the background session was given, by task. Noted at each change of
    /// state: a task that finds no server is soon gone, and its request with it.
    private var handedOver: [Int: URLRequest] = [:]
    private var handedOverIDs: Set<String> = []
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
        session = URLSession(configuration: configuration, delegate: manager, delegateQueue: nil)
        UserDefaults.standard.removeObject(forKey: PlexDownloadEntries.key)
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
        for id in ["77", "78"] { await manager.deleteDownload(itemId: id, serverID: serverID, userInitiated: false) }
        DownloadClock.aheadForTesting = 0
        DownloadDiskBudget.admitsForTesting = true
        NetworkMonitor.shared.pathDidChange(satisfied: previousPath.0, expensive: previousPath.1, constrained: previousPath.2)
        UserDefaults.standard.set(previousCellular, forKey: DownloadNetworkPolicy.allowCellularKey)
        session?.invalidateAndCancel()
        manager.signInForTesting = nil
        manager.plexPassForTesting = nil
        if let previousContainer { manager.setModelContainer(previousContainer) }
        DownloadFileManager.rootOverrideForTests = nil
        DownloadAssetFetcher.sessionForTesting = nil
        PlexHTTP.testURLProtocolClasses = []
        UserDefaults.standard.removeObject(forKey: PlexDownloadEntries.key)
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

    /// Queued behind others for free space, for longer than an answer counts:
    /// the owner may have turned downloads off meanwhile.
    func testADownloadThatHadToWaitAsksAgain() async throws {
        PlexQueueServer.held = "/library/sections"
        try enqueue()
        try await wait("the server is asked") { !PlexQueueServer.requests("/library/sections").isEmpty }
        // Something else has taken the room meanwhile.
        DownloadDiskBudget.admitsForTesting = false
        PlexQueueServer.held = nil
        try await waitForAnswer()
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        XCTAssertFalse(isAsking, "the answer still counts")

        PlexQueueServer.allowsDownloads = false
        DownloadClock.aheadForTesting = 10 * 60
        DownloadDiskBudget.admitsForTesting = true
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await waitForFailure(PlexDownloadRefusal.ownerForbids)
        XCTAssertTrue(handedOver.isEmpty)
    }

    /// The app was stopped in the middle of a season's questions. What the
    /// first episode was told is too old for the second by then.
    func testAPermissionIsAsOldAsItsQuestion() async throws {
        PlexQueueServer.held = "/metadata/78"
        manager.downloadSeason(episodes: [try episode("77"), try episode("78")], quality: .original, serverID: serverID)
        try await wait("the second is asked about") { !PlexQueueServer.requests("/metadata/78").isEmpty }
        PlexQueueServer.allowsDownloads = false
        DownloadClock.aheadForTesting = 3 * 60 * 60
        PlexQueueServer.held = nil
        try await waitForFailure(PlexDownloadRefusal.ownerForbids, of: "78")
        XCTAssertEqual(handedOverIDs, ["77"])
    }

    /// The rest of a season isn't asked about with a sign-in that is gone.
    func testNothingMoreIsAskedAfterASignOut() async throws {
        PlexQueueServer.held = "/metadata/77"
        manager.downloadSeason(episodes: [try episode("77"), try episode("78")], quality: .original, serverID: serverID)
        try await wait("the first is asked about") { !PlexQueueServer.requests("/metadata/77").isEmpty }
        manager.signInForTesting = { _ in nil }
        PlexQueueServer.held = nil
        try await wait("the questions end") { self.asking.isEmpty }
        XCTAssertTrue(PlexQueueServer.requests("/metadata/78").isEmpty)
        XCTAssertTrue(handedOverIDs.isEmpty)
        XCTAssertEqual(manager.serversToSignInTo, [serverID])
    }

    /// One question is enough to know, and the rows say what is needed.
    func testARefusedSignInIsShown() async throws {
        PlexQueueServer.status = 401
        manager.downloadSeason(episodes: [try episode("77"), try episode("78")], quality: .original, serverID: serverID)
        try await wait("it is shown") { self.manager.serversToSignInTo == [self.serverID] }
        try await wait("the questions end") { self.asking.isEmpty }
        XCTAssertTrue(PlexQueueServer.requests("/metadata/78").isEmpty)
        XCTAssertEqual(manager.downloadStatus(for: "77", serverID: serverID)?.status, .queued)

        PlexQueueServer.status = 200
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await wait("both are handed over") { self.handedOverIDs == ["77", "78"] }
        XCTAssertTrue(manager.serversToSignInTo.isEmpty)
    }

    /// Whatever answers for the server on such a network isn't the server.
    func testASignInPageMakesADownloadWait() async throws {
        PlexQueueServer.garbled = ""
        try enqueue()
        try await wait("something answers") { !PlexQueueServer.requests("/library/metadata/77").isEmpty && !self.isAsking }
        XCTAssertEqual(manager.downloadStatus(for: "77", serverID: serverID)?.status, .queued)

        PlexQueueServer.garbled = nil
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await wait("it goes on") { !self.handedOver.isEmpty }
    }

    /// The server itself, not saying anything that means yes.
    func testAnUnclearAnswerEndsTheDownload() async throws {
        PlexQueueServer.garbled = "/library/sections"
        try enqueue()
        try await waitForFailure(PlexDownloadRefusal.unclear)
    }

    /// Asking about every waiting episode would be for nothing.
    func testADownloadThatHasNoRoomIsNotAskedAbout() async throws {
        DownloadDiskBudget.admitsForTesting = false
        try enqueue()
        try await wait("its turn is over") { self.asking.isEmpty }
        XCTAssertTrue(PlexQueueServer.requests("/metadata/77").isEmpty)
        XCTAssertEqual(manager.downloadStatus(for: "77", serverID: serverID)?.status, .queued)

        DownloadDiskBudget.admitsForTesting = true
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await wait("it is handed over") { !self.handedOver.isEmpty }
    }

    /// Half a film is not the film.
    func testATitleInSeveralFilesIsNotDownloaded() async throws {
        PlexQueueServer.isInTwoParts = true
        try enqueue()
        try await waitForFailure(PlexDownloadRefusal.severalFiles)
        XCTAssertTrue(handedOver.isEmpty)
    }

    func testAFileFromAnotherAddressIsNotDownloaded() async throws {
        // Straight there, or there and back.
        for sendsBack in [false, true] {
            PlexQueueServer.reset()
            PlexQueueServer.redirectsTo = "http://other.plex-queue.stub/file.mp4"
            PlexQueueServer.sendsBack = sendsBack
            try enqueue()
            try await waitForFailure(PlexDownloadRefusal.sentElsewhere)
            XCTAssertTrue(handedOver.isEmpty)
            let asked = PlexQueueServer.requests("/file.mp4")
            XCTAssertEqual(Set(asked.map { $0.url?.host }), ["plex-queue.stub"], "nothing is asked of the other address")
            await manager.deleteDownload(itemId: "77", serverID: serverID, userInitiated: false)
        }
    }

    /// On its own host, a server may send on to another path or to https.
    func testAFileFromAnotherPathIsDownloaded() async throws {
        PlexQueueServer.redirectsTo = base + "/back/file.mp4"
        try enqueue()
        try await wait("it is handed over") { !self.handedOver.isEmpty }
        XCTAssertFalse(PlexQueueServer.requests("/back/file.mp4").isEmpty)
    }

    /// Its episodes share their library and the viewer's Plex Pass.
    func testASeasonAsksForItsLibraryOnce() async throws {
        manager.downloadSeason(episodes: [try episode("77"), try episode("78")], quality: .original, serverID: serverID)
        try await wait("both are handed over") { self.handedOverIDs == ["77", "78"] }
        XCTAssertEqual(PlexQueueServer.requests("/library/sections").count, 1)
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

    // MARK: - Videos the server prepares

    /// An MKV, or a smaller size, is asked for once the server is preparing it.
    func testAnythingButTheFileItselfIsPrepared() async throws {
        for (container, quality) in [("mkv", DownloadQuality.original), ("mp4", .medium)] {
            PlexQueueServer.reset()
            PlexQueueServer.container = container
            handedOver = [:]
            try enqueue(quality)
            try await wait("it is handed over") { !self.handedOver.isEmpty }
            let request = try XCTUnwrap(handedOver.values.first)
            XCTAssertEqual(request.url?.absoluteString, base + "/downloadQueue/4/item/1/media")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "tok")
            XCTAssertFalse(request.allowsCellularAccess)
            XCTAssertEqual(PlexQueueServer.requests("/downloadQueue/4/add").count, 1)

            // Cancelled, it is taken off the server.
            await manager.deleteDownload(itemId: "77", serverID: serverID, userInitiated: false)
            try await wait("it is off the server") {
                PlexQueueServer.requests("/downloadQueue/4/items/1").contains { $0.httpMethod == "DELETE" }
            }
            try await wait("and forgotten") { PlexDownloadEntries.done[self.serverID] == nil }
        }
    }

    /// The server begins after the viewer has cancelled: nobody would fetch it.
    func testCancelledWhileTheServerIsAskedNothingStaysThere() async throws {
        PlexQueueServer.container = "mkv"
        PlexQueueServer.held = "/add"
        try enqueue()
        try await wait("the server is asked") { !PlexQueueServer.requests("/downloadQueue/4/add").isEmpty }
        await manager.deleteDownload(itemId: "77", serverID: serverID, userInitiated: false)
        PlexQueueServer.held = nil
        try await wait("it is off the server") {
            PlexQueueServer.requests("/downloadQueue/4/items/1").contains { $0.httpMethod == "DELETE" }
        }
        XCTAssertNil(PlexDownloadEntries.kept(key))
        XCTAssertTrue(handedOver.isEmpty)
    }

    /// The file would arrive without it: the server doesn't give out a
    /// subtitle that is inside another file.
    func testAChosenSubtitleInsideTheFileComesAlong() async throws {
        PlexQueueServer.hasChosenSubtitle = true
        try enqueue()
        try await wait("it is handed over") { !self.handedOver.isEmpty }
        XCTAssertTrue(PlexClient.isPreparedVideo(handedOver.values.first?.url))
        XCTAssertEqual(PlexDownloadEntries.subtitle(key)?.index, 12)
        XCTAssertEqual(PlexDownloadEntries.subtitle(key)?.language, "eng")
    }

    /// Here with nothing beside the video yet, as after a real download.
    func testAFinishedVideosSubtitlesGoBesideIt() async throws {
        let inside = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "embedded-subtitle", withExtension: "mp4"))
        // The first video a new simulator opens can take minutes.
        _ = try await EmbeddedSubtitles.lines(in: inside)
        try DownloadFileManager.createItemDirectory(for: "77", serverID: serverID)
        let video = DownloadFileManager.itemDirectory(for: "77", serverID: serverID).appendingPathComponent("video.mp4")
        try FileManager.default.copyItem(at: inside, to: video)
        let item = try insertFinished()
        item.videoFileName = "video.mp4"
        PlexDownloadEntries.keep(
            .init(entry: PlexDownloadEntry(queue: 4, item: 9), quality: .original, added: Date()),
            subtitle: .init(index: 12, language: "eng", title: "English"), recordID: key)

        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await wait("they are read") { PlexDownloadEntries.subtitle(self.key) == nil }
        let file = DownloadFileManager.subtitlePath(for: "77", index: 12, language: "eng", serverID: serverID)
        XCTAssertTrue(DownloadFileManager.fileExists(at: file))
        // Written on a context of its own, which the main one sees later.
        manager.persistence.flush()
        let saved = try ModelContext(XCTUnwrap(container)).fetch(FetchDescriptor<DownloadedItem>())
        XCTAssertEqual(saved.first?.subtitles.map(\.subtitleIndex), [12])
    }

    /// 503: not yet. It is asked for again later, with no new preparing, no
    /// failure and no retry spent.
    func testAVideoThatIsNotReadyIsAskedForAgainLater() async throws {
        let item = try insertPrepared()
        try answerMedia(503)
        try await wait("it is asked for again") { !self.handedOver.isEmpty }
        XCTAssertEqual(handedOver.values.first?.url?.absoluteString, base + "/downloadQueue/4/item/9/media")
        XCTAssertNil(item.errorMessage)
        XCTAssertNil(manager.retryStore.entry(itemId: "77", serverID: serverID))
        XCTAssertTrue(PlexQueueServer.requests("/add").isEmpty)
        XCTAssertEqual(PlexDownloadEntries.kept(key)?.entry.item, 9)
    }

    /// The server gave up on it or let it expire: prepared once more, and then
    /// it is a failure that retries like any other.
    func testAVideoTheServerNoLongerHasIsPreparedOnceMore() async throws {
        PlexQueueServer.preparing = "expired"
        PlexQueueServer.container = "mkv"
        let item = try insertPrepared()
        PlexQueueServer.held = "/add"
        try answerMedia(404)
        try await wait("it is prepared again") { !PlexQueueServer.requests("/add").isEmpty }

        // Gone again. Held above, so that the real task doesn't come between.
        keep(10, recordID: key)
        try answerMedia(404)
        try await wait("it fails") { item.errorMessage == String(localized: "The server couldn't prepare this video.") }
        XCTAssertNotNil(manager.retryStore.entry(itemId: "77", serverID: serverID), "it is tried again by itself")
        PlexQueueServer.held = nil
    }

    func testOnlyAFewVideosArePreparedAtOnce() async throws {
        let context = try XCTUnwrap(container).mainContext
        for number in 1...PlexDownloadEntries.limit {
            let item = DownloadedItem(itemId: "other\(number)", name: "", itemType: .movie, quality: .low, serverID: serverID)
            item.status = .downloading
            context.insert(item)
            keep(9 + number, recordID: item.recordID)
        }
        try context.save()
        PlexQueueServer.container = "mkv"
        try enqueue()
        for _ in 0..<5 { await Task.yield() }
        XCTAssertTrue(PlexQueueServer.requests("/library/metadata/77").isEmpty)
        XCTAssertEqual(manager.downloadStatus(for: "77", serverID: serverID)?.status, .queued)

        // One of them goes: its turn.
        await manager.deleteDownload(itemId: "other1", serverID: serverID, userInitiated: false)
        try await wait("it is prepared") { !self.handedOver.isEmpty }
        for number in 2...PlexDownloadEntries.limit {
            await manager.deleteDownload(itemId: "other\(number)", serverID: serverID, userInitiated: false)
        }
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

    /// Nothing to fetch is an answer; only no answer is for later.
    func testASubtitleThatIsNotThereIsNotAskedForAgain() async throws {
        let client = PlexClient(
            serverID: serverID, baseURL: try XCTUnwrap(URL(string: base)), token: "tok", accountUUID: "u1", machineIdentifier: "")
        let source = PlexDownloadSource(client: client) { .active }
        let missing = try await source.subtitleRequest(itemID: "77", streamIndex: 99)
        XCTAssertNil(missing)

        PlexQueueServer.isReachable = false
        do {
            _ = try await source.subtitleRequest(itemID: "77", streamIndex: 99)
            XCTFail("nobody answered")
        } catch {
            XCTAssertEqual(error as? PlexError, .network)
        }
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
        for id in ["77", "78"] where DownloadTaskMap.entries().values.contains(where: { $0.itemId == id && $0.serverID == serverID }) {
            handedOverIDs.insert(id)
        }
        for (_, entry) in Mirror(reflecting: scheduled).children
        where Mirror(reflecting: entry).descendant("value", "recordID") as? String == key {
            guard let task = Mirror(reflecting: entry).descendant("value", "task") as? URLSessionTask else { continue }
            handedOver[task.taskIdentifier] = task.originalRequest
        }
    }

    private func episode(_ id: String) throws -> BaseItemDto {
        try JSONDecoder().decode(
            BaseItemDto.self, from: Data(#"{"Id":"\#(id)","Name":"Pilot","Type":"Episode","SeriesId":"70"}"#.utf8))
    }

    private var asking: Set<String> { Mirror(reflecting: manager).descendant("askingServer") as? Set<String> ?? [] }
    private var isAsking: Bool { asking.contains(key) }

    private func waitForAnswer() async throws {
        try await wait("the server answers") { !PlexQueueServer.requests("/library/sections").isEmpty && !self.isAsking }
    }

    private func keep(_ item: Int, recordID: String) {
        PlexDownloadEntries.keep(
            .init(entry: PlexDownloadEntry(queue: 4, item: item), quality: .original, added: Date()), subtitle: nil, recordID: recordID)
    }

    /// Under way, with the server preparing entry 9.
    private func insertPrepared() throws -> DownloadedItem {
        let context = try XCTUnwrap(container).mainContext
        let item = DownloadedItem(itemId: "77", name: "Pilot", itemType: .episode, quality: .original, serverID: serverID, seriesId: "70")
        item.status = .downloading
        context.insert(item)
        try context.save()
        DownloadOwner.set("u1", recordID: item.recordID)
        keep(9, recordID: item.recordID)
        return item
    }

    /// The download's task gets this answer. The background session takes no
    /// stubs: a session with the same delegate delivers it as the system does.
    private func answerMedia(_ status: Int) throws {
        PlexQueueServer.mediaStatus = status
        let url = try XCTUnwrap(URL(string: base + "/downloadQueue/4/item/9/media"))
        let session = try XCTUnwrap(session)
        // Well past the background session's own task numbers.
        let task = try XCTUnwrap((0..<500).map { _ in session.downloadTask(with: URLRequest(url: url)) }.last)
        DownloadTaskMap.add(task.taskIdentifier, itemId: "77", serverID: serverID)
        task.resume()
    }

    private func enqueue(_ quality: DownloadQuality = .original) throws {
        manager.enqueueDownload(item: try episode("77"), quality: quality, serverID: serverID)
    }

    @discardableResult
    private func insertFinished() throws -> DownloadedItem {
        let context = try XCTUnwrap(container).mainContext
        let item = DownloadedItem(itemId: "77", name: "Pilot", itemType: .episode, quality: .original, serverID: serverID, seriesId: "70")
        item.status = .completed
        context.insert(item)
        try context.save()
        DownloadOwner.set("u1", recordID: item.recordID)
        return item
    }

    private func waitForFailure(_ reason: Error, of id: String = "77") async throws {
        try await wait("it fails: \(reason.localizedDescription)") {
            let record = self.manager.downloadStatus(for: id, serverID: self.serverID)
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
