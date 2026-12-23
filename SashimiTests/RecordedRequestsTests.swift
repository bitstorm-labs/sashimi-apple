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
    /// The list as an earlier version saved it.
    private let savedList = """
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
        UserDefaults.standard.set(Data(savedList.utf8), forKey: "servers")
        UserDefaults.standard.set("rec", forKey: "activeServerId")
        UserDefaults.standard.set("rec", forKey: "defaultServerId")
        XCTAssertTrue(KeychainHelper.save("tok", forKey: "accessToken.rec"))
        SashimiImagePipeline.credentialsChanged()
    }

    override func tearDown() async throws {
        // Its request must not reach the next test's recorder.
        let probe = BandwidthMeasurementStore.shared.probe(for: URL(string: "http://recorded.example/base"))
        probe?.cancel()
        await probe?.value
        KeychainHelper.delete(forKey: "accessToken.rec")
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
            "GET http://recorded.example/base/Sessions?DeviceId=\(try installID)",
            "DELETE http://recorded.example/base/Videos/ActiveEncodings?deviceId=\(try installID)&playSessionId=ps",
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
                + "?Static=true&MediaSourceId=m&Container=mp4&api_key=tok&DeviceId=\(try installID)")
            let theme = await client.getAudioStreamURL(itemId: "i")
            XCTAssertEqual(theme?.absoluteString, "http://recorded.example/base/Audio/i/stream.mp3"
                + "?Static=true&api_key=tok&DeviceId=\(try installID)")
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

    /// Every way to ask for a new token.
    func testSignInRequests() async throws {
        let (manager, _) = try await restored()
        let url = try XCTUnwrap(URL(string: "http://recorded.example/base"))
        let signIn = "POST http://recorded.example/base/Users/AuthenticateByName"

        try? await manager.login(serverURL: url, username: "me", password: "pw")
        XCTAssertEqual(RequestRecorder.sent[signIn], try header(token: nil))

        RequestRecorder.reset(answers: [:])
        try? await manager.updateServer(id: "rec", nameOverride: nil, serverURL: url, username: "me", password: "pw")
        XCTAssertEqual(RequestRecorder.sent[signIn], try header(token: nil))

        _ = try? await LiveQuickConnectService().initiate(serverURL: url)
        XCTAssertEqual(RequestRecorder.sent["POST http://recorded.example/base/QuickConnect/Initiate"], try header(token: nil))
    }

    /// An entry is saved with the same fields as before.
    func testTheSavedListKeepsItsFields() async throws {
        let (manager, _) = try await restored()
        let saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(manager.servers)) as? NSArray
        let before = try JSONSerialization.jsonObject(with: Data(savedList.utf8)) as? NSArray
        XCTAssertEqual(saved, before)
    }

    // MARK: - Helpers

    /// The session as a launch restores it, and the server's own client.
    private func restored() async throws -> (SessionManager, JellyfinClient) {
        let manager = SessionManager(restoreOnLaunch: false)
        await manager.restoreSession()
        XCTAssertTrue(manager.isAuthenticated)
        return (manager, try XCTUnwrap(manager.makeClient(for: "rec")))
    }

    /// Made when the app first ran on this device.
    private var installID: String {
        get throws { try XCTUnwrap(UserDefaults.standard.string(forKey: "deviceId")) }
    }

    private func header(token: String?) throws -> String {
        #if os(tvOS)
        let device = "Sashimi tvOS"
        #else
        let device = "Sashimi iOS"
        #endif
        let version = try XCTUnwrap(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
        let base = "MediaBrowser Client=\"Sashimi\", Device=\"\(device)\", DeviceId=\"\(try installID)\", Version=\"\(version)\""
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
