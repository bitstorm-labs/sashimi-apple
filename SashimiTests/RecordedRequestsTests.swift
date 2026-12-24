import Network
import os
import XCTest
// Compiled into both test targets (project.yml lists it under
// SashimiMobileTests' sources too).
#if os(tvOS)
@testable import Sashimi
#else
@testable import SashimiMobile
#endif

/// Remembers what was sent, and answers from a table (else 404).
private final class RequestRecorder: URLProtocol {
    private struct State {
        var answers: [String: String] = [:]
        var sent: [String: String] = [:]
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    static func reset(answers: [String: String]) { state.withLock { $0 = State(answers: answers) } }
    static func forgetSent() { state.withLock { $0.sent = [:] } }
    /// The `Authorization` header by "METHOD url".
    static var sent: [String: String] { state.withLock { $0.sent } }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let method = request.httpMethod ?? "GET"
        let header = request.value(forHTTPHeaderField: "Authorization") ?? "none"
        let answer = Self.state.withLock { state in
            state.sent["\(method) \(url.absoluteString)"] = header
            return state.answers["\(method) \(url.path)"]
        }
        if let response = HTTPURLResponse(url: url, statusCode: answer == nil ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: nil) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: Data((answer ?? "").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// What the app sends for a server saved without a device id of its own, as
/// every one was before #1109. The expected headers and links were recorded
/// before that change and are written out here: the server knows this device
/// by them, so they must stay exactly as they are.
@MainActor
final class RecordedRequestsTests: XCTestCase {
    private let defaultsKeys = ["servers", "activeServerId", "defaultServerId", "serverURL", "userId", "userName"]
    private var savedDefaults: [String: Any] = [:]
    /// The id of an entry that has its own; nil: the install's is expected.
    private var ownID: String?
    private var serverAddress = "http://recorded.example/base"
    /// The list as an earlier version saved it.
    private var savedList = """
        [{"id":"rec","name":"Home","url":"http:\\/\\/recorded.example\\/base","username":"me","userId":"u1","kind":"jellyfin"}]
        """

    override func setUp() async throws {
        try await super.setUp()
        savedDefaults = UserDefaults.standard.dictionaryWithValues(forKeys: defaultsKeys)
        RequestRecorder.reset(answers: [
            // A complete sample, so the bandwidth probe doesn't come back for more.
            "GET /base/Playback/BitrateTest": String(repeating: "0", count: 1_100_000),
            "GET /base/Users/u1": #"{"Id":"u1","Name":"me"}"#,
            "POST /base/Users/AuthenticateByName": #"{"User":{"Id":"u1","Name":"me"},"AccessToken":"new","ServerId":"s"}"#,
            "POST /base/QuickConnect/Initiate": #"{"Authenticated":false,"Secret":"s","Code":"123456"}"#
        ])
        JellyfinClient.testURLProtocolClasses = [RequestRecorder.self]
        await JellyfinClient.shared.remakeSessionsForTesting()
        save(savedList)
        UserDefaults.standard.set("rec", forKey: "activeServerId")
        UserDefaults.standard.set("rec", forKey: "defaultServerId")
        XCTAssertTrue(KeychainHelper.save("tok", forKey: "accessToken.rec"))
        SashimiImagePipeline.credentialsChanged()
    }

    override func tearDown() async throws {
        // Its request must not reach the next test's recorder.
        let probe = BandwidthMeasurementStore.shared.probe(for: URL(string: serverAddress))
        probe?.cancel()
        await probe?.value
        KeychainHelper.delete(forKey: "accessToken.rec")
        KeychainHelper.delete(forKey: ownIDKey)
        ScopedJellyfinClients.remove(serverID: "rec")
        await JellyfinClient.shared.clearCredentials()
        JellyfinClient.testURLProtocolClasses = []
        await JellyfinClient.shared.remakeSessionsForTesting()
        for (key, value) in savedDefaults { UserDefaults.standard.set(value is NSNull ? nil : value, forKey: key) }
        SashimiImagePipeline.credentialsChanged()
        try await super.tearDown()
    }

    func testRequestsOfASavedServer() async throws {
        let (manager, scoped) = try await restored()
        _ = try? await scoped.getUser(userId: "scoped")
        _ = try? await JellyfinClient.shared.getUser(userId: "live")
        _ = try? await scoped.getOwnSession()
        try? await scoped.stopActiveEncoding(playSessionId: "ps")
        try await wait("the connection is measured") { RequestRecorder.sent.keys.contains { $0.contains("BitrateTest") } }

        let sent = RequestRecorder.sent
        for request in [
            "GET http://recorded.example/base/Users/scoped",
            "GET http://recorded.example/base/Users/live",
            "GET http://recorded.example/base/Sessions?DeviceId=\(try expectedID)",
            "DELETE http://recorded.example/base/Videos/ActiveEncodings?deviceId=\(try expectedID)&playSessionId=ps",
            "GET http://recorded.example/base/Playback/BitrateTest?Size=50000000"
        ] {
            XCTAssertEqual(sent[request], try header(token: "tok"), request)
        }
        XCTAssertEqual(manager.activeServerId, "rec")
    }

    func testLinksOfASavedServer() async throws {
        let (_, scoped) = try await restored()
        for client in [scoped, .shared] {
            let video = await client.getPlaybackURL(itemId: "i", mediaSourceId: "m")
            XCTAssertEqual(video?.absoluteString, "http://recorded.example/base/Videos/i/stream.mp4"
                + "?Static=true&MediaSourceId=m&Container=mp4&api_key=tok&DeviceId=\(try expectedID)")
            let theme = await client.getAudioStreamURL(itemId: "i")
            XCTAssertEqual(theme?.absoluteString, "http://recorded.example/base/Audio/i/stream.mp3"
                + "?Static=true&api_key=tok&DeviceId=\(try expectedID)")
        }
    }

    func testRequestsBuiltWithoutSendingThem() async throws {
        let (manager, scoped) = try await restored()
        let subtitle = "http://recorded.example/base/Videos/i/i/Subtitles/3/Stream.vtt"
        try assertRequest(
            await SubtitleManager.subtitleRequest(itemId: "i", subtitleIndex: 3, serverID: "rec", sessionManager: manager), subtitle)
        try assertRequest(
            await SubtitleManager.subtitleRequest(itemId: "i", subtitleIndex: 3, serverID: nil, sessionManager: manager), subtitle)
        try assertRequest(await scoped.subtitleRequest(itemId: "i", mediaSourceId: nil, subtitleIndex: 3), subtitle)
        try assertRequest(await scoped.remoteControlSocketRequest(), "ws://recorded.example/base/socket")

        let picture = try XCTUnwrap(URL(string: "http://recorded.example/base/Items/a/Images/Primary"))
        try assertRequest(SashimiImagePipeline.request(url: picture).urlRequest, picture.absoluteString)
        try assertRequest(SashimiImagePipeline.request(url: picture, serverID: "rec").urlRequest, picture.absoluteString)
    }

    /// The searches that ask every saved server go through the server's one
    /// client: with anything else in it, they would replace it.
    func testSearchesUseTheServersOwnClient() async throws {
        let (manager, scoped) = try await restored()
        let servers = manager.servers
        _ = await MultiServerSearchService.searchWithStatus(query: "a", servers: servers, tokenProvider: { _ in "tok" })
        XCTAssertTrue(ScopedJellyfinClients.cached(serverID: "rec") === scoped)
        _ = try? await MultiServerTitleDiscoveryService.search(
            query: "a", limit: 5, servers: servers, tokenProvider: { _ in "tok" })
        XCTAssertTrue(ScopedJellyfinClients.cached(serverID: "rec") === scoped)
        let person = PersonInfo(id: "p", name: "P", role: nil, type: "Actor", primaryImageTag: nil)
        _ = try? await MultiServerPeopleService.search(
            person: person, originatingServerID: "rec", servers: servers, tokenProvider: { _ in "tok" })
        XCTAssertTrue(ScopedJellyfinClients.cached(serverID: "rec") === scoped)
    }

    /// Every way to ask for a new token goes out without one, and with an id
    /// that is new each time.
    func testSignInRequests() async throws {
        let (manager, _) = try await restored()
        let url = try XCTUnwrap(URL(string: "http://recorded.example/base"))
        let signIn = "POST http://recorded.example/base/Users/AuthenticateByName"
        var used: Set<String> = [JellyfinClient.installDeviceId()]
        func assertFreshID(_ request: String, line: UInt = #line) throws {
            let sent = try XCTUnwrap(RequestRecorder.sent[request], line: line)
            let id = try XCTUnwrap(sent.components(separatedBy: "DeviceId=\"").last?.components(separatedBy: "\"").first)
            XCTAssertTrue(used.insert(id).inserted, "used before", line: line)
            XCTAssertEqual(sent, try header(token: nil, deviceId: id), line: line)
        }

        try? await manager.login(serverURL: url, username: "me", password: "pw")
        try assertFreshID(signIn)

        RequestRecorder.reset(answers: [:])
        try? await manager.updateServer(id: "rec", nameOverride: nil, serverURL: url, username: "me", password: "pw")
        try assertFreshID(signIn)

        _ = try? await LiveQuickConnectService().initiate(serverURL: url)
        try assertFreshID("POST http://recorded.example/base/QuickConnect/Initiate")
    }

    /// An entry is saved with the same fields as before.
    func testTheSavedListKeepsItsFields() async throws {
        let (manager, _) = try await restored()
        let saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(manager.servers)) as? NSArray
        let before = try JSONSerialization.jsonObject(with: Data(savedList.utf8)) as? NSArray
        XCTAssertEqual(saved, before)
    }

    // MARK: - An entry with an id of its own

    func testAnEntrysOwnIDIsInAllItsRequests() async throws {
        giveOwnID()
        try await testRequestsOfASavedServer()
        try await testRequestsBuiltWithoutSendingThem()
        try await testSearchesUseTheServersOwnClient()
    }

    func testAnEntrysOwnIDIsInAllItsLinks() async throws {
        giveOwnID()
        try await testLinksOfASavedServer()
    }

    /// Earlier versions read and rewrite the list, so nothing new is in it;
    /// the id is as it was when this version is back.
    func testTheIDIsKeptOutsideTheSavedList() async throws {
        giveOwnID()
        try await testTheSavedListKeepsItsFields()
        XCTAssertEqual(ServerDeviceID.sent(to: "rec"), "own-id")
    }

    func testTheIDGoesWithItsEntry() async throws {
        giveOwnID()
        let (manager, _) = try await restored()
        await manager.removeServer(id: "rec")
        XCTAssertNil(KeychainHelper.get(forKey: ownIDKey))

        save(savedList)
        XCTAssertTrue(KeychainHelper.save("tok", forKey: "accessToken.rec"))
        giveOwnID()
        let (again, _) = try await restored()
        again.logout()
        await again.pendingTeardown?.value
        XCTAssertNil(KeychainHelper.get(forKey: ownIDKey))
    }

    /// The entry stays for the next sign-in, and so does its id.
    func testAnExpiredSessionKeepsTheID() async throws {
        giveOwnID()
        let (manager, _) = try await restored()
        manager.logout(reason: .sessionExpired)
        await manager.pendingTeardown?.value
        XCTAssertEqual(ServerDeviceID.sent(to: "rec"), "own-id")
    }

    /// The shared client moves between servers while requests go out: each
    /// has the token and the id of the server it is sent to.
    func testNoRequestMixesTwoServers() async throws {
        let client = JellyfinClient()
        let urls = try ["one", "two"].map { try XCTUnwrap(URL(string: "http://\($0).example")) }
        await client.configure(serverURL: urls[0], accessToken: "tok0", userId: "u", deviceId: "id0")
        await withTaskGroup(of: Void.self) { group in
            for number in 0..<200 {
                group.addTask {
                    let next = number % 2
                    await client.configure(serverURL: urls[next], accessToken: "tok\(next)", userId: "u", deviceId: "id\(next)")
                }
                group.addTask { _ = try? await client.getUser(userId: "mix\(number)") }
            }
        }
        await client.close()

        let sent = RequestRecorder.sent.filter { $0.key.contains("/Users/mix") }
        XCTAssertEqual(sent.count, 200)
        for (request, authorization) in sent {
            let server = request.contains("one.example") ? 0 : 1
            XCTAssertTrue(authorization.contains("DeviceId=\"id\(server)\""), request)
            XCTAssertTrue(authorization.contains("Token=\"tok\(server)\""), request)
        }
    }

    // MARK: - The remote-control socket

    /// The token of the session on screen is replaced: the socket has to be
    /// opened again with the new one and its id.
    func testANewTokenForTheActiveServerReopensTheSocket() async throws {
        let (manager, _) = try await restored()
        let socket = manager.remoteControlIdentity
        let server = try XCTUnwrap(manager.activeServer)
        let id = server.sentDeviceId
        try await manager.updateServer(
            id: server.id, nameOverride: nil, serverURL: server.url, username: server.username, password: "pw")
        XCTAssertNotEqual(manager.remoteControlIdentity, socket)
        XCTAssertNotEqual(server.sentDeviceId, id)
        let request = await manager.remoteControlClient?.remoteControlSocketRequest()
        XCTAssertEqual(request?.value(forHTTPHeaderField: "Authorization"),
                       JellyfinClient.authorizationHeader(token: "new", deviceId: server.sentDeviceId))
    }

    /// Another server's title page has the shared client just now.
    func testTheSocketStaysWithTheActiveServer() async throws {
        save(savedList.replacingOccurrences(
            of: "}]", with: #"},{"id":"rec2","name":"Away","url":"http://away.example","username":"me","userId":"u2","kind":"jellyfin"}]"#))
        XCTAssertTrue(KeychainHelper.save("away", forKey: "accessToken.rec2"))
        defer {
            KeychainHelper.delete(forKey: "accessToken.rec2")
            ScopedJellyfinClients.remove(serverID: "rec2")
        }
        let (manager, _) = try await restored()
        let begun = await manager.beginServerScope(for: "rec2")
        let scope = try XCTUnwrap(begun)
        try assertRequest(await manager.remoteControlClient?.remoteControlSocketRequest(), "ws://recorded.example/base/socket")
        await manager.endServerScope(scope)
    }

    // MARK: - Helpers

    /// The session as a launch restores it, and the server's own client.
    private func restored() async throws -> (SessionManager, JellyfinClient) {
        let manager = SessionManager(restoreOnLaunch: false)
        await manager.restoreSession()
        XCTAssertTrue(manager.isAuthenticated)
        return (manager, try XCTUnwrap(manager.makeClient(for: "rec")))
    }

    private func save(_ list: String) {
        savedList = list
        UserDefaults.standard.set(Data(list.utf8), forKey: "servers")
        SashimiImagePipeline.credentialsChanged()
    }

    private let ownIDKey = ServerDeviceID.keyPrefix + "rec"

    /// The saved entry gets an id of its own.
    private func giveOwnID() {
        ownID = "own-id"
        XCTAssertTrue(KeychainHelper.save("own-id", forKey: ownIDKey))
    }

    /// The id the server is to know this device by.
    private var expectedID: String {
        get throws { try ownID ?? installID }
    }

    /// Made when the app first ran on this device.
    private var installID: String {
        get throws { try XCTUnwrap(UserDefaults.standard.string(forKey: "deviceId")) }
    }

    private func header(token: String?, deviceId: String? = nil) throws -> String {
        #if os(tvOS)
        let device = "Sashimi tvOS"
        #else
        let device = "Sashimi iOS"
        #endif
        let version = try XCTUnwrap(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
        let id = try deviceId ?? expectedID
        let base = "MediaBrowser Client=\"Sashimi\", Device=\"\(device)\", DeviceId=\"\(id)\", Version=\"\(version)\""
        return token.map { "\(base), Token=\"\($0)\"" } ?? base
    }

    private func assertRequest(_ request: URLRequest?, _ url: String, line: UInt = #line) throws {
        XCTAssertEqual(request?.url?.absoluteString, url, line: line)
        XCTAssertEqual(request?.value(forHTTPHeaderField: "Authorization"), try header(token: "tok"), line: line)
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Timed out: \(what)")
    }
}

/// Accepts WebSockets on this device and says nothing on them.
private final class SocketServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "SocketServer")
    private let state = OSAllocatedUnfairLock(initialState: (headers: [String](), connections: [NWConnection]()))

    /// The `Authorization` header of every socket opened, in order.
    var headers: [String] { state.withLock { $0.headers } }
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    init() throws {
        let options = NWProtocolWebSocket.Options()
        // Before the options go into the parameters, which copy them: a handler
        // set later is never called.
        options.setClientRequestHandler(queue) { [state] _, headers in
            let header = headers.first { $0.name.lowercased() == "authorization" }?.value ?? "none"
            state.withLock { $0.headers.append(header) }
            return NWProtocolWebSocket.Response(status: .accept, subprotocol: nil)
        }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [state, queue] connection in
            state.withLock { $0.connections.append(connection) }
            connection.start(queue: queue)
        }
        listener.start(queue: queue)
    }

    func stop() {
        listener.cancel()
        state.withLock { $0.connections }.forEach { $0.cancel() }
    }
}

// MARK: - The socket after its client is replaced

extension RecordedRequestsTests {
    /// The socket is on the server's own client, which is closed, and the
    /// socket with it, when someone asks for one with other credentials.
    func testTheSocketComesBackAfterItsClientIsReplaced() async throws {
        let server = try SocketServer()
        defer { server.stop() }
        try await wait("the server listens") { server.port != 0 }
        let address = "http://127.0.0.1:\(server.port)/base"
        save(savedList.replacingOccurrences(of: #"http:\/\/recorded.example\/base"#, with: address))
        serverAddress = address
        giveOwnID()
        let (manager, first) = try await restored()

        let connection = RemoteControlCoordinator.liveConnection(of: manager)
        connection.start()
        defer { connection.stop() }
        try await wait("the socket is open") { server.headers.count == 1 }

        let url = try XCTUnwrap(URL(string: address))
        _ = ScopedJellyfinClients.client(serverID: "rec", url: url, token: "stale", userId: "u1", deviceId: "stale-id")
        try await wait("the socket is open again") { server.headers.count == 2 }

        XCTAssertEqual(server.headers, [try header(token: "tok"), try header(token: "tok")])
        let isReplaced = await first.remoteControlSocketRequest() == nil
        XCTAssertTrue(isReplaced)
    }
}

#if os(iOS)
// MARK: - App Intents and downloads

/// Each of these makes its server's client itself.
extension RecordedRequestsTests {
    func testAppIntentsUseTheServersOwnID() async throws {
        giveOwnID()
        let (manager, _) = try await restored()
        let state = SashimiIntentSessionState(
            isAuthenticated: true, isConnected: true, servers: manager.servers, tokens: ["rec": "tok"],
            activeServerID: "rec", defaultServerID: "rec")
        try await SashimiIntentSession.$override.withValue(state) {
            if #available(iOS 27.0, *) {
                try await assertOwnID(in: "/Users/u1/Items?") { _ = try? await SashimiLatestAdditionsResolver.resolve() }
            }
            let title = SashimiMediaEntityIdentifier(serverID: "rec", itemID: "title").rawValue
            try await assertOwnID(in: "/Users/u1/Items/title") { _ = try? await SashimiMediaEntityQuery().entities(for: [title]) }
            try await assertOwnID(in: "/Users/u1/Items/picked") {
                _ = await SashimiMediaPlaybackResolver.resolve(
                    request: SashimiPlaybackRequest(rawTerm: "Pilot"), serverID: "rec", itemID: "picked")
            }
        }
    }

    @available(iOS 18.0, *)
    func testSpotlightUsesTheServersOwnID() async throws {
        giveOwnID()
        let (manager, _) = try await restored()
        let saved = try XCTUnwrap(SashimiMediaSpotlightIndexer.savedConnections(of: manager).first)
        try await assertOwnID(in: "/Users/u1/Items?") {
            _ = await SashimiMediaSpotlightIndexer.Dependencies.live.fetchServer(saved)
        }
    }

    func testADownloadsQuestionsUseItsServersOwnID() async throws {
        giveOwnID()
        let (manager, _) = try await restored()
        let server = try XCTUnwrap(manager.activeServer)
        DownloadManager.shared.signInForTesting = { _ in (server, "tok") }
        defer { DownloadManager.shared.signInForTesting = nil }
        try await assertOwnID(in: "/Items/film/PlaybackInfo") {
            _ = try? await DownloadManager.shared.checkOriginal(itemID: "film", itemType: .movie, serverID: "rec")
        }
    }

    /// `ask` sends something to `path`, and everything there has the entry's id.
    private func assertOwnID(in path: String, line: UInt = #line, _ ask: () async -> Void) async throws {
        RequestRecorder.forgetSent()
        await ask()
        let sent = RequestRecorder.sent.filter { $0.key.contains(" http://recorded.example/base\(path)") }
        XCTAssertFalse(sent.isEmpty, "nothing was sent to \(path)", line: line)
        for (request, header) in sent { XCTAssertEqual(header, try self.header(token: "tok"), request, line: line) }
    }
}
#endif
