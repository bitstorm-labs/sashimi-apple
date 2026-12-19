import XCTest
@testable import SashimiMobile

/// Answers for `audit.stub` only, so the host app's own client never lands here.
private final class AuditStubServer: URLProtocol {
    nonisolated(unsafe) static var asked: [URL] = []
    /// Path suffix -> (status, body). The longest matching suffix wins.
    nonisolated(unsafe) static var routes: [String: (Int, String)] = [:]
    private static let lock = NSLock()

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "audit.stub" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url ?? URL(fileURLWithPath: "/")
        let answer: (Int, String) = Self.lock.withLock {
            Self.asked.append(url)
            let key = Self.routes.keys.filter { url.path.hasSuffix($0) }.max { $0.count < $1.count }
            return key.flatMap { Self.routes[$0] } ?? (404, "")
        }
        if let response = HTTPURLResponse(url: url, statusCode: answer.0, httpVersion: "HTTP/1.1", headerFields: nil) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: Data(answer.1.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// #996: Connect checks the address, the Recently Added badges come in one
/// request, and a library that fails to load says so.
@MainActor
final class MobileAuditNetworkTests: XCTestCase {
    override func setUp() {
        super.setUp()
        AuditStubServer.asked = []
        AuditStubServer.routes = [:]
        JellyfinClient.testURLProtocolClasses = [AuditStubServer.self]
    }

    override func tearDown() {
        JellyfinClient.testURLProtocolClasses = []
        super.tearDown()
    }

    private var stubURL: URL { URL(string: "http://audit.stub") ?? URL(fileURLWithPath: "/") }

    // MARK: Connect

    /// "Connect" only pointed the client at the address, which can't fail:
    /// a wrong address went on to the password step and failed at sign-in.
    func testConnectRejectsAnAddressWithNothingListening() async throws {
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:1"))
        do {
            try await MobileServerCheck.verify(url, client: JellyfinClient())
            XCTFail("a refused connection must not reach the sign-in step")
        } catch {
            XCTAssertEqual(SignInFailure.classify(error), .connectionRefused, "\(error)")
        }
    }

    /// A web page (a router, a captive portal) is not a Jellyfin server.
    func testConnectRejectsAnAddressThatIsNotJellyfin() async {
        AuditStubServer.routes = ["/System/Info/Public": (200, "<html><body>Router login</body></html>")]
        do {
            try await MobileServerCheck.verify(stubURL, client: JellyfinClient())
            XCTFail("an HTML page must not pass for a server")
        } catch {}
        XCTAssertEqual(AuditStubServer.asked.map(\.path), ["/System/Info/Public"])
    }

    func testConnectAcceptsAJellyfinServer() async throws {
        AuditStubServer.routes = ["/System/Info/Public": (200, #"{"ServerName":"Home","Id":"abc","Version":"10.10.7"}"#)]
        try await MobileServerCheck.verify(stubURL, client: JellyfinClient())
    }

    // MARK: Recently Added badges

    private func series(_ id: String, unplayed: Int) -> String {
        #"{"Id":"\#(id)","Name":"\#(id)","Type":"Series","UserData":{"UnplayedItemCount":\#(unplayed)}}"#
    }

    /// One `getItem` per series made a TV row cost up to 20 requests in a row.
    func testUnplayedCountsComeInOneRequest() async {
        let all = [series("s1", unplayed: 3), series("s2", unplayed: 0), series("s3", unplayed: 1)]
        AuditStubServer.routes = [
            "/Users/u1/Items": (200, #"{"Items":[\#(all.joined(separator: ","))],"TotalRecordCount":3}"#),
            "/Users/u1/Items/s1": (200, all[0]),
            "/Users/u1/Items/s2": (200, all[1]),
            "/Users/u1/Items/s3": (200, all[2])
        ]
        let client = JellyfinClient(serverURL: stubURL, accessToken: "t", userId: "u1")

        let counts = await SeriesUnplayedCounts.load(seriesIds: ["s1", "s2", "s3"], client: client)

        XCTAssertEqual(counts, ["s1": 3, "s3": 1])
        XCTAssertEqual(AuditStubServer.asked.count, 1, "\(AuditStubServer.asked)")
    }

    func testNoSeriesAsksNothing() async {
        let client = JellyfinClient(serverURL: stubURL, accessToken: "t", userId: "u1")
        let counts = await SeriesUnplayedCounts.load(seriesIds: [], client: client)
        XCTAssertEqual(counts, [:])
        XCTAssertTrue(AuditStubServer.asked.isEmpty)
    }

    // MARK: Library browse

    private struct PageFailed: Error {}

    private func page(_ ids: Range<Int>, total: Int) throws -> ItemsResponse {
        let items = ids.map { #"{"Id":"i\#($0)","Name":"i\#($0)","Type":"Movie"}"# }
        let json = #"{"Items":[\#(items.joined(separator: ","))],"TotalRecordCount":\#(total)}"#
        return try JSONDecoder().decode(ItemsResponse.self, from: Data(json.utf8))
    }

    /// The first page failing read as "This library is empty." with no retry.
    func testAFailedFirstPageIsAFailureNotAnEmptyLibrary() async {
        var pages: [[BaseItemDto]] = []
        let outcome = await LibraryPageLoader.loadAll(
            fetch: { _ in throw PageFailed() },
            isCurrent: { true },
            onPage: { loaded, _ in pages.append(loaded) }
        )
        XCTAssertEqual(outcome, .failed)
        XCTAssertTrue(pages.isEmpty)
    }

    /// A later page failing left a short list under the full count, silently.
    func testAFailedLaterPageKeepsWhatLoadedAndSaysSo() async {
        var shown: [BaseItemDto] = []
        let outcome = await LibraryPageLoader.loadAll(
            fetch: { start in
                guard start == 0 else { throw PageFailed() }
                return try self.page(0..<100, total: 250)
            },
            isCurrent: { true },
            onPage: { loaded, _ in shown = loaded }
        )
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(shown.count, 100)
    }

    func testEveryPageLoads() async {
        var shown: [BaseItemDto] = []
        var total = 0
        let outcome = await LibraryPageLoader.loadAll(
            fetch: { start in try self.page(start..<min(start + 100, 250), total: 250) },
            isCurrent: { true },
            onPage: { loaded, count in shown = loaded; total = count }
        )
        XCTAssertEqual(outcome, .finished)
        XCTAssertEqual(shown.count, 250)
        XCTAssertEqual(total, 250)
    }

    /// A newer sort or filter took over: neither a failure nor its pages show.
    func testASupersededLoadShowsNothing() async {
        var pages = 0
        let outcome = await LibraryPageLoader.loadAll(
            fetch: { _ in try self.page(0..<10, total: 10) },
            isCurrent: { false },
            onPage: { _, _ in pages += 1 }
        )
        XCTAssertEqual(outcome, .superseded)
        XCTAssertEqual(pages, 0)
    }
}
