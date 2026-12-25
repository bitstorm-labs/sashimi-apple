import XCTest
@testable import Sashimi

/// Mixed and Home Videos libraries open one level at a time (#1160). A filter
/// or search lists the whole library flat, so nothing inside a folder is lost.
@MainActor
final class LibraryLevelsTests: XCTestCase {
    private typealias Query = LibraryGridLoader.Query

    private static let titles = "[Movie,Series,Video,Audio]"
    private static let anything = "[Movie,Series,Video,Audio,Season,Episode,Folder,PhotoAlbum]"

    override func tearDown() {
        JellyfinClient.testURLProtocolClasses = []
        super.tearDown()
    }

    private func item(_ id: String, _ type: String) throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"\#(id)","Name":"\#(id)","Type":"\#(type)"}"#.utf8))
    }

    /// A folder and a film at the top; the flat answer finds `deep`.
    private func makeClient() async throws -> FakeMediaServerClient {
        let client = FakeMediaServerClient(kind: .jellyfin)
        let top = [try item("kids", "Folder"), try item("top", "Movie")]
        let flat = ItemsResponse(items: [try item("deep", "Movie")], totalRecordCount: 1)
        await client.configure {
            $0.contents = ["lib": top]
            $0.itemsResponse = flat
        }
        return client
    }

    private func makeGrid(_ client: FakeMediaServerClient, _ collectionType: String?, pageSize: Int = 50) -> LibraryGridLoader {
        LibraryGridLoader(libraryId: "lib", collectionType: collectionType, pageSize: pageSize,
                          clientProvider: { client }, showError: { _ in })
    }

    private func assertFlat(_ query: Query, asksFor types: String, _ filter: String, line: UInt = #line) async throws {
        for collectionType in [nil, "homevideos", "mixed", "HomeVideos"] {
            let client = try await makeClient()
            let grid = makeGrid(client, collectionType)
            await grid.loadItems(Query(sortBy: "SortName", sortOrder: "Ascending"))
            XCTAssertEqual(grid.items.map(\.id), ["kids", "top"], line: line)

            await grid.reload(query)
            XCTAssertEqual(grid.items.map(\.id), ["deep"], "what is inside the folder is listed", line: line)
            let call = await client.calls.last ?? ""
            XCTAssertTrue(call.hasPrefix("getItems(parentId:lib includeTypes:\(types) "), call, line: line)
            XCTAssertTrue(call.contains(filter), call, line: line)

            await grid.reload(Query(sortBy: "SortName", sortOrder: "Ascending"))
            XCTAssertEqual(grid.items.map(\.id), ["kids", "top"], "back to the folders", line: line)
        }
    }

    // MARK: Filters

    func testUnwatchedFindsAFilmInsideAFolder() async throws {
        try await assertFlat(Query(sortBy: "SortName", sortOrder: "Ascending", isPlayed: false),
                             asksFor: Self.titles, "isPlayed:false")
    }

    func testWatchedFindsAFilmInsideAFolder() async throws {
        try await assertFlat(Query(sortBy: "SortName", sortOrder: "Ascending", isPlayed: true),
                             asksFor: Self.titles, "isPlayed:true")
    }

    /// A favorite folder or episode is listed too.
    func testFavoritesFindsAFilmInsideAFolder() async throws {
        try await assertFlat(Query(sortBy: "SortName", sortOrder: "Ascending", isFavorite: true),
                             asksFor: Self.anything, "isFavorite:true")
    }

    func testSearchFindsAFilmInsideAFolder() async throws {
        try await assertFlat(Query(sortBy: "SortName", sortOrder: "Ascending", searchTerm: "dee"),
                             asksFor: Self.anything, "searchTerm:dee")
    }

    // MARK: Without a filter

    func testEverySortKeepsTheFolders() async throws {
        for sort in LibrarySortOption.allCases {
            for order in SortOrder.allCases {
                let client = try await makeClient()
                let grid = makeGrid(client, "homevideos")
                await grid.loadItems(Query(sortBy: sort.rawValue, sortOrder: order.rawValue))
                XCTAssertEqual(grid.items.map(\.id), ["kids", "top"])
                let calls = await client.calls
                XCTAssertEqual(calls, ["getContents(lib sort:\(sort.rawValue) \(order.rawValue) limit:50 startIndex:0)"])
            }
        }
    }

    /// The A-Z jump loads the rest of this level, folders included.
    func testTheAZJumpLoadsTheRestOfTheLevel() async throws {
        let client = try await makeClient()
        let grid = makeGrid(client, nil, pageSize: 1)
        let query = Query(sortBy: "SortName", sortOrder: "Ascending")
        await grid.loadItems(query)
        XCTAssertEqual(grid.items.map(\.id), ["kids"])
        await grid.loadAllRemainingItems(query)
        XCTAssertEqual(grid.items.map(\.id), ["kids", "top"])
        XCTAssertEqual(LibraryLetters.target(for: "T", in: grid.items, order: .ascending, isAllLoaded: false)?.id, "top")
    }

    /// Movie, show and music libraries, collections and playlists ask for
    /// what they always did.
    func testOtherLibrariesAreUnchanged() async throws {
        let expected = [("movies", "[Movie]"), ("tvshows", "[Series]"), ("music", "nil"), ("musicvideos", "nil"),
                        ("boxsets", "nil"), ("playlists", "nil")]
        for (collectionType, types) in expected {
            let client = try await makeClient()
            await makeGrid(client, collectionType).loadItems(Query(sortBy: "SortName", sortOrder: "Ascending"))
            let calls = await client.calls
            XCTAssertEqual(calls.count, 1)
            XCTAssertTrue(calls[0].hasPrefix("getItems(parentId:lib includeTypes:\(types) "), calls[0])
        }
    }

    // MARK: The request

    func testJellyfinIsAskedForOneLevelInTheChosenOrder() async throws {
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        JellyfinRouteStub.routes["GET /Users/u1/Items"] = (200, #"{"Items":[],"TotalRecordCount":0}"#)
        let client = JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://stub.local")), accessToken: "token", userId: "u1")

        _ = try await client.getContents(of: "lib", sort: ContentsSort(by: "DateCreated", order: "Descending"), limit: 50, startIndex: 0)

        let query = try XCTUnwrap(JellyfinRouteStub.requests("GET", "/Users/u1/Items").first?.query)
        XCTAssertEqual(query["SortBy"], "DateCreated")
        XCTAssertEqual(query["SortOrder"], "Descending")
        for key in ["Recursive", "IncludeItemTypes"] { XCTAssertNil(query[key], key) }
    }
}
