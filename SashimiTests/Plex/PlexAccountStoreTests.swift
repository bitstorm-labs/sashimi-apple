import XCTest
@testable import Sashimi

private final class MemoryTokenStore: PlexTokenStore {
    var token: String?
    /// False: every write is refused, like a Keychain that won't save.
    var accepts = true
    func get() -> String? { token }
    func set(_ token: String?) -> Bool {
        guard accepts else { return false }
        self.token = token
        return true
    }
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

    /// A Keychain that can't answer at launch (locked after a reboot) is not
    /// a missing token: the account stays, and a later read gets the token.
    func testALockedKeychainAtLaunchKeepsThePlexSignIn() throws {
        final class LockedThenOpen: PlexTokenStore {
            var locked = true
            private(set) var writes = 0
            func get() -> String? { locked ? nil : "t" }
            /// -25308 is errSecInteractionNotAllowed.
            func lookup() -> KeychainHelper.Lookup { locked ? .unavailable(-25_308) : .found("t") }
            func set(_ token: String?) -> Bool {
                writes += 1
                return true
            }
        }
        let account = PlexAccount(uuid: "account-uuid", username: "owner", thumb: nil)
        defaults.set(try JSONEncoder().encode(account), forKey: PlexAccountStore.accountKey)
        let tokens = LockedThenOpen()

        let store = PlexAccountStore(defaults: defaults, keychain: tokens)

        XCTAssertEqual(store.account?.username, "owner")
        XCTAssertNotNil(defaults.data(forKey: PlexAccountStore.accountKey), "the saved account is not deleted")
        XCTAssertEqual(tokens.writes, 0, "the token is not deleted")
        tokens.locked = false
        XCTAssertEqual(store.token(), "t")
        XCTAssertEqual(PlexAccountStore(defaults: defaults, keychain: tokens).account?.username, "owner", "next launch too")
    }

    func testAMissingTokenStillClearsAHalfFinishedSignIn() throws {
        let account = PlexAccount(uuid: "account-uuid", username: "owner", thumb: nil)
        defaults.set(try JSONEncoder().encode(account), forKey: PlexAccountStore.accountKey)

        let store = PlexAccountStore(defaults: defaults, keychain: MemoryTokenStore())

        XCTAssertNil(store.account)
        XCTAssertNil(defaults.data(forKey: PlexAccountStore.accountKey))
    }

    func testAdoptSavesTokenAndAccount() async throws {
        try stubUser()
        let tokens = MemoryTokenStore()
        let store = PlexAccountStore(defaults: defaults, keychain: tokens)
        let adopted = await store.adopt(token: "t")
        XCTAssertEqual(adopted, .signedIn)
        XCTAssertEqual(store.account?.username, "owner")
        XCTAssertEqual(store.token(), "t")
        XCTAssertEqual(tokens.token, "t")
    }

    /// A managed user may have only a title, or no name at all.
    func testAnEmptyUsernameFallsBackToTheTitle() async throws {
        for (body, name) in [(#"{"uuid":"u","username":"","title":"Kids"}"#, "Kids"), (#"{"uuid":"u","username":" "}"#, "")] {
            JellyfinRouteStub.routes["GET /api/v2/user"] = (200, body)
            let account = try await PlexTVClient(accountToken: "t", defaults: defaults).user()
            XCTAssertEqual(account.username, name)
        }
    }

    /// Cancelled while plex.tv answered: the account there was stays (#1151).
    func testAdoptNoLongerWantedKeepsTheAccountThereWas() async throws {
        try stubUser()
        let store = PlexAccountStore.testStore(token: "old", username: "before")
        let adopted = await store.adopt(token: "t", isWanted: { false })
        XCTAssertEqual(adopted, .cancelled)
        XCTAssertEqual(store.account?.username, "before")
        XCTAssertEqual(store.token(), "old")
    }

    func testAdoptRejectsRevokedToken() async {
        JellyfinRouteStub.routes["GET /api/v2/user"] = (401, "")
        let store = PlexAccountStore(defaults: defaults, keychain: MemoryTokenStore())
        let adopted = await store.adopt(token: "revoked")
        XCTAssertEqual(adopted, .rejected)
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

    func testAdoptOfflineSaysUnreachableAndSavesNothing() async {
        JellyfinRouteStub.routes["GET /api/v2/user"] = (500, "")
        let tokens = MemoryTokenStore()
        let store = PlexAccountStore(defaults: defaults, keychain: tokens)
        let adopted = await store.adopt(token: "t")
        XCTAssertEqual(adopted, .unreachable)
        XCTAssertNil(tokens.token)
        XCTAssertNil(store.account)
    }

    func testTokenWithoutAccountCountsAsSignedOut() {
        let tokens = MemoryTokenStore()
        tokens.token = "orphan"
        let store = PlexAccountStore(defaults: defaults, keychain: tokens)
        XCTAssertNil(store.account)
        XCTAssertNil(store.token(), "no \"Signed in as\" means no token either")
        XCTAssertNil(tokens.token, "the half-finished sign-in's token is removed")
    }

    func testRevalidateSignsOutOnlyOnA401() async throws {
        try stubUser()
        let tokens = MemoryTokenStore()
        let store = PlexAccountStore(defaults: defaults, keychain: tokens)
        _ = await store.adopt(token: "t")

        JellyfinRouteStub.routes["GET /api/v2/user"] = (500, "")
        let offline = await store.revalidate()
        XCTAssertEqual(offline, .unreachable)
        XCTAssertEqual(store.token(), "t", "no answer is not a sign-out")

        JellyfinRouteStub.routes["GET /api/v2/user"] = (401, "")
        let revoked = await store.revalidate()
        XCTAssertEqual(revoked, .rejected)
        XCTAssertNil(store.token())
        XCTAssertNil(store.account)
    }

    func testServers401SignsOutLocally() async throws {
        try stubUser()
        let store = PlexAccountStore(defaults: defaults, keychain: MemoryTokenStore())
        _ = await store.adopt(token: "t")
        JellyfinRouteStub.routes["GET /api/v2/resources"] = (401, "")
        do {
            _ = try await store.servers()
            XCTFail("expected unauthorized")
        } catch {
            XCTAssertEqual(error as? PlexError, .unauthorized)
        }
        XCTAssertNil(store.token())
        XCTAssertNil(store.account)
    }

    func testPinRequestsUseThePlexHeaders() async throws {
        SeerrClient.testURLProtocolClasses = [SeerrStubServer.self]
        defer { SeerrClient.testURLProtocolClasses = [] }
        SeerrStubServer.reset()
        SeerrStubServer.on("POST", "/api/v2/pins", status: 201, body: "{\"id\":42,\"code\":\"K7QF\"}")
        let identifier = PlexClientIdentity.identifier(defaults: defaults)
        _ = try await PlexPinClient(clientIdentifier: identifier).createPin(strong: false)
        let request = try XCTUnwrap(SeerrStubServer.requests("POST", "/api/v2/pins").first)
        for (field, value) in PlexHTTP.headers(token: nil, defaults: defaults) {
            XCTAssertEqual(request.headers[field], value, field)
        }
    }

    func testAdoptReportsAKeychainThatWontSave() async throws {
        try stubUser()
        let tokens = MemoryTokenStore()
        tokens.accepts = false
        let store = PlexAccountStore(defaults: defaults, keychain: tokens)
        let adopted = await store.adopt(token: "t")
        XCTAssertEqual(adopted, .notSaved)
        XCTAssertNil(store.account, "no \"Signed in as\" without a saved token")
        XCTAssertNil(store.token())
        XCTAssertNil(defaults.data(forKey: PlexAccountStore.accountKey))
    }

    func testSharedSignInIsOffered() {
        XCTAssertTrue(PlexAccountStore.sharedSignIn === PlexAccountStore.shared)
    }
}
