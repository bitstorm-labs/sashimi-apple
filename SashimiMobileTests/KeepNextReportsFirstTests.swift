import SwiftData
import XCTest
@testable import SashimiMobile

/// Signs anyone in, lists one episode, and answers a stopped report as told.
final class ReportServer: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var status = 204
    nonisolated(unsafe) private static var reported = 0
    nonisolated(unsafe) private static var userRequests = 0
    nonisolated(unsafe) private static var senders: [String] = []
    /// Answers to reports that wait for `release`, while not nil.
    nonisolated(unsafe) private static var held: [() -> Void]?
    /// The token whose user has watched the episode, on the server.
    nonisolated(unsafe) private static var watcher: String?
    nonisolated(unsafe) private static var heldEpisodes: [() -> Void]?
    nonisolated(unsafe) private static var episodeAskers: [String] = []
    nonisolated(unsafe) private static var markAskers: [String] = []
    /// Where the episode stands on the server.
    nonisolated(unsafe) private static var state = (position: 0, isPlayed: false)

    static var position: Int { lock.withLock { state.position } }
    static var isPlayed: Bool { lock.withLock { state.isPlayed } }

    static var reports: Int { lock.withLock { reported } }
    /// The tokens the reports came with, in order.
    static var reportTokens: [String] { lock.withLock { senders } }
    static var userRequestCount: Int { lock.withLock { userRequests } }
    /// The tokens Keep Next asked for the show's episodes with, in order.
    static var episodeTokens: [String] { lock.withLock { episodeAskers } }
    /// The same for the Downloads screen's watched marks.
    static var markTokens: [String] { lock.withLock { markAskers } }
    static func markWatched(by token: String?) { lock.withLock { watcher = token } }
    static func holdEpisodes() { lock.withLock { heldEpisodes = [] } }
    static func releaseEpisodes() {
        let waiting = lock.withLock { () -> [() -> Void] in
            defer { heldEpisodes = nil }
            return heldEpisodes ?? []
        }
        waiting.forEach { $0() }
    }
    static func answer(_ status: Int) { lock.withLock { self.status = status; reported = 0; senders = []; episodeAskers = []; markAskers = []; state = (0, false) } }
    static func hold() { lock.withLock { held = [] } }
    static func release() {
        let waiting = lock.withLock { () -> [() -> Void] in
            defer { held = nil }
            return held ?? []
        }
        waiting.forEach { $0() }
    }

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "report.stub" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let token = (request.value(forHTTPHeaderField: "Authorization") ?? "")
            .components(separatedBy: "Token=\"").last?.components(separatedBy: "\"").first ?? ""
        switch url.path {
        case "/Users/AuthenticateByName":
            answer(url, 200, #"{"User":{"Id":"u1","Name":"me"},"AccessToken":"token","ServerId":"s"}"#)
        case "/Users/u1", "/Users/u2", "/Users/u3":
            Self.lock.withLock { Self.userRequests += 1 }
            answer(url, 200, #"{"Id":"\#(url.lastPathComponent)","Name":"me"}"#)
        case "/Shows/show/Episodes", "/Users/u1/Items", "/Users/u2/Items":
            let played = Self.lock.withLock { Self.watcher == token }
            // Watched after it was downloaded: Keep Next may delete it.
            let date = played ? #","LastPlayedDate":"2099-01-01T00:00:00Z""# : ""
            let item = #"{"Id":"ep","Name":"Pilot","Type":"Episode","SeriesId":"show","UserData":{"PlaybackPositionTicks":0,"PlayCount":0,"IsFavorite":false,"Played":\#(played)\#(date)}}"#
            let send = { [self] in answer(url, 200, #"{"Items":[\#(item)],"TotalRecordCount":1}"#) }
            let isKeepNext = url.path.hasPrefix("/Shows/")
            // The app itself runs too: its Home asks at the same address for
            // what was played last, whenever it gets to it. The marks are
            // asked for by id.
            guard isKeepNext || url.query?.contains("Ids=") == true else { return send() }
            let isHeld = Self.lock.withLock { () -> Bool in
                if isKeepNext { Self.episodeAskers.append(token) } else { Self.markAskers.append(token) }
                Self.heldEpisodes?.append(send)
                return Self.heldEpisodes != nil
            }
            if !isHeld { send() }
        case "/Playback/BitrateTest":
            // A complete sample, so the bandwidth probe doesn't come back for more.
            answer(url, 200, String(repeating: "0", count: 1_100_000))
        case "/Users/u1/PlayedItems/ep", "/Users/u2/PlayedItems/ep":
            let status = Self.lock.withLock { () -> Int in
                if Self.status == 204 { Self.state = (0, request.httpMethod != "DELETE") }
                return Self.status
            }
            answer(url, status)
        case "/Sessions/Playing/Stopped":
            let ticks = Self.positionTicks(in: request)
            let send = { [self] in
                answer(url, Self.lock.withLock { () -> Int in
                    // The episode is 1000 ticks long, watched at 90%.
                    if Self.status == 204 { Self.state = ticks >= 900 ? (0, true) : (ticks, Self.state.isPlayed) }
                    return Self.status
                })
            }
            let isHeld = Self.lock.withLock { () -> Bool in
                Self.reported += 1
                Self.senders.append(token)
                Self.held?.append(send)
                return Self.held != nil
            }
            if !isHeld { send() }
        default:
            answer(url, 404)
        }
    }

    private static func positionTicks(in request: URLRequest) -> Int {
        guard let stream = request.httpBodyStream else { return 0 }
        stream.open()
        defer { stream.close() }
        let body = try? JSONSerialization.jsonObject(with: stream) as? [String: Any]
        return body?["PositionTicks"] as? Int ?? 0
    }

    private func answer(_ url: URL, _ status: Int, _ body: String = "") {
        if let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Signed in to `ReportServer`, with an empty download list.
@MainActor
class ProgressReportTestCase: XCTestCase {
    private let defaultsKeys = ["servers", "activeServerId", "defaultServerId", "serverURL", "userId", "userName"]
    private var sandbox = FileManager.default.temporaryDirectory
    private var previousContainer: ModelContainer?
    private var previousPath = (true, false, false)
    private var container: ModelContainer?
    private var savedDefaults: [String: Any] = [:]
    private var server: ServerConfig?
    var manager: DownloadManager { .shared }
    var sessions: SessionManager { .shared }

    override func setUp() async throws {
        try await super.setUp()
        ReportServer.answer(204)
        JellyfinClient.testURLProtocolClasses = [ReportServer.self]
        savedDefaults = UserDefaults.standard.dictionaryWithValues(forKeys: defaultsKeys)
        await JellyfinClient.shared.remakeSessionsForTesting()
        sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("progress-report-\(UUID().uuidString)", isDirectory: true)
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
        monitor.pathDidChange(satisfied: true, expensive: false, constrained: false)

        let asked = ReportServer.userRequestCount
        try await sessions.login(
            serverURL: XCTUnwrap(URL(string: "http://report.stub")), username: "me", password: "pw")
        try await wait("the sign-in has settled") { ReportServer.userRequestCount > asked }
        server = sessions.activeServer
    }

    override func tearDown() async throws {
        ReportServer.release()
        ReportServer.releaseEpisodes()
        ReportServer.markWatched(by: nil)
        for item in try items() {
            await manager.deleteDownload(itemId: item.itemId, serverID: item.serverID, userInitiated: false)
        }
        for server in sessions.servers {
            PlaybackReportStore.shared.removeReports(forServer: server.id)
            KeepNextEpisodesStore.shared.removeAll(serverID: server.id)
            await sessions.removeServer(id: server.id)
            await sessions.lastSessionRevocation?.value
        }
        NetworkMonitor.shared.pathDidChange(satisfied: previousPath.0, expensive: previousPath.1, constrained: previousPath.2)
        if let previousContainer { manager.setModelContainer(previousContainer) }
        DownloadFileManager.rootOverrideForTests = nil
        JellyfinClient.testURLProtocolClasses = []
        await JellyfinClient.shared.remakeSessionsForTesting()
        for (key, value) in savedDefaults { UserDefaults.standard.set(value is NSNull ? nil : value, forKey: key) }
        try? FileManager.default.removeItem(at: sandbox)
        try await super.tearDown()
    }

    // MARK: - Helpers

    func serverID() throws -> String { try XCTUnwrap(server).id }

    /// A finished download played to its end, the server not told yet.
    func insertWatched() throws {
        try insertDownload()
        try play("first", to: 1_000)
        manager.persistence.flush()
    }

    /// What the player saves as it closes.
    func play(_ playID: String, to ticks: Int64, as userID: String? = nil) throws {
        manager.savePlaybackPosition(
            itemId: "ep", serverID: try serverID(), userID: userID, playID: playID, positionTicks: ticks, finished: false)
    }

    /// A finished download. `noted`: an earlier version of the app left it at
    /// its end and noted on it that the server is still to be told.
    func insertDownload(noted: Bool = false, on server: String? = nil) throws {
        let serverID = try server ?? serverID()
        let context = try XCTUnwrap(container).mainContext
        let item = DownloadedItem(itemId: "ep", name: "Pilot", itemType: .episode, quality: .high, serverID: serverID)
        item.seriesId = "show"
        item.status = .completed
        item.videoFileName = "video.mp4"
        item.runTimeTicks = 1_000
        if noted {
            item.lastPlaybackPositionTicks = 1_000
            item.needsProgressSync = true
        }
        context.insert(item)
        try context.save()
        let folder = DownloadFileManager.itemDirectory(for: "ep", serverID: serverID)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("video".utf8).write(to: folder.appendingPathComponent("video.mp4"))
    }

    func items() throws -> [DownloadedItem] {
        try XCTUnwrap(container).mainContext.fetch(FetchDescriptor<DownloadedItem>())
    }

    /// Reads the download as it is stored now.
    func stored<Value>(_ read: (DownloadedItem) -> Value) throws -> Value {
        let context = ModelContext(try XCTUnwrap(container))
        return read(try XCTUnwrap(context.fetch(FetchDescriptor<DownloadedItem>()).first))
    }

    /// Whether the server is still to be told, for the user signed in now.
    func isPending() throws -> Bool {
        // Read afresh: a note is cleared on another context.
        let context = ModelContext(try XCTUnwrap(container))
        return try context.fetch(FetchDescriptor<DownloadedItem>()).contains(where: manager.hasUnsentPosition)
    }

    /// As an earlier version did, on the download as it is stored now.
    func noteAgain() throws {
        let context = ModelContext(try XCTUnwrap(container))
        for item in try context.fetch(FetchDescriptor<DownloadedItem>()) { item.needsProgressSync = true }
        try context.save()
    }

    // XCTestCase offers its methods to Objective-C, which can't take this one.
    @nonobjc func wait(_ what: String, until done: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(15)
        while !done(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(done(), "never: \(what)")
    }
}

/// #1148: a position saved on this device reaches the server before Keep Next
/// deletes the watched episode.
final class KeepNextReportsFirstTests: ProgressReportTestCase {
    /// Every play of a download leaves a position to send, also online: Keep
    /// Next sends it itself, or watched episodes would pile up.
    func testKeepNextSendsThePositionThenDeletesTheEpisode() async throws {
        try insertWatched()
        KeepNextEpisodesStore.shared.set(count: 1, serverID: try serverID(), seriesId: "show")

        KeepNextEpisodesService.shared.scheduleSync(after: .zero)

        try await wait("the watched episode goes") { (try? self.items().isEmpty) == true }
        XCTAssertEqual(ReportServer.reports, 1)
    }
}
