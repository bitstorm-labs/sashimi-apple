import XCTest
@testable import Sashimi

/// Plex artwork goes through `/photo/:/transcode`; the token rides in a
/// request header (set by `SashimiImagePipeline`), never in the URL.
@MainActor
final class PlexArtworkTests: XCTestCase {
    private let suite = "PlexArtworkTests-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite) ?? .standard
    private let base = "https://plex.example:32400"
    /// A poster, as `syncImageURL` asks a server for it.
    private let poster = "/photo/:/transcode?width=1&height=1&minSize=1&upscale=1&url=%2Flibrary%2Fmetadata%2F7%2Fthumb"
    private var savedServers: Any?
    private var savedServerURL: Any?
    private var savedActiveID: Any?
    private var savedUserID: Any?
    private var savedLegacyToken: String?
    private var keychainToClean: [String] = []

    override func setUp() {
        super.setUp()
        savedServers = UserDefaults.standard.object(forKey: "servers")
        savedServerURL = UserDefaults.standard.object(forKey: "serverURL")
        savedActiveID = UserDefaults.standard.object(forKey: "activeServerId")
        savedUserID = UserDefaults.standard.object(forKey: "userId")
        savedLegacyToken = KeychainHelper.get(forKey: "accessToken")
    }

    override func tearDown() {
        if let savedServers {
            UserDefaults.standard.set(savedServers, forKey: "servers")
        } else {
            UserDefaults.standard.removeObject(forKey: "servers")
        }
        for (key, value) in [("serverURL", savedServerURL), ("activeServerId", savedActiveID), ("userId", savedUserID)] {
            if let value {
                UserDefaults.standard.set(value, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        if let savedLegacyToken {
            _ = KeychainHelper.save(savedLegacyToken, forKey: "accessToken")
        } else {
            _ = KeychainHelper.delete(forKey: "accessToken")
        }
        for key in keychainToClean { _ = KeychainHelper.delete(forKey: key) }
        keychainToClean = []
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func makeClient() throws -> PlexClient {
        PlexClient(
            serverID: "server-1", baseURL: try XCTUnwrap(URL(string: base)), token: "server-token",
            accountUUID: "account-uuid", machineIdentifier: "machine-1", defaults: defaults
        )
    }

    private func query(_ url: URL?) throws -> [String: String] {
        let url = try XCTUnwrap(url)
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    func testPosterURLUsesPhotoTranscodeWithTag() throws {
        let url = try XCTUnwrap(try makeClient().syncImageURL(
            itemId: "7", imageType: "Primary", maxWidth: 400, tag: "1699", serverURL: nil))
        XCTAssertEqual(url.host, "plex.example")
        XCTAssertEqual(url.path, "/photo/:/transcode")
        let params = try query(url)
        XCTAssertEqual(params["width"], "400")
        XCTAssertEqual(params["height"], "600")
        XCTAssertEqual(params["minSize"], "1")
        XCTAssertEqual(params["upscale"], "1")
        XCTAssertEqual(params["url"], "/library/metadata/7/thumb/1699")
    }

    func testUntaggedURLOmitsTagSegment() throws {
        let url = try makeClient().syncImageURL(itemId: "7", imageType: "Primary", maxWidth: 200, tag: nil, serverURL: nil)
        XCTAssertEqual(try query(url)["url"], "/library/metadata/7/thumb")
    }

    func testBackdropUsesArtWithSixteenNine() throws {
        let client = try makeClient()
        for type in ["Backdrop", "Thumb"] {
            let params = try query(client.syncImageURL(itemId: "7", imageType: type, maxWidth: 1920, tag: "5", serverURL: nil))
            XCTAssertEqual(params["height"], "1080")
            XCTAssertEqual(params["url"], "/library/metadata/7/art/5")
        }
    }

    func testLogoUsesClearLogoWithHalfHeight() throws {
        let params = try query(makeClient().syncImageURL(itemId: "7", imageType: "Logo", maxWidth: 600, tag: "9", serverURL: nil))
        XCTAssertEqual(params["height"], "300")
        XCTAssertEqual(params["url"], "/library/metadata/7/clearLogo/9")
    }

    func testUnknownImageTypeReturnsNil() throws {
        XCTAssertNil(try makeClient().syncImageURL(itemId: "7", imageType: "Banner", maxWidth: 400, tag: nil, serverURL: nil))
    }

    func testServerURLOverrideWinsAndRepointIsFollowed() async throws {
        let client = try makeClient()
        let other = try XCTUnwrap(URL(string: "https://other.example:32400"))
        XCTAssertEqual(client.syncImageURL(itemId: "7", imageType: "Primary", maxWidth: 100, tag: nil, serverURL: other)?.host,
                       "other.example")
        await client.repoint(baseURL: other)
        XCTAssertEqual(client.syncImageURL(itemId: "7", imageType: "Primary", maxWidth: 100, tag: nil, serverURL: nil)?.host,
                       "other.example")
    }

    func testPersonThumbAbsoluteURLReturnedAsIs() throws {
        let client = try makeClient()
        let thumb = "https://metadata-static.plex.tv/people/abc.jpg"
        XCTAssertEqual(client.personImageURL(personId: "Some Actor", maxWidth: 150, tag: thumb, serverURL: nil)?.absoluteString, thumb)
        XCTAssertNil(client.personImageURL(personId: "Some Actor", maxWidth: 150, tag: nil, serverURL: nil))
        XCTAssertNil(client.personImageURL(personId: "Some Actor", maxWidth: 150, tag: "not-a-url", serverURL: nil))
    }

    func testImageURLHasNoToken() throws {
        let url = try XCTUnwrap(try makeClient().syncImageURL(
            itemId: "7", imageType: "Primary", maxWidth: 400, tag: "1", serverURL: nil))
        XCTAssertFalse(url.absoluteString.contains("X-Plex-Token"))
        XCTAssertFalse(url.absoluteString.contains("server-token"))
    }

    // MARK: - Pipeline credentials

    private func plexServer(
        id: String, url: String? = nil, connections: [PlexConnectionInfo] = [], lastGood: URL? = nil
    ) throws -> ServerConfig {
        ServerConfig(
            id: id, name: id, url: try XCTUnwrap(URL(string: url ?? base)), username: "owner", userId: "u",
            kind: .plex,
            plex: PlexServerInfo(machineIdentifier: "m-\(id)", accountUUID: "a", isOwned: true, sourceTitle: nil,
                                 connections: connections, lastGoodURI: lastGood)
        )
    }

    private func save(_ servers: [ServerConfig], tokens: [String: String]) throws {
        UserDefaults.standard.set(try JSONEncoder().encode(servers), forKey: "servers")
        for (id, token) in tokens {
            XCTAssertTrue(KeychainHelper.save(token, forKey: "accessToken.\(id)"))
            keychainToClean.append("accessToken.\(id)")
        }
    }

    private func savePlexServer(id: String, token: String) throws {
        try save([plexServer(id: id)], tokens: [id: token])
    }

    private func headers(_ urlString: String) throws -> (plex: String?, emby: String?) {
        let request = SashimiImagePipeline.request(url: try XCTUnwrap(URL(string: urlString))).urlRequest
        return (request?.value(forHTTPHeaderField: "X-Plex-Token"), request?.jellyfinImageToken)
    }

    /// The legacy `serverURL` / `userId` mirror describing a saved Jellyfin
    /// server at `url` with `token`, the way activating it writes them.
    private func setLegacy(url: String, token: String) throws {
        let mirrored = ServerConfig(id: "jf-mirrored", name: "jf", url: try XCTUnwrap(URL(string: url)),
                                    username: "u", userId: "mirrored-user")
        try save([mirrored], tokens: [mirrored.id: token])
        UserDefaults.standard.set(url, forKey: "serverURL")
        UserDefaults.standard.set(mirrored.userId, forKey: "userId")
    }

    func testPipelineSendsPlexTokenForPlexServer() throws {
        try savePlexServer(id: "plex-art", token: "plex-tok")
        let url = try XCTUnwrap(URL(string: "\(base)\(poster)"))

        let unscoped = SashimiImagePipeline.request(url: url).urlRequest
        XCTAssertEqual(unscoped?.value(forHTTPHeaderField: "X-Plex-Token"), "plex-tok")
        XCTAssertNil(unscoped?.jellyfinImageToken)

        let scoped = SashimiImagePipeline.request(url: url, serverID: "plex-art").urlRequest
        XCTAssertEqual(scoped?.value(forHTTPHeaderField: "X-Plex-Token"), "plex-tok")
        XCTAssertNil(scoped?.jellyfinImageToken)
    }

    // MARK: - Credential selection

    func testUnmatchedPlexTVURLGetsNoCredentialEvenWithLegacyToken() throws {
        try setLegacy(url: "https://jf.example:8920", token: "legacy-tok")
        let result = try headers("https://metadata-static.plex.tv/people/abc.jpg")
        XCTAssertNil(result.emby)
        XCTAssertNil(result.plex)
    }

    func testLegacyTokenOnlyForLegacyServerOrigin() throws {
        try setLegacy(url: "https://jf.example:8920/base", token: "legacy-tok")
        XCTAssertEqual(try headers("https://jf.example:8920/base/Items/a/Images/Primary").emby, "legacy-tok")
        XCTAssertNil(try headers("https://elsewhere.example/base/Items/a/Images/Primary").emby)
        XCTAssertNil(try headers("https://abc.1-2-3-4.plex.direct:32400/Items/a/Images/Primary").emby)
        XCTAssertNil(try headers("https://jf.example:9999/base/Items/a/Images/Primary").emby, "different port is a different origin")
        XCTAssertNil(try headers("https://jf.example:8920/elsewhere/Items/a/Images/Primary").emby, "outside the server's own path")
    }

    /// An intent on the default server writes the mirror for it while the
    /// app's last active server stays saved as active: the mirror's origin
    /// gets the mirrored server's token, never the active one's.
    func testTheMirrorsOriginGetsTheMirroredServersTokenNotTheActiveOnes() throws {
        let mirrored = ServerConfig(id: "jf-default", name: "jf", url: try XCTUnwrap(URL(string: "https://jf.example:8920/base")),
                                    username: "u", userId: "default-user")
        let active = ServerConfig(id: "jf-last", name: "jf", url: try XCTUnwrap(URL(string: "https://other.example")),
                                  username: "u", userId: "last-user")
        try save([mirrored, active], tokens: [mirrored.id: "default-tok", active.id: "last-tok"])
        UserDefaults.standard.set(active.id, forKey: "activeServerId")
        UserDefaults.standard.set("https://jf.example:8920/base", forKey: "serverURL")
        UserDefaults.standard.set(mirrored.userId, forKey: "userId")

        XCTAssertEqual(try headers("https://jf.example:8920/base/Items/a/Images/Primary").emby, "default-tok")
    }

    func testJellyfinSavedServerStillGetsEmbyToken() throws {
        let server = ServerConfig(id: "jf-art", name: "jf", url: try XCTUnwrap(URL(string: "https://jf.example:8920")),
                                  username: "u", userId: "u")
        try save([server], tokens: ["jf-art": "jf-tok"])
        let result = try headers("https://jf.example:8920/Items/a/Images/Primary")
        XCTAssertEqual(result.emby, "jf-tok")
        XCTAssertNil(result.plex)
    }

    func testRepointedPlexServerKeepsItsTokenOnTheNewAddress() async throws {
        try savePlexServer(id: "plex-repoint", token: "plex-tok")
        let client = PlexClient(
            serverID: "plex-repoint", baseURL: try XCTUnwrap(URL(string: base)), token: "t",
            accountUUID: "a", machineIdentifier: "m", defaults: defaults)
        let relay = "https://relay.example:8443"
        XCTAssertNil(try headers("\(relay)\(poster)").plex, "not yet known")
        await client.repoint(baseURL: try XCTUnwrap(URL(string: relay)))
        XCTAssertEqual(try headers("\(relay)\(poster)").plex, "plex-tok")
        XCTAssertNil(try headers("\(relay)\(poster)").emby)
    }

    func testPlexDirectAndRelayConnectionURIsMatch() throws {
        let direct = try XCTUnwrap(URL(string: "https://192-0-2-5.abc.plex.direct:32400"))
        let relay = try XCTUnwrap(URL(string: "https://192-0-2-9.abc.plex.direct:8443"))
        let server = try plexServer(id: "plex-multi", connections: [
            PlexConnectionInfo(uri: direct, isLocal: false, isRelay: false),
            PlexConnectionInfo(uri: relay, isLocal: false, isRelay: true)
        ])
        try save([server], tokens: ["plex-multi": "multi-tok"])
        XCTAssertEqual(try headers("\(direct.absoluteString)\(poster)").plex, "multi-tok")
        XCTAssertEqual(try headers("\(relay.absoluteString)\(poster)").plex, "multi-tok")
    }

    func testTwoServersOneOriginSendNoCredential() throws {
        let one = try plexServer(id: "plex-a")
        let two = try plexServer(id: "plex-b")
        try save([one, two], tokens: ["plex-a": "tok-a", "plex-b": "tok-b"])
        let result = try headers("\(base)\(poster)")
        XCTAssertNil(result.plex)
        XCTAssertNil(result.emby)
        // An explicit server scope still picks its own credential.
        let scoped = SashimiImagePipeline.request(
            url: try XCTUnwrap(URL(string: "\(base)\(poster)")), serverID: "plex-b").urlRequest
        XCTAssertEqual(scoped?.value(forHTTPHeaderField: "X-Plex-Token"), "tok-b")
    }

    func testMatchRanksByTheAddressThatMatchedNotServerURL() throws {
        // `deep` lists a long path as its url but matches the request through a
        // root connection URI; `shallow` has the more specific matching path.
        let rootConn = PlexConnectionInfo(uri: try XCTUnwrap(URL(string: base)), isLocal: true, isRelay: false)
        let deep = try plexServer(id: "plex-deep", url: "https://deep.example/a/b/c/d", connections: [rootConn])
        let shallow = try plexServer(id: "plex-shallow", url: "\(base)/x")
        try save([deep, shallow], tokens: ["plex-deep": "deep-tok", "plex-shallow": "shallow-tok"])
        XCTAssertEqual(try headers("\(base)/x\(poster)").plex, "shallow-tok")
    }

    func testLegacyServerURLOnPlexHostNeverGetsLegacyCredential() throws {
        let jellyfin = ServerConfig(id: "jf-elsewhere", name: "jf", url: try XCTUnwrap(URL(string: "https://jf.example")),
                                    username: "u", userId: "u")
        try save([jellyfin], tokens: [jellyfin.id: "legacy-tok"])
        UserDefaults.standard.set(jellyfin.id, forKey: "activeServerId")
        UserDefaults.standard.set("https://abc.192-0-2-5.plex.direct:32400", forKey: "serverURL")
        let result = try headers("https://abc.192-0-2-5.plex.direct:32400/Items/a/Images/Primary")
        XCTAssertNil(result.emby)
        XCTAssertNil(result.plex)
    }

    func testSameJellyfinServerSavedForTwoUsersStillGetsActiveUsersToken() throws {
        let url = try XCTUnwrap(URL(string: "https://jf.example:8920"))
        let alice = ServerConfig(id: "jf-alice", name: "jf", url: url, username: "alice", userId: "ua")
        let bob = ServerConfig(id: "jf-bob", name: "jf", url: url, username: "bob", userId: "ub")
        try save([alice, bob], tokens: ["jf-alice": "alice-tok", "jf-bob": "bob-tok"])
        UserDefaults.standard.set("jf-bob", forKey: "activeServerId")
        let active = try headers("https://jf.example:8920/Items/a/Images/Primary")
        XCTAssertEqual(active.emby, "bob-tok")
        XCTAssertNil(active.plex)
        UserDefaults.standard.removeObject(forKey: "activeServerId")
        XCTAssertEqual(try headers("https://jf.example:8920/Items/a/Images/Primary").emby, "alice-tok",
                       "no active server: the first saved, as before")
    }

    /// Behind one address, a picture's own path says whose it is.
    func testJellyfinAndPlexOnOneOriginEachGetTheirOwn() throws {
        let jf = ServerConfig(id: "jf-mix", name: "jf", url: try XCTUnwrap(URL(string: base)), username: "u", userId: "u")
        try save([jf, try plexServer(id: "plex-mix")], tokens: ["jf-mix": "j", "plex-mix": "p"])
        let other = try headers("\(base)/x")
        XCTAssertNil(other.emby)
        XCTAssertNil(other.plex)
        let plex = try headers("\(base)\(poster)")
        XCTAssertNil(plex.emby)
        XCTAssertEqual(plex.plex, "p")
        let jellyfin = try headers("\(base)/Items/a/Images/Primary")
        XCTAssertEqual(jellyfin.emby, "j")
        XCTAssertNil(jellyfin.plex)
    }
}

// Split for type_body_length; same class, same helpers.
extension PlexArtworkTests {
    // MARK: - Scoped requests attach a credential only on the server's own origin

    private func scopedHeaders(_ urlString: String, serverID: String) throws -> (plex: String?, emby: String?) {
        let request = SashimiImagePipeline.request(
            url: try XCTUnwrap(URL(string: urlString)), serverID: serverID).urlRequest
        return (request?.value(forHTTPHeaderField: "X-Plex-Token"), request?.jellyfinImageToken)
    }

    func testScopedPlexPersonThumbOnPlexCDNGetsNoToken() throws {
        try savePlexServer(id: "plex-cast", token: "plex-tok")
        let result = try scopedHeaders("https://metadata-static.plex.tv/people/abc.jpg", serverID: "plex-cast")
        XCTAssertNil(result.plex, "the server token must never reach plex.tv's CDN")
        XCTAssertNil(result.emby)
    }

    func testScopedPlexRequestOnItsOwnAddressGetsPlexToken() throws {
        let direct = try XCTUnwrap(URL(string: "https://192-0-2-5.abc.plex.direct:32400"))
        let server = try plexServer(id: "plex-own", connections: [
            PlexConnectionInfo(uri: direct, isLocal: true, isRelay: false)
        ])
        try save([server], tokens: ["plex-own": "own-tok"])
        XCTAssertEqual(try scopedHeaders("\(base)\(poster)", serverID: "plex-own").plex, "own-tok")
        XCTAssertEqual(try scopedHeaders("\(direct.absoluteString)\(poster)", serverID: "plex-own").plex,
                       "own-tok")
        XCTAssertNil(try scopedHeaders("https://elsewhere.example\(poster)", serverID: "plex-own").plex)
    }

    func testScopedPlexRequestOnRepointedLiveAddressGetsPlexToken() async throws {
        try savePlexServer(id: "plex-live", token: "live-tok")
        let client = PlexClient(
            serverID: "plex-live", baseURL: try XCTUnwrap(URL(string: base)), token: "t",
            accountUUID: "a", machineIdentifier: "m", defaults: defaults)
        let relay = "https://relay.example:8443"
        XCTAssertNil(try scopedHeaders("\(relay)\(poster)", serverID: "plex-live").plex)
        await client.repoint(baseURL: try XCTUnwrap(URL(string: relay)))
        XCTAssertEqual(try scopedHeaders("\(relay)\(poster)", serverID: "plex-live").plex, "live-tok")
    }

    func testScopedJellyfinRequestOnItsOwnServerStillGetsEmbyToken() throws {
        let server = ServerConfig(id: "jf-scoped", name: "jf", url: try XCTUnwrap(URL(string: "https://jf.example:8920/base")),
                                  username: "u", userId: "u")
        try save([server], tokens: ["jf-scoped": "jf-tok"])
        let result = try scopedHeaders("https://jf.example:8920/base/Items/a/Images/Primary", serverID: "jf-scoped")
        XCTAssertEqual(result.emby, "jf-tok")
        XCTAssertNil(result.plex)
    }

    func testPlainHTTPConnectionOfAnHTTPSServerGetsNoToken() throws {
        let https = try XCTUnwrap(URL(string: "https://192-0-2-5.abc.plex.direct:32400"))
        let http = try XCTUnwrap(URL(string: "http://192.0.2.5:32400"))
        let server = try plexServer(id: "plex-http", url: https.absoluteString, connections: [
            PlexConnectionInfo(uri: http, isLocal: true, isRelay: false),
            PlexConnectionInfo(uri: https, isLocal: true, isRelay: false)
        ])
        try save([server], tokens: ["plex-http": "http-tok"])
        XCTAssertNil(try headers("\(http.absoluteString)\(poster)").plex)
        XCTAssertNil(try scopedHeaders("\(http.absoluteString)\(poster)", serverID: "plex-http").plex)
        XCTAssertEqual(try headers("\(https.absoluteString)\(poster)").plex, "http-tok")
    }

    /// A legacy single-server install (or one mid-migration) has a scoped
    /// token but no saved server entry: the token goes as before.
    func testScopedRequestForAServerMissingFromTheSavedListKeepsTodaysEmbyToken() throws {
        try save([], tokens: ["legacy-server": "legacy-tok"])
        let result = try scopedHeaders("https://jf.example:8920/Items/a/Images/Primary", serverID: "legacy-server")
        XCTAssertEqual(result.emby, "legacy-tok")
        XCTAssertNil(result.plex)
        XCTAssertNil(try scopedHeaders("https://jf.example:8920/Items/a/Images/Primary", serverID: "unknown-no-token").emby)
    }

    /// A saved list that won't decode (one entry from a newer build) can't say
    /// the id is Jellyfin: no legacy fallback, so a Plex token never goes out
    /// as a Jellyfin credential, and never to plex.tv's CDN.
    func testScopedRequestWithAnUndecodableServerListSendsNothing() throws {
        UserDefaults.standard.set(Data("[{\"id\":\"plex-x\",\"kind\":\"futurekind\"}]".utf8), forKey: "servers")
        XCTAssertTrue(KeychainHelper.save("plex-tok", forKey: "accessToken.plex-x"))
        keychainToClean.append("accessToken.plex-x")
        let cdn = try scopedHeaders("https://metadata-static.plex.tv/people/abc.jpg", serverID: "plex-x")
        XCTAssertNil(cdn.emby)
        XCTAssertNil(cdn.plex)
        XCTAssertNil(try scopedHeaders("https://jf.example:8920/Items/a/Images/Primary", serverID: "plex-x").emby)
    }

    /// The legacy fallback never sends a token to a Plex host.
    func testLegacyScopedFallbackRefusesPlexHosts() throws {
        try save([], tokens: ["legacy-server": "legacy-tok"])
        XCTAssertNil(try scopedHeaders("https://metadata-static.plex.tv/people/abc.jpg", serverID: "legacy-server").emby)
        XCTAssertNil(try scopedHeaders("https://plex.tv/Items/a/Images/Primary", serverID: "legacy-server").emby)
        XCTAssertNil(try scopedHeaders("https://192-0-2-5.abc.plex.direct:32400/Items/a/Images/Primary", serverID: "legacy-server").emby)
    }

    /// No `servers` key at all (a legacy single-server install) keeps the
    /// scoped token as before.
    func testScopedRequestWithNoServerListKeepsTodaysEmbyToken() throws {
        UserDefaults.standard.removeObject(forKey: "servers")
        XCTAssertTrue(KeychainHelper.save("legacy-tok", forKey: "accessToken.legacy-only"))
        keychainToClean.append("accessToken.legacy-only")
        XCTAssertEqual(try scopedHeaders("https://jf.example:8920/Items/a/Images/Primary", serverID: "legacy-only").emby,
                       "legacy-tok")
    }
}
