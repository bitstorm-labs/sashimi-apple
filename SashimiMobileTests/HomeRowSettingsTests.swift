import XCTest
@testable import SashimiMobile

/// apple#422: library rows belong to one server. A single shared list let a
/// switch to another server prune the first server's rows and preferences.
@MainActor
final class HomeRowSettingsTests: XCTestCase {
    private let keys = ["homeRowOrder.server-a", "homeRowOrder.server-b"].flatMap { [$0, "\($0).unlisted"] }

    override func tearDown() async throws {
        await MainActor.run {
            keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        }
    }

    private func library(_ id: String) -> JellyfinLibrary {
        JellyfinLibrary(id: id, name: id, collectionType: nil, imageTags: nil)
    }

    private func libraryIDs(_ settings: HomeRowSettings) -> [String] {
        settings.rows.compactMap { if case .library(let id, _) = $0.type { return id }; return nil }
    }

    func testEachServerKeepsItsOwnLibraryRows() {
        let settings = HomeRowSettings.shared
        let original = settings.serverID
        defer { settings.use(serverID: original) }

        settings.use(serverID: "server-a")
        settings.updateLibraries([library("lib-a")])
        if let index = settings.rows.firstIndex(where: { $0.id == "lib-a" }) {
            settings.toggleRow(at: index)
        }

        settings.use(serverID: "server-b")
        settings.updateLibraries([library("lib-b")])
        XCTAssertEqual(libraryIDs(settings), ["lib-b"], "The other server's rows must not show here")

        settings.use(serverID: "server-a")
        XCTAssertEqual(libraryIDs(settings), ["lib-a"], "Switching away must not prune this server's rows")
        XCTAssertEqual(settings.rows.first { $0.id == "lib-a" }?.isEnabled, false,
                       "The server's own preferences survive a round trip")
    }

    private func save(_ rows: [HomeRowConfig]) throws {
        UserDefaults.standard.set(try JSONEncoder().encode(rows), forKey: "homeRowOrder.server-a")
    }

    private func savedIDs() throws -> [String] {
        let data = try XCTUnwrap(UserDefaults.standard.data(forKey: "homeRowOrder.server-a"))
        return try JSONDecoder().decode([HomeRowConfig].self, from: data).map(\.id)
    }

    /// #1163: Music is no longer listed. Its saved row stays saved, in its
    /// place, but isn't a row any more, on the next launch either.
    func testAMusicRowIsKeptSavedButNotShown() throws {
        let settings = HomeRowSettings.shared
        let original = settings.serverID
        defer { settings.use(serverID: original) }
        let saved: [HomeRowConfig] = [
            .init(type: .library(id: "tv", name: "TV"), isEnabled: true),
            .init(type: .library(id: "music", name: "Music"), isEnabled: false),
            .init(type: .builtIn(.channels), isEnabled: true),
            .init(type: .library(id: "movies", name: "Movies"), isEnabled: true),
            .init(type: .builtIn(.continueWatching), isEnabled: true),
            .init(type: .builtIn(.requests), isEnabled: true)
        ]
        let shown = ["tv", "channels", "movies", "continue_watching", "requests"]
        try save(saved)
        settings.use(serverID: "server-a")

        settings.updateLibraries([library("movies"), library("tv")])
        XCTAssertEqual(settings.rows.map(\.id), shown, "the rest keep their order")
        XCTAssertEqual(try savedIDs(), saved.map(\.id), "the saved entry stays")

        settings.toggleRow(at: 0)
        XCTAssertEqual(try savedIDs(), saved.map(\.id), "and survives another change")

        settings.loadRows()
        XCTAssertEqual(settings.rows.map(\.id), shown, "no music row on the next launch, before the server answers")

        settings.updateLibraries([library("movies"), library("tv"), library("music")])
        XCTAssertEqual(settings.rows.map(\.id), saved.map(\.id), "listed again, it is back where it was")
        XCTAssertEqual(settings.rows.first { $0.id == "music" }?.isEnabled, false)
    }

    func testAServerWithOnlyMusicHasNoLibraryRows() throws {
        let settings = HomeRowSettings.shared
        let original = settings.serverID
        defer { settings.use(serverID: original) }
        try save([.init(type: .library(id: "music", name: "Music"), isEnabled: true)])
        settings.use(serverID: "server-a")
        settings.updateLibraries([])
        XCTAssertEqual(libraryIDs(settings), [])
        XCTAssertEqual(try savedIDs().filter { $0 == "music" }, ["music"])
    }

    /// A subscribed list that hasn't loaded keeps its row as the user left it
    /// (#1174); one that is gone loses it.
    func testAListThatHasNotLoadedKeepsItsRow() {
        let settings = HomeRowSettings.shared
        let original = settings.serverID
        defer { settings.use(serverID: original) }
        settings.use(serverID: "server-a")
        let row = HomeRowConfig(type: .list(id: "L", title: "From Marge: List L"), isEnabled: false)
        settings.rows.insert(row, at: 0)

        settings.updateWithLists([], titles: [:], keeping: ["L", "never had a row"])
        XCTAssertEqual(settings.rows.first, row)
        XCTAssertEqual(settings.rows.filter { if case .list = $0.type { return true }; return false }, [row])

        settings.updateWithLists([], titles: [:])
        XCTAssertFalse(settings.rows.contains(row))
    }
}
