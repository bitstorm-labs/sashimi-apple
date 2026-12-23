import SwiftData
import XCTest
@testable import SashimiMobile

/// Signs anyone in, lists one episode, and answers a stopped report as told.
private final class ReportServer: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var status = 204
    nonisolated(unsafe) private static var reported = 0
    nonisolated(unsafe) private static var userRequests = 0
    /// Answers to reports that wait for `release`, while not nil.
    nonisolated(unsafe) private static var held: [() -> Void]?

    static var reports: Int { lock.withLock { reported } }
    static var userRequestCount: Int { lock.withLock { userRequests } }
    static func answer(_ status: Int) { lock.withLock { self.status = status; reported = 0 } }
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
        switch url.path {
        case "/Users/AuthenticateByName":
            answer(url, 200, #"{"User":{"Id":"u1","Name":"me"},"AccessToken":"token","ServerId":"s"}"#)
        case "/Users/u1":
            Self.lock.withLock { Self.userRequests += 1 }
            answer(url, 200, #"{"Id":"u1","Name":"me"}"#)
        case "/Shows/show/Episodes":
            answer(url, 200, #"{"Items":[{"Id":"ep","Name":"Pilot","Type":"Episode"}],"TotalRecordCount":1}"#)
        case "/Playback/BitrateTest":
            // A complete sample, so the bandwidth probe doesn't come back for more.
            answer(url, 200, String(repeating: "0", count: 1_100_000))
        case "/Sessions/Playing/Stopped":
            let send = { [self] in answer(url, Self.lock.withLock { Self.status }) }
            let isHeld = Self.lock.withLock { () -> Bool in
                Self.reported += 1
                Self.held?.append(send)
                return Self.held != nil
            }
            if !isHeld { send() }
        default:
            answer(url, 404)
        }
    }

    private func answer(_ url: URL, _ status: Int, _ body: String = "") {
        if let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// #1148: a position saved on this device reaches the server before Keep Next
/// deletes the watched episode, and one the server never takes is given up.
@MainActor
final class OfflineProgressReportTests: XCTestCase {
    private let defaultsKeys = ["servers", "activeServerId", "defaultServerId", "serverURL", "userId", "userName"]
    private var sandbox = FileManager.default.temporaryDirectory
    private var previousContainer: ModelContainer?
    private var previousPath = (true, false, false)
    private var container: ModelContainer?
    private var savedDefaults: [String: Any] = [:]
    private var server: ServerConfig?
    private var manager: DownloadManager { .shared }
    private var sessions: SessionManager { .shared }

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
        for item in try items() {
            await manager.deleteDownload(itemId: item.itemId, serverID: item.serverID, userInitiated: false)
        }
        for server in sessions.servers {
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

    /// Every play of a download leaves a position to send, also online: Keep
    /// Next sends it itself, or watched episodes would pile up.
    func testKeepNextSendsThePositionThenDeletesTheEpisode() async throws {
        try insertWatched()
        KeepNextEpisodesStore.shared.set(count: 1, serverID: try serverID(), seriesId: "show")

        KeepNextEpisodesService.shared.scheduleSync(after: .zero)

        try await wait("the watched episode goes") { (try? self.items().isEmpty) == true }
        XCTAssertEqual(ReportServer.reports, 1)
    }

    /// A server that never answers must not hold up everything else.
    func testWaitingForTheReportsHasALimit() async throws {
        try insertWatched()
        ReportServer.hold()

        await manager.syncPendingProgress(waitingAtMost: .milliseconds(100))
        XCTAssertTrue(try isPending())

        try await wait("the report is on its way") { ReportServer.reports == 1 }
        ReportServer.release()
        await manager.syncPendingProgress()
        XCTAssertFalse(try isPending())
        XCTAssertEqual(ReportServer.reports, 1, "sent twice")
    }

    func testATitleTheServerDoesNotHaveIsNotReportedAgain() async throws {
        try insertWatched()
        ReportServer.answer(404)
        await manager.syncPendingProgress()
        XCTAssertFalse(try isPending())
    }

    func testAServerErrorKeepsThePosition() async throws {
        try insertWatched()
        ReportServer.answer(500)
        for _ in 0..<4 { await manager.syncPendingProgress() }
        XCTAssertTrue(try isPending())
        XCTAssertEqual(ReportServer.reports, 4)
    }

    func testAPositionForARemovedServerIsDropped() async throws {
        try insertWatched()
        await sessions.removeServer(id: try serverID())
        await manager.syncPendingProgress()
        XCTAssertFalse(try isPending())
        XCTAssertEqual(ReportServer.reports, 0)
        XCTAssertEqual(try items().count, 1, "the finished download stays")
    }

    /// Three refusals, at least an hour apart: the account may only be shut
    /// out for now.
    func testARefusedPositionIsGivenUpAfterThreeTries() {
        let id = "refusal-test"
        let start = Date(timeIntervalSince1970: 1_000_000)
        defer { OfflineProgressRefusals.forget(recordID: id) }
        func isFinal(_ status: Int, hours: Double, ticks: Int64 = 1) -> Bool {
            OfflineProgressRefusals.isFinal(
                JellyfinError.httpError(statusCode: status), recordID: id, positionTicks: ticks,
                now: start.addingTimeInterval(hours * 3_600))
        }
        XCTAssertFalse(isFinal(403, hours: 0))
        XCTAssertFalse(isFinal(403, hours: 0.1))
        XCTAssertFalse(isFinal(403, hours: 0.2))
        XCTAssertFalse(isFinal(403, hours: 1))
        XCTAssertTrue(isFinal(403, hours: 2))
        XCTAssertFalse(isFinal(403, hours: 3, ticks: 2), "another position starts over")

        for status in [401, 408, 429, 500, 503] { XCTAssertFalse(isFinal(status, hours: 9), "\(status)") }
        XCTAssertFalse(OfflineProgressRefusals.isFinal(
            JellyfinError.networkError(URLError(.timedOut)), recordID: id, positionTicks: 1))
        XCTAssertFalse(OfflineProgressRefusals.isFinal(JellyfinError.sessionExpired, recordID: id, positionTicks: 1))
    }

    // MARK: - Helpers

    private func serverID() throws -> String { try XCTUnwrap(server).id }

    /// A finished download played to its end, the server not told yet.
    private func insertWatched() throws {
        let context = try XCTUnwrap(container).mainContext
        let item = DownloadedItem(itemId: "ep", name: "Pilot", itemType: .episode, quality: .high, serverID: try serverID())
        item.seriesId = "show"
        item.status = .completed
        item.videoFileName = "video.mp4"
        item.runTimeTicks = 1_000
        item.lastPlaybackPositionTicks = 1_000
        item.needsProgressSync = true
        context.insert(item)
        try context.save()
        let folder = DownloadFileManager.itemDirectory(for: "ep", serverID: try serverID())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("video".utf8).write(to: folder.appendingPathComponent("video.mp4"))
    }

    private func items() throws -> [DownloadedItem] {
        try XCTUnwrap(container).mainContext.fetch(FetchDescriptor<DownloadedItem>())
    }

    /// Read afresh: the flag is cleared on another context.
    private func isPending() throws -> Bool {
        let context = ModelContext(try XCTUnwrap(container))
        return try context.fetch(FetchDescriptor<DownloadedItem>()).contains(where: \.needsProgressSync)
    }

    private func wait(_ what: String, until done: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(15)
        while !done(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(done(), "never: \(what)")
    }
}
