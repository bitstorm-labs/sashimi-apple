import SwiftUI
import XCTest
@testable import SashimiMobile

/// Answers `/Users/u1/Items` on `library.stub` from a library of 250 titles,
/// the way a server pages, sorts and searches it.
private final class LibraryStubServer: URLProtocol {
    nonisolated(unsafe) static var asked: [[String: String]] = []
    nonisolated(unsafe) static var failsFrom = Int.max
    static let total = 250
    private static let lock = NSLock()

    static func reset() { lock.withLock { asked = []; failsFrom = .max } }

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "library.stub" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        let start = Int(query["StartIndex"] ?? "") ?? 0
        let fails = Self.lock.withLock { Self.asked.append(query); return start >= Self.failsFrom }

        var names = (0..<Self.total).map { String(format: "Title %03d", $0) }
        if query["SortOrder"] == "Descending" { names.reverse() }
        if let term = query["SearchTerm"] { names = names.filter { $0.localizedCaseInsensitiveContains(term) } }
        let page = names.dropFirst(start).prefix(Int(query["Limit"] ?? "") ?? 0)
        let body = page.map { "{\"Id\":\"\($0)\",\"Name\":\"\($0)\",\"Type\":\"Movie\"}" }.joined(separator: ",")

        if let response = HTTPURLResponse(url: url, statusCode: fails ? 500 : 200, httpVersion: "HTTP/1.1", headerFields: nil) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: Data("{\"Items\":[\(body)],\"TotalRecordCount\":\(names.count)}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// #1020: iPhone, iPad and Mac load a library a page at a time, from a real
/// `JellyfinClient` through the grid loader the page uses.
@MainActor
final class MobileLibraryPagingTests: XCTestCase {
    private var query = LibraryGridLoader.Query(sortBy: "SortName", sortOrder: "Ascending", isPlayed: nil, isFavorite: nil)

    override func setUp() {
        super.setUp()
        LibraryStubServer.reset()
        JellyfinClient.testURLProtocolClasses = [LibraryStubServer.self]
    }

    override func tearDown() {
        JellyfinClient.testURLProtocolClasses = []
        super.tearDown()
    }

    private func loader() throws -> LibraryGridLoader {
        let url = try XCTUnwrap(URL(string: "http://library.stub"))
        let client = JellyfinClient(serverURL: url, accessToken: "t", userId: "u1")
        return LibraryGridLoader(parentId: "movies", includeTypes: [.movie], pageSize: 100,
                                 clientProvider: { client }, showError: { _ in })
    }

    func testPagesLoadOneAtATimeToTheEnd() async throws {
        let grid = try loader()
        await grid.loadItems(query)
        XCTAssertEqual(LibraryStubServer.asked.map { $0["StartIndex"] }, ["0"], "only the first page on open")
        XCTAssertEqual(grid.items.count, 100)
        XCTAssertEqual(grid.totalCount, 250)
        XCTAssertTrue(grid.isNearEnd("Title 095"))
        XCTAssertFalse(grid.isNearEnd("Title 050"))

        await grid.loadMoreItems(query)
        await grid.loadMoreItems(query)
        await grid.loadMoreItems(query)
        XCTAssertEqual(LibraryStubServer.asked.map { $0["StartIndex"] }, ["0", "100", "200"])
        XCTAssertEqual(Set(grid.items.map(\.id)).count, 250)
        XCTAssertFalse(grid.hasMore)
    }

    func testAFailedPageKeepsWhatLoadedAndRetryPicksUpThere() async throws {
        let grid = try loader()
        await grid.loadItems(query)
        LibraryStubServer.failsFrom = 100
        await grid.loadMoreItems(query)
        XCTAssertTrue(grid.loadMoreFailed)
        XCTAssertEqual(grid.items.count, 100)

        LibraryStubServer.failsFrom = .max
        await grid.loadMoreItems(query)
        XCTAssertFalse(grid.loadMoreFailed)
        XCTAssertEqual(grid.items.count, 200)
    }

    /// "Title 249" is on the third page: the server finds it, not the grid.
    func testSearchCoversTheWholeLibrary() async throws {
        let grid = try loader()
        await grid.loadItems(query)
        query.searchTerm = "249"
        await grid.reload(query)
        XCTAssertEqual(LibraryStubServer.asked.last?["SearchTerm"], "249")
        XCTAssertEqual(LibraryStubServer.asked.last?["ParentId"], "movies")
        XCTAssertEqual(grid.items.map(\.id), ["Title 249"])
        XCTAssertEqual(grid.totalCount, 1)
    }

    func testANewSortStartsOverFromItsOwnFirstPage() async throws {
        let grid = try loader()
        await grid.loadItems(query)
        await grid.loadMoreItems(query)
        query.sortOrder = "Descending"
        await grid.reload(query)
        XCTAssertEqual(grid.items.first?.id, "Title 249")
        XCTAssertEqual(grid.items.count, 100)
    }
}
