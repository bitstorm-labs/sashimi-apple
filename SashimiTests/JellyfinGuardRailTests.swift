import XCTest
@testable import Sashimi

/// Characterization tests: they pin today's Jellyfin output at the points the
/// Plex work touches (image URLs, image and subtitle credentials, scoped
/// clients, the conditional menu). They pass on the code as it was before any
/// Plex change and must stay green, unchanged, through it.
final class JellyfinGuardRailTests: XCTestCase {
    private let defaultsKeys = ["serverURL", "servers", "activeServerId", "defaultServerId", "userId",
                                "userName", "legacyAccessTokenServerID"]
    private var savedDefaults: [String: Any] = [:]
    private var keychainToClean: [String] = []
    private var savedLegacyToken: String?

    override func setUp() {
        super.setUp()
        for key in defaultsKeys {
            if let value = UserDefaults.standard.object(forKey: key) { savedDefaults[key] = value }
        }
        savedLegacyToken = KeychainHelper.get(forKey: "accessToken")
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        JellyfinRouteStub.routes["GET /Playback/BitrateTest"] = (200, String(repeating: "0", count: 1_100_000))
    }

    override func tearDown() async throws {
        // switchServer(to:) configures the shared client; never let that leak.
        await JellyfinClient.shared.clearCredentials()
        try await super.tearDown()
    }

    override func tearDown() {
        for key in defaultsKeys {
            if let value = savedDefaults[key] {
                UserDefaults.standard.set(value, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        savedDefaults = [:]
        for key in keychainToClean { _ = KeychainHelper.delete(forKey: key) }
        keychainToClean = []
        if let savedLegacyToken {
            _ = KeychainHelper.save(savedLegacyToken, forKey: "accessToken")
        } else {
            _ = KeychainHelper.delete(forKey: "accessToken")
        }
        JellyfinClient.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
        super.tearDown()
    }

    private func saveToken(_ token: String, forKey key: String) {
        XCTAssertTrue(KeychainHelper.save(token, forKey: key))
        keychainToClean.append(key)
    }

    private func makeServer(id: String, url: String = "https://jf.example:8920/base") -> ServerConfig {
        ServerConfig(id: id, name: id, url: URL(string: url) ?? URL(fileURLWithPath: "/"), username: "tester", userId: "user-\(id)")
    }

    // MARK: - Image URLs

    func testSyncImageURLJellyfinShapeUnchanged() {
        UserDefaults.standard.set("https://jf.example:8920/base", forKey: "serverURL")
        let url = JellyfinClient.shared.syncImageURL(itemId: "abc", imageType: "Backdrop", maxWidth: 1920, tag: "t1")
        XCTAssertEqual(url?.absoluteString, "https://jf.example:8920/base/Items/abc/Images/Backdrop?maxWidth=1920&tag=t1")
    }

    func testSyncImageURLWithOverrideServerUnchanged() {
        UserDefaults.standard.set("https://other.example/ignored", forKey: "serverURL")
        let url = JellyfinClient.shared.syncImageURL(
            itemId: "abc", imageType: "Primary", maxWidth: 400, tag: "t1",
            serverURL: URL(string: "https://override.example:8096/jf")
        )
        XCTAssertEqual(url?.absoluteString, "https://override.example:8096/jf/Items/abc/Images/Primary?maxWidth=400&tag=t1")
    }

    func testPersonImageURLJellyfinShapeUnchanged() {
        UserDefaults.standard.set("https://jf.example:8920/base", forKey: "serverURL")
        let url = JellyfinClient.shared.personImageURL(personId: "p1", maxWidth: 150, tag: "pt")
        XCTAssertEqual(url?.absoluteString, "https://jf.example:8920/base/Items/p1/Images/Primary?maxWidth=150&tag=pt")
    }

    func testUserImageURLJellyfinShapeUnchanged() {
        UserDefaults.standard.set("https://jf.example:8920/base", forKey: "serverURL")
        let url = JellyfinClient.shared.userImageURL(userId: "u1", maxWidth: 100)
        XCTAssertEqual(url?.absoluteString, "https://jf.example:8920/base/Users/u1/Images/Primary?maxWidth=100")
    }

    // MARK: - Image credentials

    func testImagePipelineSendsEmbyTokenForJellyfinServer() throws {
        // Servers saved today carry no "kind" key.
        let data = try JSONEncoder().encode([makeServer(id: "s1")])
        UserDefaults.standard.set(data, forKey: "servers")
        saveToken("tok", forKey: "accessToken.s1")

        let url = try XCTUnwrap(URL(string: "https://jf.example:8920/base/Items/a/Images/Primary"))
        let unscoped = SashimiImagePipeline.request(url: url)
        XCTAssertEqual(unscoped.urlRequest?.value(forHTTPHeaderField: "X-Emby-Token"), "tok")
        XCTAssertNil(unscoped.urlRequest?.value(forHTTPHeaderField: "X-Plex-Token"))

        let scoped = SashimiImagePipeline.request(url: url, serverID: "s1")
        XCTAssertEqual(scoped.urlRequest?.value(forHTTPHeaderField: "X-Emby-Token"), "tok")
        XCTAssertNil(scoped.urlRequest?.value(forHTTPHeaderField: "X-Plex-Token"))
        XCTAssertFalse(url.absoluteString.contains("tok"), "the token never goes into the URL")
    }

    // MARK: - Subtitles

    @MainActor
    func testSubtitleRequestJellyfinShapeUnchanged() async throws {
        let server = makeServer(id: "sub1")
        saveToken("scoped-tok", forKey: "accessToken.sub1")
        JellyfinRouteStub.routes["GET /Users/user-sub1"] = (200, #"{"Id":"user-sub1","Name":"tester","Policy":{}}"#)
        let manager = SessionManager(
            restoreOnLaunch: false,
            initialServers: [server],
            initialActiveServerId: server.id,
            initialDefaultServerId: server.id
        )

        // Scoped: the saved server's own URL and token.
        let scopedRequest = await SubtitleManager.subtitleRequest(
            itemId: "i", subtitleIndex: 3, serverID: "sub1", sessionManager: manager
        )
        let scoped = try XCTUnwrap(scopedRequest)
        XCTAssertEqual(scoped.url?.absoluteString, "https://jf.example:8920/base/Videos/i/i/Subtitles/3/Stream.vtt")
        XCTAssertEqual(scoped.value(forHTTPHeaderField: "Authorization"), JellyfinClient.authorizationHeader(token: "scoped-tok"))

        // A saved server with no credential (and not the active one) yields no
        // request: it never borrows another server's token.
        saveToken("legacy-tok", forKey: "accessToken")
        let other = makeServer(id: "sub2", url: "https://sub2.example")
        let twoServers = SessionManager(
            restoreOnLaunch: false,
            initialServers: [server, other],
            initialActiveServerId: server.id,
            initialDefaultServerId: server.id
        )
        let borrowed = await SubtitleManager.subtitleRequest(
            itemId: "i", subtitleIndex: 3, serverID: "sub2", sessionManager: twoServers
        )
        XCTAssertNil(borrowed)

        // Unscoped: the active server's URL and the legacy token. Activating the
        // server populates the manager's URL the way a real sign-in does.
        let signedOut = SessionManager(restoreOnLaunch: false, initialServers: [server])
        let signedOutRequest = await SubtitleManager.subtitleRequest(
            itemId: "i", subtitleIndex: 3, serverID: nil, sessionManager: signedOut
        )
        XCTAssertNil(signedOutRequest, "no active server, no unscoped request")
        await signedOut.switchServer(to: server.id)
        let unscopedRequest = await SubtitleManager.subtitleRequest(
            itemId: "i", subtitleIndex: 3, serverID: nil, sessionManager: signedOut
        )
        let unscoped = try XCTUnwrap(unscopedRequest)
        XCTAssertEqual(unscoped.url?.absoluteString, "https://jf.example:8920/base/Videos/i/i/Subtitles/3/Stream.vtt")
        XCTAssertEqual(unscoped.value(forHTTPHeaderField: "Authorization"), JellyfinClient.authorizationHeader(token: "scoped-tok"), "activation mirrors the server's token into the legacy slot")
        XCTAssertFalse(unscoped.url?.absoluteString.contains("tok") ?? true, "the token never goes into the URL")
        BandwidthMeasurementStore.shared.clearMeasurement(for: server.url)
    }

    // MARK: - Scoped client

    @MainActor
    func testMakeClientForJellyfinServerIsScopedJellyfinClient() async {
        let server = makeServer(id: "mk1", url: "https://mk1.example:8096")
        saveToken("mk-tok", forKey: "accessToken.mk1")
        let manager = SessionManager(
            restoreOnLaunch: false,
            initialServers: [server],
            initialActiveServerId: server.id,
            initialDefaultServerId: server.id
        )
        let client = manager.makeClient(for: "mk1")
        XCTAssertNotNil(client)
        let url = await client?.currentServerURL
        XCTAssertEqual(url, server.url)
        let userId = await client?.currentUserId
        XCTAssertEqual(userId, server.userId)
        let configured = await client?.isConfigured
        XCTAssertEqual(configured, true)
        XCTAssertNil(manager.makeClient(for: "unknown"))
    }

    // MARK: - Menu

    func testConditionalDestinationsUnchanged() {
        XCTAssertEqual(
            RailOrder.conditionalDestinations(seerr: .signedIn(SeerrUser(id: 1)), canViewDashboard: true, hasWatchlist: true),
            [.watchlist, .requests, .dashboard]
        )
        XCTAssertEqual(
            RailOrder.conditionalDestinations(seerr: .notConfigured, canViewDashboard: false),
            []
        )
        XCTAssertEqual(
            RailOrder.conditionalDestinations(seerr: .expired, canViewDashboard: false, hasWatchlist: false, hasDownloads: true),
            [.requests, .downloads]
        )
    }
}
