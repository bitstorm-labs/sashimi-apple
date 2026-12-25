import SwiftUI
import XCTest
@testable import Sashimi

/// "More Episodes" on the real episode page opens at the current episode. A
/// refresh that brings the same episodes leaves the strip where the viewer
/// moved it (#1129).
@MainActor
final class EpisodeStripScrollTests: XCTestCase {
    private var window: UIWindow?
    private var savedServer: String?

    override func setUp() async throws {
        savedServer = UserDefaults.standard.string(forKey: "serverURL")
        UserDefaults.standard.set("http://strip.stub", forKey: "serverURL")
        StripServer.reset()
        JellyfinClient.testURLProtocolClasses = [StripServer.self]
        await JellyfinClient.shared.remakeSessionsForTesting()
        await JellyfinClient.shared.configure(
            serverURL: try XCTUnwrap(URL(string: "http://strip.stub")), accessToken: "t", userId: "u1"
        )
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        JellyfinClient.testURLProtocolClasses = []
        await JellyfinClient.shared.clearCredentials()
        await JellyfinClient.shared.remakeSessionsForTesting()
        UserDefaults.standard.set(savedServer, forKey: "serverURL")
    }

    func testAnotherEpisodeMarkedWatchedLeavesTheStripInPlace() async throws {
        let strip = try await openAndMoveStripToStart()

        try await refresh { StripServer.watched = ["e15"] }
        try await Task.sleep(for: .milliseconds(1500))

        XCTAssertLessThan(strip.contentOffset.x, 100)
    }

    func testANewEpisodeBringsTheCurrentOneBack() async throws {
        let strip = try await openAndMoveStripToStart()

        try await refresh { StripServer.count = 21 }

        try await waitUntil("the strip is back at the current episode") { strip.contentOffset.x > 1000 }
    }

    func testARemovedEpisodeBringsTheCurrentOneBack() async throws {
        let strip = try await openAndMoveStripToStart()

        try await refresh { StripServer.count = 19 }

        try await waitUntil("the strip is back at the current episode") { strip.contentOffset.x > 1000 }
    }

    // MARK: Support

    /// Opens the tenth of twenty episodes, which the strip scrolls to, then
    /// moves the strip to its start.
    private func openAndMoveStripToStart() async throws -> UIScrollView {
        let item = try JSONDecoder().decode(BaseItemDto.self, from: Data(StripServer.episode(10).utf8))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: MediaDetailView(item: item))
        window.isHidden = false
        self.window = window

        try await waitUntil("the strip opens at the current episode") {
            (self.strip(in: window)?.contentOffset.x ?? 0) > 1000
        }
        // Past the end of the opening scroll.
        try await Task.sleep(for: .seconds(1))
        let strip = try XCTUnwrap(strip(in: window))
        strip.setContentOffset(CGPoint(x: 0, y: strip.contentOffset.y), animated: false)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertLessThan(strip.contentOffset.x, 100, "the strip can be moved")
        return strip
    }

    /// The page fetches its episodes again when one is marked elsewhere.
    private func refresh(_ change: () -> Void) async throws {
        change()
        let before = StripServer.episodeRequests
        PlayedStateChange(itemId: "e15", played: true).post()
        try await waitUntil("the episodes are fetched again") { StripServer.episodeRequests > before }
    }

    private func strip(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView, scroll.contentSize.width > scroll.bounds.width + 1000 { return scroll }
        for child in view.subviews {
            if let found = strip(in: child) { return found }
        }
        return nil
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("10 seconds passed before \(what)")
    }
}

/// One season of a show, whose episodes the test can change.
private final class StripServer: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = (count: 20, watched: Set<String>(), requests: 0)

    static var count: Int {
        get { lock.withLock { state.count } }
        set { lock.withLock { state.count = newValue } }
    }
    static var watched: Set<String> {
        get { lock.withLock { state.watched } }
        set { lock.withLock { state.watched = newValue } }
    }
    static var episodeRequests: Int { lock.withLock { state.requests } }

    static func reset() { lock.withLock { state = (20, [], 0) } }

    static func episode(_ number: Int) -> String {
        #"{"Id":"e\#(number)","Name":"Episode \#(number)","Type":"Episode","SeriesId":"s1","SeriesName":"Show","#
            + #""SeasonId":"season1","IndexNumber":\#(number),"ParentIndexNumber":1,"#
            + #""UserData":{"Played":\#(watched.contains("e\(number)"))}}"#
    }

    private static func list(_ items: [String]) -> String {
        #"{"Items":[\#(items.joined(separator: ","))],"TotalRecordCount":\#(items.count)}"#
    }

    private static func body(for path: String) -> String? {
        switch path {
        case "/Users/u1/Items/e10": return episode(10)
        case "/Users/u1/Items/s1": return #"{"Id":"s1","Name":"Show","Type":"Series"}"#
        case "/Shows/s1/Seasons": return list([#"{"Id":"season1","Name":"Season 1","Type":"Season","IndexNumber":1}"#])
        case "/Shows/s1/Episodes":
            lock.withLock { state.requests += 1 }
            return list((1...count).map(episode))
        default: return nil
        }
    }

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "strip.stub" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let body = Self.body(for: url.path)
        guard let response = HTTPURLResponse(
            url: url, statusCode: body == nil ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: nil
        ) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
