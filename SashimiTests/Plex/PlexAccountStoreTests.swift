import XCTest
@testable import Sashimi

private final class MemoryTokenStore: PlexTokenStore {
    var token: String?
    func get() -> String? { token }
    func set(_ token: String?) { self.token = token }
}

@MainActor
final class PlexAccountStoreTests: XCTestCase {
    private let suite = "PlexAccountStoreTests-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite) ?? .standard

    override func setUp() {
        super.setUp()
        JellyfinRouteStub.reset()
        PlexHTTP.testURLProtocolClasses = [JellyfinRouteStub.self]
    }

    override func tearDown() {
        PlexHTTP.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func stubUser() throws {
        JellyfinRouteStub.routes["GET /api/v2/user"] = (200, try XCTUnwrap(String(bytes: PlexFixture.load("user"), encoding: .utf8)))
    }

    /// The fixture holds `REDACTED` for every token; give each server its own.
    private func stubResources() throws {
        var resources = try XCTUnwrap(JSONSerialization.jsonObject(with: PlexFixture.load("resources")) as? [[String: Any]])
        for index in resources.indices {
            let owned = resources[index]["owned"] as? Bool == true
            resources[index]["accessToken"] = owned ? "owned-server-token" : "shared-server-token"
        }
        let data = try JSONSerialization.data(withJSONObject: resources)
        JellyfinRouteStub.routes["GET /api/v2/resources"] = (200, try XCTUnwrap(String(bytes: data, encoding: .utf8)))
    }

    func testAdoptSavesTokenAndAccount() async throws {
        try stubUser()
        let tokens = MemoryTokenStore()
        let store = PlexAccountStore(defaults: defaults, keychain: tokens)
        let adopted = await store.adopt(token: "t")
        XCTAssertTrue(adopted)
        XCTAssertEqual(store.account?.username, "owner")
        XCTAssertEqual(store.token(), "t")
        XCTAssertEqual(tokens.token, "t")
    }

    func testAdoptRejectsRevokedToken() async {
        JellyfinRouteStub.routes["GET /api/v2/user"] = (401, "")
        let store = PlexAccountStore(defaults: defaults, keychain: MemoryTokenStore())
        let adopted = await store.adopt(token: "revoked")
        XCTAssertFalse(adopted)
        XCTAssertNil(store.token())
        XCTAssertNil(store.account)
    }

    func testServersKeepsOnlyServersWithTheirOwnTokens() async throws {
        try stubResources()
        let choices = try await PlexTVClient(accountToken: "t", defaults: defaults).servers()
        XCTAssertEqual(choices.count, 2)
        let shared = try XCTUnwrap(choices.first { !$0.isOwned })
        XCTAssertEqual(shared.sourceTitle, "friend")
        XCTAssertEqual(shared.accessToken, "shared-server-token")
        XCTAssertNotEqual(shared.accessToken, "t")
        let owned = try XCTUnwrap(choices.first { $0.isOwned })
        XCTAssertNil(owned.sourceTitle)
        XCTAssertNotEqual(owned.accessToken, shared.accessToken)
        XCTAssertTrue(shared.connections.contains { $0.isLocal })
        XCTAssertTrue(shared.connections.contains { $0.isRelay })
        let request = try XCTUnwrap(JellyfinRouteStub.requests("GET", "/api/v2/resources").first)
        XCTAssertEqual(request.query["includeHttps"], "1")
        XCTAssertEqual(request.query["includeRelay"], "1")
    }

    func testHeadersUsePlexClientIdentity() async throws {
        try stubUser()
        _ = try await PlexTVClient(accountToken: "t", defaults: defaults).user()
        let request = try XCTUnwrap(JellyfinRouteStub.requests("GET", "/api/v2/user").first)
        XCTAssertEqual(request.headers["X-Plex-Client-Identifier"], PlexClientIdentity.identifier(defaults: defaults))
        XCTAssertEqual(request.headers["X-Plex-Token"], "t")
        XCTAssertEqual(request.headers["X-Plex-Product"], "Sashimi")
        XCTAssertEqual(request.headers["Accept"], "application/json")
        XCTAssertFalse(request.url.contains("X-Plex-Token"))
    }

    func testAccountSurvivesRelaunch() async throws {
        try stubUser()
        let tokens = MemoryTokenStore()
        let first = PlexAccountStore(defaults: defaults, keychain: tokens)
        _ = await first.adopt(token: "t")
        let second = PlexAccountStore(defaults: defaults, keychain: tokens)
        XCTAssertEqual(second.account, first.account)
        XCTAssertEqual(second.token(), "t")
        second.signOutLocally()
        XCTAssertNil(PlexAccountStore(defaults: defaults, keychain: tokens).account)
        XCTAssertNil(tokens.token)
    }
}
