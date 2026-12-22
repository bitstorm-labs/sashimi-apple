import Combine
import SwiftData
import XCTest
@testable import SashimiMobile

/// Refuses every video with a 401, as Jellyfin does for a revoked token.
private final class RefusingServer: URLProtocol {
    /// What it answers when asked who the token's user is.
    nonisolated(unsafe) static var userStatus = 200

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "refused.stub" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let status = switch url.path {
        case "/video": 401
        case "/Users/u1": Self.userStatus
        default: 404
        }
        if let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: Data(#"{"Id":"u1","Name":"me"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// #1112: a queued download carries the token it was queued with. Signing in
/// again revokes that one, and each used to fail for good.
@MainActor
final class DownloadReplacedTokenTests: XCTestCase {
    private let serverID = "replaced-token-server"
    private let taskMap = "downloadTaskMap"
    private let taskServerMap = "downloadTaskServerMap"
    private var sandbox = FileManager.default.temporaryDirectory
    private var previousContainer: ModelContainer?
    private var container: ModelContainer?
    private var session: URLSession?
    private var observation: AnyCancellable?
    /// The refused task, so a new one for the same download can be told apart.
    private var refusedTask = 0
    private var handedOverAgain = false
    private var errors: Set<String> = []
    private var manager: DownloadManager { .shared }

    override func setUp() async throws {
        try await super.setUp()
        RefusingServer.userStatus = 200
        JellyfinClient.testURLProtocolClasses = [RefusingServer.self]
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RefusingServer.self]
        DownloadAssetFetcher.sessionForTesting = URLSession(configuration: configuration)
        // The background session takes no stubs: a session with the same
        // delegate delivers the refusal the way the system does.
        session = URLSession(configuration: configuration, delegate: manager, delegateQueue: nil)
        sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("replaced-token-\(UUID().uuidString)", isDirectory: true)
        DownloadFileManager.rootOverrideForTests = sandbox
        previousContainer = manager.modelContainer
        let container = try ModelContainer(
            for: DownloadedItem.self, DownloadedSubtitle.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        self.container = container
        manager.setModelContainer(container)
    }

    override func tearDown() async throws {
        observation = nil
        await manager.deleteDownload(itemId: "ep", serverID: serverID, userInitiated: false)
        session?.invalidateAndCancel()
        manager.signInForTesting = nil
        if let previousContainer { manager.setModelContainer(previousContainer) }
        DownloadFileManager.rootOverrideForTests = nil
        DownloadAssetFetcher.sessionForTesting = nil
        JellyfinClient.testURLProtocolClasses = []
        try? FileManager.default.removeItem(at: sandbox)
        try await super.tearDown()
    }

    func testARefusedDownloadGoesOnWithTheCurrentToken() async throws {
        try signIn(token: "new")
        let item = try refuse(sentToken: "old")
        try await wait("it is handed over again") { self.handedOverAgain || item.status == .failed }
        XCTAssertTrue(handedOverAgain)
        XCTAssertFalse(errors.contains("Server returned HTTP 401"))
    }

    func testSignedOutItWaitsAndGoesOnAfterSigningIn() async throws {
        manager.signInForTesting = { _ in nil }
        let item = try refuse(sentToken: "old")
        try await assertWaits(item)

        try signIn(token: "new")
        await sessionChanges()
        try await wait("it goes on") { self.handedOverAgain || item.status == .failed }
        XCTAssertTrue(handedOverAgain)
    }

    /// Refused before the app itself learned that its session has ended.
    func testATokenTheServerNoLongerAcceptsWaitsForTheNextOne() async throws {
        RefusingServer.userStatus = 401
        try signIn(token: "old")
        let item = try refuse(sentToken: "old")
        try await assertWaits(item)
        await sessionChanges()
        XCTAssertFalse(handedOverAgain, "the same token again would only be refused again")

        try signIn(token: "new")
        await sessionChanges()
        try await wait("it goes on") { self.handedOverAgain || item.status == .failed }
        XCTAssertTrue(handedOverAgain)
    }

    /// The server takes the token but not for this: trying again can't help.
    func testARefusalOfAGoodTokenStillFails() async throws {
        try signIn(token: "old")
        let item = try refuse(sentToken: "old")
        try await wait("it fails") { item.status == .failed }
        XCTAssertEqual(item.errorMessage, "Server returned HTTP 401")
        XCTAssertFalse(handedOverAgain)
    }

    /// An Original's check that finds the session gone says nothing about the
    /// file: it used to turn the download into High.
    func testAnOriginalCheckWithoutASessionWaits() {
        for error in [JellyfinError.sessionExpired, .notConfigured] {
            XCTAssertEqual(DownloadHandOff.originalCheckOutcome(.failure(error)), .waitForNetwork)
        }
    }

    // MARK: - Helpers

    private func signIn(token: String) throws {
        let url = try XCTUnwrap(URL(string: "http://refused.stub"))
        let server = ServerConfig(id: serverID, name: "Stub", url: url, username: "me", userId: "u1")
        manager.signInForTesting = { _ in (server, token) }
    }

    /// The app's session manager says something changed, as after a sign-in.
    private func sessionChanges() async {
        SessionManager.shared.logout()
        await SessionManager.shared.pendingTeardown?.value
        // The downloads hear of it on the main queue's next turn.
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }

    /// A download under way whose task, sent with `sentToken`, gets a 401.
    private func refuse(sentToken: String) throws -> DownloadedItem {
        let context = try XCTUnwrap(container).mainContext
        let item = DownloadedItem(itemId: "ep", name: "Pilot", itemType: .episode, quality: .high, serverID: serverID)
        item.status = .downloading
        context.insert(item)
        try context.save()

        let url = try XCTUnwrap(URL(string: "http://refused.stub/video"))
        let request = try XCTUnwrap(DownloadURLBuilder.authorizedRequest(for: url, accessToken: sentToken))
        let session = try XCTUnwrap(session)
        // Well past the background session's own task numbers.
        let task = try XCTUnwrap((0..<500).map { _ in session.downloadTask(with: request) }.last)
        refusedTask = task.taskIdentifier
        var map = UserDefaults.standard.dictionary(forKey: taskMap) ?? [:]
        map[String(refusedTask)] = "ep"
        UserDefaults.standard.set(map, forKey: taskMap)
        var servers = UserDefaults.standard.dictionary(forKey: taskServerMap) ?? [:]
        servers[String(refusedTask)] = serverID
        UserDefaults.standard.set(servers, forKey: taskServerMap)

        // Every change of the download's state: the new task finds no server
        // and may fail (for that) before a poll would see it.
        observation = manager.$stateVersion.sink { [weak self] _ in
            guard let self else { return }
            if let message = item.errorMessage { errors.insert(message) }
            if tasks.contains(where: { $0 != String(self.refusedTask) }) { handedOverAgain = true }
        }
        task.resume()
        return item
    }

    /// The download's tasks, by number.
    private var tasks: [String] {
        let map = UserDefaults.standard.dictionary(forKey: taskMap) as? [String: String] ?? [:]
        return map.filter { $0.value == "ep" }.map(\.key)
    }

    /// Queued with nothing running, no error and no retry spent.
    private func assertWaits(_ item: DownloadedItem) async throws {
        try await wait("the refusal is handled") { self.tasks.isEmpty }
        XCTAssertEqual(item.status, .queued)
        XCTAssertNil(item.errorMessage)
        XCTAssertNil(manager.retryStore.entry(itemId: "ep", serverID: serverID))
        XCTAssertFalse(handedOverAgain)
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Timed out: \(what)")
    }
}
