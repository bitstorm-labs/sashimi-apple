import XCTest
@testable import Sashimi

/// Rows that load their own items (Recently Added) reload when Home does
/// (#994), keyed on `contentRevision`; and a watched mark made over Home
/// makes the next return reload.
@MainActor
final class HomeContentRevisionTests: XCTestCase {
    private let suite = "HomeContentRevisionTests-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite) ?? .standard

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func home() async throws -> (HomeViewModel, FakeMediaServerClient) {
        let client = FakeMediaServerClient(kind: .jellyfin, serverURL: URL(string: "https://rev.example"), userId: "user")
        let library = try JSONDecoder().decode(JellyfinLibrary.self, from: Data(#"{"Id":"lib","Name":"Shows","CollectionType":"tvshows"}"#.utf8))
        await client.configure { $0.libraryViews = [library] }
        return (HomeViewModel(client: client, hideStore: ContinueWatchingHideStore(defaults: defaults)), client)
    }

    func testTheFirstLoadDoesNotBumpButEachReloadDoes() async throws {
        let (home, _) = try await home()
        await home.loadContent()
        XCTAssertEqual(home.contentRevision, 0, "rows load themselves on the first load; a bump would load them twice")
        await home.refresh()
        XCTAssertEqual(home.contentRevision, 1)
        await home.refresh()
        XCTAssertEqual(home.contentRevision, 2)
    }

    func testAFailedReloadDoesNotBump() async throws {
        let (home, client) = try await home()
        await home.loadContent()
        await home.refresh()
        await client.configure { $0.error = FakeMediaServerClient.Failure() }
        await home.refresh()
        XCTAssertEqual(home.contentRevision, 1)
    }

    func testAWatchedMarkMakesHomeStale() async throws {
        let (home, _) = try await home()
        await home.loadContent()
        XCTAssertFalse(home.isStale())
        home.markStale()
        XCTAssertTrue(home.isStale())
    }
}
