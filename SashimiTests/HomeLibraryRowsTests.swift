import SwiftUI
import XCTest
@testable import Sashimi

/// tvOS Home draws a library row only once `HomeScreenSettings` has its
/// config. The configs must follow the libraries as soon as they're
/// published, not when the whole Home load ends: otherwise one slow
/// library's latest items keep every new library row hidden (first launch,
/// a new library, a new Plex server). Review round 2, #942.
@MainActor
final class HomeLibraryRowsTests: XCTestCase {
    private let key = "homeScreenRowOrder"
    private var savedRows: Data?
    private var savedConfigs: [HomeRowConfig] = []

    override func setUp() {
        super.setUp()
        savedRows = UserDefaults.standard.data(forKey: key)
        savedConfigs = HomeScreenSettings.shared.rowConfigs
        UserDefaults.standard.removeObject(forKey: key)
        HomeScreenSettings.shared.rowConfigs = []
    }

    override func tearDown() {
        HomeScreenSettings.shared.rowConfigs = savedConfigs
        UserDefaults.standard.set(savedRows, forKey: key)
        super.tearDown()
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    func testLibraryRowsGetTheirConfigWhileASlowLibraryIsStillLoading() async throws {
        let fake = FakeMediaServerClient(kind: .jellyfin, serverURL: URL(string: "https://rows.example"), userId: "user-rows")
        let fast = try decode(JellyfinLibrary.self, #"{"Id":"lib-fast","Name":"Movies","CollectionType":"movies"}"#)
        let slow = try decode(JellyfinLibrary.self, #"{"Id":"lib-slow","Name":"Shows","CollectionType":"tvshows"}"#)
        await fake.configure {
            $0.libraryViews = [fast, slow]
            $0.holdLatestFor = ["lib-slow"]
        }
        let viewModel = HomeViewModel(client: fake)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        window.rootViewController = UIHostingController(
            rootView: HomeView(viewModel: viewModel).environmentObject(SessionManager(restoreOnLaunch: false))
        )
        window.makeKeyAndVisible()

        let started = Date()
        func libraryRows() -> Set<String> {
            Set(HomeScreenSettings.shared.rowConfigs.compactMap(\.libraryId))
        }
        // Wait on this Home's own libraries: the shared settings alone can be
        // filled by a Home an earlier run left loading (the nightly repeats
        // each test, and the repeat failed in under a second).
        // The slow library stays held until the test lets it go, so the time
        // limits here only end a hang.
        while viewModel.libraries.isEmpty || libraryRows().isEmpty, Date().timeIntervalSince(started) < 30 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(viewModel.libraries.map(\.id), ["lib-fast", "lib-slow"])
        XCTAssertTrue(viewModel.isLoading, "the slow library is still loading")
        XCTAssertEqual(libraryRows(), ["lib-fast", "lib-slow"], "rows have their config while the load runs")

        // Let this Home finish and take it down, so it writes nothing to the
        // shared settings after tearDown restores them.
        await fake.configure { $0.holdLatestFor = [] }
        while viewModel.isLoading, Date().timeIntervalSince(started) < 60 {
            try await Task.sleep(for: .milliseconds(20))
        }
        window.rootViewController = nil
        window.isHidden = true
    }
}
