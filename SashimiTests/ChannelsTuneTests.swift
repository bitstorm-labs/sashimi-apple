import XCTest
@testable import Sashimi

private class ChannelStub: URLProtocol {
    @Locked static var routes: [String: (Int, String)] = [:]
    @Locked static var requested: [String] = []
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

/// Every tune, from Home, the guide or a reminder, asks the server the same way.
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

    private func tune() async throws -> ChannelTuner.Outcome {
        let client = JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://stub.local")), accessToken: "t", userId: "u1")
        return await ChannelTuner().tune(to: "c1", client: client)
    }

    func testAChannelThatWentOffAirOpensNothing() async throws {
        let outcome = try await tune()
        XCTAssertEqual(outcome, .offAir)
    }

    func testAnAiringChannelResolvesToItsCurrentItem() async throws {
        ChannelStub.routes["/VirtualChannels/c1/NowPlaying"] = (200, """
        {"ItemId":"i1","StartPositionSeconds":12,"StartUtc":"2026-12-19T10:00:00Z","EndUtc":"2026-12-19T11:00:00Z"}
        """)
        ChannelStub.routes["/Users/u1/Items/i1"] = (200, #"{"Id":"i1","Name":"Heat","Type":"Movie"}"#)

        let outcome = try await tune()

        guard case .tuned(let tuned) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(tuned.item.id, "i1")
        XCTAssertEqual(tuned.context.channelID, "c1")
    }

    /// Passed for a channel that is off air, so nothing was said.
    func testAServerThatRefusesIsAFailure() async throws {
        ChannelStub.routes["/VirtualChannels/c1/NowPlaying"] = (400, "")
        let outcome = try await tune()
        XCTAssertEqual(outcome, .failed)
    }
}
