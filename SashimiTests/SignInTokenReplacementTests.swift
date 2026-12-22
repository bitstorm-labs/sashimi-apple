import Combine
import XCTest
@testable import Sashimi

/// Answers "METHOD /path", and can hold an answer until the test lets it go.
private final class HeldStub: URLProtocol {
    struct Recorded {
        let key: String
        let host: String
        let authorization: String
    }

    private static let lock = NSLock()
    /// Answers given in turn; the last one repeats.
    nonisolated(unsafe) private static var answers: [String: [(Int, String)]] = [:]
    nonisolated(unsafe) private static var held: [String: [() -> Void]] = [:]
    nonisolated(unsafe) private static var log: [Recorded] = []

    static func reset() { lock.withLock { answers = [:]; held = [:]; log = [] } }
    static func answer(_ key: String, _ turns: (Int, String)...) { lock.withLock { answers[key] = turns } }
    /// Requests to `key` get no answer until `release(key)`.
    static func hold(_ key: String) { lock.withLock { held[key] = [] } }
    static func release(_ key: String) {
        (lock.withLock { held.removeValue(forKey: key) } ?? []).forEach { $0() }
    }
    static func requests(_ key: String) -> [Recorded] { lock.withLock { log.filter { $0.key == key } } }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let key = "\(request.httpMethod ?? "GET") \(url.path)"
        let (status, body) = Self.lock.withLock { () -> (Int, String) in
            Self.log.append(Recorded(key: key, host: url.host ?? "",
                                     authorization: request.value(forHTTPHeaderField: "Authorization") ?? ""))
            guard var turns = Self.answers[key], let first = turns.first else { return (404, "") }
            if turns.count > 1 { turns.removeFirst() }
            Self.answers[key] = turns
            return first
        }
        let send = { [self] in
            if let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil) {
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            }
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        let isHeld = Self.lock.withLock { () -> Bool in
            guard Self.held[key] != nil else { return false }
            Self.held[key]?.append(send)
            return true
        }
        if !isHeld { send() }
    }
}

/// Since 10.9 Jellyfin revokes a device's old token when the same user signs in
/// on it again. The new token has to take the old one's place whatever becomes
/// of the sign-in, and the live session goes on meanwhile (#1105).
@MainActor
final class SignInTokenReplacementTests: XCTestCase {
    private let passwordSignIn = "POST /Users/AuthenticateByName"
    private let quickConnectSignIn = "POST /Users/AuthenticateWithQuickConnect"
    /// A request only these tests make: the app's Home also loads while
    /// `SessionManager.shared` is signed in.
    private let probe = "GET /Users/late"
    private let defaultsKeys = ["servers", "activeServerId", "defaultServerId", "serverURL", "userId", "userName"]
    private var savedDefaults: [String: Any] = [:]
    // swiftlint:disable:next force_unwrapping
    private let home = URL(string: "http://home.example")!
    // swiftlint:disable:next force_unwrapping
    private let other = URL(string: "http://other.example")!

    override func setUp() async throws {
        try await super.setUp()
        savedDefaults = UserDefaults.standard.dictionaryWithValues(forKeys: defaultsKeys)
        HeldStub.reset()
        // A complete sample, so the bandwidth probe doesn't come back for more.
        HeldStub.answer("GET /Playback/BitrateTest", (200, String(repeating: "0", count: 1_100_000)))
        JellyfinClient.testURLProtocolClasses = [HeldStub.self]
        await JellyfinClient.shared.remakeSessionsForTesting()
    }

    override func tearDown() async throws {
        for key in [passwordSignIn, quickConnectSignIn, probe] { HeldStub.release(key) }
        await JellyfinClient.shared.clearCredentials()
        JellyfinClient.testURLProtocolClasses = []
        await JellyfinClient.shared.remakeSessionsForTesting()
        for key in defaultsKeys { UserDefaults.standard.set(savedDefaults[key] is NSNull ? nil : savedDefaults[key], forKey: key) }
        try await super.tearDown()
    }

    func testAddingTheSignedInAccountAgainKeepsTheNewToken() async throws {
        let (manager, server) = try await signedIn(token: "old")
        HeldStub.answer(passwordSignIn, session("new"))
        await assertDuplicate { try await manager.login(serverURL: self.home, username: "me", password: "pw") }
        try await assertLive(manager, server, token: "new")

        HeldStub.answer(quickConnectSignIn, session("newer"))
        await assertDuplicate { try await manager.loginWithQuickConnect(serverURL: self.home, secret: "s") }
        try await assertLive(manager, server, token: "newer")
    }

    func testTheLiveSessionKeepsItsServerDuringASignIn() async throws {
        let (manager, server) = try await signedIn(token: "old")
        HeldStub.answer(passwordSignIn, (401, ""))
        HeldStub.hold(passwordSignIn)
        let attempt = Task { try await manager.login(serverURL: self.other, username: "me", password: "wrong") }
        try await wait("the sign-in is under way") { HeldStub.requests(self.passwordSignIn).last?.host == "other.example" }
        try await assertLive(manager, server, token: "old")

        HeldStub.release(passwordSignIn)
        guard case .failure = await attempt.result else { return XCTFail("the password was wrong") }
        try await assertLive(manager, server, token: "old")
    }

    /// Backing out can't call back a token the server is already issuing.
    func testBackingOutKeepsTheNewToken() async throws {
        let (manager, server) = try await signedIn(token: "old")
        HeldStub.answer(passwordSignIn, session("new"))
        try await backOut { try await manager.login(serverURL: self.home, username: "me", password: "pw") }
        try await assertLive(manager, server, token: "new")
    }

    func testBackingOutOfANewServerAddsNothing() async throws {
        let (manager, server) = try await signedIn(token: "old")
        HeldStub.answer(passwordSignIn, session("new"))
        try await backOut { try await manager.login(serverURL: self.other, username: "me", password: "pw") }
        XCTAssertEqual(manager.servers.map(\.id), [server.id])
        try await assertLive(manager, server, token: "old")
    }

    /// Backed out and tried again at once: the later sign-in's token counts.
    func testTryingAgainWhileACancelledSignInIsStillRunning() async throws {
        let (manager, server) = try await signedIn(token: "old")
        HeldStub.answer(passwordSignIn, session("new"), session("newer"))
        HeldStub.hold(passwordSignIn)
        let sent = HeldStub.requests(passwordSignIn).count
        let first = Task { try await manager.login(serverURL: self.home, username: "me", password: "pw") }
        try await wait("the first is under way") { HeldStub.requests(self.passwordSignIn).count > sent }
        first.cancel()
        let second = Task { try await manager.login(serverURL: self.home, username: "me", password: "pw") }
        await Task.yield()
        HeldStub.release(passwordSignIn)
        _ = await first.result
        _ = await second.result
        try await assertLive(manager, server, token: "newer")
    }

    /// The signed-in root reloads as `activeServerId` changes, so the client
    /// has to be on the new server by then; and a re-auth prompt left from
    /// launch must not come up over it.
    func testANewServerIsPublishedOnceTheClientPointsAtIt() async throws {
        let (manager, server) = try await signedIn(token: "old")
        manager.reauthServer = server
        var urlWhenPublished: URL?
        let observation = manager.$activeServerId.dropFirst().sink { _ in urlWhenPublished = manager.serverURL }
        defer { observation.cancel() }
        HeldStub.answer(passwordSignIn, session("other-token"))
        try await manager.login(serverURL: other, username: "me", password: "pw")

        XCTAssertEqual(urlWhenPublished, other)
        XCTAssertNil(manager.reauthServer)
        let added = try XCTUnwrap(manager.activeServer)
        XCTAssertEqual(manager.servers.map(\.id), [server.id, added.id])
        try await assertLive(manager, added, token: "other-token")
        await manager.removeServer(id: added.id)
    }

    // MARK: - A 401 for the replaced token
    // `JellyfinClient` reports these to the app's own session manager.

    func testALate401ForTheReplacedTokenDoesNotSignOut() async throws {
        let manager = SessionManager.shared
        let (_, server) = try await signedIn(token: "old", manager: manager)
        HeldStub.answer(probe, (401, ""))
        HeldStub.hold(probe)
        let late = Task { try await JellyfinClient.shared.getUser(userId: "late") }
        try await wait("a request is out with the old token") { !HeldStub.requests(self.probe).isEmpty }

        HeldStub.answer(passwordSignIn, session("new"))
        await assertDuplicate { try await manager.login(serverURL: self.home, username: "me", password: "pw") }
        HeldStub.release(probe)
        _ = await late.result

        await manager.pendingTeardown?.value
        try await assertLive(manager, server, token: "new")
    }

    /// The server has revoked the old token, and its answer with the new one
    /// is still on the way.
    func testA401WhileTheNewTokenIsOnItsWayDoesNotSignOut() async throws {
        let manager = SessionManager.shared
        let (_, server) = try await signedIn(token: "old", manager: manager)
        HeldStub.answer(passwordSignIn, session("new"))
        HeldStub.hold(passwordSignIn)
        let sent = HeldStub.requests(passwordSignIn).count
        let attempt = Task { try await manager.login(serverURL: self.home, username: "me", password: "pw") }
        try await wait("the sign-in is under way") { HeldStub.requests(self.passwordSignIn).count > sent }

        // Not even for a moment: the app would drop to the sign-in screen.
        var signedOut = false
        let observation = manager.$isAuthenticated.sink { if !$0 { signedOut = true } }
        defer { observation.cancel() }
        HeldStub.answer(probe, (401, ""))
        let refused = Task { try await JellyfinClient.shared.getUser(userId: "late") }
        try await wait("the old token is refused") { !HeldStub.requests(self.probe).isEmpty }
        HeldStub.release(passwordSignIn)
        _ = await attempt.result
        _ = await refused.result

        await manager.pendingTeardown?.value
        XCTAssertFalse(signedOut)
        try await assertLive(manager, server, token: "new")
    }

    func testA401ForTheCurrentTokenStillSignsOut() async throws {
        let manager = SessionManager.shared
        _ = try await signedIn(token: "old", manager: manager)
        HeldStub.answer(probe, (401, ""))
        _ = try? await JellyfinClient.shared.getUser(userId: "late")
        XCTAssertFalse(manager.isAuthenticated)
        XCTAssertEqual(manager.logoutReason, .sessionExpired)
        await manager.pendingTeardown?.value
    }

    // MARK: - Helpers

    private func session(_ token: String) -> (Int, String) {
        (200, #"{"User":{"Id":"u1","Name":"me"},"AccessToken":"\#(token)","ServerId":"s"}"#)
    }

    /// Signed in to `home` through the real sign-in, and removed again after the test.
    private func signedIn(token: String, manager: SessionManager? = nil) async throws -> (SessionManager, ServerConfig) {
        let manager = manager ?? SessionManager(restoreOnLaunch: false, suppressRestore: true)
        HeldStub.answer(passwordSignIn, session(token))
        try await manager.login(serverURL: home, username: "me", password: "pw")
        let server = try XCTUnwrap(manager.activeServer)
        addTeardownBlock { @MainActor in
            await manager.removeServer(id: server.id)
            await manager.lastSessionRevocation?.value
        }
        return (manager, server)
    }

    /// Starts `signIn`, cancels it once the server has it, then lets the server answer.
    private func backOut(of signIn: @escaping @MainActor () async throws -> Void) async throws {
        HeldStub.hold(passwordSignIn)
        let sent = HeldStub.requests(passwordSignIn).count
        let attempt = Task { try await signIn() }
        try await wait("the sign-in is under way") { HeldStub.requests(self.passwordSignIn).count > sent }
        attempt.cancel()
        HeldStub.release(passwordSignIn)
        guard case .failure = await attempt.result else { return XCTFail("a cancelled sign-in must not succeed") }
    }

    private func assertDuplicate(_ signIn: () async throws -> Void) async {
        do {
            try await signIn()
            XCTFail("expected to be told the account is already added")
        } catch SessionError.duplicateServer {
            // Reported, as before.
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    /// Still signed in to `server`, with `token` saved and sent.
    private func assertLive(
        _ manager: SessionManager, _ server: ServerConfig, token: String, line: UInt = #line
    ) async throws {
        XCTAssertTrue(manager.isAuthenticated, line: line)
        XCTAssertEqual(manager.activeServerId, server.id, line: line)
        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.\(server.id)"), token, "the saved token", line: line)
        let url = await JellyfinClient.shared.currentServerURL
        XCTAssertEqual(url, server.url, line: line)
        _ = try? await JellyfinClient.shared.getUser(userId: "live")
        let sent = HeldStub.requests("GET /Users/live").last
        XCTAssertEqual(sent?.host, server.url.host, line: line)
        XCTAssertTrue(sent?.authorization.contains("Token=\"\(token)\"") ?? false, "the token in use", line: line)
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Timed out: \(what)")
    }
}
