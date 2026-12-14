import XCTest
@testable import Sashimi

/// The library A-Z bar jumps to the first item filed under a letter. A grid
/// sorted by name is ordered by the server's sort title, which drops leading
/// articles: "The Ultimate Gift" sits under U, not T. Matching letters
/// against the display name sent T to the first "The ..." title near the top
/// and found nothing at all for U. Both servers sort this way (checked
/// against the owner's Plex and Jellyfin libraries, 2026-12-13).
final class LibraryAlphabetJumpTests: XCTestCase {
    override func setUp() {
        super.setUp()
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
    }

    override func tearDown() {
        JellyfinClient.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
        super.tearDown()
    }

    // MARK: - Plex

    /// A Plex section listing in `sort=titleSort` order. Plex sends
    /// `titleSort` only when it differs from `title`.
    private let plexListing = """
    {"MediaContainer":{"size":7,"totalSize":7,"librarySectionTitle":"Movies","Metadata":[
      {"ratingKey":"1","type":"movie","title":"2001: A Space Odyssey"},
      {"ratingKey":"2","type":"movie","title":"The Abyss","titleSort":"Abyss"},
      {"ratingKey":"3","type":"movie","title":"Batman"},
      {"ratingKey":"4","type":"movie","title":"The Dark Knight","titleSort":"Dark Knight"},
      {"ratingKey":"5","type":"movie","title":"Dune"},
      {"ratingKey":"6","type":"movie","title":"Toy Story"},
      {"ratingKey":"7","type":"movie","title":"The Ultimate Gift","titleSort":"Ultimate Gift"}
    ]}}
    """

    private func plexItems() throws -> [BaseItemDto] {
        let container = try JSONDecoder().decode(
            PlexResponse<PlexMediaContainer>.self, from: Data(plexListing.utf8)
        ).mediaContainer
        return (container.metadata ?? []).map { PlexTranslator.item($0, libraryName: container.librarySectionTitle) }
    }

    func testPlexSortNameIsTitleSortOrTitle() throws {
        let items = try plexItems()
        XCTAssertEqual(items[1].sortName, "Abyss")
        XCTAssertEqual(items[2].sortName, "Batman", "no titleSort: Plex sorts by the title")
    }

    func testPlexJumpUsesTheSortTitle() throws {
        let items = try plexItems()
        XCTAssertEqual(LibraryDetailView.jumpTarget(for: "T", in: items)?.name, "Toy Story")
        XCTAssertEqual(LibraryDetailView.jumpTarget(for: "U", in: items)?.name, "The Ultimate Gift")
        XCTAssertEqual(LibraryDetailView.jumpTarget(for: "D", in: items)?.name, "The Dark Knight")
        XCTAssertEqual(LibraryDetailView.jumpTarget(for: "A", in: items)?.name, "The Abyss")
        XCTAssertEqual(LibraryDetailView.jumpTarget(for: "#", in: items)?.name, "2001: A Space Odyssey")
        XCTAssertNil(LibraryDetailView.jumpTarget(for: "Z", in: items))
    }

    // MARK: - Jellyfin

    /// A Jellyfin `/Items` page sorted by SortName. Jellyfin lowercases the
    /// sort name and zero-pads numbers.
    private let jellyfinPage = """
    {"TotalRecordCount":5,"Items":[
      {"Id":"a","Name":"2001: A Space Odyssey","SortName":"0000002001: a space odyssey"},
      {"Id":"b","Name":"The Abyss","SortName":"abyss"},
      {"Id":"c","Name":"Batman","SortName":"batman"},
      {"Id":"d","Name":"Toy Story","SortName":"toy story"},
      {"Id":"e","Name":"The Ultimate Gift","SortName":"ultimate gift"}
    ]}
    """

    func testJellyfinGridAsksForAndDecodesSortName() async throws {
        JellyfinRouteStub.routes["GET /Users/me/Items"] = (200, jellyfinPage)
        let client = JellyfinClient(
            serverURL: try XCTUnwrap(URL(string: "http://jump-\(UUID().uuidString.lowercased()).local")),
            accessToken: "token", userId: "me"
        )

        let response = try await client.getItems(
            parentId: "lib", includeTypes: [.movie], sortBy: "SortName", sortOrder: "Ascending",
            limit: 50, startIndex: 0, isPlayed: nil, isFavorite: nil
        )

        let request = try XCTUnwrap(JellyfinRouteStub.requests("GET", "/Users/me/Items").last)
        let fields = (request.query["Fields"] ?? "").split(separator: ",").map(String.init)
        XCTAssertTrue(fields.contains("SortName"), "the grid must ask for SortName")
        XCTAssertEqual(response.items[1].sortName, "abyss")

        XCTAssertEqual(LibraryDetailView.jumpTarget(for: "T", in: response.items)?.name, "Toy Story")
        XCTAssertEqual(LibraryDetailView.jumpTarget(for: "U", in: response.items)?.name, "The Ultimate Gift")
        XCTAssertEqual(LibraryDetailView.jumpTarget(for: "#", in: response.items)?.name, "2001: A Space Odyssey")
    }

    // MARK: - Fallback

    func testItemWithoutSortNameFallsBackToName() throws {
        let items = try JSONDecoder().decode(
            ItemsResponse.self,
            from: Data(#"{"TotalRecordCount":2,"Items":[{"Id":"x","Name":"Alien"},{"Id":"y","Name":"Up"}]}"#.utf8)
        ).items
        XCTAssertEqual(LibraryDetailView.jumpTarget(for: "U", in: items)?.name, "Up")
        XCTAssertEqual(LibraryDetailView.jumpTarget(for: "A", in: items)?.name, "Alien")
    }
}
