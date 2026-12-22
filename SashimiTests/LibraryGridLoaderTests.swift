import XCTest
@testable import Sashimi

/// The library grid's paging against a scripted client (#994): a sort or
/// filter change while a page is in flight.
@MainActor
final class LibraryGridLoaderTests: XCTestCase {
    private let byName = LibraryGridLoader.Query(sortBy: "SortName", sortOrder: "Ascending", isPlayed: nil, isFavorite: nil)
    private let byDate = LibraryGridLoader.Query(sortBy: "DateCreated", sortOrder: "Descending", isPlayed: nil, isFavorite: nil)

    private func items(_ ids: [String], total: Int) throws -> ItemsResponse {
        let json = ids.map { "{\"Id\":\"\($0)\",\"Name\":\"\($0)\",\"Type\":\"Movie\"}" }.joined(separator: ",")
        return try JSONDecoder().decode(ItemsResponse.self, from: Data("{\"Items\":[\(json)],\"TotalRecordCount\":\(total)}".utf8))
    }

    private func loader(_ client: FakeMediaServerClient) -> LibraryGridLoader {
        LibraryGridLoader(parentId: "lib", includeTypes: [.movie], pageSize: 2,
                          clientProvider: { client }, showError: { _ in })
    }

    /// A page that comes back after the sort changed is dropped -- and must
    /// still clear `isLoadingMore`, or paging stops for good and the bottom
    /// spinner never goes away.
    func testAStaleNextPageStillEndsTheLoadingState() async throws {
        let client = FakeMediaServerClient()
        let first = try items(["a", "b"], total: 4)
        let stalePage = try items(["c", "d"], total: 4)
        let resorted = try items(["d", "c"], total: 4)
        await client.configure {
            $0.itemsScript = [(.zero, first), (.milliseconds(300), stalePage), (.zero, resorted)]
        }
        let grid = loader(client)
        await grid.loadItems(byName)

        let paging = Task { await grid.loadMoreItems(byName) }
        try await Task.sleep(for: .milliseconds(50))
        await grid.reload(byDate)
        await paging.value

        XCTAssertEqual(grid.items.map(\.id), ["d", "c"], "the stale page is dropped")
        XCTAssertFalse(grid.isLoadingMore, "a dropped page must not leave paging switched off")
    }

    /// Same for the A-Z jump's "load the rest" fetch.
    func testAStaleRemainderStillEndsTheLoadingState() async throws {
        let client = FakeMediaServerClient()
        let first = try items(["a", "b"], total: 4)
        let staleRest = try items(["c", "d"], total: 4)
        let resorted = try items(["d", "c"], total: 4)
        await client.configure {
            $0.itemsScript = [(.zero, first), (.milliseconds(300), staleRest), (.zero, resorted)]
        }
        let grid = loader(client)
        await grid.loadItems(byName)

        let jump = Task { await grid.loadAllRemainingItems(byName) }
        try await Task.sleep(for: .milliseconds(50))
        await grid.reload(byDate)
        await jump.value

        XCTAssertFalse(grid.isLoadingMore)
    }

    /// Two quick Sort presses: the first request answers last. The grid must
    /// show the second ordering, not whichever answer landed last.
    func testTheOlderOfTwoReloadsCannotOverwriteTheNewer() async throws {
        let client = FakeMediaServerClient()
        let initial = try items(["a", "b"], total: 2)
        let oldOrder = try items(["a", "b"], total: 2)
        let newOrder = try items(["b", "a"], total: 2)
        await client.configure {
            $0.itemsScript = [(.zero, initial), (.milliseconds(300), oldOrder), (.zero, newOrder)]
        }
        let grid = loader(client)
        await grid.loadItems(byName)

        let firstPress = Task { await grid.reload(byName) }
        try await Task.sleep(for: .milliseconds(50))
        await grid.reload(byDate)
        await firstPress.value

        XCTAssertEqual(grid.items.map(\.id), ["b", "a"], "the newer sort's answer stays")
        XCTAssertFalse(grid.isLoading)
    }

    /// An item added on the server between two pages pushes the last one onto
    /// the next page as well: shown once, and paging still moves on.
    func testAnItemOnTwoPagesIsShownOnce() async throws {
        let client = FakeMediaServerClient()
        let pages = [try items(["a", "b"], total: 5), try items(["b", "c"], total: 5), try items(["d"], total: 5)]
        await client.configure { $0.itemsScript = pages.map { (.zero, $0) } }
        let grid = loader(client)
        await grid.loadItems(byName)
        await grid.loadMoreItems(byName)
        await grid.loadMoreItems(byName)

        XCTAssertEqual(grid.items.map(\.id), ["a", "b", "c", "d"])
        XCTAssertFalse(grid.hasMore)
    }

    /// Two of the loaded unwatched titles were watched since: the server's
    /// list is two shorter, so "from 2" is really the fifth title.
    func testMarkingItemsWatchedSkipsNothingInTheUnwatchedFilter() async throws {
        let client = FakeMediaServerClient()
        let unwatched = LibraryGridLoader.Query(sortBy: "SortName", sortOrder: "Ascending", isPlayed: false, isFavorite: nil)
        let first = try items(["a", "b"], total: 6)
        let afterTheGap = try items(["d", "e", "f"], total: 4)
        let fromTheStart = try items(["c", "d", "e"], total: 4)
        await client.configure { $0.itemsScript = [(.zero, first), (.zero, afterTheGap), (.zero, fromTheStart)] }
        let grid = loader(client)
        await grid.loadItems(unwatched)
        await grid.loadMoreItems(unwatched)

        XCTAssertEqual(grid.items.map(\.id), ["a", "b", "c", "d", "e"], "c must not be skipped")
        XCTAssertTrue(grid.hasMore)
    }

    /// The A-Z jump loads the rest in one go. With one title watched since,
    /// the page steps back to join up and must still reach the end.
    func testTheJumpReachesTheEndAfterATitleLeftTheFilter() async throws {
        let client = FakeMediaServerClient()
        let unwatched = LibraryGridLoader.Query(sortBy: "SortName", sortOrder: "Ascending", isPlayed: false, isFavorite: nil)
        // a to h; "a" is watched after the first page.
        let first = try items(["a", "b"], total: 8)
        let noJoin = try items(["c", "d", "e", "f", "g", "h"], total: 7)
        let whole = try items(["b", "c", "d", "e", "f", "g", "h"], total: 7)
        await client.configure { $0.itemsScript = [(.zero, first), (.zero, noJoin), (.zero, whole)] }
        let grid = loader(client)
        await grid.loadItems(unwatched)
        await grid.loadAllRemainingItems(unwatched)

        let calls = await client.calls
        let last = try XCTUnwrap(calls.last)
        XCTAssertTrue(last.contains("limit:8 startIndex:0 "), "as far as the first try reached: \(last)")
        XCTAssertEqual(grid.items.map(\.id), ["a", "b", "c", "d", "e", "f", "g", "h"])
        XCTAssertFalse(grid.hasMore)
    }

    /// Deleted from its detail page: gone from the grid, and the next page
    /// starts one earlier.
    func testADeletedTitleLeavesTheGrid() async throws {
        for gone in [JellyfinError.httpError(statusCode: 404), PlexError.httpStatus(404)] as [Error] {
            let client = FakeMediaServerClient()
            let first = try items(["a", "b"], total: 4)
            let next = try items(["c", "d"], total: 3)
            await client.configure { $0.itemsScript = [(.zero, first), (.zero, next)] }
            let grid = loader(client)
            await grid.loadItems(byName)

            await client.configure { $0.error = gone }
            await grid.refreshItem(id: "a")
            XCTAssertEqual(grid.items.map(\.id), ["b"])
            XCTAssertEqual(grid.totalCount, 3)

            await client.configure { $0.error = nil }
            await grid.loadMoreItems(byName)
            let calls = await client.calls
            XCTAssertTrue(calls.last?.contains("startIndex:1 ") == true)
            XCTAssertEqual(grid.items.map(\.id), ["b", "c", "d"])
        }
    }

    func testATitleStaysWhenItsRefreshFailsForAnotherReason() async throws {
        let client = FakeMediaServerClient()
        let first = try items(["a", "b"], total: 2)
        await client.configure { $0.itemsResponse = first }
        let grid = loader(client)
        await grid.loadItems(byName)
        for error in [JellyfinError.httpError(statusCode: 500), PlexError.network, FakeMediaServerClient.Failure()] as [Error] {
            await client.configure { $0.error = error }
            await grid.refreshItem(id: "a")
            XCTAssertEqual(grid.items.map(\.id), ["a", "b"])
        }
    }

    /// Two loads of the first page (the page appearing twice): the one that
    /// fails last must not cover the grid with the error.
    func testALateFailureDoesNotCoverALoadedGrid() async throws {
        let client = FakeMediaServerClient()
        let page = try items(["a", "b"], total: 2)
        await client.configure { $0.itemsScript = [(.milliseconds(200), page)]; $0.itemsResponse = page }
        let grid = loader(client)
        let slow = Task { await grid.loadItems(byName) }
        try await Task.sleep(for: .milliseconds(50))
        await client.configure { $0.error = FakeMediaServerClient.Failure() }
        await grid.loadItems(byName)
        XCTAssertTrue(grid.loadFailed)
        await slow.value
        XCTAssertFalse(grid.loadFailed)
        XCTAssertEqual(grid.items.map(\.id), ["a", "b"])
    }

    /// A page from the old order, still in flight, must not hold up paging in
    /// the new one.
    func testTheNewOrderPagesWhileAnOldPageIsStillInFlight() async throws {
        let client = FakeMediaServerClient()
        let first = try items(["a", "b"], total: 4)
        let stale = try items(["c", "d"], total: 4)
        let resorted = try items(["d", "c"], total: 4)
        let resortedNext = try items(["b", "a"], total: 4)
        await client.configure {
            $0.itemsScript = [(.zero, first), (.milliseconds(300), stale), (.zero, resorted), (.zero, resortedNext)]
        }
        let grid = loader(client)
        await grid.loadItems(byName)
        let paging = Task { await grid.loadMoreItems(byName) }
        try await Task.sleep(for: .milliseconds(50))
        await grid.reload(byDate)
        await grid.loadMoreItems(byDate)
        await paging.value

        XCTAssertEqual(grid.items.map(\.id), ["d", "c", "b", "a"])
    }

    /// A failed first page is not an empty library: the view needs the flag to
    /// offer Retry, and a successful reload must clear it.
    func testAFailedFirstPageIsFlaggedAndRetryClearsIt() async throws {
        let client = FakeMediaServerClient()
        await client.configure { $0.error = FakeMediaServerClient.Failure() }
        let grid = loader(client)
        await grid.loadItems(byName)
        XCTAssertTrue(grid.loadFailed)
        XCTAssertTrue(grid.items.isEmpty)

        let page = try items(["a", "b"], total: 2)
        await client.configure { $0.error = nil; $0.itemsResponse = page }
        await grid.reload(byName)
        XCTAssertFalse(grid.loadFailed)
        XCTAssertEqual(grid.items.map(\.id), ["a", "b"])
    }
}
