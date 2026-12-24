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

    private func loader(_ client: FakeMediaServerClient, pageSize: Int = 50) -> LibraryGridLoader {
        LibraryGridLoader(contentsOf: "c", pageSize: pageSize, clientProvider: { client })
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

    /// The list page only knows the active Jellyfin server.
    func testWhatOpensLooksAndSoundsLikeAFolder() throws {
        for type in ["Folder", "PhotoAlbum", "BoxSet"] {
            let container = try item(type)
            XCTAssertEqual(container.placeholderSymbol, "folder", type)
            XCTAssertEqual(container.spokenTitle("Trips"), "Trips, \(try XCTUnwrap(container.type).displayName)", type)
        }
        for type in ["Movie", "Video", "Episode", "Series"] {
            let title = try item(type)
            XCTAssertEqual(title.placeholderSymbol, "photo", type)
            XCTAssertEqual(title.spokenTitle("Trips"), "Trips", type)
        }
    }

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

    // MARK: The request

    /// `Recursive`, or `IncludeItemTypes` alone, makes Jellyfin answer with
    /// everything below; a `SortBy` overrides the collection's own order.
    func testJellyfinIsAskedForOneLevelInItsOwnOrder() async throws {
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        JellyfinRouteStub.routes["GET /Users/u1/Items"] = (200, #"{"Items":[{"Id":"m","Name":"M","Type":"Movie"}],"TotalRecordCount":1}"#)
        let client = JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://stub.local")), accessToken: "token", userId: "u1")

        let response = try await client.getContents(of: "c", limit: 20, startIndex: 40)

        XCTAssertEqual(response.items.map(\.id), ["m"])
        let query = try XCTUnwrap(JellyfinRouteStub.requests("GET", "/Users/u1/Items").first?.query)
        XCTAssertEqual(query["ParentId"], "c")
        XCTAssertEqual(query["ExcludeItemTypes"], "Photo")
        XCTAssertEqual(query["Limit"], "20")
        XCTAssertEqual(query["StartIndex"], "40")
        for key in ["Recursive", "IncludeItemTypes", "SortBy"] { XCTAssertNil(query[key], key) }
    }
}
