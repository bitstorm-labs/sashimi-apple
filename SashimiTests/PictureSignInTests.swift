import XCTest
@testable import Sashimi

/// Which picture requests carry the server's sign-in: the addresses the app
/// makes itself, on each kind of server, and the redirects between them.
final class PictureSignInTests: XCTestCase {
    private let keys = ["servers", "serverURL", "activeServerId", "userId"]
    private let ids = ["pic-jf", "pic-plex"]
    private let suite = "PictureSignInTests-\(UUID().uuidString)"
    private var saved: [String: Any] = [:]

    override func setUp() {
        super.setUp()
        for key in keys { saved[key] = UserDefaults.standard.object(forKey: key) }
    }

    override func tearDown() {
        for key in keys {
            if let value = saved[key] {
                UserDefaults.standard.set(value, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        for id in ids { _ = KeychainHelper.delete(forKey: "accessToken.\(id)") }
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        SashimiImagePipeline.credentialsChanged()
        super.tearDown()
    }

    private func url(_ string: String) throws -> URL { try XCTUnwrap(URL(string: string), string) }

    private func save(jellyfin: String, plex: String) throws {
        let servers = [
            ServerConfig(id: "pic-jf", name: "jf", url: try url(jellyfin), username: "u", userId: "u"),
            ServerConfig(id: "pic-plex", name: "plex", url: try url(plex), username: "u", userId: "u", kind: .plex,
                         plex: PlexServerInfo(machineIdentifier: "m", accountUUID: "a", isOwned: true, sourceTitle: nil,
                                              connections: [], lastGoodURI: nil))
        ]
        UserDefaults.standard.set(try JSONEncoder().encode(servers), forKey: "servers")
        UserDefaults.standard.set(jellyfin, forKey: "serverURL")
        XCTAssertTrue(KeychainHelper.save("jf-tok", forKey: "accessToken.pic-jf"))
        XCTAssertTrue(KeychainHelper.save("plex-tok", forKey: "accessToken.pic-plex"))
        SashimiImagePipeline.credentialsChanged()
    }

    /// The token a request for `picture` carries, with the server named and without.
    private func tokens(_ picture: URL, serverID: String) -> [String?] {
        [nil, serverID].map { scope in
            let request = SashimiImagePipeline.request(url: picture, serverID: scope).urlRequest
            return request?.value(forHTTPHeaderField: "X-Plex-Token") ?? request?.jellyfinImageToken
        }
    }

    // MARK: - The app's own addresses

    func testEveryJellyfinPictureTheAppMakesCarriesTheSignIn() async throws {
        for base in ["https://jf.example:8920", "https://jf.example:8920/", "https://jf.example/base", "https://jf.example/my%20tv/",
                     "https://home:tv@jf.example/base"] {
            try save(jellyfin: base, plex: "https://plex.example:32400")
            let server = try url(base)
            let client = JellyfinClient(serverURL: server, accessToken: "jf-tok", userId: "u", deviceId: "d")
            var pictures = ["Primary", "Backdrop", "Thumb", "Logo", "Banner", "Art", "Screenshot"].map {
                client.syncImageURL(itemId: "0f3a-9b", imageType: $0, maxWidth: 400, tag: "t1", serverURL: server)
            }
            pictures.append(client.syncImageURL(itemId: "0f3a", imageType: "Primary", maxWidth: 400, tag: nil, serverURL: server))
            pictures.append(client.personImageURL(personId: "0f3a", maxWidth: 100, tag: "t", serverURL: server))
            pictures.append(client.userImageURL(userId: "0f3a"))
            pictures.append(await client.imageURL(itemId: "0f3a"))
            pictures.append(await client.channelLogoURL(channelId: "0f3a-9b", key: "winter", mono: true))
            let sheet = await client.trickplayTileRequest(itemId: "0f3a", mediaSourceId: "0f3a", width: 320, sheetIndex: 4)
            pictures.append(sheet?.url)
            // Requests' people come with the server's own picture of them.
            pictures.append(try url(base.hasSuffix("/") ? "\(base)Users/0f3a/Images/Primary/?tag=t&quality=90"
                                        : "\(base)/Users/0f3a/Images/Primary/?tag=t&quality=90"))
            for picture in pictures {
                let picture = try XCTUnwrap(picture)
                XCTAssertEqual(tokens(picture, serverID: "pic-jf"), ["jf-tok", "jf-tok"], picture.absoluteString)
            }
        }
    }

    func testEveryPlexPictureTheAppMakesCarriesTheSignIn() async throws {
        for base in ["https://plex.example:32400", "https://plex.example:32400/", "https://plex.example/base", "https://plex.example/my%20tv/"] {
            try save(jellyfin: "https://jf.example:8920", plex: base)
            let client = PlexClient(serverID: "pic-plex", baseURL: try url(base), token: "plex-tok", accountUUID: "a",
                                    machineIdentifier: "m", defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
            var pictures = ["Primary", "Backdrop", "Thumb", "Logo"].flatMap { type in
                [nil, "1699"].map { client.syncImageURL(itemId: "7", imageType: type, maxWidth: 400, tag: $0, serverURL: nil) }
            }
            let moment = await client.trickplayTileRequest(itemId: "7", mediaSourceId: "12", width: 320, sheetIndex: 3)
            pictures.append(moment?.url)
            for picture in pictures {
                let picture = try XCTUnwrap(picture)
                XCTAssertEqual(tokens(picture, serverID: "pic-plex"), ["plex-tok", "plex-tok"], picture.absoluteString)
            }
        }
    }

    /// A picture's version can come with a size of its own; the app asks for
    /// its own size, and for the title's picture as it is now.
    func testAPlexPictureVersionIsOnlyAVersion() throws {
        let client = PlexClient(serverID: "pic-plex", baseURL: try url("https://plex.example:32400"), token: "plex-tok",
                                accountUUID: "a", machineIdentifier: "m", defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        func asked(_ tag: String?, id: String = "7") -> String? {
            client.syncImageURL(itemId: id, imageType: "Primary", maxWidth: 400, tag: tag, serverURL: nil)
                .flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "url" }?.value }
        }
        XCTAssertEqual(asked("1699"), "/library/metadata/7/thumb/1699")
        XCTAssertEqual(asked("1699?width=400&height=600"), "/library/metadata/7/thumb/1699")
        XCTAssertEqual(asked("poster.jpg"), "/library/metadata/7/thumb")
        XCTAssertNil(asked("1699", id: "7/children"))
    }

    // MARK: - Other addresses

    func testOtherAddressesOnAServerCarryNoSignIn() throws {
        try save(jellyfin: "https://media.example/base", plex: "https://plex.example:32400")
        for path in ["", "/", "/Items", "/Items/a", "/Items/a/Images", "/Items/a/Images/Other", "/Items/a/Images/Primary/x",
                     "/Items/a/Images/Primary/", "/Items//Images/Primary", "/items/a/images/primary", "/Items/a%2Fb/Images/Primary",
                     "/Items/a/%49mages/Primary", "/x/Items/a/Images/Primary", "/x/../Items/a/Images/Primary", "/Users/a/Images/Logo",
                     "/Videos/a/stream.mp4", "/Videos/a/Trickplay/320/x.jpg", "/VirtualChannels/a", "/photo/:/transcode"] {
            XCTAssertEqual(tokens(try url("https://media.example/base\(path)"), serverID: "pic-jf"), [nil, nil], path)
        }
        XCTAssertEqual(tokens(try url("https://media.example/Items/a/Images/Primary"), serverID: "pic-jf"), [nil, nil],
                       "beside the server's own path")

        let sized = "width=1&height=1&minSize=1&upscale=1"
        let poster = "%2Flibrary%2Fmetadata%2F7%2Fthumb"
        for path in ["", "/identity", "/library/metadata/7", "/library/metadata/7/thumb/1", "/photo/:/transcode",
                     "/photo/:/transcode?\(sized)", "/photo/%3A/transcode?\(sized)&url=\(poster)",
                     "/x/photo/:/transcode?\(sized)&url=\(poster)", "/photo/:/transcode?\(sized)&url=\(poster)&x=1",
                     "/photo/:/transcode?\(sized)&url=\(poster)&url=\(poster)", "/photo/:/transcode?\(sized)&url=",
                     "/photo/:/transcode?\(sized)&url=%2Flibrary%2Fmetadata%2F7",
                     "/photo/:/transcode?\(sized)&url=\(poster)%2F1%2F2", "/photo/:/transcode?\(sized)&url=\(poster)%3Fx",
                     "/photo/:/transcode?\(sized)&url=%2Flibrary%2Fmetadata%2F..%2Fthumb",
                     "/photo/:/transcode?\(sized)&url=https%3A%2F%2Fpictures.example%2Fa.jpg",
                     "/library/parts/12/file.mkv", "/library/parts/12/indexes/sd/x", "/library/parts/12/indexes/sd/1?x=1",
                     "/Items/a/Images/Primary"] {
            XCTAssertEqual(tokens(try url("https://plex.example:32400\(path)"), serverID: "pic-plex"), [nil, nil], path)
        }
    }

    /// What the loader sends for a request as a view hands it over.
    func testTheLoaderSendsTheSignInWithPicturesOnly() throws {
        try save(jellyfin: "https://jf.example", plex: "https://plex.example")
        func sent(_ address: String, method: String = "GET", own token: String? = nil) throws -> URLRequest {
            var request = URLRequest(url: try url(address))
            request.httpMethod = method
            if let token { request.setValue(token, forHTTPHeaderField: "X-Plex-Token") }
            return SashimiImagePipeline.authorized(request)
        }
        XCTAssertEqual(try sent("https://jf.example/Items/a/Images/Primary").jellyfinImageToken, "jf-tok")
        XCTAssertNil(try sent("https://jf.example/Items/a").jellyfinImageToken)
        XCTAssertNil(try sent("https://jf.example/Items/a/Images/Primary", method: "POST").jellyfinImageToken)

        let moment = "https://plex.example/library/parts/12/indexes/sd/3000"
        XCTAssertEqual(try sent(moment, own: "own").value(forHTTPHeaderField: "X-Plex-Token"), "own", "a scrub picture brings its own")
        XCTAssertNil(try sent("https://plex.example/library/parts/12", own: "own").value(forHTTPHeaderField: "X-Plex-Token"))

        // A request for a server that has none doesn't get another's.
        let scoped = try XCTUnwrap(SashimiImagePipeline.request(
            url: try url("https://jf.example/Items/a/Images/Primary"), serverID: "pic-plex").urlRequest)
        let loaded = SashimiImagePipeline.authorized(scoped)
        XCTAssertNil(loaded.jellyfinImageToken)
        XCTAssertNil(loaded.value(forHTTPHeaderField: "X-Sashimi-Scoped-Server"), "the app's own mark stays in the app")
    }

    // MARK: - Redirects

    /// The headers a picture's redirect goes on with.
    private func redirected(_ header: String, from: String, to: String) throws -> String? {
        var request = URLRequest(url: try url(from))
        request.setValue("tok", forHTTPHeaderField: header)
        let task = URLSession(configuration: .ephemeral).dataTask(with: request)
        defer { task.cancel() }
        let response = try XCTUnwrap(HTTPURLResponse(url: url(from), statusCode: 302, httpVersion: nil, headerFields: nil))
        request.url = try url(to)
        var next: URLRequest??
        SashimiImagePipeline.sessionDelegate.urlSession(
            .shared, task: task, willPerformHTTPRedirection: response, newRequest: request
        ) { next = $0 }
        let followed = try XCTUnwrap(try XCTUnwrap(next), "the redirect itself is followed")
        XCTAssertEqual(followed.url, try url(to))
        return followed.value(forHTTPHeaderField: header)
    }

    func testAPictureRedirectKeepsTheSignInFromPictureToPicture() throws {
        let poster = "http://jf.example/base/Items/a/Images/Primary"
        XCTAssertEqual(try redirected("Authorization", from: poster, to: "http://jf.example/base/Items/a/Images/Primary?tag=1"), "tok")
        XCTAssertEqual(try redirected("Authorization", from: poster, to: "https://jf.example/base/Items/b/Images/Thumb"), "tok")
        for other in ["/base/Items/a", "/base", "/Items/a/Images/Primary", "/other/Items/a/Images/Primary"] {
            XCTAssertNil(try redirected("Authorization", from: poster, to: "http://jf.example\(other)"), other)
        }

        let sized = "https://plex.example/photo/:/transcode?width=1&height=1&minSize=1&upscale=1&url="
        let thumb = "\(sized)%2Flibrary%2Fmetadata%2F7%2Fthumb"
        XCTAssertEqual(try redirected("X-Plex-Token", from: thumb, to: "\(thumb)%2F1699"), "tok")
        for other in ["https://plex.example/identity", "\(sized)%2Fidentity", "https://plex.example/library/metadata/7/thumb"] {
            XCTAssertNil(try redirected("X-Plex-Token", from: thumb, to: other), other)
        }
    }

    /// Subtitle files saved with a download go through the same session.
    func testASubtitleFileKeepsItsSignInOnItsServer() throws {
        let file = "https://plex.example/library/streams/42"
        XCTAssertEqual(try redirected("X-Plex-Token", from: file, to: "https://plex.example/library/streams/43"), "tok")
        XCTAssertNil(try redirected("X-Plex-Token", from: file, to: "https://elsewhere.example/library/streams/42"))
    }

    // MARK: - Cast

    func testPlexCastPicturesComeFromPlexTV() throws {
        let client = PlexClient(serverID: "pic-plex", baseURL: try url("https://plex.example:32400"), token: "plex-tok",
                                accountUUID: "a", machineIdentifier: "m", defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        func picture(_ tag: String) -> String? {
            client.personImageURL(personId: "1", maxWidth: 100, tag: tag, serverURL: nil)?.absoluteString
        }
        for tag in ["https://metadata-static.plex.tv/a/people/b.jpg", "https://plex.tv/a.jpg?x=1", "https://plex.tv:443/a.jpg",
                    "https://Metadata-Static.Plex.TV/a.jpg"] {
            XCTAssertEqual(picture(tag), tag)
        }
        for tag in ["http://metadata-static.plex.tv/a.jpg", "https://metadata-static.plex.tv:8443/a.jpg", "https://u@plex.tv/a.jpg",
                    "https://u:p@plex.tv/a.jpg", "https://notplex.tv/a.jpg", "https://plex.tv.example/a.jpg",
                    "https://pictures.example/a.jpg", "https://pictures.example%2F.plex.tv/a.jpg", "https://plex.example:32400/a.jpg",
                    "/library/people/1", ""] {
            XCTAssertNil(picture(tag), tag)
        }
    }
}
