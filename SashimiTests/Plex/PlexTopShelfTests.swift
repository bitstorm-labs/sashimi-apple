import XCTest
@testable import Sashimi

/// Fix wave item 6: Plex has no Top Shelf (capabilities.topShelf is false),
/// and its activation removes the legacy serverURL the Jellyfin writer
/// needs, so the writer used to return early and leave the last Jellyfin
/// account's rows on the Top Shelf.
@MainActor
final class PlexTopShelfTests: XCTestCase {
    private let key = "continueWatchingItems"
    private var group: UserDefaults? { UserDefaults(suiteName: "group.com.mondominator.sashimi") }
    private var savedItems: Any?
    private var savedServerURL: Any?

    override func setUp() async throws {
        try await super.setUp()
        savedItems = group?.object(forKey: key)
        savedServerURL = UserDefaults.standard.object(forKey: "serverURL")
        group?.set([["id": "stale-jellyfin-row", "name": "Old"]], forKey: key)
        UserDefaults.standard.removeObject(forKey: "serverURL")
    }

    override func tearDown() async throws {
        if let savedItems { group?.set(savedItems, forKey: key) } else { group?.removeObject(forKey: key) }
        if let savedServerURL {
            UserDefaults.standard.set(savedServerURL, forKey: "serverURL")
        } else {
            UserDefaults.standard.removeObject(forKey: "serverURL")
        }
        try await super.tearDown()
    }

    private var topShelfRows: [[String: Any]]? { group?.array(forKey: key) as? [[String: Any]] }

    func testPlexHomeLoadEmptiesTheTopShelf() async throws {
        let fake = FakeMediaServerClient(kind: .plex)
        let movie = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"m1","Name":"m","Type":"Movie"}"#.utf8))
        await fake.configure { $0.continueWatching = [movie] }
        let model = HomeViewModel(client: fake)

        await model.loadContent()

        XCTAssertEqual(topShelfRows?.count, 0, "no Jellyfin rows left, and no Plex rows written")
    }
}
