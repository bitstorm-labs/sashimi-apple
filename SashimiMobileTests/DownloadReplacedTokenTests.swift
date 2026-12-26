import Combine
import SwiftData
import XCTest
@testable import SashimiMobile

/// Refuses every video with a 401, as Jellyfin does for a revoked token.
private final class RefusingServer: URLProtocol {
    private static let lock = NSLock()
    /// What it answers for a video.
    @Locked static var videoStatus = 401
    /// What it answers when asked who a token's user is.
    @Locked static var userStatus = 200
    /// Tokens it has revoked: asked with one of these, it answers 401.
    @Locked static var revoked: Set<String> = []
    /// Who the next sign-in is, and its token.
    @Locked static var nextSignIn = (user: "u1", token: "old")
    nonisolated(unsafe) private static var userRequests = 0
    /// Answers about users that wait for `releaseUsers`, while not nil.
    nonisolated(unsafe) private static var held: [() -> Void]?

    static func reset() {
        lock.withLock { videoStatus = 401; userStatus = 200; revoked = []; userRequests = 0; held = nil }
    }
    static var userRequestCount: Int { lock.withLock { userRequests } }
    static func holdUsers() { lock.withLock { held = [] } }
    static func releaseUsers() {
        let waiting = lock.withLock { () -> [() -> Void] in
            defer { held = nil }
            return held ?? []
        }
        waiting.forEach { $0() }
    }

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "refused.stub" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        switch url.path {
        case "/video", "/Videos/ep/stream.mp4":
            answer(url, Self.videoStatus, "video")
        case "/Users/AuthenticateByName":
            let (user, token) = Self.nextSignIn
            answer(url, 200, #"{"User":{"Id":"\#(user)","Name":"\#(user)"},"AccessToken":"\#(token)","ServerId":"s"}"#)
        case "/Users/u1", "/Users/u2":
            let sent = request.value(forHTTPHeaderField: "Authorization") ?? ""
            let send = { [self] in
                let refused = Self.revoked.contains { sent.contains("Token=\"\($0)\"") }
                answer(url, refused ? 401 : Self.userStatus, #"{"Id":"\#(url.lastPathComponent)","Name":"me"}"#)
            }
            let isHeld = Self.lock.withLock { () -> Bool in
                Self.userRequests += 1
                Self.held?.append(send)
                return Self.held != nil
            }
            if !isHeld { send() }
        case "/Playback/BitrateTest":
            // A complete sample, so the bandwidth probe doesn't come back for more.
            answer(url, 200, String(repeating: "0", count: 1_100_000))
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

/// #1112: a queued download carries the token it was queued with. Signing in
/// again revokes that one, and each used to fail for good.
@MainActor
final class DownloadReplacedTokenTests: XCTestCase {
    /// The download's server: a stand-in, unless the test signs in for real.
    private var serverID = "replaced-token-server"
    private let defaultsKeys = ["servers", "activeServerId", "defaultServerId", "serverURL", "userId", "userName"]
    private let taskMap = "downloadTaskMap"
    private let taskServerMap = "downloadTaskServerMap"
    /// How the user who queued a download is stored, by record.
    private let owners = "downloadOwnerUserIDs"
    private let ownersNoted = "downloadOwnersNoted"
    private let othersRetry = "Retry to download this as the current user."
    private var sandbox = FileManager.default.temporaryDirectory
    private var previousContainer: ModelContainer?
    private var container: ModelContainer?
    private var session: URLSession?
    private var observation: AnyCancellable?
    /// The refused task, so a new one for the same download can be told apart.
    private var refusedTask = 0
    private var handedOverAgain = false
    /// What the app's own session was given for "ep", by task.
    private var handedOver: [Int: URLRequest] = [:]
    private var signedInForReal = false
    private var errors: Set<String> = []
    private var manager: DownloadManager { .shared }

    override func setUp() async throws {
        try await super.setUp()
        RefusingServer.reset()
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
        RefusingServer.releaseUsers()
        for item in try XCTUnwrap(container).mainContext.fetch(FetchDescriptor<DownloadedItem>()) {
            await manager.deleteDownload(itemId: item.itemId, serverID: item.serverID, userInitiated: false)
        }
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

    /// iOS may hand back a task without its header after a relaunch. Which
    /// token was refused is unknown then: with a saved token the server takes,
    /// it gets one more round, not an endless one.
    func testARefusalWithoutItsHeaderGoesBackOnce() async throws {
        try signIn(token: "current")
        let item = try refuse(sentToken: nil)
        try await wait("the refusal is handled") { self.refusalIsHandled }
        XCTAssertFalse(errors.contains("Server returned HTTP 401"))
        try await wait("it is handed over again") { self.handedOverAgain }

        try refuse(sentToken: nil, item: item)
        try await wait("the second refusal is handled") { self.refusalIsHandled }
        XCTAssertTrue(errors.contains("Server returned HTTP 401"))
    }

    /// Not a question of who is signed in.
    func testAForbiddenDownloadStillFails() async throws {
        RefusingServer.videoStatus = 403
        try signIn(token: "new")
        let item = try refuse(sentToken: "old")
        try await wait("it fails") { item.status == .failed }
        XCTAssertEqual(item.errorMessage, "Server returned HTTP 403")
        XCTAssertFalse(handedOverAgain)
    }

    /// Put back once for a token, and refused again without it: the server is
    /// asked instead of another round. A newer token earns another one.
    func testEachNewTokenPutsADownloadBackOnlyOnce() async throws {
        try signIn(token: "new")
        let item = try refuse(sentToken: "old")
        try await wait("the first refusal is handled") { self.refusalIsHandled }
        XCTAssertFalse(errors.contains("Server returned HTTP 401"))

        try signIn(token: "newer")
        try refuse(sentToken: "new", item: item)
        try await wait("the refusal of the next token is handled") { self.refusalIsHandled }
        XCTAssertFalse(errors.contains("Server returned HTTP 401"))

        try refuse(sentToken: "old", item: item)
        try await wait("the repeated refusal is handled") { self.refusalIsHandled }
        XCTAssertTrue(errors.contains("Server returned HTTP 401"))
    }

    /// Deleted and queued anew, it is a new download, not a second refusal.
    func testADownloadQueuedAfreshMayGoBackAgain() async throws {
        try signIn(token: "new")
        try refuse(sentToken: "old")
        try await wait("the first refusal is handled") { self.refusalIsHandled }
        await manager.deleteDownload(itemId: "ep", serverID: serverID, userInitiated: false)

        errors = []
        try refuse(sentToken: "old")
        try await wait("the refusal is handled") { self.refusalIsHandled }
        XCTAssertFalse(errors.contains("Server returned HTTP 401"))
    }

    func testADownloadStartedOverMayGoBackAgain() async throws {
        try signIn(token: "new")
        let item = try refuse(sentToken: "old")
        try await wait("the first refusal is handled") { self.refusalIsHandled }
        await manager.retryDownload(itemId: "ep", serverID: serverID)

        errors = []
        try refuse(sentToken: "old", item: item)
        try await wait("the refusal is handled") { self.refusalIsHandled }
        XCTAssertFalse(errors.contains("Server returned HTTP 401"))
    }

    // MARK: - Queued by an earlier version

    /// The link and header an earlier version made, written out: refused after
    /// a new sign-in, the download goes on with the same link and the new token.
    func testADownloadOfAnEarlierVersionGoesOnWithTheSameLink() async throws {
        try signIn(token: "new")
        let earlier = try earlierRequest(token: "old")
        try refuse(sentToken: "old", request: earlier)
        try await wait("it is handed over again") { !self.handedOver.isEmpty }

        let requests = Array(handedOver.values)
        XCTAssertEqual(requests.map(\.url), [earlier.url])
        XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: "Authorization") }, [#"MediaBrowser Token="new""#])
    }

    /// Its header still says which token was refused: the current one here,
    /// so there is no better one to go on with.
    func testARefusedDownloadOfAnEarlierVersionIsNotMistakenForAReplacedToken() async throws {
        try signIn(token: "current")
        let item = try refuse(sentToken: "current", request: try earlierRequest(token: "current"))
        try await wait("it fails") { item.status == .failed }
        XCTAssertFalse(handedOverAgain)
    }

    /// Waiting without a task when the app was updated.
    func testAWaitingDownloadOfAnEarlierVersionGetsTheSameLink() async throws {
        serverID = try await reallySignIn(user: "u1", token: "mine").id
        // Signed in to by that version too.
        ServerDeviceID.forget(serverID)
        watch(try insertUnowned())
        try launch(updated: true)
        manager.reconnectTasks()
        try await wait("it is handed over") { !self.handedOver.isEmpty }

        let requests = Array(handedOver.values)
        XCTAssertEqual(requests.map(\.url), [try earlierRequest(token: "mine").url])
        XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: "Authorization") }, [#"MediaBrowser Token="mine""#])
    }

    func testADownloadUsesItsServersOwnDeviceID() async throws {
        let url = try XCTUnwrap(URL(string: "http://refused.stub"))
        let server = ServerConfig(id: serverID, name: "Stub", url: url, username: "me", userId: "u1")
        let key = ServerDeviceID.keyPrefix + serverID
        XCTAssertTrue(KeychainHelper.save("own-id", forKey: key))
        addTeardownBlock { KeychainHelper.delete(forKey: key) }
        manager.signInForTesting = { _ in (server, "tok") }
        manager.enqueueDownload(item: try episode("ep"), quality: .high, serverID: serverID)
        watch(try XCTUnwrap(manager.downloadStatus(for: "ep", serverID: serverID)))
        try await wait("it is handed over") { !self.handedOver.isEmpty }

        let installID = try XCTUnwrap(UserDefaults.standard.string(forKey: "deviceId"))
        let link = try XCTUnwrap(try earlierRequest(token: "tok").url?.absoluteString)
        XCTAssertEqual(handedOver.values.map { $0.url?.absoluteString }, [link.replacingOccurrences(of: installID, with: "own-id")])
    }

    // MARK: - Whose download it is

    /// Edit Server can sign the same entry in as someone else.
    func testARefusedDownloadDoesNotGoOnAsAnotherUser() async throws {
        let server = try await reallySignIn(user: "u1", token: "old")
        serverID = server.id
        RefusingServer.nextSignIn = ("u2", "theirs")
        try await SessionManager.shared.updateServer(
            id: server.id, nameOverride: nil, serverURL: server.url, username: "u2", password: "pw")

        let item = try refuse(sentToken: "old")
        try await assertLeftToTheViewer(item)

        // Retry makes it theirs.
        await manager.retryDownload(itemId: "ep", serverID: serverID)
        try await wait("it starts") { self.handedOverAgain }
    }

    func testAWaitingDownloadDoesNotGoOnAsAnotherUser() async throws {
        manager.signInForTesting = { _ in nil }
        let item = try refuse(sentToken: "old")
        try await assertWaits(item)

        try signIn(token: "theirs", user: "u2")
        await sessionChanges()
        try await assertLeftToTheViewer(item)
    }

    /// None was noted: it has no server, or its server wasn't saved.
    func testADownloadOfAnUnknownUserIsLeftToTheViewer() async throws {
        try signIn(token: "new")
        let item = try refuse(sentToken: "old", owner: nil)
        try await assertLeftToTheViewer(item)

        await manager.restartAllFailed()
        try await wait("Retry All starts it") { self.handedOverAgain }
    }

    /// The first launch after the update: what was waiting goes on by itself.
    func testAnUpdateKeepsTheQueueGoing() async throws {
        serverID = try await reallySignIn(user: "u1", token: "mine").id
        let item = try insertUnowned()
        let withoutServer = try insertUnowned(on: nil)
        watch(item)

        try launch(updated: true)
        manager.reconnectTasks()

        try await wait("it goes on") { self.handedOverAgain || item.status == .failed }
        XCTAssertTrue(handedOverAgain)
        XCTAssertFalse(errors.contains(othersRetry))
        try await wait("the one without a server stops") { withoutServer.status == .failed }
        XCTAssertEqual(withoutServer.errorMessage, othersRetry)
    }

    func testAChangeOfUserAfterTheUpdateStopsTheQueue() async throws {
        let server = try await reallySignIn(user: "u1", token: "mine")
        serverID = server.id
        let item = try insertUnowned()
        watch(item)
        try launch(updated: true)

        RefusingServer.nextSignIn = ("u2", "theirs")
        try await SessionManager.shared.updateServer(
            id: server.id, nameOverride: nil, serverURL: server.url, username: "u2", password: "pw")
        try launch(updated: false)
        manager.reconnectTasks()

        try await assertLeftToTheViewer(item)
    }

    /// Only the first launch: later, a download without a user is a question.
    func testOnlyTheFirstLaunchNotesTheUser() async throws {
        serverID = try await reallySignIn(user: "u1", token: "mine").id
        try launch(updated: true)
        try insertUnowned()
        try launch(updated: false)
        XCTAssertNil(ownerMap["\(serverID):ep"])
    }

    /// At launch the downloads can be ahead of the session's restore.
    func testTheSavedServersAreKnownBeforeTheSessionIsRestored() async throws {
        let server = try await reallySignIn(user: "u1", token: "mine")
        let early = SessionManager(restoreOnLaunch: false)
        XCTAssertEqual(early.servers, [])
        let saved: [ServerConfig]? = early.savedServers
        XCTAssertEqual(saved?.first { $0.id == server.id }?.userId, "u1")
    }

    func testTheUserIsForgottenOnceItFinishesOrIsDeleted() async throws {
        RefusingServer.videoStatus = 200
        try signIn(token: "current")
        let item = try refuse(sentToken: "current")
        XCTAssertNotNil(ownerMap["\(serverID):ep"])
        try await wait("it finishes") { item.status == .completed }
        XCTAssertNil(ownerMap["\(serverID):ep"])

        manager.signInForTesting = { _ in nil }
        manager.enqueueDownload(item: try episode("deleted"), quality: .high, serverID: serverID)
        setOwner("u1", of: "deleted")
        await manager.deleteDownload(itemId: "deleted", serverID: serverID, userInitiated: false)
        XCTAssertNil(ownerMap["\(serverID):deleted"])
    }

    /// A list that can't be read says nothing about which servers are left.
    func testAnUnreadableServerListKeepsTheQueue() async throws {
        let saved = try keepingSavedSession()
        UserDefaults.standard.set(Data("broken".utf8), forKey: "servers")
        manager.enqueueDownload(item: try episode("waiting"), quality: .high, serverID: serverID)
        XCTAssertEqual(manager.downloadStatus(for: "waiting", serverID: serverID)?.status, .queued)

        try insertUnowned()
        try launch(updated: true)
        XCTAssertNil(ownerMap["\(serverID):ep"])

        // Readable at the next launch: still in time to note the user.
        UserDefaults.standard.set(try JSONEncoder().encode([saved]), forKey: "servers")
        try launch(updated: false)
        XCTAssertEqual(ownerMap["\(serverID):ep"], "u1")
    }

    /// The restore used to write its empty list over the one it couldn't read.
    func testARestoreLeavesAnUnreadableServerListAlone() async throws {
        _ = try keepingSavedSession()
        let broken = Data("broken".utf8)
        UserDefaults.standard.set(broken, forKey: "servers")
        UserDefaults.standard.set(serverID, forKey: "activeServerId")
        await SessionManager().restoreSession()
        XCTAssertEqual(UserDefaults.standard.data(forKey: "servers"), broken)
    }

    // MARK: - Seasons

    func testASeasonStarts() async throws {
        try signIn(token: "new")
        var started: Set<String> = []
        observation = manager.$stateVersion.sink { [weak self] _ in
            guard let self else { return }
            started.formUnion(["ep", "ep2"].filter { !self.tasks(of: $0).isEmpty })
        }
        manager.downloadSeason(episodes: [try episode("ep"), try episode("ep2")], quality: .high, serverID: serverID)
        try await wait("both are handed over") { started == ["ep", "ep2"] }
    }

    func testASeasonQueuedWhileSignedOutGoesOnAfterTheSignIn() async throws {
        let server = try await reallySignIn(user: "u1", token: "old")
        serverID = server.id
        manager.signInForTesting = { _ in nil }
        manager.downloadSeason(episodes: [try episode("ep"), try episode("ep2")], quality: .high, serverID: serverID)
        for id in ["ep", "ep2"] {
            XCTAssertEqual(manager.downloadStatus(for: id, serverID: serverID)?.status, .queued)
        }

        let item = try XCTUnwrap(manager.downloadStatus(for: "ep", serverID: serverID))
        let second = try XCTUnwrap(manager.downloadStatus(for: "ep2", serverID: serverID))
        watch(item)
        manager.signInForTesting = nil
        RefusingServer.nextSignIn = ("u1", "new")
        try await SessionManager.shared.updateServer(
            id: server.id, nameOverride: nil, serverURL: server.url, username: "u1", password: "pw")
        try await wait("both go on") { self.handedOverAgain && (second.status != .queued || !self.tasks(of: "ep2").isEmpty) }
        XCTAssertFalse(errors.contains(othersRetry))
        XCTAssertNotEqual(second.errorMessage, othersRetry)
    }

    // MARK: - The queue

    /// Its server is gone, so no sign-in will ever answer the check.
    func testAnOriginalOfARemovedServerFails() async throws {
        // Known to be gone only once a saved list says so: not one an earlier run left.
        let saved = UserDefaults.standard.object(forKey: "servers")
        addTeardownBlock { UserDefaults.standard.set(saved, forKey: "servers") }
        UserDefaults.standard.removeObject(forKey: "servers")
        manager.enqueueDownload(item: try episode("ep"), quality: .original, serverID: "removed-server")
        let item = try XCTUnwrap(manager.downloadStatus(for: "ep", serverID: "removed-server"))
        UserDefaults.standard.set(Data("[]".utf8), forKey: "servers")
        await sessionChanges()
        try await wait("it fails") { item.status == .failed }
    }

    /// The saved token is read from the Keychain, on the main thread.
    func testTheTokenIsReadOncePerServerNotPerDownload() async throws {
        var reads = 0
        manager.signInForTesting = { _ in reads += 1; return nil }
        manager.enqueueDownload(item: try episode("ep"), quality: .high, serverID: serverID)
        reads = 0
        await sessionChanges()
        let forOne = reads
        XCTAssertGreaterThan(forOne, 0)

        for number in 2...6 { manager.enqueueDownload(item: try episode("ep\(number)"), quality: .high, serverID: serverID) }
        reads = 0
        await sessionChanges()
        XCTAssertEqual(reads, forOne)
    }

    /// Cancelling waits for the list of tasks: one started meanwhile isn't on
    /// it, and used to go on without a record.
    func testCancellingAlsoStopsATaskStartedMeanwhile() async throws {
        manager.signInForTesting = { _ in nil }
        manager.enqueueDownload(item: try episode("ep"), quality: .high, serverID: serverID)
        setOwner("u1")

        let cancel = Task { await manager.cancelDownload(itemId: "ep", serverID: serverID) }
        await Task.yield()
        try signIn(token: "new")
        // Hands over whatever waits.
        manager.enqueueDownload(item: try episode("other"), quality: .high, serverID: serverID)
        await cancel.value

        XCTAssertEqual(tasks, [])
        XCTAssertNil(manager.downloadStatus(for: "ep", serverID: serverID))
    }

    // MARK: - The active account (signed in for real)

    /// Two accounts on one server: the other one's dead token is not the
    /// active one's.
    func testARefusedTokenOfAnotherAccountLeavesTheActiveOneSignedIn() async throws {
        let other = try await reallySignIn(user: "u2", token: "theirs")
        let active = try await reallySignIn(user: "u1", token: "mine")
        RefusingServer.revoked = ["theirs"]
        serverID = other.id
        let item = try refuse(sentToken: "theirs")
        try await assertWaits(item)

        await SessionManager.shared.pendingTeardown?.value
        XCTAssertTrue(SessionManager.shared.isAuthenticated)
        XCTAssertEqual(SessionManager.shared.activeServerId, active.id)
        XCTAssertEqual(SessionManager.shared.token(for: active), "mine")
    }

    /// The password is entered again in Edit Server while the server is being
    /// asked about the old token: its answer must not cost the new one.
    func testALateAnswerAboutTheOldTokenKeepsTheNewOne() async throws {
        let server = try await reallySignIn(user: "u1", token: "old")
        serverID = server.id
        RefusingServer.holdUsers()
        let asked = RefusingServer.userRequestCount
        let item = try refuse(sentToken: "old")
        try await wait("the server is asked about the old token") { RefusingServer.userRequestCount > asked }

        RefusingServer.revoked = ["old"]
        RefusingServer.nextSignIn = ("u1", "new")
        try await SessionManager.shared.updateServer(
            id: server.id, nameOverride: nil, serverURL: server.url, username: "u1", password: "pw")
        XCTAssertEqual(SessionManager.shared.token(for: server), "new")
        RefusingServer.releaseUsers()
        try await wait("the refusal is handled") { self.refusalIsHandled }

        await SessionManager.shared.pendingTeardown?.value
        XCTAssertTrue(SessionManager.shared.isAuthenticated)
        guard SessionManager.shared.token(for: server) == "new" else { return XCTFail("the new token is gone") }
        try await wait("it goes on") { self.handedOverAgain || item.status == .failed }
        XCTAssertTrue(handedOverAgain)
    }

    /// An Original's check that finds the session gone says nothing about the
    /// file: it used to turn the download into High.
    func testAnOriginalCheckWithoutASessionWaits() {
        for error in [JellyfinError.sessionExpired, .notConfigured] {
            XCTAssertEqual(DownloadHandOff.originalCheckOutcome(.failure(error)), .waitForSignIn)
        }
    }

    // MARK: - Helpers

    private func signIn(token: String, user: String = "u1") throws {
        let url = try XCTUnwrap(URL(string: "http://refused.stub"))
        let server = ServerConfig(id: serverID, name: "Stub", url: url, username: "me", userId: user)
        manager.signInForTesting = { _ in (server, token) }
    }

    /// Signs in through the app's own session manager; undone after the test.
    private func reallySignIn(user: String, token: String) async throws -> ServerConfig {
        let sessions = SessionManager.shared
        if !signedInForReal {
            signedInForReal = true
            let saved = UserDefaults.standard.dictionaryWithValues(forKeys: defaultsKeys)
            await JellyfinClient.shared.remakeSessionsForTesting()
            addTeardownBlock { @MainActor in
                RefusingServer.releaseUsers()
                // The active one last, so that no other takes over from it.
                for server in sessions.servers.sorted(by: { $1.id == sessions.activeServerId && $0.id != $1.id }) {
                    await sessions.removeServer(id: server.id)
                    await sessions.lastSessionRevocation?.value
                }
                JellyfinClient.testURLProtocolClasses = []
                await JellyfinClient.shared.remakeSessionsForTesting()
                for (key, value) in saved { UserDefaults.standard.set(value is NSNull ? nil : value, forKey: key) }
            }
        }
        RefusingServer.nextSignIn = (user, token)
        let asked = RefusingServer.userRequestCount
        try await sessions.login(
            serverURL: XCTUnwrap(URL(string: "http://refused.stub")), username: user, password: "pw")
        // Each sign-in asks whether the user is an administrator. Once that is
        // out, the next question about a user is the download's.
        try await wait("the sign-in has settled") { RefusingServer.userRequestCount > asked }
        return try XCTUnwrap(sessions.activeServer)
    }

    /// The app's session manager says something changed, as after a sign-in.
    private func sessionChanges() async {
        SessionManager.shared.logout()
        await SessionManager.shared.pendingTeardown?.value
        // The downloads hear of it on the main queue's next turn.
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }

    /// A download under way whose task, sent with `sentToken`, gets a 401.
    @discardableResult
    private func refuse(
        sentToken: String?, item existing: DownloadedItem? = nil, owner: String? = "u1", request sent: URLRequest? = nil
    ) throws -> DownloadedItem {
        if existing == nil { setOwner(owner) }
        let context = try XCTUnwrap(container).mainContext
        let item = existing
            ?? DownloadedItem(itemId: "ep", name: "Pilot", itemType: .episode, quality: .high, serverID: serverID)
        item.status = .downloading
        if existing == nil { context.insert(item) }
        try context.save()

        let url = try XCTUnwrap(URL(string: "http://refused.stub/video"))
        let request = sent ?? DownloadURLBuilder.authorizedRequest(for: url, accessToken: sentToken) ?? URLRequest(url: url)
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

        watch(item)
        task.resume()
        return item
    }

    /// As the versions before #1109 asked for "ep" in High quality.
    private func earlierRequest(token: String) throws -> URLRequest {
        let installID = try XCTUnwrap(UserDefaults.standard.string(forKey: "deviceId"))
        var request = URLRequest(url: try XCTUnwrap(URL(string: "http://refused.stub/Videos/ep/stream.mp4"
            + "?MediaSourceId=ep&VideoCodec=h264&AudioCodec=aac&Container=mp4&VideoBitRate=19616000&AudioBitRate=384000"
            + "&DeviceId=\(installID)&MaxWidth=1920&MaxHeight=1080&AudioChannels=6&MaxAudioChannels=6")))
        request.setValue("MediaBrowser Token=\"\(token)\"", forHTTPHeaderField: "Authorization")
        return request
    }

    /// Asked at each change of state and not later: a task that finds no
    /// server is soon gone, and its request with it.
    private func noteHandOvers() {
        guard let scheduled = Mirror(reflecting: manager).descendant("scheduledTasks") else { return }
        for (_, entry) in Mirror(reflecting: scheduled).children {
            guard let task = Mirror(reflecting: entry).descendant("value", "task") as? URLSessionTask,
                  task.taskIdentifier != refusedTask, tasks.contains(String(task.taskIdentifier)) else { continue }
            handedOver[task.taskIdentifier] = task.originalRequest
        }
    }

    /// Every change of the download's state: the new task finds no server
    /// and may fail (for that) before a poll would see it.
    private func watch(_ item: DownloadedItem) {
        observation = manager.$stateVersion.sink { [weak self] _ in
            guard let self else { return }
            if let message = item.errorMessage { errors.insert(message) }
            if tasks.contains(where: { $0 != String(self.refusedTask) }) { handedOverAgain = true }
            noteHandOvers()
        }
    }

    /// Waiting since before downloads had a user.
    @discardableResult
    private func insertUnowned(on server: String?) throws -> DownloadedItem {
        let context = try XCTUnwrap(container).mainContext
        let item = DownloadedItem(
            itemId: server == nil ? "old" : "ep", name: "Pilot", itemType: .episode, quality: .high, serverID: server)
        item.status = .queued
        context.insert(item)
        try context.save()
        return item
    }

    @discardableResult
    private func insertUnowned() throws -> DownloadedItem { try insertUnowned(on: serverID) }

    /// The store opens, as at a launch; `updated`: the first with this version.
    private func launch(updated: Bool) throws {
        if updated { UserDefaults.standard.removeObject(forKey: ownersNoted) }
        manager.setModelContainer(try XCTUnwrap(container))
    }

    private var ownerMap: [String: String] {
        UserDefaults.standard.dictionary(forKey: owners) as? [String: String] ?? [:]
    }

    private func setOwner(_ user: String?, of item: String = "ep") {
        var map = ownerMap
        map["\(serverID):\(item)"] = user
        UserDefaults.standard.set(map, forKey: owners)
    }

    private func episode(_ id: String) throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"\#(id)","Name":"\#(id)","Type":"Episode"}"#.utf8))
    }

    /// Failed, saying what to do about it, and never sent.
    private func assertLeftToTheViewer(_ item: DownloadedItem) async throws {
        try await wait("it stops") { item.status == .failed || self.handedOverAgain }
        XCTAssertFalse(handedOverAgain)
        XCTAssertEqual(item.errorMessage, othersRetry)
        XCTAssertNil(manager.retryStore.entry(itemId: "ep", serverID: serverID), "it would be retried by itself")
    }

    /// The download's tasks, by number.
    private var tasks: [String] { tasks(of: "ep") }

    private func tasks(of item: String) -> [String] {
        let map = UserDefaults.standard.dictionary(forKey: taskMap) as? [String: String] ?? [:]
        return map.filter { $0.value == item }.map(\.key)
    }

    /// The saved session's settings are put back after the test; returns an
    /// entry for the download's server.
    private func keepingSavedSession() throws -> ServerConfig {
        let saved = UserDefaults.standard.dictionaryWithValues(forKeys: defaultsKeys)
        addTeardownBlock {
            for (key, value) in saved { UserDefaults.standard.set(value is NSNull ? nil : value, forKey: key) }
        }
        XCTAssertEqual(SessionManager.shared.servers, [], "the test needs a signed-out app")
        let url = try XCTUnwrap(URL(string: "http://refused.stub"))
        return ServerConfig(id: serverID, name: "Stub", url: url, username: "me", userId: "u1")
    }

    /// The refused task has been dealt with, whichever way.
    private var refusalIsHandled: Bool { !tasks.contains(String(refusedTask)) }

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
