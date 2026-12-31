import XCTest
@testable import Sashimi

/// All / Available on the Watchlist page (#1267).
@MainActor
final class WatchlistFilterTests: XCTestCase {
    private let base = "/SashimiLists/Watchlist"
    private var defaults = UserDefaults.standard

    override func setUp() async throws {
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        defaults = SeerrFixtures.defaults()
    }

    override func tearDown() async throws {
        JellyfinClient.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
    }

    // MARK: The filter

    private func tile(_ id: String, itemId: String? = nil, tag: Watchlist.MissingTag? = .notOnServer) -> WatchlistTile {
        WatchlistTile(
            entry: WatchlistEntry(id: id, kind: .movie, title: "Title \(id)", ids: WatchlistIds(tmdb: "1"), itemId: itemId),
            libraryItem: nil, missingTag: tag)
    }

    private var mixed: [WatchlistTile] {
        [tile("a"), tile("b", itemId: "i1"), tile("c", tag: .requested), tile("d", itemId: "i2")]
    }
    private var allOnServer: [WatchlistTile] { [tile("a", itemId: "i1"), tile("b", itemId: "i2")] }
    private var noneOnServer: [WatchlistTile] { [tile("a"), tile("b", tag: .requested)] }

    func testAvailableKeepsWhatTheServerHasInItsOrder() {
        XCTAssertEqual(WatchlistFilter.available.shown(mixed).map(\.id), ["b", "d"])
        XCTAssertEqual(WatchlistFilter.available.shown(mixed.reversed()).map(\.id), ["d", "b"])
        XCTAssertEqual(WatchlistFilter.available.shown(allOnServer).map(\.id), ["a", "b"])
        XCTAssertEqual(WatchlistFilter.available.shown(noneOnServer), [], "a requested title isn't there yet")
        XCTAssertEqual(WatchlistFilter.available.shown([]), [])
    }

    func testAllKeepsEverything() {
        XCTAssertEqual(WatchlistFilter.all.shown(mixed), mixed)
    }

    func testTheChoiceIsOfferedForBothKindsOrToTurnItOff() {
        XCTAssertTrue(WatchlistFilter.all.isOffered(for: mixed))
        XCTAssertFalse(WatchlistFilter.all.isOffered(for: allOnServer))
        XCTAssertFalse(WatchlistFilter.all.isOffered(for: noneOnServer))
        XCTAssertTrue(WatchlistFilter.available.isOffered(for: mixed))
        XCTAssertTrue(WatchlistFilter.available.isOffered(for: allOnServer))
        XCTAssertTrue(WatchlistFilter.available.isOffered(for: noneOnServer))
        for filter in WatchlistFilter.allCases { XCTAssertFalse(filter.isOffered(for: [])) }
    }

    func testTheCountLine() {
        XCTAssertEqual(WatchlistFilter.all.countLine(for: mixed), "4 titles")
        XCTAssertEqual(WatchlistFilter.available.countLine(for: mixed), "2 of 4 titles")
        XCTAssertEqual(WatchlistFilter.available.countLine(for: allOnServer), "2 of 2 titles")
        XCTAssertEqual(WatchlistFilter.available.countLine(for: noneOnServer), "0 of 2 titles")
        XCTAssertEqual(WatchlistFilter.available.countLine(for: [tile("a", itemId: "i1")]), "1 of 1 title")
        XCTAssertEqual(WatchlistFilter.available.countLine(for: []), "0 titles")
    }

    func testTheSpotlightStaysOnATitleThatIsShown() {
        let shown = WatchlistFilter.available.shown(mixed)
        XCTAssertEqual(WatchlistFilter.spotlight("d", in: shown)?.id, "d")
        XCTAssertEqual(WatchlistFilter.spotlight("c", in: shown)?.id, "b")
        XCTAssertEqual(WatchlistFilter.spotlight(nil, in: shown)?.id, "b")
        XCTAssertNil(WatchlistFilter.spotlight("c", in: []))
    }

    func testTheButtonSaysWhatPressingDoes() {
        XCTAssertEqual(WatchlistFilter.all.switchTitle, "Available Only")
        XCTAssertEqual(WatchlistFilter.available.switchTitle, "Show All")
    }

    func testTheChoiceIsNotASyncedSetting() {
        XCTAssertFalse(SettingsSync.keys.contains { $0.name == WatchlistFilter.defaultsKey })
    }

    // MARK: The page's model

    private func entry(_ id: String, itemId: String? = nil) -> String {
        let item = itemId.map { #","itemId":"\#($0)""# } ?? ""
        return #"{"id":"\#(id)","type":"Movie","title":"Title \#(id)","tmdbId":"1"\#(item)}"#
    }

    private func list(_ entries: [String]) -> (Int, String) {
        (200, #"{"cardDismissed":true,"entries":[\#(entries.joined(separator: ","))]}"#)
    }

    private func serveItems(_ ids: [String]) {
        let items = ids.map { #"{"Id":"\#($0)","Name":"Item \#($0)","Type":"Movie"}"# }.joined(separator: ",")
        JellyfinRouteStub.routes["GET /Users/me/Items"] = (200, #"{"Items":[\#(items)],"TotalRecordCount":\#(ids.count)}"#)
    }

    private func makeModel() throws -> WatchlistPageViewModel {
        let client = JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://filter.stub")), accessToken: "t", userId: "me")
        let service = WatchlistService(client: client)
        let seerr = SeerrSession(defaults: SeerrFixtures.defaults(), credentials: InMemorySeerrCredentials(), pollInterval: .zero,
                                 plexAccount: FakePlexAccount())
        return WatchlistPageViewModel(
            store: WatchlistStore(service: service), service: service, seerr: seerr,
            features: SashimiListsFeatures(service: service, seerr: seerr), defaults: defaults)
    }

    private func loadedModel() async throws -> WatchlistPageViewModel {
        JellyfinRouteStub.routes["GET \(base)"] = list([entry("a"), entry("b", itemId: "i1"), entry("c"), entry("d", itemId: "i2")])
        serveItems(["i1", "i2"])
        let model = try makeModel()
        await model.load()
        return model
    }

    func testFilteringAsksTheServerForNothing() async throws {
        let model = try await loadedModel()
        XCTAssertEqual(model.shownTiles.map(\.id), ["a", "b", "c", "d"])
        XCTAssertTrue(model.offersFilter)
        let asked = JellyfinRouteStub.recorded.count

        model.show(.available)

        XCTAssertEqual(model.shownTiles.map(\.id), ["b", "d"])
        XCTAssertEqual(model.eyebrow, "Watchlist · 2 of 4 titles")
        model.show(.all)
        XCTAssertEqual(model.shownTiles.map(\.id), ["a", "b", "c", "d"])
        XCTAssertEqual(model.eyebrow, "Watchlist · 4 titles")
        XCTAssertEqual(JellyfinRouteStub.recorded.count, asked)
    }

    func testTheSpotlightMovesOnlyWhenItsTitleGoes() async throws {
        let model = try await loadedModel()
        model.spotlightId = "d"
        model.show(.available)
        XCTAssertEqual(model.spotlightTile?.id, "d")
        model.show(.all)
        XCTAssertEqual(model.spotlightTile?.id, "d")

        model.spotlightId = "c"
        model.show(.available)
        XCTAssertEqual(model.spotlightTile?.id, "b")
        model.show(.all)
        XCTAssertEqual(model.spotlightTile?.id, "b", "it is still shown: no jump back to c")
    }

    func testTheChoiceIsRemembered() async throws {
        let model = try await loadedModel()
        XCTAssertEqual(model.filter, .all)
        model.show(.available)
        await model.load()
        XCTAssertEqual(model.shownTiles.map(\.id), ["b", "d"], "a reload keeps it")
        XCTAssertEqual(try makeModel().filter, .available, "and so does the next visit")

        let other = try makeModel()
        other.show(.all)
        await model.load()
        XCTAssertEqual(model.filter, .all, "changed on another Watchlist page")
    }

    func testATitleArrivingOnTheServerJoinsTheOthers() async throws {
        let model = try await loadedModel()
        model.show(.available)
        JellyfinRouteStub.routes["GET \(base)"] = list(
            [entry("a", itemId: "i3"), entry("b", itemId: "i1"), entry("c"), entry("d", itemId: "i2")])
        serveItems(["i1", "i2", "i3"])
        await model.load()
        XCTAssertEqual(model.shownTiles.map(\.id), ["a", "b", "d"])
        XCTAssertEqual(model.filter, .available)
    }

    func testRemovingTheLastAvailableTitleLeavesTheOthersAndTheFilter() async throws {
        JellyfinRouteStub.sequences["GET \(base)"] = [list([entry("a"), entry("b", itemId: "i1")]), list([entry("a")])]
        JellyfinRouteStub.routes["DELETE \(base)/Items/b"] = (204, "")
        serveItems(["i1"])
        let model = try makeModel()
        await model.load()
        model.show(.available)
        XCTAssertTrue(model.menuItems.contains(.removeTitles))

        let removed = await model.remove(try XCTUnwrap(model.shownTiles.first))

        XCTAssertTrue(removed)
        XCTAssertEqual(JellyfinRouteStub.requests("DELETE", "\(base)/Items/b").count, 1, "the one shown, not the first of all")
        XCTAssertEqual(model.tiles.map(\.id), ["a"])
        XCTAssertTrue(model.isNothingAvailable)
        XCTAssertTrue(model.offersFilter)
        XCTAssertNil(model.spotlightTile)
        XCTAssertFalse(model.menuItems.contains(.removeTitles), "nothing on screen to remove")
        XCTAssertEqual(model.eyebrow, "Watchlist · 0 of 1 title")
    }

    func testAnEmptyWatchlistKeepsItsOwnText() async throws {
        WatchlistFilter.available.save(in: defaults)
        JellyfinRouteStub.routes["GET \(base)"] = list([])
        let model = try makeModel()
        await model.load()
        XCTAssertFalse(model.offersFilter)
        XCTAssertFalse(model.isNothingAvailable)
        XCTAssertEqual(model.eyebrow, "Watchlist · 0 titles")
    }
}
