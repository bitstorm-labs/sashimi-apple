import Combine
import os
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
    static func hasSent(token: String) -> Bool {
        lock.withLock { log.contains { $0.authorization.contains("Token=\"\(token)\"") } }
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

private extension JellyfinClient {
    /// Holds this actor without suspending: a suspended actor would let the
    /// next caller in. The limit only keeps a failed test from hanging the rest.
    func stayBusy(until gate: DispatchSemaphore, started: @Sendable () -> Void) {
        started()
        _ = gate.wait(timeout: .now() + 60)
    }
}

/// Since 10.9 Jellyfin revokes a device's old token when the same user signs in
/// on it again. The new token has to take the old one's place whatever becomes
/// of the sign-in, and the live session goes on meanwhile (#1105).
@MainActor
final class SignInTokenReplacementTests: XCTestCase {
    private let passwordSignIn = "POST /Users/AuthenticateByName"
    private let quickConnectSignIn = "POST /Users/AuthenticateWithQuickConnect"
    private let quickConnectState = "GET /QuickConnect/Connect"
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
        for key in [passwordSignIn, quickConnectSignIn, probe, "GET /System/Info/Public"] { HeldStub.release(key) }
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

    /// Backed out and tried again at once: the later sign-in waits its turn,
    /// so its token, which revoked the first one's, is saved last.
    func testTryingAgainWhileACancelledSignInIsStillRunning() async throws {
        let (manager, server) = try await signedIn(token: "old")
        HeldStub.answer(passwordSignIn, session("new"), session("newer"))
        let (first, second) = try await backOutAndTryAgain(manager)
        guard case .failure(is CancellationError) = await first.result else { return XCTFail("the first was cancelled") }
        guard case .failure(SessionError.duplicateServer) = await second.result else { return XCTFail("already added") }
        try await assertLive(manager, server, token: "newer")
    }

    /// The first got a token, which revoked the old one; the retry got none.
    func testAFailedRetryLeavesTheCancelledSignInsTokenLive() async throws {
        let (manager, server) = try await signedIn(token: "old")
        HeldStub.answer(passwordSignIn, session("new"), (401, ""))
        let (first, second) = try await backOutAndTryAgain(manager)
        _ = await first.result
        guard case .failure(JellyfinError.invalidCredentials) = await second.result else { return XCTFail("the retry was refused") }
        try await assertLive(manager, server, token: "new")
    }

    // MARK: - The user moved on while a cancelled sign-in finished

    func testALateTokenDoesNotUndoAServerSwitch() async throws {
        let (manager, away, server) = try await signedInTwice()
        try await backOut({ try await manager.login(serverURL: self.home, username: "me", password: "pw") }, meanwhile: {
            await manager.switchServer(to: away.id)
        })
        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.\(server.id)"), "new")
        try await assertLive(manager, away, token: "away")
    }

    func testALateTokenDoesNotUndoASignOut() async throws {
        let (manager, _) = try await signedIn(token: "old")
        try await backOut({ try await manager.login(serverURL: self.home, username: "me", password: "pw") }, meanwhile: {
            manager.logout()
            await manager.pendingTeardown?.value
        })
        XCTAssertFalse(manager.isAuthenticated)
        XCTAssertTrue(manager.servers.isEmpty)
        let configured = await JellyfinClient.shared.isConfigured
        XCTAssertFalse(configured)
    }

    /// A title page open on another saved server keeps its client, and hands
    /// back the new token when it closes.
    func testALateTokenLeavesAnOpenScopeAlone() async throws {
        let (manager, away, server) = try await signedInTwice()
        let opened = await manager.beginServerScope(for: away.id)
        let scope = try XCTUnwrap(opened)
        try await backOut { try await manager.login(serverURL: self.home, username: "me", password: "pw") }
        let url = await JellyfinClient.shared.currentServerURL
        XCTAssertEqual(url, away.url)
        await manager.endServerScope(scope)
        try await assertLive(manager, server, token: "new")
    }

    /// A title page open on the server that isn't active: its client gets the
    /// new token too.
    func testANewTokenReachesAPageScopedToThatServer() async throws {
        let (manager, away, server) = try await signedInTwice()
        await manager.switchServer(to: away.id)
        let opened = await manager.beginServerScope(for: server.id)
        let scope = try XCTUnwrap(opened)
        try await backOut { try await manager.login(serverURL: self.home, username: "me", password: "pw") }
        try await assertClient(on: server, token: "new")
        await manager.endServerScope(scope)
        try await assertLive(manager, away, token: "away")
    }

    /// The token is replaced after a switch has read it, before the client is
    /// configured: `activate` empties the Watchlist in between.
    func testASwitchUsesATokenReplacedMeanwhile() async throws {
        let (manager, away, server) = try await signedInTwice()
        await manager.switchServer(to: away.id)
        WatchlistStore.shared.notice = "a notice"
        var replaced = false
        let observation = WatchlistStore.shared.$notice.dropFirst().sink { _ in
            if !replaced { replaced = KeychainHelper.save("new", forKey: "accessToken.\(server.id)") }
        }
        defer { observation.cancel() }
        await manager.switchServer(to: server.id)
        XCTAssertTrue(replaced)
        try await assertLive(manager, server, token: "new")
    }

    /// The same for a page opening on another server while a switch has the
    /// client: it has read the token and waits for its turn.
    func testAScopeUsesATokenReplacedMeanwhile() async throws {
        let (manager, away, server) = try await signedInTwice()
        let letGo = try await occupyClient()
        defer { letGo() }
        let switching = try await switchUpToTheClient(manager, to: away)
        let hasRead = OSAllocatedUnfairLock(initialState: false)
        let opening = Task {
            hasRead.withLock { $0 = true }
            // Runs on from here, without a pause, until it waits for its turn.
            return await manager.beginServerScope(for: server.id)
        }
        try await wait("the page is opening") { hasRead.withLock { $0 } }
        XCTAssertTrue(KeychainHelper.save("newer", forKey: "accessToken.\(server.id)"))
        letGo()
        await switching.value
        let opened = await opening.value
        let scope = try XCTUnwrap(opened)
        try await assertClient(on: server, token: "newer")
        await manager.endServerScope(scope)
        try await assertLive(manager, away, token: "away")
    }

    /// Too late for that second read: the sign-in that saved the token waits
    /// for its turn and hands it to the client itself.
    func testATokenReplacedAfterTheLastReadStillReachesTheClient() async throws {
        let (manager, away, _) = try await signedInTwice()
        let letGo = try await occupyClient()
        defer { letGo() }
        let switching = try await switchUpToTheClient(manager, to: away)
        HeldStub.answer(passwordSignIn, session("newer"))
        HeldStub.hold(passwordSignIn)
        let sent = HeldStub.requests(passwordSignIn).count
        let signIn = Task { try await manager.login(serverURL: self.other, username: "me", password: "pw") }
        try await wait("the sign-in is under way") { HeldStub.requests(self.passwordSignIn).count > sent }
        // Backed out, so it only replaces the token and activates nothing.
        signIn.cancel()
        HeldStub.release(passwordSignIn)
        try await wait("the new token is saved") { KeychainHelper.get(forKey: "accessToken.\(away.id)") == "newer" }
        letGo()
        await switching.value
        guard case .failure = await signIn.result else { return XCTFail("a cancelled sign-in must not succeed") }
        try await assertLive(manager, away, token: "newer")
    }

    // MARK: - Edit Server

    /// Entering the password again, at the same address or another one of the
    /// same server, revokes the old token as well. The new one is in use
    /// before the server is asked anything else.
    func testEditingTheServerKeepsTheNewToken() async throws {
        let info = "GET /System/Info/Public"
        let (manager, server) = try await signedIn(token: "old")
        for (address, token) in [(home, "new"), (other, "newer")] {
            HeldStub.answer(passwordSignIn, session(token))
            HeldStub.hold(info)
            let asked = HeldStub.requests(info).count
            let edit = Task {
                try await manager.updateServer(id: server.id, nameOverride: nil, serverURL: address, username: "me", password: "pw")
            }
            try await wait("the server's name is asked for") { HeldStub.requests(info).count > asked }
            try await assertLive(manager, server, token: token)
            HeldStub.release(info)
            try await edit.value
            XCTAssertEqual(manager.servers.map(\.url), [address])
        }
        try await assertLive(manager, try XCTUnwrap(manager.activeServer), token: "newer")
    }

    /// An account the server doesn't let in is told so, and the saved server
    /// stays as it was (#1134).
    func testEditingWithARefusedAccountSaysSo() async throws {
        let (manager, server) = try await signedIn(token: "old")
        HeldStub.answer(passwordSignIn, (403, ""))
        do {
            try await manager.updateServer(id: server.id, nameOverride: nil, serverURL: home, username: "me", password: "pw")
            XCTFail("the server refused")
        } catch {
            XCTAssertEqual(ServerEditView.message(for: error), """
                The server didn't allow this sign-in. The account may be restricted or disabled. \
                Ask the server's administrator.
                """)
        }
        try await assertLive(manager, server, token: "old")
    }

    /// Any other 403 can come from a proxy or firewall, and says nothing
    /// about the account; nor does a wrong password's 401.
    func testOtherFailuresWhileEditingKeepTheirText() {
        for error in [JellyfinError.httpError(statusCode: 403), .invalidCredentials] {
            XCTAssertEqual(ServerEditView.message(for: error),
                           "Couldn’t connect to the server. Check the server details and try again.")
        }
    }

    // MARK: - Publishing a new server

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

    /// Quick Connect: the server revokes the old token when the code is
    /// approved, seconds before the app asks and collects the new one.
    func testA401AfterTheCodeIsApprovedDoesNotSignOut() async throws {
        let manager = SessionManager.shared
        let (_, server) = try await signedIn(token: "old", manager: manager)
        let (model, poll) = try await showCode()
        var signedOut = false
        let observation = manager.$isAuthenticated.sink {
            guard !$0 else { return }
            signedOut = true
            // The code screen is part of the signed-in app, and goes with it.
            model.cancel()
        }
        defer { observation.cancel() }

        HeldStub.answer(quickConnectState, code(approved: true))
        HeldStub.answer(quickConnectSignIn, session("new"))
        HeldStub.answer(probe, (401, ""))
        let refused = Task { try await JellyfinClient.shared.getUser(userId: "late") }
        // Not before the 401 has been dealt with: it signs out, or the code is
        // looked at first.
        try await wait("the 401 is dealt with") { signedOut || !HeldStub.requests(self.quickConnectState).isEmpty }
        poll()
        await model.pollTask?.value
        _ = await refused.result

        await manager.pendingTeardown?.value
        XCTAssertFalse(signedOut)
        try await assertLive(manager, server, token: "new")
    }

    /// Left just after the approval: nobody asks about the code any more, and
    /// the old token is dead all the same. Many requests, one look at the code.
    func testLeavingTheCodeScreenAfterTheApprovalKeepsTheNewToken() async throws {
        let manager = SessionManager.shared
        let (_, server) = try await signedIn(token: "old", manager: manager)
        let (model, _) = try await showCode()
        HeldStub.answer(quickConnectState, code(approved: true))
        HeldStub.answer(quickConnectSignIn, session("new"))
        model.cancel()
        HeldStub.answer(probe, (401, ""))
        HeldStub.hold(probe)
        let refused = (0..<3).map { _ in Task { try await JellyfinClient.shared.getUser(userId: "late") } }
        try await wait("the requests are out") { HeldStub.requests(self.probe).count == 3 }
        HeldStub.release(probe)
        for request in refused { _ = await request.result }

        await manager.pendingTeardown?.value
        try await assertLive(manager, server, token: "new")
        XCTAssertEqual(HeldStub.requests(quickConnectState).count, 1)
        XCTAssertEqual(HeldStub.requests(quickConnectSignIn).count, 1)
    }

    /// Another user approved the code: that explains no 401, and their token
    /// is theirs alone.
    func testACodeApprovedByAnotherUserDoesNotKeepTheSession() async throws {
        let saved = try await refuseAfterAnApproval(trade: session("theirs", user: "u2"))
        XCTAssertFalse(saved.contains("theirs"), "not saved for the first user")
        XCTAssertFalse(HeldStub.hasSent(token: "theirs"), "nor sent as them")
    }

    func testAnApprovedCodeThatCannotBeTradedDoesNotKeepTheSession() async throws {
        let saved = try await refuseAfterAnApproval(trade: (500, ""))
        XCTAssertEqual(saved, [])
    }

    /// A code nobody approved explains no 401: the session has ended.
    func testA401WhileTheCodeIsNotApprovedStillSignsOut() async throws {
        let manager = SessionManager.shared
        _ = try await signedIn(token: "old", manager: manager)
        let (model, _) = try await showCode()
        defer { model.cancel() }
        HeldStub.answer(probe, (401, ""))
        _ = try? await JellyfinClient.shared.getUser(userId: "late")
        XCTAssertFalse(manager.isAuthenticated)
        XCTAssertEqual(manager.logoutReason, .sessionExpired)
        await manager.pendingTeardown?.value
    }

    /// The Keychain refuses the new token while the old one is already dead:
    /// the form says so, and the next request asks the user to sign in.
    func testATokenThatCannotBeSavedIsReportedAndThenAsksForASignIn() async throws {
        let manager = SessionManager.shared
        _ = try await signedIn(token: "old", manager: manager)
        HeldStub.answer(passwordSignIn, session("new"))
        let save = manager.saveCredential
        manager.saveCredential = { _, _ in false }
        defer { manager.saveCredential = save }
        do {
            try await manager.login(serverURL: home, username: "me", password: "pw")
            XCTFail("the token was not saved")
        } catch {
            XCTAssertEqual(SignInFailure.message(for: error) ?? error.localizedDescription,
                           "Could not save credentials securely. Please try signing in again.")
        }

        HeldStub.answer(probe, (401, ""))
        _ = try? await JellyfinClient.shared.getUser(userId: "late")
        XCTAssertFalse(manager.isAuthenticated)
        XCTAssertEqual(manager.logoutReason, .sessionExpired)
        await manager.pendingTeardown?.value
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

    private func session(_ token: String, user: String = "u1") -> (Int, String) {
        (200, #"{"User":{"Id":"\#(user)","Name":"me"},"AccessToken":"\#(token)","ServerId":"s"}"#)
    }

    private func code(approved: Bool) -> (Int, String) {
        (200, #"{"Secret":"s","Code":"482917","Authenticated":\#(approved)}"#)
    }

    /// The session gets a 401 after a code was approved, and the server answers
    /// `trade` to the code. The session must end. Returns the tokens saved since.
    private func refuseAfterAnApproval(trade: (Int, String), line: UInt = #line) async throws -> [String] {
        let manager = SessionManager.shared
        _ = try await signedIn(token: "old", manager: manager)
        let (model, _) = try await showCode()
        defer { model.cancel() }
        HeldStub.answer(quickConnectState, code(approved: true))
        HeldStub.answer(quickConnectSignIn, trade)
        let save = manager.saveCredential
        defer { manager.saveCredential = save }
        var saved: [String] = []
        manager.saveCredential = { token, server in
            saved.append(token)
            return save(token, server)
        }
        HeldStub.answer(probe, (401, ""))
        _ = try? await JellyfinClient.shared.getUser(userId: "late")
        XCTAssertEqual(HeldStub.requests(quickConnectSignIn).count, 1, "the code was traded", line: line)
        XCTAssertFalse(manager.isAuthenticated, line: line)
        XCTAssertEqual(manager.logoutReason, .sessionExpired, line: line)
        await manager.pendingTeardown?.value
        return saved
    }

    /// The code screen for `home`, with its code up. It asks whether the code
    /// is approved once the returned closure is called.
    private func showCode() async throws -> (model: QuickConnectViewModel, poll: () -> Void) {
        HeldStub.answer("POST /QuickConnect/Initiate", code(approved: false))
        HeldStub.answer(quickConnectState, code(approved: false))
        let mayPoll = OSAllocatedUnfairLock(initialState: false)
        let model = QuickConnectViewModel(service: LiveQuickConnectService(), sleep: { _ in
            while !mayPoll.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
        })
        model.start(serverURL: home)
        try await wait("the code is up") { model.phase == .waiting(code: "482917") }
        return (model, { mayPoll.withLock { $0 = true } })
    }

    /// Signed in to `url` through the real sign-in, and removed again after the test.
    private func signedIn(
        token: String, at url: URL? = nil, manager: SessionManager? = nil
    ) async throws -> (SessionManager, ServerConfig) {
        let manager = manager ?? SessionManager(restoreOnLaunch: false, suppressRestore: true)
        HeldStub.answer(passwordSignIn, session(token))
        try await manager.login(serverURL: url ?? home, username: "me", password: "pw")
        let server = try XCTUnwrap(manager.activeServer)
        addTeardownBlock { @MainActor in
            await manager.removeServer(id: server.id)
            await manager.lastSessionRevocation?.value
        }
        return (manager, server)
    }

    /// Two saved servers, `home` the active one, and "new" as home's next token.
    private func signedInTwice() async throws -> (manager: SessionManager, away: ServerConfig, home: ServerConfig) {
        let (manager, away) = try await signedIn(token: "away", at: other)
        let (_, server) = try await signedIn(token: "old", manager: manager)
        HeldStub.answer(passwordSignIn, session("new"))
        return (manager, away, server)
    }

    /// Starts `signIn`, cancels it once the server has it, does `meanwhile`,
    /// then lets the server answer.
    private func backOut(
        _ signIn: @escaping @MainActor () async throws -> Void, meanwhile: @MainActor () async -> Void = {}
    ) async throws {
        HeldStub.hold(passwordSignIn)
        let sent = HeldStub.requests(passwordSignIn).count
        let attempt = Task { try await signIn() }
        try await wait("the sign-in is under way") { HeldStub.requests(self.passwordSignIn).count > sent }
        attempt.cancel()
        await meanwhile()
        HeldStub.release(passwordSignIn)
        guard case .failure = await attempt.result else { return XCTFail("a cancelled sign-in must not succeed") }
    }

    /// Cancels a sign-in the server has, starts another, and lets the server answer.
    private func backOutAndTryAgain(
        _ manager: SessionManager
    ) async throws -> (first: Task<Void, Error>, second: Task<Void, Error>) {
        HeldStub.hold(passwordSignIn)
        let sent = HeldStub.requests(passwordSignIn).count
        let signIn = { @MainActor in try await manager.login(serverURL: self.home, username: "me", password: "pw") }
        let first = Task { try await signIn() }
        try await wait("the first is under way") { HeldStub.requests(self.passwordSignIn).count > sent }
        first.cancel()
        let second = Task { try await signIn() }
        // Whole round trips started after it: time enough for its request to
        // have gone out, if it didn't wait.
        for _ in 0..<5 { _ = try? await JellyfinClient.shared.getUser(userId: "live") }
        XCTAssertEqual(HeldStub.requests(passwordSignIn).count, sent + 1, "the second waits for the first")
        HeldStub.release(passwordSignIn)
        return (first, second)
    }

    /// Keeps the shared client busy, so whatever sets it up waits, until the
    /// returned closure is called.
    private func occupyClient() async throws -> () -> Void {
        let gate = DispatchSemaphore(value: 0)
        let isBusy = OSAllocatedUnfairLock(initialState: false)
        Task.detached {
            await JellyfinClient.shared.stayBusy(until: gate) { isBusy.withLock { $0 = true } }
        }
        try await wait("the client is busy") { isBusy.withLock { $0 } }
        return { gate.signal() }
    }

    /// Starts a switch and returns once it has read the token for the last
    /// time and has the client's turn: it writes the server's address to the
    /// defaults between that read and setting up the client.
    private func switchUpToTheClient(_ manager: SessionManager, to server: ServerConfig) async throws -> Task<Void, Never> {
        let switching = Task { await manager.switchServer(to: server.id) }
        try await wait("the switch is at the client") {
            UserDefaults.standard.string(forKey: "serverURL") == server.url.absoluteString
        }
        return switching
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
        try await assertClient(on: server, token: token, line: line)
    }

    /// The shared client asks `server`, with `token`.
    private func assertClient(on server: ServerConfig, token: String, line: UInt = #line) async throws {
        let url = await JellyfinClient.shared.currentServerURL
        XCTAssertEqual(url, server.url, line: line)
        let before = HeldStub.requests("GET /Users/live").count
        _ = try? await JellyfinClient.shared.getUser(userId: "live")
        // This request's, not one an earlier check sent.
        let sent = HeldStub.requests("GET /Users/live").dropFirst(before).last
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
