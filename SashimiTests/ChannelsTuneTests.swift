import XCTest
@testable import Sashimi

private final class ChannelStub: URLProtocol {
    nonisolated(unsafe) static var routes: [String: (Int, String)] = [:]
    nonisolated(unsafe) static var requested: [String] = []
    private static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let path = request.url?.path ?? ""
        let (status, body) = Self.lock.withLock {
            Self.requested.append(path)
            return Self.routes[path] ?? (404, "")
        }
        let url = request.url ?? URL(fileURLWithPath: "/")
        if let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Tapping a channel card on iPhone and iPad Home shares one resolution path.
@MainActor
final class ChannelsTuneTests: XCTestCase {
    override func setUp() {
        super.setUp()
        ChannelStub.routes = [:]
        ChannelStub.requested = []
        JellyfinClient.testURLProtocolClasses = [ChannelStub.self]
    }

    override func tearDown() {
        JellyfinClient.testURLProtocolClasses = []
        super.tearDown()
    }

    private func makeModel() throws -> ChannelsViewModel {
        let client = JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://stub.local")), accessToken: "t", userId: "u1")
        return ChannelsViewModel(client: client, capabilities: { .jellyfin })
    }

    private func card() throws -> ChannelCard {
        let channel = try JSONDecoder().decode(VirtualChannel.self, from: Data(
            #"{"Id":"c1","Name":"Movies","TimeZoneId":"UTC","DaypartCount":1}"#.utf8))
        return ChannelCard(channel: channel, nowPlaying: nil, item: nil, nextItem: nil)
    }

    func testAChannelThatWentOffAirReloadsTheRowAndOpensNothing() async throws {
        let model = try makeModel()

        let tuned = await model.tunedChannel(for: try card())

        XCTAssertNil(tuned)
        XCTAssertTrue(ChannelStub.requested.contains("/VirtualChannels"), "the row is refreshed")
        XCTAssertTrue(model.offAirChannelIDs.contains("c1"))
    }

    func testAnAiringChannelResolvesToItsCurrentItem() async throws {
        ChannelStub.routes["/VirtualChannels/c1/NowPlaying"] = (200, """
        {"ItemId":"i1","StartPositionSeconds":12,"StartUtc":"2026-12-19T10:00:00Z","EndUtc":"2026-12-19T11:00:00Z"}
        """)
        ChannelStub.routes["/Users/u1/Items/i1"] = (200, #"{"Id":"i1","Name":"Heat","Type":"Movie"}"#)
        let model = try makeModel()

        let tuned = await model.tunedChannel(for: try card())

        XCTAssertEqual(tuned?.item.id, "i1")
        XCTAssertEqual(tuned?.context.channelID, "c1")
    }
}
