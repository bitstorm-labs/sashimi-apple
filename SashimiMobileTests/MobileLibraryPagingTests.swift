import SwiftUI
import XCTest
@testable import SashimiMobile

/// Answers `/Users/u1/Items` on `library.stub` from a library of 250 titles,
/// the way a server pages, sorts and searches it.
private final class LibraryStubServer: URLProtocol {
    nonisolated(unsafe) static var asked: [[String: String]] = []
    nonisolated(unsafe) static var urls: [String] = []
    nonisolated(unsafe) static var failsFrom = Int.max
    static let total = 250
    private static let lock = NSLock()

    static func reset() { lock.withLock { asked = []; urls = []; failsFrom = .max } }

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "library.stub" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        // One title's own page: these have been deleted.
        if !url.path.hasSuffix("/Items") {
            if let gone = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil) {
                client?.urlProtocol(self, didReceive: gone, cacheStoragePolicy: .notAllowed)
            }
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        Self.lock.withLock { Self.urls.append(url.absoluteString) }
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

    /// #1008: a letter touched while the grid is loading its next page did nothing.
    func testALetterTouchedDuringAPageStillGetsTheRest() async throws {
        let grid = try loader()
        await grid.loadItems(query)
        async let page: Void = grid.loadMoreItems(query)
        while !grid.isLoadingMore { await Task.yield() }
        await grid.loadAllRemainingItems(query)
        await page
        XCTAssertEqual(grid.items.count, 250)
        XCTAssertEqual(Set(grid.items.map(\.id)).count, 250)
        XCTAssertFalse(grid.isLoadingMore)
    }

    func testAFailedJumpOffersRetry() async throws {
        let grid = try loader()
        await grid.loadItems(query)
        LibraryStubServer.failsFrom = 100
        await grid.loadAllRemainingItems(query)
        XCTAssertTrue(grid.loadMoreFailed)
        XCTAssertEqual(grid.items.count, 100)
    }

    /// The page shows the load and its failure, and Retry goes on to the letter.
    func testAJumpThatFailedGetsThereOnRetry() async throws {
        let grid = try loader()
        await grid.loadItems(query)
        LibraryStubServer.failsFrom = 100
        let jump = LetterJump()
        var scrolledTo: [String] = []
        let go = { jump.go(to: "Z", in: grid, query: self.query, isCurrent: { _ in true }, scroll: { scrolledTo.append($0) }) }

        go()
        XCTAssertEqual(jump.state, .loading)
        await jump.task?.value
        XCTAssertEqual(jump.state, .failed("Z"))
        XCTAssertEqual(scrolledTo, [])

        LibraryStubServer.failsFrom = .max
        go()
        XCTAssertEqual(jump.state, .loading)
        await jump.task?.value
        XCTAssertEqual(jump.state, .idle)
        XCTAssertEqual(scrolledTo, ["Title 249"], "past the end: the last title")
    }

    /// Its notice came back with the next failed page, for a letter nobody
    /// was waiting for.
    func testAFailedJumpIsOverOnceTheGridLoadsAgain() async throws {
        let grid = try loader()
        await grid.loadItems(query)
        LibraryStubServer.failsFrom = 100
        let jump = LetterJump()
        jump.go(to: "Z", in: grid, query: query, isCurrent: { _ in true }, scroll: { _ in })
        await jump.task?.value
        XCTAssertEqual(jump.state, .failed("Z"))

        LibraryStubServer.failsFrom = 200
        await grid.loadMoreItems(query)
        XCTAssertEqual(jump.state, .idle)
        await grid.loadMoreItems(query)
        XCTAssertTrue(grid.loadMoreFailed)
        XCTAssertEqual(jump.state, .idle, "that page's failure has its own notice")
    }

    /// A finger drawn across the letters: each one queued a load of its own,
    /// and the next in the queue took the notice of the one before away.
    func testManyLettersTouchedShareOneLoad() async throws {
        let grid = try loader()
        await grid.loadItems(query)
        LibraryStubServer.failsFrom = 100
        let jump = LetterJump()
        let go = { jump.go(to: $0, in: grid, query: self.query, isCurrent: { _ in true }, scroll: { _ in }) }
        go("Z")
        await jump.task?.value
        // One page, and however often the client asks again for a failed one.
        let oneLoad = LibraryStubServer.asked.count - 1

        let before = LibraryStubServer.asked.count
        var jumps: [Task<Void, Never>] = []
        for letter in ["U", "V", "W", "X", "Z"] {
            go(letter)
            jumps += [jump.task].compactMap { $0 }
            // Far enough for its load to be under way, or waiting for its turn.
            for _ in 0..<20 { await Task.yield() }
        }
        for jump in jumps { await jump.value }
        // The loads left in a queue would end after the last jump's own.
        while grid.isLoadingMore { await Task.yield() }
        XCTAssertEqual(jumps.count, 5)
        XCTAssertEqual(LibraryStubServer.asked.count - before, oneLoad)
        XCTAssertEqual(jump.state, .failed("Z"))
    }

    /// Pulled to refresh during a jump: the load belonged to the old list, so
    /// the jump loads the new one's.
    func testAJumpGoesOnWhenTheListIsRefreshed() async throws {
        let grid = try loader()
        await grid.loadItems(query)
        let jump = LetterJump()
        var scrolledTo: [String] = []
        jump.go(to: "Z", in: grid, query: query, isCurrent: { _ in true }, scroll: { scrolledTo.append($0) })
        while !grid.isLoadingMore { await Task.yield() }
        await grid.refresh(query)
        await jump.task?.value
        XCTAssertEqual(scrolledTo, ["Title 249"])
        XCTAssertEqual(jump.state, .idle)
    }

    func testAJumpGivesWayToANewSortAndToAnotherLetter() async throws {
        let grid = try loader()
        await grid.loadItems(query)
        let jump = LetterJump()
        var scrolledTo: [String] = []
        jump.go(to: "Z", in: grid, query: query, isCurrent: { _ in false }, scroll: { scrolledTo.append($0) })
        let first = jump.task
        await first?.value
        XCTAssertEqual(jump.state, .idle)
        XCTAssertEqual(scrolledTo, [], "the list is another one now")

        await grid.reload(query)
        jump.go(to: "Z", in: grid, query: query, isCurrent: { _ in true }, scroll: { scrolledTo.append("Z " + $0) })
        let slow = jump.task
        jump.go(to: "T", in: grid, query: query, isCurrent: { _ in true }, scroll: { scrolledTo.append("T " + $0) })
        await slow?.value
        XCTAssertEqual(jump.state, .idle)
        XCTAssertEqual(scrolledTo, ["T Title 000"])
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

    /// "+" arrived as a space.
    func testAPlusInASearchReachesJellyfinAsAPlus() async throws {
        let grid = try loader()
        query.searchTerm = "Romeo + Juliet"
        await grid.loadItems(query)
        XCTAssertTrue(LibraryStubServer.urls.last?.contains("SearchTerm=Romeo%20%2B%20Juliet") == true)
    }

    /// The real client's answer for a deleted title takes it off the page.
    func testADeletedTitleIsGoneOnReturn() async throws {
        let grid = try loader()
        await grid.loadItems(query)
        await grid.refreshItem(id: "Title 005")
        XCTAssertFalse(grid.items.contains { $0.id == "Title 005" })
        XCTAssertEqual(grid.items.count, 99)
        XCTAssertEqual(grid.totalCount, 249)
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
