import Nuke
import XCTest
@testable import Sashimi

/// Which picture requests carry the server's sign-in: the addresses the app
/// makes itself, on each kind of server, and the redirects between them.
@MainActor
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
        var wrong: [String] = []
        for base in ["https://jf.example:8920", "https://jf.example:8920/", "https://jf.example/base", "https://jf.example/my%20tv/",
                     "https://home:tv@jf.example/base"] {
            try save(jellyfin: base, plex: "https://plex.example:32400")
            let server = try url(base)
            let client = JellyfinClient(serverURL: server, accessToken: "jf-tok", userId: "u", deviceId: "d")
            var pictures = ["Primary", "Backdrop", "Thumb", "Logo", "Banner", "Art", "Screenshot", "Backdrop/1"].map {
                client.syncImageURL(itemId: "0f3a-9b", imageType: $0, maxWidth: 400, tag: "t1", serverURL: server)
            }
            pictures.append(client.syncImageURL(itemId: "0f3a", imageType: "Primary", maxWidth: 400, tag: nil, serverURL: server))
            pictures.append(client.personImageURL(personId: "0f3a", maxWidth: 100, tag: "t", serverURL: server))
            pictures.append(client.userImageURL(userId: "0f3a"))
            pictures.append(await client.imageURL(itemId: "0f3a"))
            pictures.append(await client.channelLogoURL(channelId: "0f3a-9b", key: "winter", mono: true))
            let sheet = await client.trickplayTileRequest(itemId: "0f3a", mediaSourceId: "0f3a", width: 320, sheetIndex: 4)
            pictures.append(sheet?.url)
            pictures.append(await client.channelLogoURL(key: "solstice-winter"))
            pictures.append(await client.channelLogoURL(key: "nebula", mono: true))
            for picture in pictures {
                let picture = try XCTUnwrap(picture)
                let sent = tokens(picture, serverID: "pic-jf")
                if sent != ["jf-tok", "jf-tok"] { wrong.append("\(picture.absoluteString): \(sent)") }
            }
        }
        XCTAssertEqual(wrong, [])
    }

    func testEveryPlexPictureTheAppMakesCarriesTheSignIn() async throws {
        var wrong: [String] = []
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
                let sent = tokens(picture, serverID: "pic-plex")
                if sent != ["plex-tok", "plex-tok"] { wrong.append("\(picture.absoluteString): \(sent)") }
            }
        }
        XCTAssertEqual(wrong, [])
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
                     "/Items/a/Images/Backdrop/1/x", "/Items/a/Images/Other/1", "/x/Items/a/Images/Backdrop/1",
                     "/Items/a/Images/Primary/", "/Items//Images/Primary", "/items/a/images/primary", "/Items/a%2Fb/Images/Primary",
                     "/Items/a/%49mages/Primary", "/x/Items/a/Images/Primary", "/x/../Items/a/Images/Primary", "/Users/a/Images/Logo",
                     "/Videos/a/stream.mp4", "/Videos/a/Trickplay/320/x.jpg", "/VirtualChannels/a", "/VirtualChannels/Logos", "/VirtualChannels/Logos/",
                     "/VirtualChannels/Logos/a%2Fb", "/VirtualChannels/Logos/a/b", "/VirtualChannels/Manage/a", "/photo/:/transcode"] {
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

    /// A Plex server takes its cast pictures from plex.tv or from elsewhere on
    /// the web. An address at home or on a saved server isn't one of those.
    func testPlexCastPicturesComeFromTheWeb() throws {
        try save(jellyfin: "https://media.example/base", plex: "https://plex.example:32400")
        let client = try plexClient()
        func picture(_ tag: String) -> String? {
            client.personImageURL(personId: "1", maxWidth: 100, tag: tag, serverURL: nil)?.absoluteString
        }
        for tag in ["https://metadata-static.plex.tv/a/people/b.jpg", "https://image.tmdb.org/t/p/original/a.jpg",
                    "https://pictures.example:8443/a.jpg?x=1", "https://203.0.113.7/a.jpg", "https://172.32.0.1/a.jpg",
                    "https://[2001:db8::1]/a.jpg", "https://[64:ff9b::203.0.113.7]/a.jpg", "https://[2002:cb00:7107::1]/a.jpg"] {
            XCTAssertEqual(picture(tag), tag)
        }
        let name = "https://b\u{FC}cher2.example/a.jpg"
        XCTAssertEqual(picture(name), try url(name).absoluteString, "a name with an umlaut is a name like any other")
        for tag in ["http://image.tmdb.org/a.jpg", "https://u@pictures.example/a.jpg", "https://u:p@pictures.example/a.jpg",
                    "https://media.example/a.jpg", "https://MEDIA.example.:9443/a.jpg", "https://plex.example:32400/a.jpg",
                    "https://pictures.example/Items/a/Images/Primary", "https://pictures.example%2F.plex.tv/a.jpg",
                    "https://localhost/a.jpg", "https://localhost./a.jpg", "https://nas/a.jpg", "https://nas.local/a.jpg",
                    "https://nas.lan/a.jpg", "https://127.0.0.1/a.jpg", "https://127.1/a.jpg", "https://2130706433/a.jpg",
                    "https://0x7f000001/a.jpg", "https://0.0.0.0/a.jpg", "https://10.0.0.5/a.jpg", "https://172.16.0.5/a.jpg",
                    "https://192.168.1.5/a.jpg", "https://192.168.1.5./a.jpg", "https://169.254.1.5/a.jpg", "https://[::1]/a.jpg",
                    "https://[::]/a.jpg", "https://[::ffff:192.168.1.5]/a.jpg", "https://[fe80::1]/a.jpg", "https://[fd00::1]/a.jpg",
                    "https://192-168-1-5.0f3a.plex.direct:32400/a.jpg", "https://[fec0::1]/a.jpg",
                    "https://[64:ff9b::192.168.1.5]/a.jpg", "https://[64:ff9b:1::1]/a.jpg", "https://[2002:c0a8:105::1]/a.jpg",
                    "https://[::ffff:0:192.168.1.5]/a.jpg", "https://b%2Fc.example/a.jpg", "/library/people/1", ""] {
            XCTAssertNil(picture(tag), tag)
        }
    }

    /// A saved server's number is the same one however it is written.
    func testASavedServersNumberIsComparedByValue() throws {
        try save(jellyfin: "https://203.0.113.7:8920", plex: "https://[2001:db8::1]:32400")
        for address in ["https://203.0.113.7/a.jpg", "https://3405803783/a.jpg", "https://0xcb007107/a.jpg", "https://203.0.113.7./a.jpg",
                        "https://[::ffff:203.0.113.7]/a.jpg", "https://[2001:db8::1]/a.jpg", "https://[2001:0DB8:0:0:0:0:0:1]/a.jpg"] {
            XCTAssertTrue(SashimiImagePipeline.isOnSavedServer(try url(address)), address)
        }
        for address in ["https://203.0.113.8/a.jpg", "https://[2001:db8::2]/a.jpg", "https://image.tmdb.org/a.jpg"] {
            XCTAssertFalse(SashimiImagePipeline.isOnSavedServer(try url(address)), address)
        }
    }

    func testPlexCastPicturesGoWithoutTheSignInAndJellyfinOnesWithIt() async throws {
        try save(jellyfin: "https://jf.example", plex: "https://plex.example")
        let onPlex = PersonInfo(id: "1", name: "A", role: nil, type: "Actor", primaryImageTag: "https://image.tmdb.org/a.jpg")
        var wrong: [String] = []
        for serverID in [nil, "pic-plex"] {
            let request = try XCTUnwrap(try plexClient().personImageRequest(onPlex, maxWidth: 100, serverURL: nil, serverID: serverID))
            if try !WebPicture.isMarked(XCTUnwrap(request.urlRequest)) {
                wrong.append("Plex \(serverID ?? "-"): redirects may leave the web")
            }
            let sent = try await PictureStub.sent(request)
            if sent.url?.host != "image.tmdb.org" { wrong.append("Plex \(serverID ?? "-"): sent to \(sent.url?.host ?? "-")") }
            wrong += signInHeaders(sent).map { "Plex \(serverID ?? "-"): sent \($0)" }
        }

        let client = JellyfinClient(serverURL: try url("https://jf.example"), accessToken: "jf-tok", userId: "u", deviceId: "d")
        let onJellyfin = PersonInfo(id: "0f3a", name: "A", role: nil, type: "Actor", primaryImageTag: "t")
        for serverID in [nil, "pic-jf"] {
            let request = try XCTUnwrap(client.personImageRequest(onJellyfin, maxWidth: 100, serverURL: nil, serverID: serverID))
            if try WebPicture.isMarked(XCTUnwrap(request.urlRequest)) {
                wrong.append("Jellyfin \(serverID ?? "-"): marked as a web picture")
            }
            let sent = try await PictureStub.sent(request)
            if sent.jellyfinImageToken != "jf-tok" { wrong.append("Jellyfin \(serverID ?? "-"): no sign-in") }
        }
        XCTAssertEqual(wrong, [])
        let noPicture = PersonInfo(id: "0f3a", name: "A", role: nil, type: "Actor", primaryImageTag: nil)
        XCTAssertNil(client.personImageRequest(noPicture, maxWidth: 100, serverURL: nil, serverID: nil))
    }

    /// Every redirect of a cast picture leads to another picture on the web,
    /// or there is no picture.
    func testACastPictureIsRedirectedOnTheWebOnly() async throws {
        try save(jellyfin: "https://jf.example", plex: "https://plex.example:32400")
        let first = "https://pictures.example/a.jpg", second = "https://cdn.example/a.jpg"
        let person = PersonInfo(id: "1", name: "A", role: nil, type: "Actor", primaryImageTag: first)
        let picture = try XCTUnwrap(try plexClient().personImageRequest(person, maxWidth: 100, serverURL: nil, serverID: "pic-plex"))

        let sent = try await PictureStub.sent(picture, redirects: [first: second, second: "https://image.tmdb.org/a.jpg"])
        XCTAssertEqual(sent.url?.absoluteString, "https://image.tmdb.org/a.jpg")
        assertNoSignIn(sent)

        var wrong: [String] = []
        for end in ["http://image.tmdb.org/a.jpg", "https://jf.example/a.jpg", "https://plex.example:32400/identity",
                    "https://192.168.1.5/a.jpg", "https://127.0.0.1/a.jpg", "https://nas.local/a.jpg"] {
            for redirects in [[first: end], [first: second, second: end]] {
                do {
                    _ = try await PictureStub.sent(picture, redirects: redirects)
                    wrong.append("a picture from \(end)")
                } catch {
                    if PictureStub.last?.url?.absoluteString != (redirects.count == 1 ? first : second) {
                        wrong.append("\(end) was asked")
                    }
                }
            }
        }
        XCTAssertEqual(wrong, [])

        // Other pictures without a sign-in go where they are sent.
        let avatar = SashimiImagePipeline.request(withoutSignIn: try url(first))
        let followed = try await PictureStub.sent(avatar, redirects: [first: "http://192.168.1.5/a.jpg"])
        XCTAssertEqual(followed.url?.host, "192.168.1.5")
    }

    // MARK: - Through the pipeline

    /// Plain addresses, as `LazyImage(url:)` hands them over: the pipeline
    /// itself adds the sign-in, to pictures only.
    func testThePipelineAddsTheSignInToPicturesOnly() async throws {
        try save(jellyfin: "https://jf.example", plex: "https://plex.example")
        let jellyfin = try await PictureStub.sent(ImageRequest(url: try url("https://jf.example/Items/a/Images/Primary")))
        XCTAssertEqual(jellyfin.jellyfinImageToken, "jf-tok")
        let plex = try await PictureStub.sent(ImageRequest(url: try url("https://plex.example/library/parts/12/indexes/sd/3000")))
        XCTAssertEqual(plex.value(forHTTPHeaderField: "X-Plex-Token"), "plex-tok")
        for other in ["https://jf.example/Items/a", "https://plex.example/identity", "https://image.tmdb.org/a.jpg"] {
            assertNoSignIn(try await PictureStub.sent(ImageRequest(url: try url(other))))
        }
    }

    /// Seerr's and the Watchlist's pictures, wherever they are: also a Jellyfin
    /// person's own picture, which Seerr can give as somebody's avatar.
    func testAPictureFromAnAnswerGoesWithoutASignIn() async throws {
        try save(jellyfin: "https://jf.example", plex: "https://plex.example")
        for address in ["https://jf.example/Users/0f3a/Images/Primary", "https://jf.example/Users/0f3a/Images/Primary/?tag=t",
                        "https://jf.example/Items/a/Images/Primary", "https://image.tmdb.org/a.jpg"] {
            let sent = try await PictureStub.sent(SashimiImagePipeline.request(withoutSignIn: try url(address)))
            XCTAssertEqual(sent.url, try url(address))
            assertNoSignIn(sent, address)
        }
    }

    /// The views that show a picture whose whole address an answer gave.
    private static let answerPictures: Set<String> = [
        "Shared/Views/SeerrArtwork.swift", "Shared/Services/SessionManager+Avatar.swift",
        "Sashimi/Views/Lists/WatchlistTitleView.swift", "SashimiMobile/Views/Lists/MobileWatchlistTitleView.swift",
        "Sashimi/Views/Requests/SeerrDetailView.swift", "SashimiMobile/Views/Requests/MobileSeerrDetailView.swift",
        "Sashimi/Views/Requests/SeerrRequestListSection.swift", "SashimiMobile/Views/Requests/MobileSeerrRequestListView.swift"
    ]
    /// Every plain `LazyImage(url:)`, with what it shows: addresses the app
    /// makes itself.
    private static let plainPictures: Set<String> = [
        "Sashimi/Views/Home/ChannelCardView.swift: JellyfinClient.shared.syncImageURL",
        "Sashimi/Views/Player/StationBanner.swift: logo",
        "SashimiMobile/Views/Home/MobileChannelsRow.swift: JellyfinClient.shared.syncImageURL",
        "SashimiMobile/Views/Lists/MobileWatchlistView.swift: JellyfinClient.shared.syncImageURL",
        "SashimiMobile/Views/Lists/MobileWatchlistTitleView.swift: JellyfinClient.shared.syncImageURL",
        "SashimiMobile/Views/Components/MobileContinueWatchingCard.swift: url",
        "Shared/Views/ChannelLogoKeyView.swift: url",
        "Shared/Views/ChannelLogoView.swift: url",
        "Shared/Views/UpNextCardView.swift: logo"
    ]

    /// Pictures from answers ask for no sign-in where they are shown. A new
    /// plain `LazyImage(url:)` fails this until it is listed on purpose.
    func testPicturesFromAnswersAreShownWithoutASignIn() throws {
        var answers: Set<String> = [], plain: Set<String> = []
        let plainUse = try NSRegularExpression(pattern: #"LazyImage\(\s*url:\s*([\w.]+)"#)
        for folder in ["Sashimi", "SashimiMobile", "Shared"] {
            let base = TVSeamAuditTests.repoRoot.appendingPathComponent(folder)
            let files = try XCTUnwrap(FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil))
            for case let file as URL in files where file.pathExtension == "swift" {
                let path = folder + file.path.dropFirst(base.path.count)
                let code = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
                    .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
                if code.contains("SashimiImagePipeline.request(withoutSignIn:") { answers.insert(path) }
                for use in plainUse.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
                    plain.insert("\(path): \(Range(use.range(at: 1), in: code).map { String(code[$0]) } ?? "")")
                }
            }
        }
        XCTAssertEqual(answers.symmetricDifference(Self.answerPictures).sorted(), [])
        XCTAssertEqual(plain.symmetricDifference(Self.plainPictures).sorted(), [])
    }

    private func signInHeaders(_ request: URLRequest) -> [String] {
        (CredentialRedirectPolicy.credentialHeaders + ["X-Sashimi-Scoped-Server"])
            .filter { request.value(forHTTPHeaderField: $0) != nil }
    }

    private func assertNoSignIn(_ request: URLRequest, _ message: String = "", line: UInt = #line) {
        XCTAssertEqual(signInHeaders(request), [], message, line: line)
    }

    private func plexClient() throws -> PlexClient {
        PlexClient(serverID: "pic-plex", baseURL: try url("https://plex.example:32400"), token: "plex-tok", accountUUID: "a",
                   machineIdentifier: "m", defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    }
}

/// Answers every picture, and keeps what was asked. Nothing leaves the simulator.
private final class PictureStub: URLProtocol {
    @Locked private(set) static var last: URLRequest?
    @Locked private static var redirects: [String: String] = [:]

    /// What the app's image pipeline sends for `request`.
    static func sent(_ request: ImageRequest, redirects: [String: String] = [:]) async throws -> URLRequest {
        last = nil
        self.redirects = redirects
        let pipeline = SashimiImagePipeline.makePipeline(dataCache: nil, protocolClasses: [PictureStub.self])
        _ = try await pipeline.data(for: request)
        return try XCTUnwrap(last)
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.last = request
        if let url = request.url, let target = Self.redirects[url.absoluteString].flatMap(URL.init(string:)),
           let redirect = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString]) {
            var next = request
            next.url = target
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: redirect)
            // The answer when the redirect isn't followed.
            client?.urlProtocol(self, didReceive: redirect, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("picture".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
