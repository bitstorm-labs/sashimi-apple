import XCTest
@testable import Sashimi

/// What a collection, folder or playlist opens (#1160), and how its page loads.
@MainActor
final class ContainerPageTests: XCTestCase {
    override func tearDown() {
        JellyfinClient.testURLProtocolClasses = []
        super.tearDown()
    }

    private func item(_ type: String, id: String = "c") throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"\#(id)","Name":"Holidays","Type":"\#(type)"}"#.utf8))
    }

    private func loader(_ client: FakeMediaServerClient, type: ItemType = .boxSet, pageSize: Int = 50) -> LibraryGridLoader {
        LibraryGridLoader(contentsOf: "c", type: type, pageSize: pageSize, clientProvider: { client })
    }

    // MARK: Which page

    func testCollectionsAndFoldersOpenWhatIsInside() throws {
        for type in ["BoxSet", "Folder", "PhotoAlbum", "CollectionFolder"] {
            XCTAssertEqual(ContainerPage.page(for: try item(type), isActiveServer: true, capabilities: .jellyfin), .contents, type)
        }
        for type in ["Movie", "Series", "Season", "Episode", "Video", "MusicAlbum", "Audio", "SomethingNew"] {
            XCTAssertEqual(ContainerPage.page(for: try item(type), isActiveServer: true, capabilities: .jellyfin), .title, type)
        }
    }

    func testWhatOpensLooksAndSoundsLikeAFolder() throws {
        for (type, name) in [("Folder", "Folder"), ("PhotoAlbum", "Folder"), ("BoxSet", "Collection"), ("Playlist", "Playlist")] {
            let container = try item(type)
            XCTAssertEqual(container.placeholderSymbol, "folder", type)
            XCTAssertEqual(container.spokenTitle("Trips"), "Trips, \(name)", type)
        }
        for type in ["Movie", "Video", "Episode", "Series"] {
            let title = try item(type)
            XCTAssertEqual(title.placeholderSymbol, "photo", type)
            XCTAssertEqual(title.spokenTitle("Trips"), "Trips", type)
        }
    }

    /// The list page only knows the active Jellyfin server.
    func testAPlaylistOpensItsListOnTheActiveServerOnly() throws {
        let playlist = try item("Playlist")
        guard case .list(let list) = ContainerPage.page(for: playlist, isActiveServer: true, capabilities: .jellyfin) else {
            return XCTFail("expected the list page")
        }
        XCTAssertEqual(list.id, "c")
        XCTAssertEqual(list.name, "Holidays")
        XCTAssertEqual(ContainerPage.page(for: playlist, isActiveServer: false, capabilities: .jellyfin), .contents)
        XCTAssertEqual(ContainerPage.page(for: playlist, isActiveServer: true, capabilities: .plex), .contents)
    }

    func testAFolderIsNeverOfferedToPlay() throws {
        XCTAssertEqual(ListSpotlight(item: try item("Folder")).action, .none)
        let movie = try item("Movie")
        XCTAssertEqual(ListSpotlight(item: movie).action, .play(movie))
    }

    func testTheSpotlightStartsOnSomethingToPlay() throws {
        let folder = try item("Folder", id: "folder"), video = try item("Video", id: "video")
        XCTAssertEqual(ContainerPage.spotlight(in: [folder, video], pickedId: nil)?.id, "video")
        XCTAssertEqual(ContainerPage.spotlight(in: [folder, video], pickedId: "folder")?.id, "folder")
        XCTAssertEqual(ContainerPage.spotlight(in: [folder], pickedId: nil)?.id, "folder")
        XCTAssertNil(ContainerPage.spotlight(in: [], pickedId: nil))
    }

    // MARK: Links

    func testAPlayLinkToACollectionOpensItsPage() async throws {
        for type in ["BoxSet", "Folder", "PhotoAlbum", "Playlist"] {
            let container = try item(type)
            let destination = await DeepLinkDestination.resolve(.play, item: container, serverID: "s") { [] }
            XCTAssertEqual(destination, .detail(container), type)
        }
        for type in ["Movie", "Series", "Season", "Episode"] {
            let title = try item(type)
            let destination = await DeepLinkDestination.resolve(.play, item: title, serverID: "s") { [] }
            XCTAssertEqual(destination, .play(title, serverID: "s"), type)
        }
    }

    func testALinkToALibraryOpensItsGrid() async throws {
        let library = JellyfinLibrary(id: "c", name: "Home Videos", collectionType: "homevideos", imageTags: nil)
        let item = try item("CollectionFolder")
        for action in [DeepLink.Action.play, .item] {
            let destination = await DeepLinkDestination.resolve(action, item: item, serverID: nil) { [library] }
            XCTAssertEqual(destination, .library(library))
        }
        // Its list didn't come: what is inside still opens.
        let unlisted = await DeepLinkDestination.resolve(.play, item: item, serverID: nil) { throw URLError(.timedOut) }
        XCTAssertEqual(unlisted, .detail(item))
    }

    // MARK: Loading

    func testThePagesOfACollectionInTheServersOrder() async throws {
        let client = FakeMediaServerClient(kind: .jellyfin)
        let all = try ["z", "a", "m"].map { try item("Movie", id: $0) }
        await client.configure { $0.contents = ["c": all] }
        let grid = loader(client, pageSize: 2)

        await grid.loadItems(.contents)
        XCTAssertEqual(grid.items.map(\.id), ["z", "a"])
        XCTAssertEqual(grid.totalCount, 3)
        await grid.loadMoreItems(.contents)

        XCTAssertEqual(grid.items.map(\.id), ["z", "a", "m"])
        XCTAssertFalse(grid.hasMore)
        let calls = await client.calls
        XCTAssertEqual(calls, ["getContents(c limit:2 startIndex:0)", "getContents(c limit:2 startIndex:2)"])
    }

    func testAnEmptyFolderIsEmptyNotFailed() async throws {
        let client = FakeMediaServerClient(kind: .jellyfin)
        await client.configure { $0.contents = ["c": []] }
        let grid = loader(client)
        XCTAssertEqual(ContainerPage.eyebrow(name: "Trips", count: grid.knownCount), "Trips", "not \"0 items\" while loading")
        await grid.loadItems(.contents)
        XCTAssertEqual(ContainerPage.eyebrow(name: "Trips", count: grid.knownCount), "Trips · 0 items")
        XCTAssertTrue(grid.items.isEmpty)
        XCTAssertFalse(grid.isLoading)
        XCTAssertFalse(grid.loadFailed)
        XCTAssertFalse(grid.isGone)
    }

    /// Seen once on a test server: a new collection answered with nothing.
    func testAnEmptyPageCanBeAskedForAgain() async throws {
        let client = FakeMediaServerClient(kind: .jellyfin)
        let movie = try item("Movie", id: "m")
        await client.configure { $0.contents = ["c": []] }
        let grid = loader(client)
        await grid.loadItems(.contents)
        XCTAssertTrue(grid.items.isEmpty)

        await client.configure { $0.contents = ["c": [movie]] }
        await grid.reload(.contents)
        XCTAssertEqual(grid.items.map(\.id), ["m"])
    }

    /// Jellyfin answers a deleted collection's contents with 400 and the
    /// collection itself with 404.
    func testADeletedCollectionIsGone() async throws {
        let client = FakeMediaServerClient(kind: .jellyfin)
        await client.configure { $0.missingItemError = JellyfinError.httpError(statusCode: 404) }
        let grid = loader(client)
        await grid.loadItems(.contents)
        XCTAssertTrue(grid.isGone)
    }

    func testAServerErrorCanBeRetried() async throws {
        let client = FakeMediaServerClient(kind: .jellyfin)
        let collection = try item("BoxSet"), movie = try item("Movie", id: "m")
        await client.configure { $0.items = ["c": collection] }
        let grid = loader(client)
        await grid.loadItems(.contents)
        XCTAssertTrue(grid.loadFailed)
        XCTAssertNil(grid.knownCount)
        XCTAssertFalse(grid.isGone, "it's still there")

        await client.configure { $0.contents = ["c": [movie]] }
        await grid.reload(.contents)
        XCTAssertFalse(grid.loadFailed)
        XCTAssertEqual(grid.items.map(\.id), ["m"])
    }

    /// Only collections and playlists have an order of their own.
    func testAFolderIsAskedForByName() async throws {
        for (type, sort) in [(ItemType.folder, "sort:SortName Ascending "), (.photoAlbum, "sort:SortName Ascending "),
                             (.collectionFolder, "sort:SortName Ascending "), (.boxSet, ""), (.playlist, "")] {
            let client = FakeMediaServerClient(kind: .jellyfin)
            await client.configure { $0.contents = ["c": []] }
            await loader(client, type: type).loadItems(.contents)
            let calls = await client.calls
            XCTAssertEqual(calls, ["getContents(c \(sort)limit:50 startIndex:0)"], type.rawValue)
        }
    }

    private func waitUntilAsked(_ client: FakeMediaServerClient, times: Int = 1) async {
        while await client.waitingCount("getContents") < times { await Task.yield() }
    }

    /// It showed "No Items · 0 items" for a full collection.
    func testACancelledLoadIsNotAnEmptyCollection() async throws {
        let client = FakeMediaServerClient(kind: .jellyfin)
        let movie = try item("Movie", id: "m")
        await client.configure { $0.contents = ["c": [movie]]; $0.holds = ["getContents"] }
        let grid = loader(client)
        let load = Task { await grid.loadItems(.contents) }
        await waitUntilAsked(client)
        load.cancel()
        await client.release("getContents")
        await load.value
        XCTAssertTrue(grid.isLoading)
        XCTAssertNil(grid.knownCount)

        await grid.loadItems(.contents)
        XCTAssertEqual(grid.items.map(\.id), ["m"])
        XCTAssertFalse(grid.isLoading)
    }

    /// SwiftUI may cancel a pull to refresh; the page keeps its titles meanwhile.
    func testARefreshKeepsThePageUntilTheNewOneIsHere() async throws {
        let client = FakeMediaServerClient(kind: .jellyfin)
        let old = try item("Movie", id: "old"), new = try item("Movie", id: "new")
        await client.configure { $0.contents = ["c": [old]] }
        let grid = loader(client)
        await grid.loadItems(.contents)

        await client.configure { $0.contents = ["c": [new, old]]; $0.holds = ["getContents"] }
        let refresh = Task { await grid.refresh(.contents) }
        await waitUntilAsked(client)
        XCTAssertEqual(grid.items.map(\.id), ["old"])
        refresh.cancel()
        await client.release("getContents")
        await refresh.value
        XCTAssertEqual(grid.items.map(\.id), ["new", "old"])
        XCTAssertEqual(grid.knownCount, 2)
    }

    /// A refresh answered before a next page asked for meanwhile: that page
    /// starts where the old list ended, so it must not be added.
    func testScrollingDuringARefreshLeavesNoGap() async throws {
        let client = FakeMediaServerClient(kind: .jellyfin)
        let all = try (1...8).map { try item("Movie", id: "\($0)") }
        await client.configure { $0.contents = ["c": all] }
        let grid = loader(client, pageSize: 2)
        await grid.loadItems(.contents)
        await grid.loadMoreItems(.contents)
        XCTAssertEqual(grid.items.map(\.id), ["1", "2", "3", "4"])

        await client.configure { $0.holds = ["getContents"] }
        let refresh = Task { await grid.refresh(.contents) }
        await waitUntilAsked(client)
        let more = Task { await grid.loadMoreItems(.contents) }
        await waitUntilAsked(client, times: 2)
        await client.releaseFirst("getContents")
        await refresh.value
        await client.release("getContents")
        await more.value
        XCTAssertEqual(grid.items.map(\.id), ["1", "2"])
        XCTAssertFalse(grid.isLoadingMore)

        await grid.loadMoreItems(.contents)
        XCTAssertEqual(grid.items.map(\.id), ["1", "2", "3", "4"])
    }

    func testAFailedRefreshKeepsThePage() async throws {
        let client = FakeMediaServerClient(kind: .jellyfin)
        let collection = try item("BoxSet"), movie = try item("Movie", id: "m")
        await client.configure { $0.contents = ["c": [movie]]; $0.items = ["c": collection] }
        let grid = loader(client)
        await grid.loadItems(.contents)

        await client.configure { $0.contents = [:] }
        await grid.refresh(.contents)
        XCTAssertEqual(grid.items.map(\.id), ["m"])
        XCTAssertFalse(grid.loadFailed)
        XCTAssertFalse(grid.isGone)

        await client.configure { $0.items = [:]; $0.missingItemError = JellyfinError.httpError(statusCode: 404) }
        await grid.refresh(.contents)
        XCTAssertTrue(grid.isGone, "deleted meanwhile")
    }

    // MARK: The request

    /// `Recursive`, or `IncludeItemTypes` alone, makes Jellyfin answer with
    /// everything below; a `SortBy` overrides the collection's own order.
    func testJellyfinIsAskedForOneLevelInItsOwnOrder() async throws {
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        JellyfinRouteStub.routes["GET /Users/u1/Items"] = (200, #"{"Items":[{"Id":"m","Name":"M","Type":"Movie"}],"TotalRecordCount":1}"#)
        let client = JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://stub.local")), accessToken: "token", userId: "u1")

        let response = try await client.getContents(of: "c", sort: nil, limit: 20, startIndex: 40)

        XCTAssertEqual(response.items.map(\.id), ["m"])
        let query = try XCTUnwrap(JellyfinRouteStub.requests("GET", "/Users/u1/Items").first?.query)
        XCTAssertEqual(query["ParentId"], "c")
        XCTAssertEqual(query["ExcludeItemTypes"], "Photo")
        XCTAssertEqual(query["Limit"], "20")
        XCTAssertEqual(query["StartIndex"], "40")
        for key in ["Recursive", "IncludeItemTypes", "SortBy"] { XCTAssertNil(query[key], key) }

        _ = try await client.getContents(of: "f", sort: .inside(.folder), limit: 20, startIndex: 0)
        let folder = try XCTUnwrap(JellyfinRouteStub.requests("GET", "/Users/u1/Items").last?.query)
        XCTAssertEqual(folder["SortBy"], "SortName")
        XCTAssertEqual(folder["SortOrder"], "Ascending")
    }
}
