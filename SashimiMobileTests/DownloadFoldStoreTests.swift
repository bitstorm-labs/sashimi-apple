import XCTest
@testable import SashimiMobile

/// #1220: what is folded in Downloads is kept per server and user.
@MainActor
final class DownloadFoldStoreTests: XCTestCase {
    private static let suiteName = "DownloadFoldStoreTests"
    private var defaults: UserDefaults!
    private var user = "ada"

    override func setUp() async throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: Self.suiteName))
        defaults.removePersistentDomain(forName: Self.suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: Self.suiteName)
    }

    private func store() -> DownloadFoldStore {
        DownloadFoldStore(defaults: defaults) { [unowned self] _ in user }
    }

    private func show(seasons: [Int?], server: String? = "srv") throws -> DownloadGroup {
        let items = seasons.map {
            DownloadedItem(
                itemId: "\($0 ?? -1)", name: "e", itemType: .episode, quality: .high,
                serverID: server, seasonNumber: $0, episodeNumber: 1, seriesId: "show"
            )
        }
        return try XCTUnwrap(DownloadGroup.groups(items).first)
    }

    func testItOutlivesARestartForThatUserAndServerOnly() throws {
        let show = try show(seasons: [1, 2])
        let first = store()
        first.toggle(show.seasons[0], in: show)

        let restarted = store()
        XCTAssertTrue(restarted.isFolded(show.seasons[0], in: show))
        XCTAssertFalse(restarted.isFolded(show.seasons[1], in: show))
        XCTAssertFalse(restarted.isFolded(show))
        let elsewhere = try self.show(seasons: [1, 2], server: "other")
        XCTAssertFalse(restarted.isFolded(elsewhere.seasons[0], in: elsewhere))
        user = "bo"
        XCTAssertFalse(restarted.isFolded(show.seasons[0], in: show))
    }

    /// Season 2's last episode is deleted: season 1 loses its row, not its fold.
    func testAFoldedSeasonStaysFoldedWhenItIsTheOnlyOneLeft() throws {
        let both = try show(seasons: [1, 2]), one = try show(seasons: [1])
        let store = store()
        store.toggle(both.seasons[0], in: both)
        XCTAssertTrue(store.isFolded(one))
        store.toggle(one)
        XCTAssertFalse(store.isFolded(one))
        XCTAssertFalse(store.isFolded(both.seasons[0], in: both))
    }

    func testAShowFoldedWithOneSeasonStaysFoldedWithTwo() throws {
        let store = store()
        store.toggle(try show(seasons: [1]))
        XCTAssertTrue(store.isFolded(try show(seasons: [1, 2])))
    }

    func testARemovedServerTakesItsFoldsWithIt() throws {
        let store = store()
        let kept = try show(seasons: [1], server: "other")
        store.toggle(try show(seasons: [1]))
        store.toggle(kept)
        store.removeAll(serverID: "srv")
        XCTAssertFalse(store.isFolded(try show(seasons: [1])))
        XCTAssertTrue(DownloadFoldStore(defaults: defaults) { [unowned self] _ in user }.isFolded(kept))
        store.removeAll()
        XCTAssertFalse(store.isFolded(kept))
    }
}
