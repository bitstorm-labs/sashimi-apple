import XCTest
@testable import Sashimi

/// Continue Watching is one row of Home, not Home (#994): when only its
/// requests fail, the libraries and the hero still load.
@MainActor
final class HomeContinueWatchingFailureTests: XCTestCase {
    private let suite = "HomeContinueWatchingFailureTests-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite) ?? .standard

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    private func client() throws -> FakeMediaServerClient {
        FakeMediaServerClient(kind: .jellyfin, serverURL: URL(string: "https://home.example"), userId: "user")
    }

    func testAFailingContinueWatchingRowStillLoadsTheLibrariesAndHero() async throws {
        let client = try client()
        let library = try decode(JellyfinLibrary.self, #"{"Id":"lib","Name":"Movies","CollectionType":"movies"}"#)
        let latest = try decode(BaseItemDto.self, #"{"Id":"new","Name":"New","Type":"Movie"}"#)
        await client.configure {
            $0.libraryViews = [library]
            $0.latestMedia = [latest]
            $0.continueWatchingError = FakeMediaServerClient.Failure()
        }
        let home = HomeViewModel(client: client, hideStore: ContinueWatchingHideStore(defaults: defaults))
        await home.loadContent()

        XCTAssertNil(home.error, "one failed row is not a failed Home")
        XCTAssertEqual(home.libraries.map(\.id), ["lib"])
        XCTAssertEqual(home.heroItems.map(\.id), ["new"])
        XCTAssertTrue(home.continueWatchingItems.isEmpty)
        XCTAssertFalse(home.isLoading)
    }

    /// A refresh whose Continue Watching fails keeps the row it had rather
    /// than blanking it.
    func testAFailedRefreshKeepsTheLastContinueWatchingRow() async throws {
        let client = try client()
        let library = try decode(JellyfinLibrary.self, #"{"Id":"lib","Name":"Movies","CollectionType":"movies"}"#)
        let resume = try decode(BaseItemDto.self, #"{"Id":"m1","Name":"Movie","Type":"Movie","UserData":{"PlaybackPositionTicks":100}}"#)
        await client.configure {
            $0.libraryViews = [library]
            $0.resumeItems = [resume]
        }
        let home = HomeViewModel(client: client, hideStore: ContinueWatchingHideStore(defaults: defaults))
        await home.loadContent()
        XCTAssertEqual(home.continueWatchingItems.map(\.id), ["m1"])

        await client.configure { $0.continueWatchingError = FakeMediaServerClient.Failure() }
        await home.refresh()

        XCTAssertNil(home.error)
        XCTAssertEqual(home.continueWatchingItems.map(\.id), ["m1"])
        XCTAssertEqual(home.libraries.map(\.id), ["lib"])
    }
}
