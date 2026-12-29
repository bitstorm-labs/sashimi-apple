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

        var token: String { part("Token") }
        var deviceId: String { part("DeviceId") }
        private func part(_ name: String) -> String {
            authorization.components(separatedBy: "\(name)=\"").dropFirst().first?.components(separatedBy: "\"").first ?? ""
        }
    }

    private static let lock = NSLock()
    /// Answers given in turn; the last one repeats.
    nonisolated(unsafe) private static var answers: [String: [(Int, String)]] = [:]
    nonisolated(unsafe) private static var held: [String: [() -> Void]] = [:]
    nonisolated(unsafe) private static var log: [Recorded] = []

    static func reset() { lock.withLock { answers = [:]; held = [:]; log = [] } }
    static func answer(_ key: String, _ turns: (Int, String)...) { lock.withLock { answers[key] = turns } }
    /// A status for no answer at all: the request times out.
    static let noAnswer = 0
    /// Requests to `key` get no answer until `release(key)`.
    static func hold(_ key: String) { lock.withLock { held[key] = [] } }
    static func release(_ key: String) {
        (lock.withLock { held.removeValue(forKey: key) } ?? []).forEach { $0() }
    }
    /// Answers those that wait and goes on holding the next.
    static func releaseWaiting(_ key: String) {
        lock.withLock { () -> [() -> Void] in
            let waiting = held[key] ?? []
            held[key] = []
            return waiting
        }.forEach { $0() }
    }
    static var sent: [Recorded] { lock.withLock { log } }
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
            guard status != Self.noAnswer else {
                client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
                return
            }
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

/// Stands still until a test moves it on.
private final class CodeClock: Sendable {
    private let time = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
    var now: ContinuousClock.Instant { time.withLock { $0 } }
    func advance(by duration: Duration) { time.withLock { $0 = $0.advanced(by: duration) } }
}

private extension JellyfinClient {
    /// Holds this actor without suspending: a suspended actor would let the
    /// next caller in. The limit only keeps a failed test from hanging the rest.
    func stayBusy(until gate: DispatchSemaphore, started: @Sendable () -> Void) {
        started()
        _ = gate.wait(timeout: .now() + 60)
    }
}

/// Every sign-in has a device id of its own and ends no other entry's session
/// (#1109). The app ends what it has no more use for: the token
/// a new one replaced, or a new one it doesn't keep. The live session goes on
/// meanwhile (#1105).
@MainActor
final class SignInTokenReplacementTests: XCTestCase {
    private let passwordSignIn = "POST /Users/AuthenticateByName"
    private let quickConnectSignIn = "POST /Users/AuthenticateWithQuickConnect"
    private let quickConnectState = "GET /QuickConnect/Connect"
    private let signOut = "POST /Sessions/Logout"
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
        for key in [passwordSignIn, quickConnectSignIn, probe, signOut, "GET /System/Info/Public"] { HeldStub.release(key) }
        await JellyfinClient.shared.clearCredentials()
        JellyfinClient.testURLProtocolClasses = []
        await JellyfinClient.shared.remakeSessionsForTesting()
        for key in defaultsKeys { UserDefaults.standard.set(savedDefaults[key] is NSNull ? nil : savedDefaults[key], forKey: key) }
        try await super.tearDown()
    }

    func testAddingTheSignedInAccountAgainChangesNothing() async throws {
        let (manager, server) = try await signedIn(token: "old")
        HeldStub.answer(passwordSignIn, session("new"))
        await assertDuplicate { try await manager.login(serverURL: self.home, username: "me", password: "pw") }
        try await assertLive(manager, server, token: "old")
        try await assertEnded(manager, ["new"])

        HeldStub.answer(quickConnectSignIn, session("newer"))
        await assertDuplicate {
            try await manager.loginWithQuickConnect(serverURL: self.home, secret: "s", deviceId: "code-id")
        }
        try await assertLive(manager, server, token: "old")
        try await assertEnded(manager, ["new", "newer"])
        XCTAssertEqual(HeldStub.requests(signOut).last?.deviceId, "code-id")
    }

    /// To tell it from other servers with its name.
    func testASignInSavesTheServersOwnID() async throws {
        let (manager, server) = try await signedIn(token: "old")
        XCTAssertEqual(server.jellyfinID, "s")
        let stored = try JSONDecoder().decode([ServerConfig].self, from: try XCTUnwrap(UserDefaults.standard.data(forKey: "servers")))
        XCTAssertEqual(stored.map(\.jellyfinID), ["s"])

        // Another server at that address, once its session has expired.
        HeldStub.answer(passwordSignIn, (200, #"{"User":{"Id":"u1","Name":"me"},"AccessToken":"new","ServerId":"other"}"#))
        manager.logout(reason: .sessionExpired)
        try await manager.login(serverURL: home, username: "me", password: "pw")
        XCTAssertEqual(manager.servers.map(\.id), [server.id])
        XCTAssertEqual(manager.servers.map(\.jellyfinID), ["other"])

        try await manager.updateServer(id: server.id, nameOverride: "Alias", serverURL: home, username: "me", password: nil)
        XCTAssertEqual(manager.servers.map(\.jellyfinID), ["other"], "a new name changes nothing else")
        HeldStub.answer(passwordSignIn, session("newer"))
        try await enterPasswordAgain(manager, server)
        XCTAssertEqual(manager.servers.map(\.jellyfinID), ["s"])
    }

    func testAServerSavedWithoutItsOwnIDStillLoads() throws {
        let old = #"{"id":"a","name":"Home","url":"http://home.example","username":"me","userId":"u1"}"#
        let server = try JSONDecoder().decode(ServerConfig.self, from: Data(old.utf8))
        XCTAssertNil(server.jellyfinID)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(server), as: UTF8.self).contains("jellyfinID"))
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

    /// Backing out can't call back a token the server is already issuing: it
    /// is ended.
    func testBackingOutKeepsTheOldTokenAndEndsTheNewOne() async throws {
        let (manager, server) = try await signedIn(token: "old")
        HeldStub.answer(passwordSignIn, session("new"))
        try await backOut { try await manager.login(serverURL: self.home, username: "me", password: "pw") }
        try await assertLive(manager, server, token: "old")
        try await assertEnded(manager, ["new"])
    }

    func testBackingOutOfANewServerAddsNothing() async throws {
        let (manager, server) = try await signedIn(token: "old")
        HeldStub.answer(passwordSignIn, session("new"))
        try await backOut { try await manager.login(serverURL: self.other, username: "me", password: "pw") }
        XCTAssertEqual(manager.servers.map(\.id), [server.id])
        try await assertLive(manager, server, token: "old")
        try await assertEnded(manager, ["new"])
        XCTAssertEqual(HeldStub.requests(signOut).map(\.host), ["other.example"])
    }

    /// Backed out and tried again at once, for a server that isn't saved yet:
    /// one entry, with the second one's token.
    func testTryingAgainWhileACancelledSignInIsStillRunning() async throws {
        let (manager, server) = try await signedIn(token: "old")
        HeldStub.answer(passwordSignIn, session("new"), session("newer"))
        HeldStub.hold(passwordSignIn)
        let sent = HeldStub.requests(passwordSignIn).count
        let signIn = { @MainActor in try await manager.login(serverURL: self.other, username: "me", password: "pw") }
        let first = Task { try await signIn() }
        try await wait("the first is under way") { HeldStub.requests(self.passwordSignIn).count == sent + 1 }
        first.cancel()
        let second = Task { try await signIn() }
        try await wait("so is the second") { HeldStub.requests(self.passwordSignIn).count == sent + 2 }
        HeldStub.release(passwordSignIn)
        guard case .failure(is CancellationError) = await first.result else { return XCTFail("the first was cancelled") }
        try await second.value
        XCTAssertEqual(manager.servers.count, 2)
        let added = try XCTUnwrap(manager.activeServer)
        XCTAssertNotEqual(added.id, server.id)
        try await assertLive(manager, added, token: "newer")
        try await assertEnded(manager, ["new"])
        await manager.removeServer(id: added.id)
    }

    /// Two that both go through: the later one finds the entry of the first.
    func testTwoSignInsToOneNewServerAddItOnce() async throws {
        let (manager, _) = try await signedIn(token: "old")
        HeldStub.answer(passwordSignIn, session("new"), session("newer"))
        HeldStub.hold(passwordSignIn)
        let sent = HeldStub.requests(passwordSignIn).count
        let both = (0..<2).map { _ in
            Task { try await manager.login(serverURL: self.other, username: "me", password: "pw") }
        }
        try await wait("both are under way") { HeldStub.requests(self.passwordSignIn).count == sent + 2 }
        HeldStub.release(passwordSignIn)
        for signIn in both { _ = await signIn.result }
        XCTAssertEqual(manager.servers.count, 2)
        let added = try XCTUnwrap(manager.activeServer)
        let kept = try XCTUnwrap(manager.token(for: added))
        try await assertEnded(manager, [kept == "new" ? "newer" : "new"])
        await manager.removeServer(id: added.id)
    }

    // MARK: - The user moved on while a cancelled sign-in finished

    func testALateTokenDoesNotUndoAServerSwitch() async throws {
        let (manager, away, server) = try await signedInTwice()
        try await backOut({ try await manager.login(serverURL: self.home, username: "me", password: "pw") }, meanwhile: {
            await manager.switchServer(to: away.id)
        })
        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.\(server.id)"), "old")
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

    /// A title page open on another saved server keeps its client.
    func testALateTokenLeavesAnOpenScopeAlone() async throws {
        let (manager, away, server) = try await signedInTwice()
        let opened = await manager.beginServerScope(for: away.id)
        let scope = try XCTUnwrap(opened)
        try await backOut { try await manager.login(serverURL: self.home, username: "me", password: "pw") }
        let url = await JellyfinClient.shared.currentServerURL
        XCTAssertEqual(url, away.url)
        await manager.endServerScope(scope)
        try await assertLive(manager, server, token: "old")
    }

    /// A title page open on a server that isn't active, whose password is
    /// entered again: its client gets the new token too.
    func testANewTokenReachesAPageScopedToThatServer() async throws {
        let (manager, away, server) = try await signedInTwice()
        await manager.switchServer(to: away.id)
        let opened = await manager.beginServerScope(for: server.id)
        let scope = try XCTUnwrap(opened)
        try await enterPasswordAgain(manager, server)
        try await assertClient(on: server, token: "new")
        await manager.endServerScope(scope)
        try await assertLive(manager, away, token: "away")
        try await assertEnded(manager, ["old"])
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

    /// Too late for that second read: the edit that saved the token waits for
    /// its turn and hands it to the client itself.
    func testATokenReplacedAfterTheLastReadStillReachesTheClient() async throws {
        let (manager, away, _) = try await signedInTwice()
        let letGo = try await occupyClient()
        defer { letGo() }
        let switching = try await switchUpToTheClient(manager, to: away)
        HeldStub.answer(passwordSignIn, session("newer"))
        let edit = Task { try await self.enterPasswordAgain(manager, away) }
        try await wait("the new token is saved") { KeychainHelper.get(forKey: "accessToken.\(away.id)") == "newer" }
        letGo()
        await switching.value
        try await edit.value
        try await assertLive(manager, away, token: "newer")
    }

    // MARK: - Edit Server

    /// Entering the password again, at the same address or another one: the old
    /// token works until the new one is in use, and is then ended where it
    /// came from.
    func testEditingTheServerReplacesTheTokenAndThenEndsTheOldOne() async throws {
        let info = "GET /System/Info/Public"
        let (manager, server) = try await signedIn(token: "old")
        var inUse = "old", ended: [String] = []
        for (address, token) in [(home, "new"), (other, "newer")] {
            HeldStub.answer(passwordSignIn, session(token))
            HeldStub.hold(info)
            let asked = HeldStub.requests(info).count
            let edit = Task {
                try await manager.updateServer(id: server.id, nameOverride: nil, serverURL: address, username: "me", password: "pw")
            }
            try await wait("the server's name is asked for") { HeldStub.requests(info).count > asked }
            try await assertLive(manager, server, token: inUse)
            HeldStub.release(info)
            try await edit.value
            XCTAssertEqual(manager.servers.map(\.url), [address])
            ended.append(inUse)
            inUse = token
            try await assertLive(manager, try XCTUnwrap(manager.activeServer), token: token)
            try await assertEnded(manager, ended)
        }
        XCTAssertEqual(HeldStub.requests(signOut).map(\.host), ["home.example", "home.example"], "each at its own address")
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
        try await enterPasswordAgain(manager, server)
        HeldStub.release(probe)
        _ = await late.result

        await manager.pendingTeardown?.value
        try await assertLive(manager, server, token: "new")
    }

    /// The password is being entered again, perhaps because it was changed:
    /// the old token is refused while the new one is on its way.
    func testA401WhileTheNewTokenIsOnItsWayDoesNotSignOut() async throws {
        let manager = SessionManager.shared
        let (_, server) = try await signedIn(token: "old", manager: manager)
        HeldStub.answer(passwordSignIn, session("new"))
        HeldStub.hold(passwordSignIn)
        let sent = HeldStub.requests(passwordSignIn).count
        let attempt = Task { try await self.enterPasswordAgain(manager, server) }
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

    /// The Keychain refuses the new token or its id: the form says so, and the
    /// entry keeps the token and the id it had.
    func testWhatCannotBeSavedIsReportedAndChangesNothing() async throws {
        let (manager, server) = try await signedIn(token: "old")
        let id = ServerDeviceID.sent(to: server.id)
        let (saveToken, saveID) = (manager.saveCredential, manager.saveDeviceID)
        var ended: [String] = []
        for failing in ["token", "id"] {
            manager.saveCredential = failing == "token" ? { _, _ in false } : saveToken
            manager.saveDeviceID = failing == "id" ? { _, _ in false } : saveID
            for address in [home, other] {
                HeldStub.answer(passwordSignIn, session("new-\(ended.count)"))
                do {
                    try await manager.updateServer(id: server.id, nameOverride: nil, serverURL: address, username: "me", password: "pw")
                    XCTFail("the \(failing) was not saved")
                } catch {
                    XCTAssertEqual(error.localizedDescription, SessionError.credentialStorageFailed.localizedDescription)
                }
                ended.append("new-\(ended.count)")
                XCTAssertEqual(manager.servers, [server])
                XCTAssertEqual(ServerDeviceID.sent(to: server.id), id)
                try await assertLive(manager, server, token: "old")
                try await assertEnded(manager, ended)
            }
        }
        (manager.saveCredential, manager.saveDeviceID) = (saveToken, saveID)
    }

    /// The token and its id are saved, but the list isn't: they are put back,
    /// also for an entry that had no id of its own or no token.
    func testAListThatCannotBeSavedPutsTheTokenAndTheIDBack() async throws {
        let (manager, server) = try await signedIn(token: "old")
        let ownID = server.sentDeviceId
        let encode = manager.encodeServers
        let cases: [(token: String?, id: String?)] = [("old", ownID), ("old", nil), (nil, ownID)]
        for (number, before) in cases.enumerated() {
            if before.id == nil { ServerDeviceID.forget(server.id) } else { XCTAssertTrue(ServerDeviceID.save(ownID, for: server.id)) }
            if before.token == nil { ServerToken.delete(serverID: server.id) }
            HeldStub.answer(passwordSignIn, session("new-\(number)"))
            manager.encodeServers = { _ in nil }
            do {
                try await manager.updateServer(id: server.id, nameOverride: nil, serverURL: other, username: "me", password: "pw")
                XCTFail("the list was not saved")
            } catch {
                XCTAssertEqual(error.localizedDescription, SessionError.credentialStorageFailed.localizedDescription)
            }
            manager.encodeServers = encode
            XCTAssertEqual(manager.servers, [server])
            XCTAssertEqual(manager.token(for: server), before.token)
            XCTAssertEqual(KeychainHelper.get(forKey: ServerDeviceID.keyPrefix + server.id), before.id)
            if before.token != nil { try await assertLive(manager, server, token: "old") }
            try await assertEnded(manager, (0...number).map { "new-\($0)" })
        }
        XCTAssertEqual(Set(HeldStub.requests(signOut).map(\.host)), ["other.example"])
        XCTAssertTrue(manager.saveCredential("old", server))
    }

    /// No token is asked for that couldn't be saved.
    func testNoSignInWhileTheKeychainCannotBeRead() async throws {
        let (manager, server) = try await signedIn(token: "old")
        let sent = HeldStub.requests(passwordSignIn).count
        manager.keychainAnswers = { false }
        for signIn in [
            { @MainActor in try await manager.login(serverURL: self.other, username: "me", password: "pw") },
            { @MainActor in try await self.enterPasswordAgain(manager, server) }
        ] {
            do {
                try await signIn()
                XCTFail("nothing can be saved")
            } catch SessionError.credentialStorageFailed {
                // Said so.
            }
        }
        XCTAssertEqual(HeldStub.requests(passwordSignIn).count, sent)
        manager.keychainAnswers = { true }
        try await assertLive(manager, server, token: "old")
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

    // MARK: - One id per sign-in (#1109)

    /// One account under two addresses of one server: signing in to either
    /// again touches only that one.
    func testTwoAddressesOfOneServerStaySeparate() async throws {
        let (manager, away, server) = try await signedInTwice()
        XCTAssertEqual(Set(HeldStub.requests(passwordSignIn).map(\.deviceId)).count, 2, "an id for each sign-in")
        XCTAssertNotEqual(away.sentDeviceId, server.sentDeviceId)
        let (awayID, oldID) = (away.sentDeviceId, server.sentDeviceId)

        try await enterPasswordAgain(manager, server)
        XCTAssertEqual(manager.token(for: away), "away")
        XCTAssertEqual(away.sentDeviceId, awayID)
        XCTAssertEqual(server.sentDeviceId, HeldStub.requests(passwordSignIn).last?.deviceId, "the id the token was issued to")
        try await assertEnded(manager, ["old"])
        XCTAssertEqual(HeldStub.requests(signOut).last?.deviceId, oldID)
        XCTAssertEqual(HeldStub.requests(signOut).last?.host, "home.example")
    }

    /// An entry from an earlier version: it goes by the install's id until it
    /// is signed in to again.
    func testAnEntryWithoutAnIDGetsOneAtItsNextSignIn() async throws {
        let (manager, server) = try await signedIn(token: "old")
        ServerDeviceID.forget(server.id)
        XCTAssertEqual(server.sentDeviceId, JellyfinClient.installDeviceId())
        HeldStub.answer(passwordSignIn, session("new"))
        try await enterPasswordAgain(manager, server)
        XCTAssertNotEqual(server.sentDeviceId, JellyfinClient.installDeviceId())
        try await assertEnded(manager, ["old"])
        XCTAssertEqual(HeldStub.requests(signOut).last?.deviceId, JellyfinClient.installDeviceId())
    }

    // MARK: - An account limited to certain devices

    /// The install's id is tried after a 403, and the entry keeps it.
    func testALimitedAccountSignsInWithTheInstallsID() async throws {
        let installed = JellyfinClient.installDeviceId()
        let (manager, server) = try await signedInLimited()
        var ids = HeldStub.requests(passwordSignIn).map(\.deviceId)
        XCTAssertEqual(ids.count, 2)
        XCTAssertNotEqual(ids.first, installed, "an id of its own first")
        XCTAssertEqual(ids.last, installed)
        XCTAssertEqual(server.sentDeviceId, installed)
        try await assertLive(manager, server, token: "old")

        // Signed in to again, by editing the entry.
        HeldStub.answer(passwordSignIn, (403, ""), session("new"))
        try await enterPasswordAgain(manager, server)
        ids = HeldStub.requests(passwordSignIn).map(\.deviceId)
        XCTAssertEqual(ids.count, 4)
        XCTAssertEqual(ids.last, installed)
        XCTAssertEqual(server.sentDeviceId, installed)
        try await assertLive(manager, server, token: "new")
        try await assertEnded(manager, ["old"])
    }

    /// A wrong password is sent once, adding a server or editing one. So is
    /// one that gets any other answer but a 403.
    func testOnlyARefusedAccountIsTriedAgain() async throws {
        let (manager, server) = try await signedIn(token: "old")
        for (status, tries) in [(401, 1), (404, 1), (500, 1), (403, 2)] {
            HeldStub.answer(passwordSignIn, (status, ""))
            let signIns: [@MainActor () async throws -> Void] = [
                { try await manager.login(serverURL: self.other, username: "me", password: "wrong") },
                { try await self.enterPasswordAgain(manager, server) }
            ]
            for signIn in signIns {
                let before = HeldStub.requests(passwordSignIn).count
                do {
                    try await signIn()
                    XCTFail("\(status) is no session")
                } catch JellyfinError.signInNotAllowed {
                    XCTAssertEqual(status, 403)
                } catch {
                    XCTAssertNotEqual(status, 403, "\(error)")
                }
                XCTAssertEqual(HeldStub.requests(passwordSignIn).count - before, tries, "\(status)")
            }
        }
        XCTAssertEqual(manager.servers.map(\.id), [server.id])
        try await assertLive(manager, server, token: "old")
        try await assertEnded(manager, [])
    }

    /// Two entries of it on one server share the install's id, and can have
    /// one token: it isn't ended while an entry has it.
    func testTwoEntriesOfALimitedAccountShareTheID() async throws {
        let (manager, away) = try await signedInLimited(token: "shared", at: other)
        let (_, server) = try await signedInLimited(token: "shared", manager: manager)
        XCTAssertEqual(away.sentDeviceId, server.sentDeviceId)
        HeldStub.answer(passwordSignIn, (403, ""), session("shared"))
        try await enterPasswordAgain(manager, server)
        try await assertEnded(manager, [])
        try await assertLive(manager, server, token: "shared")
        XCTAssertEqual(manager.token(for: away), "shared")

        // Or each its own.
        HeldStub.answer(passwordSignIn, (403, ""), session("new"))
        try await enterPasswordAgain(manager, server)
        try await assertLive(manager, server, token: "new")
        try await assertEnded(manager, [])
    }

    /// The entry goes on with the token of a sign-in that isn't kept, if that
    /// was issued to its own id.
    func testASignInThatIsNotKeptLeavesALimitedAccountSignedIn() async throws {
        let (manager, server) = try await signedInLimited()
        HeldStub.answer(passwordSignIn, (403, ""), session("again"))
        await assertDuplicate { try await manager.login(serverURL: self.home, username: "me", password: "pw") }
        try await assertLive(manager, server, token: "again")

        let signIns: [(String, @MainActor () async throws -> Void)] = [
            ("added", { try await manager.login(serverURL: self.home, username: "me", password: "pw") }),
            ("edited", { try await self.enterPasswordAgain(manager, server) })
        ]
        for (token, signIn) in signIns {
            HeldStub.answer(passwordSignIn, (403, ""), session(token))
            HeldStub.hold(passwordSignIn)
            let sent = HeldStub.requests(passwordSignIn).count
            let attempt = Task { try await signIn() }
            try await wait("the first try") { HeldStub.requests(self.passwordSignIn).count == sent + 1 }
            HeldStub.releaseWaiting(passwordSignIn)
            try await wait("the second") { HeldStub.requests(self.passwordSignIn).count == sent + 2 }
            attempt.cancel()
            HeldStub.release(passwordSignIn)
            guard case .failure = await attempt.result else { return XCTFail("a cancelled sign-in must not succeed") }
            try await assertLive(manager, server, token: token)
            try await assertEnded(manager, [])
        }
    }

    // MARK: - A sign-in that finishes while an expired session signs out (#1171)

    /// The old token is refused just before the new one is saved: the app goes
    /// straight back in with that one.
    func testATokenSavedMeanwhileSignsStraightBackIn() async throws {
        let (manager, server) = try await signedInLimited()
        let save = manager.saveCredential
        manager.saveCredential = { token, entry in
            // What `serverRefused` does.
            manager.logout(reason: .sessionExpired, refused: "old")
            return save(token, entry)
        }
        HeldStub.answer(passwordSignIn, (403, ""), session("new"))
        await assertDuplicate { try await manager.login(serverURL: self.home, username: "me", password: "pw") }
        manager.saveCredential = save
        await manager.pendingTeardown?.value
        try await assertLive(manager, server, token: "new")
        XCTAssertEqual(manager.serverURL, server.url)
        XCTAssertNil(manager.logoutReason)
        try await assertEnded(manager, [])

        // Nothing newer: the refused one goes, and the app stays signed out.
        manager.logout(reason: .sessionExpired, refused: "new")
        await manager.pendingTeardown?.value
        XCTAssertNil(manager.token(for: server))
        XCTAssertFalse(manager.isAuthenticated)
        let url = await JellyfinClient.shared.currentServerURL
        XCTAssertNil(url)
    }

    /// The session expires while the app moves to another server, which has
    /// the client's turn: the teardown comes after it and leaves it alone.
    func testAnotherServerSignedInToMeanwhileStaysSignedIn() async throws {
        let (manager, away, server) = try await signedInTwice()
        let letGo = try await occupyClient()
        defer { letGo() }
        let switching = try await switchUpToTheClient(manager, to: away)
        manager.logout(reason: .sessionExpired, refused: "old")
        letGo()
        await switching.value
        await manager.pendingTeardown?.value

        try await assertLive(manager, away, token: "away")
        XCTAssertNil(manager.token(for: server), "the refused token goes")
    }

    /// Two entries of an account limited to certain devices can have one token.
    /// If that is refused too, the other one's own requests find out.
    func testAnotherEntryWithTheSameTokenKeepsItsServer() async throws {
        let (manager, away) = try await signedInLimited(token: "shared", at: other)
        _ = try await signedInLimited(token: "shared", manager: manager)
        let letGo = try await occupyClient()
        defer { letGo() }
        let switching = try await switchUpToTheClient(manager, to: away)
        manager.logout(reason: .sessionExpired, refused: "shared")
        letGo()
        await switching.value
        await manager.pendingTeardown?.value
        try await assertLive(manager, away, token: "shared")
    }

    /// The same, and the other server is the active one before the teardown
    /// starts: it still forgets the token of the one that expired.
    func testTheTeardownIsForTheServerThatExpired() async throws {
        let (manager, away, server) = try await signedInTwice()
        var hasExpired = false
        let observation = manager.$serverURL.dropFirst().sink { url in
            guard !hasExpired, url == away.url else { return }
            hasExpired = true
            manager.logout(reason: .sessionExpired, refused: "old")
        }
        defer { observation.cancel() }
        await manager.switchServer(to: away.id)
        await manager.pendingTeardown?.value

        XCTAssertTrue(hasExpired)
        try await assertLive(manager, away, token: "away")
        XCTAssertNil(manager.token(for: server), "the refused token goes")
    }

    /// Both at once: the entry that expired has a newer token, but the user
    /// has moved on to another server.
    func testTheNewerTokenDoesNotCallBackAUserWhoMovedOn() async throws {
        let (manager, away, server) = try await signedInTwice()
        let letGo = try await occupyClient()
        defer { letGo() }
        let switching = try await switchUpToTheClient(manager, to: away)
        manager.logout(reason: .sessionExpired, refused: "old")
        XCTAssertTrue(KeychainHelper.save("newer", forKey: "accessToken.\(server.id)"))
        letGo()
        await switching.value
        await manager.pendingTeardown?.value

        try await assertLive(manager, away, token: "away")
        XCTAssertEqual(manager.token(for: server), "newer")
    }

    /// The second try gets lost: the person reads what the first one said.
    func testTheFirstRefusalIsShownWhenTheSecondTryFails() async throws {
        let (manager, server) = try await signedIn(token: "old")
        for status in [HeldStub.noAnswer, 500, 401] {
            let signIns: [@MainActor () async throws -> Void] = [
                { try await manager.login(serverURL: self.other, username: "me", password: "pw") },
                { try await self.enterPasswordAgain(manager, server) }
            ]
            for signIn in signIns {
                HeldStub.answer(passwordSignIn, (403, ""), (status, ""))
                let before = HeldStub.requests(passwordSignIn).count
                do {
                    try await signIn()
                    XCTFail("\(status) is no session")
                } catch JellyfinError.signInNotAllowed {
                    // As the first answer.
                } catch {
                    XCTFail("\(status): \(error)")
                }
                XCTAssertEqual(HeldStub.requests(passwordSignIn).count - before, 2, "\(status)")
            }
        }
        try await assertLive(manager, server, token: "old")
    }

    /// Backed out before the second try: the password isn't sent again.
    func testBackingOutBeforeTheSecondTry() async throws {
        let (manager, server) = try await signedIn(token: "old")
        HeldStub.answer(passwordSignIn, (403, ""), session("new"))
        let sent = HeldStub.requests(passwordSignIn).count
        try await backOut { try await manager.login(serverURL: self.home, username: "me", password: "pw") }
        XCTAssertEqual(HeldStub.requests(passwordSignIn).count, sent + 1)
        try await assertLive(manager, server, token: "old")
        try await assertEnded(manager, [])
    }

    /// The code, the polls and the exchange: the token belongs to the id the
    /// code was asked for with.
    func testQuickConnectUsesOneIDFromTheCodeToTheSession() async throws {
        let manager = SessionManager.shared
        let (_, server) = try await signedIn(token: "old", at: other, manager: manager)
        let initiate = "POST /QuickConnect/Initiate"
        func code(_ approved: Bool) -> (Int, String) { (200, #"{"Secret":"s","Code":"482917","Authenticated":\#(approved)}"#) }
        HeldStub.answer(initiate, code(false))
        HeldStub.answer(quickConnectState, code(false), code(true))
        HeldStub.answer(quickConnectSignIn, session("new"))
        let service = LiveQuickConnectService()
        _ = await service.availability(serverURL: home)
        let model = QuickConnectViewModel(service: service, sleep: { _ in })
        model.start(serverURL: home)
        await model.pollTask?.value

        XCTAssertEqual(model.phase, .signedIn)
        let added = try XCTUnwrap(manager.activeServer)
        let ids = Set([initiate, quickConnectState, quickConnectSignIn].flatMap { HeldStub.requests($0) }.map(\.deviceId))
        XCTAssertEqual(ids, [added.sentDeviceId])
        XCTAssertNotEqual(added.sentDeviceId, server.sentDeviceId)
        XCTAssertNotEqual(added.sentDeviceId, JellyfinClient.installDeviceId())
        try await assertLive(manager, added, token: "new")
        XCTAssertEqual(manager.token(for: server), "old")
        await manager.removeServer(id: added.id)
    }

    /// A code nobody could approve: the next one the person asks for, by
    /// coming back or by its button once it has expired, has the install's id.
    func testTheCodeAfterOneThatCouldNotBeApprovedHasTheInstallsID() async throws {
        let manager = SessionManager.shared
        let installed = JellyfinClient.installDeviceId(), initiate = "POST /QuickConnect/Initiate"
        HeldStub.answer(initiate, code(approved: false))
        HeldStub.answer(quickConnectSignIn, session("new"))
        for expires in [false, true] {
            let clock = CodeClock()
            let service = LiveQuickConnectService(now: { clock.now })
            let before = HeldStub.requests(initiate).count
            let model = QuickConnectViewModel(service: service, sleep: { _ in })
            if expires {
                HeldStub.answer(quickConnectState, code(approved: false), (404, ""))
                model.start(serverURL: home)
                await model.pollTask?.value
                XCTAssertEqual(model.phase, .expired)
            } else {
                try await showCode(service, clock, at: home, for: .seconds(30))
            }
            XCTAssertEqual(HeldStub.requests(initiate).count, before + 1, "none by itself")
            HeldStub.answer(quickConnectState, code(approved: true))
            if expires { model.requestNewCode() } else { model.start(serverURL: home) }
            await model.pollTask?.value

            XCTAssertEqual(model.phase, .signedIn)
            let ids = HeldStub.requests(initiate).dropFirst(before).map(\.deviceId)
            XCTAssertEqual(ids.map { $0 == installed }, [false, true], "an id of its own first")
            let added = try XCTUnwrap(manager.activeServer)
            XCTAssertEqual(added.sentDeviceId, installed)
            XCTAssertEqual(HeldStub.requests(quickConnectSignIn).last?.deviceId, installed)
            try await assertLive(manager, added, token: "new")

            _ = try await service.initiate(serverURL: home)
            XCTAssertNotEqual(HeldStub.requests(initiate).last?.deviceId, installed, "signed in: from the start again")
            await manager.removeServer(id: added.id)
            await manager.lastSessionRevocation?.value
        }
    }

    /// Opened, left and opened again: that code has an id of its own too, and
    /// approving it leaves the entry from before the update signed in.
    func testOtherCodesHaveAnIDOfTheirOwn() async throws {
        let installed = JellyfinClient.installDeviceId(), initiate = "POST /QuickConnect/Initiate"
        HeldStub.answer(initiate, code(approved: false))
        let clock = CodeClock()
        func isFresh(_ service: LiveQuickConnectService, at url: URL, _ what: String) async throws {
            let request = try await service.initiate(serverURL: url)
            XCTAssertNotEqual(HeldStub.requests(initiate).last?.deviceId, installed, what)
            await service.forget(secret: request.secret)
        }
        let service = LiveQuickConnectService(now: { clock.now })
        try await showCode(service, clock, at: home, for: .milliseconds(29_900))
        clock.advance(by: .seconds(600))
        try await isFresh(service, at: home, "not long enough on screen, however long ago")

        try await showCode(service, clock, at: home, for: .seconds(60))
        try await isFresh(service, at: other, "another server")
        try await isFresh(service, at: home, "and back")

        // Approved, and the session didn't come through.
        HeldStub.answer(quickConnectState, code(approved: true))
        HeldStub.answer(quickConnectSignIn, (500, ""))
        let model = QuickConnectViewModel(service: service, sleep: { _ in clock.advance(by: .seconds(60)) })
        model.start(serverURL: home)
        await model.pollTask?.value
        guard case .failed = model.phase else { return XCTFail("\(model.phase)") }
        try await isFresh(service, at: home, "approved")

        // Given up on, and signed in with the password.
        HeldStub.answer(quickConnectState, code(approved: false), (404, ""))
        let shared = QuickConnectViewModel(service: LiveQuickConnectService.shared, sleep: { _ in })
        shared.start(serverURL: home)
        await shared.pollTask?.value
        XCTAssertEqual(shared.phase, .expired)
        _ = try await signedIn(token: "old")
        try await isFresh(.shared, at: home, "signed in without the code")
    }

    private func code(approved: Bool) -> (Int, String) {
        (200, #"{"Secret":"s","Code":"482917","Authenticated":\#(approved)}"#)
    }

    /// Has a code on screen for `duration`, asked about and not approved, and
    /// leaves the page.
    private func showCode(
        _ service: LiveQuickConnectService, _ clock: CodeClock, at url: URL, for duration: Duration
    ) async throws {
        HeldStub.answer(quickConnectState, code(approved: false))
        let waits = OSAllocatedUnfairLock(initialState: 0)
        let model = QuickConnectViewModel(service: service, sleep: { _ in
            // After the first answer, for good.
            if waits.withLock({ $0 += 1; return $0 }) > 1 { try await Task.sleep(for: .seconds(60)) }
        })
        model.start(serverURL: url)
        try await wait("the code isn't approved yet") { waits.withLock { $0 } == 2 }
        clock.advance(by: duration)
        let running = model.pollTask
        model.cancel()
        await running?.value
    }

    /// Backed out while the code is asked for, on screen, checked, or traded
    /// for a session: nothing changes, and a token issued all the same is ended.
    func testBackingOutOfQuickConnectAtEachStep() async throws {
        let manager = SessionManager.shared
        let (_, server) = try await signedIn(token: "old", at: other, manager: manager)
        let id = server.sentDeviceId
        let initiate = "POST /QuickConnect/Initiate"
        func code(_ approved: Bool) -> (Int, String) { (200, #"{"Secret":"s","Code":"482917","Authenticated":\#(approved)}"#) }
        HeldStub.answer(initiate, code(false))
        HeldStub.answer(quickConnectState, code(true))
        HeldStub.answer(quickConnectSignIn, session("new"))
        for step in [initiate, "on screen", quickConnectState, quickConnectSignIn] {
            let service = LiveQuickConnectService()
            let model = QuickConnectViewModel(service: service, sleep: { _ in
                if step == "on screen" { try await Task.sleep(for: .seconds(60)) }
            })
            let isRequest = step != "on screen"
            if isRequest { HeldStub.hold(step) }
            let sent = HeldStub.requests(step).count
            model.start(serverURL: home)
            try await wait(step) {
                isRequest ? HeldStub.requests(step).count > sent : model.phase == .waiting(code: "482917")
            }
            let running = model.pollTask
            model.cancel()
            if isRequest { HeldStub.release(step) }
            await running?.value

            XCTAssertEqual(model.phase, .idle, step)
            XCTAssertEqual(manager.servers.map(\.id), [server.id], step)
            XCTAssertEqual(server.sentDeviceId, id, step)
            try await assertLive(manager, server, token: "old")
            try await assertEnded(manager, step == quickConnectSignIn ? ["new"] : [])
            let kept = await service.deviceIds
            XCTAssertEqual(kept, [:], "the code's id is dropped: \(step)")
        }
    }

    /// Signed in to again while the last session's end is still on its way:
    /// each is ended, and never the one in use.
    func testASecondSignInWhileTheFirstOnesEndIsHeldBack() async throws {
        let (manager, server) = try await signedIn(token: "old")
        let firstID = server.sentDeviceId
        HeldStub.hold(signOut)
        HeldStub.answer(passwordSignIn, session("new"))
        try await enterPasswordAgain(manager, server)
        let secondID = server.sentDeviceId
        let firstEnd = manager.lastSessionRevocation
        try await wait("the first end is under way") { HeldStub.requests(self.signOut).count == 1 }
        HeldStub.answer(passwordSignIn, session("newer"))
        try await enterPasswordAgain(manager, server)
        try await wait("so is the second") { HeldStub.requests(self.signOut).count == 2 }
        try await assertLive(manager, server, token: "newer")
        HeldStub.release(signOut)
        await firstEnd?.value
        try await assertEnded(manager, ["old", "new"])
        XCTAssertEqual(HeldStub.requests(signOut).map(\.deviceId), [firstID, secondID])
        try await assertLive(manager, server, token: "newer")
    }

    /// A Plex server at the same address, for the same user, and even with the
    /// same token: a sign-in, and the clean-up at launch, leave it alone.
    func testAPlexServerIsLeftAlone() async throws {
        let plex = ServerConfig(id: "plex", name: "Plex", url: home, username: "me", userId: "u1", kind: .plex)
        XCTAssertTrue(ServerToken.save("old", for: plex))
        XCTAssertTrue(KeychainHelper.save("unlisted-plex", forKey: "accessToken.plex-unlisted"))
        defer { for id in ["plex", "plex-unlisted"] { ServerToken.delete(serverID: id) } }
        let manager = SessionManager(restoreOnLaunch: false, initialServers: [plex], initialActiveServerId: nil,
                                     initialDefaultServerId: nil)
        let (_, server) = try await signedIn(token: "old", manager: manager)
        XCTAssertEqual(manager.servers.map(\.id), ["plex", server.id], "it isn't taken for the signed-in entry")
        HeldStub.answer(passwordSignIn, session("new"))
        try await enterPasswordAgain(manager, server)
        try await assertEnded(manager, ["old"])

        XCTAssertEqual(manager.servers.first, plex)
        XCTAssertNil(KeychainHelper.get(forKey: ServerDeviceID.keyPrefix + "plex"))
        let again = SessionManager(restoreOnLaunch: false)
        await again.restoreSession()
        XCTAssertEqual(again.servers.map(\.id), ["plex", server.id])
        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.plex"), "old")
        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.plex-unlisted"), "unlisted-plex")
        try await assertLive(again, server, token: "new")
    }

    /// It ends with the last entry that has it.
    func testATokenTwoEntriesHaveEndsWithTheLastOne() async throws {
        let (manager, away, server) = try await signedInTwice()
        XCTAssertTrue(ServerToken.save("shared", for: away))
        XCTAssertTrue(ServerToken.save("shared", for: server))

        try await enterPasswordAgain(manager, server)
        try await assertEnded(manager, [])
        XCTAssertTrue(ServerToken.save("shared", for: server))
        await manager.removeServer(id: server.id)
        try await assertEnded(manager, [])
        XCTAssertEqual(manager.token(for: away), "shared")
        await manager.removeServer(id: away.id)
        try await assertEnded(manager, ["shared"])
    }

    /// Two entries with one address and user, both signed out: the one whose
    /// "Sign in again" was tapped is signed in, not the first.
    func testSigningInAgainIsForTheTappedEntry() async throws {
        let entries = ["tap-1", "tap-2"].map { ServerConfig(id: $0, name: $0, url: home, username: "me", userId: "u1") }
        for tapped in ["tap-2", nil] {
            let manager = SessionManager(restoreOnLaunch: false, initialServers: entries, initialActiveServerId: nil,
                                         initialDefaultServerId: "tap-1")
            manager.reauthServer = entries.first { $0.id == tapped }
            HeldStub.answer(passwordSignIn, session("new"))
            try await manager.login(serverURL: home, username: "me", password: "pw")
            let signedIn = tapped ?? "tap-1"
            XCTAssertEqual(manager.activeServerId, signedIn)
            XCTAssertEqual(entries.filter { manager.token(for: $0) != nil }.map(\.id), [signedIn])
            for entry in entries { await manager.removeServer(id: entry.id) }
            await manager.lastSessionRevocation?.value
        }
    }

    /// Nobody waits for the old server: it may be gone, which can be why the
    /// address was changed.
    func testAnOldAddressThatDoesNotAnswerHoldsNothingUp() async throws {
        let (manager, server) = try await signedIn(token: "old")
        HeldStub.answer(passwordSignIn, session("new"))
        HeldStub.hold(signOut)
        try await manager.updateServer(id: server.id, nameOverride: nil, serverURL: other, username: "me", password: "pw")
        try await assertLive(manager, try XCTUnwrap(manager.activeServer), token: "new")
        HeldStub.release(signOut)
        try await assertEnded(manager, ["old"])
        XCTAssertEqual(HeldStub.requests(signOut).map(\.host), ["home.example"])
    }

    // MARK: - The app is closed between two saves

    func testClosedWhileEnteringThePasswordAgain() async throws {
        try await assertClosed(at: home, user: "u1", [
            .init(token: "old"), .init(token: "new"), .init(token: "new"), .init(token: "new")
        ])
    }

    func testClosedWhileChangingTheAddress() async throws {
        try await assertClosed(at: other, user: "u1", [
            .init(token: "old"), .init(token: nil), .init(token: "new", isChanged: true), .init(token: nil)
        ])
    }

    func testClosedWhileChangingTheUser() async throws {
        try await assertClosed(at: home, user: "u2", [
            .init(token: "old"), .init(token: nil), .init(token: "new", isChanged: true), .init(token: nil)
        ])
    }

    /// After a new server's id, its token, the list, and with the list lost:
    /// the saved server is as it was, and no id or token stays without its server.
    func testClosedWhileAddingAServer() async throws {
        let (manager, server) = try await signedIn(token: "old")
        HeldStub.answer(passwordSignIn, session("new"))
        let stages = try await stored(manager) {
            try await manager.login(serverURL: self.other, username: "me", password: "pw")
        }
        let added = try XCTUnwrap(manager.activeServer)
        XCTAssertNotEqual(added.id, server.id)
        for (stage, isAdded) in zip(stages, [false, false, true, false]) {
            restore(stage)
            let again = SessionManager()
            await again.restoreSession()
            XCTAssertEqual(again.servers.map(\.id), isAdded ? [server.id, added.id] : [server.id])
            let active = try XCTUnwrap(again.activeServer)
            try await assertLive(again, active, token: isAdded ? "new" : "old")
            let ids = KeychainHelper.keys(withPrefix: ServerDeviceID.keyPrefix)
            XCTAssertEqual(ids.contains(ServerDeviceID.keyPrefix + added.id), isAdded, "no id without its server")
            XCTAssertTrue(ids.contains(ServerDeviceID.keyPrefix + server.id))
            XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.\(added.id)"), isAdded ? "new" : nil, "no token either")
        }
        restore(stages[2])
        assertTokensStayedAtTheirAddress(["old": "home.example", "new": "other.example"])
        await manager.removeServer(id: added.id)
    }

    /// Without a list that can be read, nothing says an id or token is left
    /// over. With one, a token that doesn't say whom it is for stays.
    func testNothingIsRemovedWithoutAList() async throws {
        let unlisted = ServerConfig(id: "unlisted", name: "", url: home, username: "me", userId: "u1")
        XCTAssertTrue(ServerDeviceID.save("an-id", for: "unlisted"))
        XCTAssertTrue(ServerToken.save("a-token", for: unlisted))
        XCTAssertTrue(KeychainHelper.save("earlier", forKey: "accessToken.unlisted-earlier"))
        defer {
            ServerDeviceID.forget("unlisted")
            for id in ["unlisted", "unlisted-earlier"] { ServerToken.delete(serverID: id) }
        }
        for list in [nil, Data("broken".utf8), Data("[]".utf8)] {
            UserDefaults.standard.set(list, forKey: "servers")
            await SessionManager().restoreSession()
            XCTAssertEqual(ServerDeviceID.sent(to: "unlisted"), "an-id")
            XCTAssertEqual(ServerToken.get(for: unlisted), "a-token")
        }
        let listed = ServerConfig(id: "listed", name: "", url: other, username: "me", userId: "u1")
        UserDefaults.standard.set(try JSONEncoder().encode([listed]), forKey: "servers")
        await SessionManager().restoreSession()
        XCTAssertNil(ServerToken.get(for: unlisted))
        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.unlisted-earlier"), "earlier")
    }

    // MARK: - Helpers

    /// How the saved server is after a restart: its token, or nil if it asks
    /// for a sign-in, and whether it is the changed one.
    private struct Restarted {
        let token: String?
        var isChanged = false
    }

    /// Edits a signed-in server, and starts the app again from what was stored
    /// after the id, after the token, after the list, and with the list lost.
    private func assertClosed(at address: URL, user: String, _ expected: [Restarted], line: UInt = #line) async throws {
        let (manager, server) = try await signedIn(token: "old")
        HeldStub.answer(passwordSignIn, session("new", user: user))
        let stages = try await stored(manager) {
            try await manager.updateServer(id: server.id, nameOverride: nil, serverURL: address, username: "me", password: "pw")
        }
        XCTAssertEqual(stages.count, expected.count, line: line)
        for (number, (stage, outcome)) in zip(stages, expected).enumerated() {
            restore(stage)
            let again = SessionManager()
            await again.restoreSession()
            let entry = try XCTUnwrap(again.servers.first, line: line)
            XCTAssertEqual(entry.url, outcome.isChanged ? address : home, "stage \(number)", line: line)
            XCTAssertEqual(entry.userId, outcome.isChanged ? user : "u1", "stage \(number)", line: line)
            XCTAssertEqual(again.token(for: entry), outcome.token, "stage \(number)", line: line)
            if let token = outcome.token {
                try await assertLive(again, entry, token: token, line: line)
            } else {
                XCTAssertFalse(again.isAuthenticated, line: line)
                XCTAssertEqual(again.reauthServer?.id, entry.id, "it asks for a sign-in", line: line)
                HeldStub.answer(passwordSignIn, session("again-\(number)", user: entry.userId))
                try await again.login(serverURL: entry.url, username: "me", password: "pw")
                XCTAssertEqual(again.servers.count, 1, line: line)
                try await assertLive(again, entry, token: "again-\(number)", line: line)
            }
            await again.lastSessionRevocation?.value
        }
        let issuedAt = address.host ?? ""
        assertTokensStayedAtTheirAddress(["old": "home.example", "new": issuedAt], line: line)
        restore(stages[2])
    }

    /// Every request with one of these tokens went to its address.
    private func assertTokensStayedAtTheirAddress(_ addresses: [String: String], line: UInt = #line) {
        for request in HeldStub.sent {
            guard let address = addresses[request.token] else { continue }
            XCTAssertEqual(request.host, address, "\(request.key) with \(request.token)", line: line)
        }
    }

    /// What the app has stored: the list, and the tokens and ids.
    private struct Stored {
        struct Item { let value: String, mark: Data? }
        let defaults: [String: Any]
        let items: [String: Item]
    }

    private static func isServers(_ key: String) -> Bool {
        key.hasPrefix("accessToken.") || key.hasPrefix(ServerDeviceID.keyPrefix)
    }

    private func now() -> Stored {
        var items: [String: Stored.Item] = [:]
        for key in KeychainHelper.keys(withPrefix: "") where Self.isServers(key) {
            let (item, mark) = KeychainHelper.lookupWithMark(forKey: key)
            if case .found(let value) = item { items[key] = .init(value: value, mark: mark) }
        }
        return Stored(defaults: UserDefaults.standard.dictionaryWithValues(forKeys: defaultsKeys), items: items)
    }

    private func restore(_ stored: Stored) {
        for key in KeychainHelper.keys(withPrefix: "") where Self.isServers(key) { KeychainHelper.delete(forKey: key) }
        for (key, item) in stored.items { XCTAssertTrue(KeychainHelper.save(item.value, forKey: key, mark: item.mark)) }
        for key in defaultsKeys {
            UserDefaults.standard.set(stored.defaults[key] is NSNull ? nil : stored.defaults[key], forKey: key)
        }
        SashimiImagePipeline.credentialsChanged()
    }

    /// What is stored right after the new id is written, after the token,
    /// after the list, and at the end but for the list.
    private func stored(_ manager: SessionManager, during work: () async throws -> Void) async throws -> [Stored] {
        let before = now()
        let (saveToken, saveID) = (manager.saveCredential, manager.saveDeviceID)
        var stages: [Stored] = []
        manager.saveDeviceID = { id, server in
            defer { stages.append(self.now()) }
            return saveID(id, server)
        }
        manager.saveCredential = { token, server in
            defer { stages.append(self.now()) }
            return saveToken(token, server)
        }
        try await work()
        (manager.saveCredential, manager.saveDeviceID) = (saveToken, saveID)
        XCTAssertEqual(stages.count, 2, "one id and one token")
        let after = now()
        return stages + [after, Stored(defaults: before.defaults, items: after.items)]
    }

    private func session(_ token: String, user: String = "u1") -> (Int, String) {
        (200, #"{"User":{"Id":"\#(user)","Name":"me"},"AccessToken":"\#(token)","ServerId":"s"}"#)
    }

    /// The same for an account that is refused with an id of its own.
    private func signedInLimited(
        token: String = "old", at url: URL? = nil, manager: SessionManager? = nil
    ) async throws -> (SessionManager, ServerConfig) {
        try await signedIn(token: token, at: url, manager: manager, isLimited: true)
    }

    /// Signed in to `url` through the real sign-in, and removed again after the test.
    private func signedIn(
        token: String, at url: URL? = nil, manager: SessionManager? = nil, isLimited: Bool = false
    ) async throws -> (SessionManager, ServerConfig) {
        let manager = manager ?? SessionManager(restoreOnLaunch: false, suppressRestore: true)
        if isLimited { HeldStub.answer(passwordSignIn, (403, ""), session(token)) } else { HeldStub.answer(passwordSignIn, session(token)) }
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

    /// Edit Server with the same address and user.
    private func enterPasswordAgain(_ manager: SessionManager, _ server: ServerConfig) async throws {
        try await manager.updateServer(
            id: server.id, nameOverride: nil, serverURL: server.url, username: server.username, password: "pw")
    }

    /// The tokens ended on a server so far, in this order.
    private func assertEnded(_ manager: SessionManager, _ tokens: [String], line: UInt = #line) async throws {
        await manager.lastSessionRevocation?.value
        XCTAssertEqual(HeldStub.requests(signOut).map(\.token), tokens, "ended on the server", line: line)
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
