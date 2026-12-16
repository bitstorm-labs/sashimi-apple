import CoreGraphics
import XCTest
@testable import Sashimi

/// Jellyfin trickplay: which thumbnail a scrub head shows, which tile width
/// the app asks for, and how the sheet is requested (token in the header,
/// one request per sheet).
@MainActor
final class TrickplayTests: XCTestCase {
    override func tearDown() {
        JellyfinClient.testURLProtocolClasses = []
        super.tearDown()
    }

    private static func item(trickplay: String?) throws -> BaseItemDto {
        let extra = trickplay.map { ",\"Trickplay\":\($0)" } ?? ""
        let json = "{\"Id\":\"item1\",\"Name\":\"Movie\",\"Type\":\"Movie\"\(extra)}"
        return try JSONDecoder().decode(BaseItemDto.self, from: Data(json.utf8))
    }

    private static func infoJSON(width: Int) -> String {
        "{\"Width\":\(width),\"Height\":\(width * 9 / 16),\"TileWidth\":10,\"TileHeight\":10,"
            + "\"ThumbnailCount\":950,\"Interval\":10000,\"Bandwidth\":12345}"
    }

    private static let info = TrickplayInfo(
        width: 320, height: 180, tileWidth: 10, tileHeight: 10, thumbnailCount: 950, interval: 10_000
    )

    func testTileMath() {
        let info = Self.info
        XCTAssertEqual(TrickplayTile.locate(seconds: 0, info: info), .init(sheetIndex: 0, column: 0, row: 0))
        XCTAssertEqual(TrickplayTile.locate(seconds: 1_234, info: info), .init(sheetIndex: 1, column: 3, row: 2))   // thumb 123
        XCTAssertNil(TrickplayTile.locate(seconds: 9_500, info: info))
        XCTAssertNil(TrickplayTile.locate(seconds: -1, info: info))
    }

    func testDecodesTrickplayAndPicksNarrowestAtLeast320() throws {
        let widths = [160, 320, 640].map { "\"\($0)\":\(Self.infoJSON(width: $0))" }.joined(separator: ",")
        let item = try Self.item(trickplay: "{\"abc\":{\(widths)}}")

        let chosen = TrickplayChoice.info(for: item, mediaSourceId: "abc")

        XCTAssertEqual(chosen?.width, 320)
        XCTAssertEqual(chosen?.thumbnailCount, 950)
        XCTAssertEqual(chosen?.interval, 10_000)
        XCTAssertNil(TrickplayChoice.info(for: item, mediaSourceId: "other"), "another version's tiles never stand in")
    }

    /// One bad entry must not cost the whole item (detail, playback and
    /// stations all decode it): bad entries drop, good ones stay.
    func testMalformedTrickplayStillDecodesTheItem() throws {
        let bad = "{\"Width\":null,\"Height\":180,\"TileWidth\":10}"
        let mixed = try Self.item(trickplay: "{\"abc\":{\"320\":\(Self.infoJSON(width: 320)),\"640\":\(bad)},\"def\":{\"320\":\(bad)}}")
        XCTAssertEqual(mixed.name, "Movie")
        XCTAssertEqual(mixed.trickplay?["abc"].map { Array($0.keys) }, ["320"])
        XCTAssertNil(mixed.trickplay?["def"], "a source with only bad entries is dropped")

        for garbage in ["\"oops\"", "[1,2]", "null", "{\"abc\":7}"] {
            let item = try Self.item(trickplay: garbage)
            XCTAssertEqual(item.id, "item1", garbage)
            XCTAssertNil(item.trickplay, garbage)
        }
    }

    func testOnlySmallTilesFallBackToTheWidestOffered() throws {
        let widths = [120, 160].map { "\"\($0)\":\(Self.infoJSON(width: $0))" }.joined(separator: ",")
        let item = try Self.item(trickplay: "{\"abc\":{\(widths)}}")
        XCTAssertEqual(TrickplayChoice.info(for: item, mediaSourceId: "abc")?.width, 160)
    }

    func testTileRequestCarriesTokenInHeaderNotURL() async throws {
        JellyfinClient.testURLProtocolClasses = []
        let client = JellyfinClient(
            serverURL: try XCTUnwrap(URL(string: "http://stub.local")), accessToken: "secret", userId: "u1"
        )

        let request = await client.trickplayTileRequest(itemId: "item1", mediaSourceId: "abc", width: 320, sheetIndex: 1)

        let url = try XCTUnwrap(request?.url)
        XCTAssertTrue(url.path.hasSuffix("/Videos/item1/Trickplay/320/1.jpg"), url.path)
        XCTAssertFalse(url.absoluteString.contains("api_key"))
        XCTAssertFalse(url.absoluteString.contains("secret"))
        XCTAssertTrue(url.absoluteString.contains("MediaSourceId=abc"))
        XCTAssertNil(request?.value(forHTTPHeaderField: "X-Emby-Token"), "Jellyfin 12 answers X-Emby-Token with 401 here")
    }

    /// Hardware walk 2026-12-16: the sheet request 401'd with `X-Emby-Token`
    /// and loaded with `Authorization: MediaBrowser …`, so it carries exactly
    /// the header every other client request does.
    func testTileRequestCarriesTheClientsAuthorizationHeader() async throws {
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        defer { JellyfinClient.testURLProtocolClasses = [] }
        let client = JellyfinClient(
            serverURL: try XCTUnwrap(URL(string: "http://trickplay-auth.local")), accessToken: "secret", userId: "u1"
        )
        _ = try? await client.getItem(itemId: "item1")
        let normal = try XCTUnwrap(
            JellyfinRouteStub.recorded.last { $0.host == "trickplay-auth.local" }?.headers["Authorization"]
        )
        XCTAssertTrue(normal.hasPrefix("MediaBrowser ") && normal.contains("Token=\"secret\""), normal)

        let built = await client.trickplayTileRequest(itemId: "item1", mediaSourceId: "abc", width: 320, sheetIndex: 0)
        let request = try XCTUnwrap(built)

        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), normal)
        XCTAssertNil(request.value(forHTTPHeaderField: "X-Emby-Token"))
        XCTAssertFalse(try XCTUnwrap(request.url).absoluteString.contains("api_key"))
    }

    /// The sideloaded subtitle request carries the client's own
    /// `Authorization` header (as every other request does), never
    /// `X-Emby-Token` or a token in the URL, and that header is all mpv gets.
    func testSubtitleRequestCarriesTheClientsAuthorizationHeader() async throws {
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        defer { JellyfinClient.testURLProtocolClasses = [] }
        let client = JellyfinClient(
            serverURL: try XCTUnwrap(URL(string: "http://subtitle-auth.local")), accessToken: "secret", userId: "u1"
        )
        _ = try? await client.getItem(itemId: "item1")
        let normal = try XCTUnwrap(
            JellyfinRouteStub.recorded.last { $0.host == "subtitle-auth.local" }?.headers["Authorization"]
        )

        let built = await client.subtitleRequest(itemId: "item1", mediaSourceId: "abc", subtitleIndex: 0)
        let request = try XCTUnwrap(built)

        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), normal)
        XCTAssertNil(request.value(forHTTPHeaderField: "X-Emby-Token"))
        let url = try XCTUnwrap(request.url).absoluteString
        XCTAssertFalse(url.contains("api_key") || url.contains("secret"), url)
        XCTAssertEqual(
            PlayerViewModel.engineAuthHeaders(request.allHTTPHeaderFields ?? [:]), ["Authorization": normal],
            "mpv gets the Authorization header and nothing else"
        )
    }

    func testNoTrickplayMeansNoTileRequest() async throws {
        let itemWithoutTrickplay = try Self.item(trickplay: nil)
        XCTAssertNil(TrickplayChoice.info(for: itemWithoutTrickplay, mediaSourceId: "abc"))

        let fake = FakeMediaServerClient(kind: .plex)
        let loader = MPVTrickplayLoader(client: fake) { _ in XCTFail("no sheet fetch"); return nil }
        loader.configure(itemId: "item1", mediaSourceId: "abc", info: nil)
        loader.show(headSeconds: 120)
        await loader.loadTask?.value

        let calls = await fake.calls
        XCTAssertFalse(calls.contains { $0.hasPrefix("trickplayTileRequest") })
        XCTAssertNil(loader.tile)
    }

    func testScrubbingWithinASheetRequestsItOnce() async throws {
        let fake = FakeMediaServerClient(kind: .jellyfin)
        await fake.configure { $0.trickplayRequest = URLRequest(url: URL(fileURLWithPath: "/sheet.jpg")) }
        var fetches = 0
        let sheet = try XCTUnwrap(Self.blankImage(width: 3_200, height: 1_800))
        let loader = MPVTrickplayLoader(client: fake) { _ in fetches += 1; return sheet }
        loader.configure(itemId: "item1", mediaSourceId: "abc", info: Self.info)

        for seconds in [0.0, 10, 250, 990] {   // thumbs 0, 1, 25, 99: all on sheet 0
            loader.show(headSeconds: seconds)
            await loader.loadTask?.value
        }
        XCTAssertEqual(fetches, 1)
        XCTAssertEqual(loader.tile?.width, 320)
        XCTAssertEqual(loader.tile?.height, 180)

        loader.show(headSeconds: 1_234)   // sheet 1
        await loader.loadTask?.value
        XCTAssertEqual(fetches, 2)
        let calls = await fake.calls.filter { $0.hasPrefix("trickplayTileRequest") }
        XCTAssertEqual(calls, [
            "trickplayTileRequest(item1 mediaSourceId:abc width:320 sheet:0)",
            "trickplayTileRequest(item1 mediaSourceId:abc width:320 sheet:1)"
        ])
    }

    /// The host asks for the head's sheet once scrubbing starts, from the
    /// playing title's own source, and never while the bar merely shows.
    func testScrubbingAsksForTheHeadsSheet() async throws {
        let fake = FakeMediaServerClient(kind: .jellyfin)
        let engine = FakePlaybackEngine(kind: .mpv)
        engine.emit { $0.time = 100; $0.duration = 3_600; $0.isPlaying = true }
        let vm = PlayerViewModel(client: fake)
        vm.engine = engine
        vm.setCurrentItem(try Self.item(trickplay: "{\"item1\":{\"320\":\(Self.infoJSON(width: 320))}}"))
        let host = MPVPlayerViewController(viewModel: vm, onDismiss: {}, idleDelay: .seconds(60))

        host.send(.select)
        host.refresh()
        await host.trickplay.loadTask?.value
        XCTAssertNil(host.trickplay.loadTask, "the bar alone loads nothing")

        host.send(.pan(fraction: 0.5))   // head 100 + 180 = 280 s: thumb 28, sheet 0
        await host.trickplay.loadTask?.value

        let calls = await fake.calls.filter { $0.hasPrefix("trickplayTileRequest") }
        XCTAssertEqual(calls, ["trickplayTileRequest(item1 mediaSourceId:item1 width:320 sheet:0)"])
    }

    private static func blankImage(width: Int, height: Int) -> CGImage? {
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )?.makeImage()
    }
}
