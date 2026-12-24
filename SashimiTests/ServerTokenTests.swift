import XCTest
@testable import Sashimi

/// A token is only ever used for the address and user it was saved for (#1109).
@MainActor
final class ServerTokenTests: XCTestCase {
    private let id = "server-token-test"
    private let defaultsKeys = ["servers", "activeServerId", "defaultServerId", "serverURL", "userId", "userName"]
    private var savedDefaults: [String: Any] = [:]

    override func setUp() async throws {
        try await super.setUp()
        savedDefaults = UserDefaults.standard.dictionaryWithValues(forKeys: defaultsKeys)
        JellyfinClient.testURLProtocolClasses = [RefuseEverything.self]
        await JellyfinClient.shared.remakeSessionsForTesting()
        ServerToken.delete(serverID: id)
    }

    override func tearDown() async throws {
        ServerToken.delete(serverID: id)
        ScopedJellyfinClients.remove(serverID: id)
        await JellyfinClient.shared.clearCredentials()
        JellyfinClient.testURLProtocolClasses = []
        await JellyfinClient.shared.remakeSessionsForTesting()
        for key in defaultsKeys { UserDefaults.standard.set(savedDefaults[key] is NSNull ? nil : savedDefaults[key], forKey: key) }
        SashimiImagePipeline.credentialsChanged()
        try await super.tearDown()
    }

    // MARK: - One client per server

    /// It read the token before a new sign-in replaced it.
    func testAnEarlierTokenDoesNotCloseTheCurrentClient() async throws {
        let home = try server("https://home.example", user: "u")
        func client(_ token: String) -> JellyfinClient {
            ScopedJellyfinClients.client(serverID: id, url: home.url, token: token, userId: "u")
        }
        XCTAssertTrue(ServerToken.save("new", for: home))
        let current = client("new")
        XCTAssertTrue(client("old") === current)
        XCTAssertTrue(ScopedJellyfinClients.cached(serverID: id) === current)

        // A new sign-in still replaces it.
        XCTAssertTrue(ServerToken.save("newer", for: home))
        XCTAssertFalse(client("newer") === current)
    }

    // MARK: - What counts as the same

    func testTheSameAddressAndUserWrittenDifferently() throws {
        let user = "0f8fad5bd9cb469fa16570867728950e"
        let same = [
            ("https://home.example", "https://HOME.example"),
            ("https://home.example", "HTTPS://home.example"),
            ("https://home.example", "https://home.example/"),
            ("https://home.example", "https://home.example:443"),
            ("http://home.example:80/", "http://home.example"),
            ("https://home.example/jellyfin", "https://home.example/jellyfin/"),
            ("https://me:pw@home.example", "https://home.example"),
            ("http://[fe80::1]:8096", "http://[FE80::1]:8096/")
        ]
        for (saved, entry) in same {
            for (one, other) in [(saved, entry), (entry, saved)] {
                XCTAssertTrue(ServerToken.save("t", for: try server(one, user: user)))
                XCTAssertEqual(ServerToken.lookup(for: try server(other, user: user)), .found("t"), "\(one) and \(other)")
            }
        }
        XCTAssertTrue(ServerToken.save("t", for: try server("https://home.example", user: user)))
        XCTAssertEqual(ServerToken.lookup(for: try server("https://home.example", user: "0F8FAD5B-D9CB-469F-A165-70867728950E")),
                       .found("t"), "the same id with dashes and capitals")
    }

    func testAnotherAddressOrUserGetsNothingAndTheTokenStays() throws {
        XCTAssertTrue(ServerToken.save("t", for: try server("https://home.example/a", user: "u1")))
        let others = [
            ("http://home.example/a", "u1"), ("https://home.example:8920/a", "u1"), ("https://other.example/a", "u1"),
            ("https://home.example", "u1"), ("https://home.example/b", "u1"), ("https://home.example/A", "u1"),
            ("https://home.example/a", "u2")
        ]
        for (address, user) in others {
            let entry = try server(address, user: user)
            XCTAssertEqual(ServerToken.lookup(for: entry), .forAnother, "\(address) \(user)")
            XCTAssertNil(ServerToken.get(for: entry))
        }
        XCTAssertEqual(ServerToken.get(for: try server("https://home.example/a", user: "u1")), "t")
    }

    /// Nobody is signed out by the update that brings the marks.
    func testATokenFromAnEarlierVersionCountsAsTheEntrys() throws {
        XCTAssertTrue(KeychainHelper.save("t", forKey: "accessToken.\(id)"))
        XCTAssertEqual(ServerToken.lookup(for: try server("https://home.example", user: "u1")), .found("t"))
    }

    /// plex.tv gives a Plex server new addresses: those tokens don't say.
    func testAPlexTokenFollowsItsServerToANewAddress() throws {
        XCTAssertTrue(ServerToken.save("t", for: try server("https://one.example", user: "u1", kind: .plex)))
        XCTAssertNil(KeychainHelper.lookupWithMark(forKey: "accessToken.\(id)").mark)
        XCTAssertEqual(ServerToken.lookup(for: try server("https://two.example", user: "u1", kind: .plex)), .found("t"))
    }

    func testAKeychainThatCannotAnswerIsNotAnotherOnesToken() throws {
        XCTAssertTrue(ServerToken.save("t", for: try server("https://other.example", user: "u2")))
        let mark = KeychainHelper.lookupWithMark(forKey: "accessToken.\(id)").mark
        XCTAssertNotNil(mark)
        let entry = try server("https://home.example", user: "u1")
        XCTAssertEqual(ServerToken.answer(.unavailable(errSecInteractionNotAllowed), mark: mark, for: entry), .unavailable)
        XCTAssertEqual(ServerToken.answer(.unavailable(errSecInteractionNotAllowed), mark: nil, for: entry), .unavailable)
    }

    /// Deleting takes the mark along: it can't meet the next token.
    func testADeletedTokenLeavesNoMark() throws {
        let entry = try server("https://home.example", user: "u1")
        XCTAssertTrue(ServerToken.save("t", for: try server("https://other.example", user: "u1")))
        ServerToken.delete(serverID: id)
        XCTAssertEqual(ServerToken.lookup(for: entry), .notFound)
        XCTAssertTrue(KeychainHelper.save("next", forKey: "accessToken.\(id)"))
        XCTAssertEqual(ServerToken.lookup(for: entry), .found("next"))
    }

    // MARK: - The app closes and the edited list is lost

    func testALostAddressChangeAsksForASignIn() async throws {
        try await assertLostEdit(to: "https://new.example", user: "u1")
    }

    func testALostUserChangeAsksForASignIn() async throws {
        try await assertLostEdit(to: "https://home.example", user: "u2")
    }

    /// Edits a signed-in server, puts the list from before the edit back, and
    /// starts again from what is stored.
    private func assertLostEdit(to address: String, user: String, line: UInt = #line) async throws {
        let entry = try server("https://home.example", user: "u1")
        XCTAssertTrue(ServerToken.save("old", for: entry))
        store([entry])
        let list = UserDefaults.standard.data(forKey: "servers")
        let before = SessionManager()
        await before.restoreSession()
        XCTAssertTrue(before.isAuthenticated, line: line)

        try await before.updateServer(id: id, nameOverride: nil, serverURL: url(address), username: user, password: "pw") { _, name, _ in
            ServerEditAuthentication(accessToken: "new", deviceId: "edit-id", username: name, userId: user, serverName: "Home")
        }
        XCTAssertEqual(before.token(for: try XCTUnwrap(before.activeServer)), "new", "the edited entry works", line: line)

        UserDefaults.standard.set(list, forKey: "servers")
        SashimiImagePipeline.credentialsChanged()
        let after = SessionManager()
        await after.restoreSession()
        XCTAssertFalse(after.isAuthenticated, line: line)
        XCTAssertEqual(after.reauthServer?.id, id, "it asks for a sign-in", line: line)
        XCTAssertNil(after.makeClient(for: id), "no request goes out with it", line: line)
        let image = try url("https://home.example/Items/1/Images/Primary")
        for scope in [id, nil] {
            let header = SashimiImagePipeline.request(url: image, serverID: scope).urlRequest?.value(forHTTPHeaderField: "Authorization")
            XCTAssertFalse(header?.contains("Token=") ?? false, "nor a picture's", line: line)
        }
        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.\(id)"), "new", "it isn't deleted", line: line)

        // Signing in to the entry again puts it right.
        XCTAssertTrue(after.saveCredential("again", entry), line: line)
        XCTAssertEqual(after.token(for: entry), "again", line: line)
    }

    /// An id that isn't in the list: only the token's own address gets it.
    func testATokenWithoutAnEntryOnlyGoesToItsAddress() throws {
        XCTAssertTrue(ServerToken.save("t", for: try server("https://home.example/jf", user: "u1")))
        XCTAssertEqual(ServerToken.get(unlistedID: id, for: try url("https://home.example:443/jf/Items/1/Images/Primary")), "t")
        XCTAssertNil(ServerToken.get(unlistedID: id, for: try url("https://home.example/jfx/Items/1")))
        XCTAssertNil(ServerToken.get(unlistedID: id, for: try url("https://other.example/jf/Items/1")))
    }

    // MARK: - Helpers

    private func url(_ text: String) throws -> URL { try XCTUnwrap(URL(string: text)) }

    private func server(_ address: String, user: String, kind: ServerKind = .jellyfin) throws -> ServerConfig {
        ServerConfig(id: id, name: "Home", url: try url(address), username: "me", userId: user, kind: kind)
    }

    private func store(_ servers: [ServerConfig]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(servers), forKey: "servers")
        UserDefaults.standard.set(servers.first?.id, forKey: "activeServerId")
        UserDefaults.standard.set(servers.first?.id, forKey: "defaultServerId")
    }
}

/// No request of these tests leaves the simulator.
private final class RefuseEverything: URLProtocol {
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}
