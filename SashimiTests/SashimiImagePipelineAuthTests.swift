import XCTest
@testable import Sashimi

/// Artwork requests carry the server token in a header, never in the URL or
/// the cache key, and a request scoped to one saved server never borrows
/// another credential. (Header choice per server kind is in `PlexArtworkTests`.)
final class SashimiImagePipelineAuthTests: XCTestCase {
    private var savedServers: Any?
    private var savedServerURL: Any?
    private var savedLegacyToken: String?
    private var keychainToClean: [String] = []

    override func setUp() {
        super.setUp()
        savedServers = UserDefaults.standard.object(forKey: "servers")
        savedServerURL = UserDefaults.standard.object(forKey: "serverURL")
        savedLegacyToken = KeychainHelper.get(forKey: "accessToken")
    }

    override func tearDown() {
        for (key, value) in [("servers", savedServers), ("serverURL", savedServerURL)] {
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
        SashimiImagePipeline.credentialsChanged()
        super.tearDown()
    }

    private func saveJellyfin(id: String, url: String, token: String?) throws {
        let server = ServerConfig(id: id, name: id, url: try XCTUnwrap(URL(string: url)), username: "u", userId: "u")
        UserDefaults.standard.set(try JSONEncoder().encode([server]), forKey: "servers")
        if let token {
            XCTAssertTrue(KeychainHelper.save(token, forKey: "accessToken.\(id)"))
            keychainToClean.append("accessToken.\(id)")
        }
        // Requests read a cached snapshot of the saved servers and tokens.
        SashimiImagePipeline.credentialsChanged()
    }

    func testTheTokenIsInTheHeaderAndNotInTheURLOrCacheKey() throws {
        try saveJellyfin(id: "img-auth", url: "https://img.example:8920", token: "secret-token")
        let url = try XCTUnwrap(URL(string: "https://img.example:8920/Items/a/Images/Primary?tag=t1"))

        for request in [SashimiImagePipeline.request(url: url), SashimiImagePipeline.request(url: url, serverID: "img-auth")] {
            // Jellyfin's token travels in the Authorization header (the legacy
            // X-Emby-Token is answered with 401 on Jellyfin 12).
            let header = try XCTUnwrap(request.urlRequest?.value(forHTTPHeaderField: "Authorization"))
            XCTAssertTrue(header.contains("Token=\"secret-token\""))
            XCTAssertNil(request.urlRequest?.value(forHTTPHeaderField: "X-Emby-Token"))
            XCTAssertEqual(request.url, url, "the URL is untouched, so the cache key is the artwork's own")
            XCTAssertFalse(request.urlRequest?.url?.absoluteString.contains("secret-token") ?? true)
            XCTAssertFalse((request.imageId ?? "").contains("secret-token"))
        }
    }

    /// A scoped request whose server credential is gone must not fall back to
    /// the global token, even when the URL is the legacy server's own origin.
    func testAScopedRequestWithoutItsCredentialFailsClosed() throws {
        try saveJellyfin(id: "img-missing", url: "https://img.example:8920", token: nil)
        UserDefaults.standard.set("https://img.example:8920", forKey: "serverURL")
        XCTAssertTrue(KeychainHelper.save("legacy-token", forKey: "accessToken"))
        SashimiImagePipeline.credentialsChanged()
        let url = try XCTUnwrap(URL(string: "https://img.example:8920/Items/a/Images/Primary"))

        let scoped = SashimiImagePipeline.request(url: url, serverID: "img-missing").urlRequest
        XCTAssertNil(scoped?.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(scoped?.value(forHTTPHeaderField: "X-Plex-Token"))
        XCTAssertEqual(scoped?.value(forHTTPHeaderField: "X-Sashimi-Scoped-Server"), "true",
                       "the loader must not add the global token either")
    }

    func testAScopedTokenNeverTravelsToAnotherHost() throws {
        try saveJellyfin(id: "img-origin", url: "https://img.example:8920", token: "secret-token")
        let other = try XCTUnwrap(URL(string: "https://cdn.elsewhere.example/poster.jpg"))
        let request = SashimiImagePipeline.request(url: other, serverID: "img-origin").urlRequest
        XCTAssertNil(request?.value(forHTTPHeaderField: "Authorization"))
    }
}
