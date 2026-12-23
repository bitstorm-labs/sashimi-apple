import os
import XCTest
@testable import Sashimi

/// Notes which token each stopped report came with, and answers as told.
private final class ReportStub: URLProtocol {
    private static let state = OSAllocatedUnfairLock(initialState: (status: 204, tokens: [String]()))
    static var tokens: [String] { state.withLock { $0.tokens } }
    static func answer(_ status: Int) { state.withLock { $0 = (status, []) } }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        var status = 404
        var body = ""
        if url.path == "/Users/AuthenticateByName" {
            status = 200
            body = #"{"User":{"Id":"anna","Name":"anna"},"AccessToken":"token-old","ServerId":"s"}"#
        }
        if url.path == "/Sessions/Playing/Stopped" {
            let token = (request.value(forHTTPHeaderField: "Authorization") ?? "")
                .components(separatedBy: "Token=\"").last?.components(separatedBy: "\"").first ?? ""
            status = Self.state.withLock { state in
                state.tokens.append(token)
                return state.status
            }
        }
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
        JellyfinClient.testURLProtocolClasses = [ReportStub.self]
        serverID = "report-user-\(UUID().uuidString)"
        let url = try XCTUnwrap(URL(string: "http://reports.example"))
        let server = ServerConfig(id: serverID, name: "Home", url: url, username: "anna", userId: "anna")
        // Saved but not the active one: nothing else asks its server for anything.
        manager = SessionManager(restoreOnLaunch: false, initialServers: [server])
        XCTAssertTrue(KeychainHelper.save("token-old", forKey: "accessToken.\(serverID)"))
    }

    override func tearDown() async throws {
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

        try await edit(to: "anna")
        XCTAssertEqual(ReportStub.tokens, [])
        await flush()
        XCTAssertEqual(ReportStub.tokens, ["token-anna"])
        XCTAssertEqual(waiting, [])
    }

    /// Another address can be another server, with the same name but another
    /// user: only its answer says so.
    func testAnAddressThatTurnsOutToHaveAnotherUser() async throws {
        store.enqueue(report("film"))
        let url = try XCTUnwrap(URL(string: "http://other.example"))
        try await manager.updateServer(
            id: serverID, nameOverride: nil, serverURL: url, username: "anna", password: "pw"
        ) { _, _, _ in
            ServerEditAuthentication(accessToken: "token-other", username: "anna", userId: "anna-2", serverName: "Other")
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
        let shared = SessionManager.shared
        let url = try XCTUnwrap(URL(string: "http://reports.example"))
        XCTAssertEqual(shared.servers, [], "the test needs a signed-out app")
        await JellyfinClient.shared.remakeSessionsForTesting()
        try await shared.login(serverURL: url, username: "anna", password: "pw")
        let id = try XCTUnwrap(shared.activeServerId)
        addTeardownBlock { @MainActor in
            await shared.removeServer(id: id)
            await shared.lastSessionRevocation?.value
            await JellyfinClient.shared.remakeSessionsForTesting()
        }
        ReportStub.answer(401)
        store.enqueue(PendingPlaybackReport(serverID: id, itemID: "film", playSessionID: "s", kind: .stopped, positionTicks: 1))
        try await shared.updateServer(id: id, nameOverride: nil, serverURL: url, username: "ben", password: "pw") { _, _, _ in
            ServerEditAuthentication(accessToken: "token-ben", username: "ben", userId: "ben", serverName: "Home")
        }
        await shared.pendingTeardown?.value
        XCTAssertFalse(ReportStub.tokens.isEmpty)
        XCTAssertTrue(shared.isAuthenticated)
        XCTAssertEqual(shared.activeServer.flatMap { shared.token(for: $0) }, "token-ben")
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
        let server = try XCTUnwrap(manager.servers.first)
        try await manager.updateServer(
            id: serverID, nameOverride: nil, serverURL: server.url, username: user, password: "pw"
        ) { _, _, _ in
            ServerEditAuthentication(accessToken: "token-\(user)", username: user, userId: user, serverName: "Home")
        }
    }

    private func flush() async {
        await PlaybackReportDelivery(store: store, sessionManager: manager).flush()
    }
}
