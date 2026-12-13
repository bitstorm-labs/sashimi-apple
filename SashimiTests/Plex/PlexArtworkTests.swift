import XCTest
@testable import Sashimi

/// Plex artwork goes through `/photo/:/transcode`; the token rides in a
/// request header (set by `SashimiImagePipeline`), never in the URL.
final class PlexArtworkTests: XCTestCase {
    private let suite = "PlexArtworkTests-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite) ?? .standard
    private let base = "https://plex.example:32400"
    private var savedServers: Any?
    private var keychainToClean: [String] = []

    override func setUp() {
        super.setUp()
        savedServers = UserDefaults.standard.object(forKey: "servers")
    }

    override func tearDown() {
        if let savedServers {
            UserDefaults.standard.set(savedServers, forKey: "servers")
        } else {
            UserDefaults.standard.removeObject(forKey: "servers")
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

    private func savePlexServer(id: String, token: String) throws {
        let server = ServerConfig(
            id: id, name: id, url: try XCTUnwrap(URL(string: base)), username: "owner", userId: "u",
            kind: .plex,
            plex: PlexServerInfo(machineIdentifier: "m", accountUUID: "a", isOwned: true, sourceTitle: nil,
                                 connections: [], lastGoodURI: nil)
        )
        UserDefaults.standard.set(try JSONEncoder().encode([server]), forKey: "servers")
        XCTAssertTrue(KeychainHelper.save(token, forKey: "accessToken.\(id)"))
        keychainToClean.append("accessToken.\(id)")
    }

    func testPipelineSendsPlexTokenForPlexServer() throws {
        try savePlexServer(id: "plex-art", token: "plex-tok")
        let url = try XCTUnwrap(URL(string: "\(base)/photo/:/transcode?width=1"))

        let unscoped = SashimiImagePipeline.request(url: url).urlRequest
        XCTAssertEqual(unscoped?.value(forHTTPHeaderField: "X-Plex-Token"), "plex-tok")
        XCTAssertNil(unscoped?.value(forHTTPHeaderField: "X-Emby-Token"))

        let scoped = SashimiImagePipeline.request(url: url, serverID: "plex-art").urlRequest
        XCTAssertEqual(scoped?.value(forHTTPHeaderField: "X-Plex-Token"), "plex-tok")
        XCTAssertNil(scoped?.value(forHTTPHeaderField: "X-Emby-Token"))
    }
}
