import XCTest
@testable import Sashimi

private class ChannelStub: URLProtocol {
    nonisolated(unsafe) static var routes: [String: (Int, String)] = [:]
    fileprivate static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let path = request.url?.path ?? ""
        let (status, body) = Self.lock.withLock { Self.routes[path] ?? (404, "") }
        let url = request.url ?? URL(fileURLWithPath: "/")
        if let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func set(_ path: String, _ status: Int, _ body: String = "") {
        lock.withLock { routes[path] = (status, body) }
    }
}

@MainActor
final class ChannelsViewModelTests: XCTestCase {
    override func setUp() {
        super.setUp()
        ChannelStub.lock.withLock { ChannelStub.routes = [:] }
        JellyfinClient.testURLProtocolClasses = [ChannelStub.self]
        let channels = ["a", "b"].map {
            "{\"Id\":\"\($0)\",\"Name\":\"\($0)\",\"TimeZoneId\":\"UTC\",\"DaypartCount\":1}"
        }
        ChannelStub.set("/VirtualChannels", 200, "[\(channels.joined(separator: ","))]")
    }

    override func tearDown() {
        JellyfinClient.testURLProtocolClasses = []
        super.tearDown()
    }

    private func nowPlaying(_ item: String) -> String {
        "{\"ItemId\":\"\(item)\",\"StartPositionSeconds\":10,\"StartUtc\":\"2026-12-19T10:00:00Z\",\"EndUtc\":\"2026-12-19T11:00:00Z\"}"
    }

    private func model() throws -> ChannelsViewModel {
        let client = JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://stub.local")), accessToken: "t", userId: "u1")
        return ChannelsViewModel(client: client, capabilities: { .jellyfin })
    }

    /// A failed now-playing request used to be turned into "off air"; only a
    /// real "nothing airs" answer (404) is.
    func testAFailedRequestKeepsTheCardAndOnlyANilAnswerIsOffAir() async throws {
        ChannelStub.set("/VirtualChannels/a/NowPlaying", 200, nowPlaying("ia"))
        ChannelStub.set("/VirtualChannels/b/NowPlaying", 200, nowPlaying("ib"))
        let model = try model()
        await model.load()
        XCTAssertEqual(model.cards.map(\.id), ["a", "b"])
        XCTAssertEqual(model.cards.map(\.isOffAir), [false, false])

        ChannelStub.set("/VirtualChannels/a/NowPlaying", 400)
        ChannelStub.set("/VirtualChannels/b/NowPlaying", 404)
        await model.load()

        XCTAssertEqual(model.cards.map(\.id), ["a", "b"], "the server's order is kept")
        XCTAssertFalse(model.cards[0].isOffAir, "a failed request is not off air")
        XCTAssertTrue(model.cards[1].isOffAir)
    }
}
