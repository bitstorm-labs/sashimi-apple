import os
import XCTest
@testable import Sashimi

/// Notes which token each stopped report came with, and answers as told.
private final class ReportStub: URLProtocol {
    private static let state = OSAllocatedUnfairLock(initialState: (status: 204, tokens: [String]()))
    static var tokens: [String] { state.withLock { $0.tokens } }
    static func answer(_ status: Int) { state.withLock { $0 = (status, []) } }
    static func answerFromNowOn(_ status: Int) { state.withLock { $0.status = status } }
    /// Who signs in with a password, and the watched marks made.
    static let account = OSAllocatedUnfairLock(initialState: (user: "anna", token: "token-old"))
    static let marks = OSAllocatedUnfairLock(initialState: [String]())

    /// The answer to one report, waiting for `release`.
    private static let held = OSAllocatedUnfairLock(initialState: (holdsNext: false, answer: (@Sendable () -> Void)?.none))
    static var isHolding: Bool { held.withLock { $0.answer != nil } }
    static func holdNext() { held.withLock { $0.holdsNext = true } }
    static func release() {
        let answer = held.withLock { held in
            defer { held = (false, nil) }
            return held.answer
        }
        answer?()
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        var status = 404
        var body = ""
        if url.path == "/Users/AuthenticateByName" {
            status = 200
            let (user, token) = Self.account.withLock { $0 }
            body = #"{"User":{"Id":"\#(user)","Name":"\#(user)"},"AccessToken":"\#(token)","ServerId":"s"}"#
        }
        if url.path.contains("/PlayedItems/") {
            status = 200
            Self.marks.withLock { $0.append(url.path) }
        }
        if url.path == "/Sessions/Playing/Stopped" {
            let token = (request.value(forHTTPHeaderField: "Authorization") ?? "")
                .components(separatedBy: "Token=\"").last?.components(separatedBy: "\"").first ?? ""
            status = Self.state.withLock { state in
                state.tokens.append(token)
                return state.status
            }
        }
        let (answered, text) = (status, body)
        let send: @Sendable () -> Void = { [self] in finish(url, answered, text) }
        let isHeld = url.path == "/Sessions/Playing/Stopped" && Self.held.withLock { held in
            guard held.holdsNext else { return false }
            held = (false, send)
            return true
        }
        if !isHeld { send() }
    }

    private func finish(_ url: URL, _ status: Int, _ body: String) {
        if let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// #1150: Edit Server can sign a server in as someone else. What the previous
/// user watched must not reach the new one's account.
@MainActor
final class ReportsStayWithTheirUserTests: XCTestCase {
    private let defaultsKeys = ["servers", "activeServerId", "defaultServerId", "serverURL", "userId", "userName"]
    private var savedDefaults: [String: Any] = [:]
    private var manager = SessionManager(restoreOnLaunch: false)
    private var serverID = ""
    private let store = PlaybackReportStore.shared

    override func setUp() async throws {
        try await super.setUp()
        savedDefaults = UserDefaults.standard.dictionaryWithValues(forKeys: defaultsKeys)
        ReportStub.answer(204)
        ReportStub.account.withLock { $0 = ("anna", "token-old") }
        ReportStub.marks.withLock { $0 = [] }
        JellyfinClient.testURLProtocolClasses = [ReportStub.self]
        serverID = "report-user-\(UUID().uuidString)"
        let url = try XCTUnwrap(URL(string: "http://reports.example"))
        let server = ServerConfig(id: serverID, name: "Home", url: url, username: "anna", userId: "anna")
        // Saved but not the active one: nothing else asks its server for anything.
        manager = SessionManager(restoreOnLaunch: false, initialServers: [server])
        XCTAssertTrue(KeychainHelper.save("token-old", forKey: "accessToken.\(serverID)"))
    }

    override func tearDown() async throws {
        ReportStub.release()
        store.removeReports(forServer: serverID)
        KeychainHelper.delete(forKey: "accessToken.\(serverID)")
        ScopedJellyfinClients.remove(serverID: serverID)
        JellyfinClient.testURLProtocolClasses = []
        for (key, value) in savedDefaults { UserDefaults.standard.set(value is NSNull ? nil : value, forKey: key) }
        try await super.tearDown()
    }

    func testWaitingReportsAreSentBeforeTheEditAsTheirUser() async throws {
        store.enqueue(report("film"))
        try await edit(to: "ben")
        XCTAssertEqual(ReportStub.tokens, ["token-old"])
        XCTAssertEqual(waiting, [])
    }

    func testAnUnsentReportWaitsForItsUser() async throws {
        ReportStub.answer(500)
        store.enqueue(report("film"))
        try await edit(to: "ben")

        ReportStub.answer(204)
        await flush()
        XCTAssertEqual(ReportStub.tokens, [], "sent as the new user")
        XCTAssertEqual(waiting, ["film"])

        // By itself, before she can watch any further.
        try await edit(to: "anna")
        try await waitUntil { self.waiting.isEmpty }
        XCTAssertEqual(ReportStub.tokens, ["token-anna"])
    }

    /// The user changes while the first report of a pass is being sent: the
    /// new user's, behind it, doesn't go out with the old sign-in.
    func testAUserChangeDuringAPass() async throws {
        store.enqueue(report("film", user: "anna"))
        store.enqueue(report("show", user: "ben"))
        ReportStub.holdNext()
        let pass = Task { await flush() }
        try await waitUntil { ReportStub.isHolding }

        // What the edit itself sends fails, so both stay for the pass.
        ReportStub.answerFromNowOn(500)
        try await edit(to: "ben")
        try await waitUntil { ReportStub.tokens.count == 3 }
        XCTAssertEqual(ReportStub.tokens, ["token-old", "token-old", "token-ben"])

        ReportStub.release()
        await pass.value
        XCTAssertEqual(ReportStub.tokens.count, 4)
        XCTAssertEqual(ReportStub.tokens.last, "token-ben", "sent with the old user's client")
        XCTAssertEqual(waiting, ["show"])
    }

    /// Another address can be another server, with the same name but another
    /// user: only its answer says so.
    func testAnAddressThatTurnsOutToHaveAnotherUser() async throws {
        store.enqueue(report("film"))
        let url = try XCTUnwrap(URL(string: "http://other.example"))
        try await manager.updateServer(
            id: serverID, nameOverride: nil, serverURL: url, username: "anna", password: "pw"
        ) { _, _, _ in
            ServerEditAuthentication(accessToken: "token-other", deviceId: "edit-id", username: "anna", userId: "anna-2", serverName: "Other")
        }
        XCTAssertEqual(ReportStub.tokens, ["token-old"])
        XCTAssertEqual(waiting, [])
    }

    func testANewPasswordKeepsTheReports() async throws {
        store.enqueue(report("film"))
        try await edit(to: "anna")
        await flush()
        XCTAssertEqual(ReportStub.tokens, ["token-anna"])
        XCTAssertEqual(waiting, [])
    }

    func testRemovingTheServerDropsEveryUsersReports() async throws {
        ReportStub.answer(500)
        store.enqueue(report("film"))
        try await edit(to: "ben")
        store.enqueue(report("show"))
        XCTAssertEqual(waiting.count, 2)
        await manager.removeServer(id: serverID)
        XCTAssertEqual(waiting, [])
    }

    /// Two users' plays of one title are two plays: neither replaces, ends or
    /// overrules the other's.
    func testUsersPlaysOfOneTitleStayApart() throws {
        store.enqueue(report("film", user: "anna", kind: .progress, ticks: 100))
        store.enqueue(report("film", user: "anna", ticks: 200))
        store.enqueue(report("film", user: "ben", kind: .progress, ticks: 5))
        store.enqueue(report("film", user: "ben", ticks: 10))
        let left = store.reports.filter { $0.serverID == serverID }
        XCTAssertEqual(left.map(\.positionTicks), [200, 10])
        XCTAssertTrue(left.allSatisfy { $0.superseded != true })
    }

    /// Queued by an earlier version, without a user.
    func testReportsFromBeforeTheUpdateAreTheCurrentUsers() async throws {
        let suite = "ReportsStayWithTheirUser.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let earlier = """
            [{"id":"\(UUID().uuidString)","serverID":"\(serverID)","itemID":"film","kind":"stopped","positionTicks":7,
            "isPaused":false,"createdAt":\(Date().timeIntervalSinceReferenceDate),
            "completionStoppedDelivered":false,"completionMarkedPlayed":false}]
            """
        defaults.set(Data(earlier.utf8), forKey: "pendingPlaybackReports.v1")

        ReportStub.answer(500)
        let updated = PlaybackReportStore(defaults: defaults)
        XCTAssertEqual(updated.reports.map(\.positionTicks), [7])
        await PlaybackReportDelivery(store: updated, sessionManager: manager).flush()
        XCTAssertEqual(PlaybackReportStore(defaults: defaults).reports.map(\.userID), ["anna"])
    }

    /// The old sign-in has expired unnoticed: its 401 comes in the middle of
    /// the edit and must not sign the new user out.
    func testAnExpiredOldSignInDoesNotEndTheNewOne() async throws {
        let (shared, id) = try await signInForReal()
        ReportStub.answer(401)
        store.enqueue(PendingPlaybackReport(serverID: id, itemID: "film", playSessionID: "s", kind: .stopped, positionTicks: 1))
        try await edit(shared, id: id, to: "ben")
        await shared.pendingTeardown?.value
        XCTAssertFalse(ReportStub.tokens.isEmpty)
        XCTAssertTrue(shared.isAuthenticated)
        XCTAssertEqual(shared.activeServer.flatMap { shared.token(for: $0) }, "token-ben")
    }

    /// 401s are only ignored while an edit runs, not after one that failed.
    func testA401AfterAFailedEditStillSignsOut() async throws {
        let (shared, id) = try await signInForReal()
        let server = try XCTUnwrap(shared.activeServer)
        do {
            try await shared.updateServer(
                id: id, nameOverride: nil, serverURL: server.url, username: "ben", password: "wrong"
            ) { _, _, _ in throw JellyfinError.invalidCredentials }
            XCTFail("the edit should fail")
        } catch {}
        XCTAssertTrue(shared.isAuthenticated)

        ReportStub.answer(401)
        let client = try XCTUnwrap(shared.makeClient(for: id))
        try? await client.reportPlaybackStopped(itemId: "film", positionTicks: 1)
        await shared.pendingTeardown?.value
        XCTAssertFalse(shared.isAuthenticated)
    }

    /// The player hands its user to the reports it makes, also after an edit.
    func testThePlayersReportsNameTheUserWhoOpenedIt() async throws {
        let (shared, id) = try await signInForReal()
        ReportStub.answer(500)
        let player = PlayerViewModel(
            serverID: id, client: FakeMediaServerClient(kind: .jellyfin),
            reportDelivery: PlaybackReportDelivery(store: store, sessionManager: shared)
        )
        try await edit(shared, id: id, to: "ben")
        await player.playbackReporter.start(itemID: "film", positionTicks: 0, playSessionID: "s", playMethod: "DirectStream")
        player.playbackReporter.prepareStopped(itemID: "film", positionTicks: 5, playSessionID: "s")
        XCTAssertEqual(store.reports.filter { $0.serverID == id && $0.kind == .stopped }.map(\.userID), ["anna"])
    }

    /// #1181: Anna marks a title, which waits for a report on its way, and
    /// the app is switched to Ben meanwhile.
    func testAMarkThatWaitsStaysWithItsUser() async throws {
        let (shared, anna) = try await signInForReal()
        ReportStub.account.withLock { $0 = ("ben", "token-ben") }
        try await shared.login(serverURL: XCTUnwrap(URL(string: "http://reports.example")), username: "ben", password: "pw")
        let ben = try XCTUnwrap(shared.activeServerId)
        XCTAssertNotEqual(ben, anna)
        addTeardownBlock { @MainActor in await shared.removeServer(id: ben) }
        await shared.switchServer(to: anna)

        let delivery = PlaybackReportDelivery(store: store, sessionManager: shared)
        let film = store.enqueue(PendingPlaybackReport(
            serverID: anna, userID: "anna", itemID: "film", playSessionID: "s", kind: .stopped, positionTicks: 1))
        ReportStub.holdNext()
        let sending = Task { await delivery.deliver(film, using: JellyfinClient.shared) }
        try await waitUntil { ReportStub.isHolding }
        let marking = Task {
            try await delivery.mark("film", played: true, hasEpisodes: false, on: anna, through: JellyfinClient.shared)
        }
        // Long enough for the mark to have begun.
        try await Task.sleep(for: .milliseconds(100))
        await shared.switchServer(to: ben)
        ReportStub.release()
        _ = await sending.value
        try await marking.value
        XCTAssertEqual(ReportStub.marks.withLock { $0 }, ["/Users/anna/PlayedItems/film"])
    }

    // MARK: - Helpers

    private var waiting: [String] { store.reports.filter { $0.serverID == serverID }.map(\.itemID) }

    private func report(
        _ item: String, user: String? = nil, kind: PlaybackReportKind = .stopped, ticks: Int64 = 1
    ) -> PendingPlaybackReport {
        PendingPlaybackReport(
            serverID: serverID, userID: user, itemID: item, playSessionID: "s", kind: kind, positionTicks: ticks)
    }

    private func edit(to user: String) async throws {
        try await edit(manager, id: serverID, to: user)
    }

    private func edit(_ manager: SessionManager, id: String, to user: String) async throws {
        let server = try XCTUnwrap(manager.servers.first { $0.id == id })
        try await manager.updateServer(
            id: id, nameOverride: nil, serverURL: server.url, username: user, password: "pw"
        ) { _, _, _ in
            ServerEditAuthentication(accessToken: "token-\(user)", deviceId: "edit-id", username: user, userId: user, serverName: "Home")
        }
    }

    /// Signs the app itself in, as anna with "token-old".
    private func signInForReal() async throws -> (SessionManager, id: String) {
        let shared = SessionManager.shared
        XCTAssertEqual(shared.servers, [], "the test needs a signed-out app")
        await JellyfinClient.shared.remakeSessionsForTesting()
        let url = try XCTUnwrap(URL(string: "http://reports.example"))
        try await shared.login(serverURL: url, username: "anna", password: "pw")
        let id = try XCTUnwrap(shared.activeServerId)
        addTeardownBlock { @MainActor in
            await shared.removeServer(id: id)
            await shared.lastSessionRevocation?.value
            JellyfinClient.testURLProtocolClasses = []
            await JellyfinClient.shared.remakeSessionsForTesting()
        }
        return (shared, id)
    }

    private func waitUntil(_ done: () -> Bool, line: UInt = #line) async throws {
        let end = ContinuousClock.now + .seconds(15)
        while !done(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(done(), line: line)
    }

    private func flush() async {
        await PlaybackReportDelivery(store: store, sessionManager: manager).flush()
    }
}
