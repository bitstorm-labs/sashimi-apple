import XCTest
@testable import Sashimi

/// The saved Home row layout (`homeScreenRowOrder`) is one list for every
/// saved server (#994). Loading a server, or a load that came back empty,
/// used to prune the other libraries' rows, so a hidden row came back shown
/// and lost its place once anything saved.
@MainActor
final class HomeRowsAcrossServersTests: XCTestCase {
    private let suite = "HomeRowsAcrossServersTests-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite) ?? .standard

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private let serverA = [
        JellyfinLibrary(id: "a-movies", name: "Movies", collectionType: "movies", imageTags: nil),
        JellyfinLibrary(id: "a-tv", name: "TV Shows", collectionType: "tvshows", imageTags: nil)
    ]
    private let serverB = [
        JellyfinLibrary(id: "b-films", name: "Films", collectionType: "movies", imageTags: nil)
    ]

    /// Server A's layout as the user left it: TV Shows hidden and moved
    /// above Movies.
    private func customisedOnServerA() -> HomeScreenSettings {
        let settings = HomeScreenSettings(defaults: defaults)
        settings.updateWithLibraries(serverA)
        if let tv = settings.rowConfigs.first(where: { $0.libraryId == "a-tv" }) {
            settings.toggleVisibility(for: tv)
        }
        var rows = settings.rowConfigs
        if let tvIndex = rows.firstIndex(where: { $0.libraryId == "a-tv" }),
           let moviesIndex = rows.firstIndex(where: { $0.libraryId == "a-movies" }) {
            let row = rows.remove(at: tvIndex)
            rows.insert(row, at: moviesIndex)
        }
        settings.rowConfigs = rows
        settings.saveSettings()
        return settings
    }

    private func libraryRows(_ settings: HomeScreenSettings) -> [String] {
        settings.rowConfigs.compactMap(\.libraryId)
    }

    func testSwitchingServersKeepsTheOtherServersLayout() {
        let settings = customisedOnServerA()
        XCTAssertEqual(libraryRows(settings), ["a-tv", "a-movies"])

        // Switch to server B and change something there, which saves.
        settings.updateWithLibraries(serverB)
        let films = settings.rowConfigs.first { $0.libraryId == "b-films" }
        if let films { settings.toggleVisibility(for: films) }

        // Back on server A, in a fresh launch.
        let reopened = HomeScreenSettings(defaults: defaults)
        reopened.updateWithLibraries(serverA)
        XCTAssertEqual(libraryRows(reopened), ["a-tv", "a-movies"], "server A's order survives a visit to B")
        XCTAssertEqual(reopened.rowConfigs.first { $0.libraryId == "a-tv" }?.isVisible, false, "and so does its hidden row")
    }

    /// A Home load that failed reports no libraries; that is not "the server
    /// has none".
    func testAnEmptyLoadDoesNotDropTheSavedRows() {
        let settings = customisedOnServerA()

        settings.updateWithLibraries([])
        settings.updateWithLibraries(serverA)

        XCTAssertEqual(libraryRows(settings), ["a-tv", "a-movies"])
        XCTAssertEqual(settings.rowConfigs.first { $0.libraryId == "a-tv" }?.isVisible, false)
    }

    /// The same, when something saves while the load is failing.
    func testAnEmptyLoadThenASaveDoesNotDropTheSavedRows() {
        let settings = customisedOnServerA()

        settings.updateWithLibraries([])
        settings.saveSettings()

        let reopened = HomeScreenSettings(defaults: defaults)
        reopened.updateWithLibraries(serverA)
        XCTAssertEqual(libraryRows(reopened), ["a-tv", "a-movies"])
        XCTAssertEqual(reopened.rowConfigs.first { $0.libraryId == "a-tv" }?.isVisible, false)
    }
}
