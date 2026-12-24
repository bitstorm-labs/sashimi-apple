import XCTest
@testable import Sashimi

/// A subscription only goes when the server really doesn't have the list any
/// more (#1174). The production client, service and store, against a stub.
@MainActor
final class SubscribedListStaysTests: XCTestCase {
    private let user = "me"

    override func setUp() {
        super.setUp()
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
    }

    override func tearDown() {
        JellyfinClient.testURLProtocolClasses = []
        super.tearDown()
    }

    private func service() throws -> SharedListsService {
        SharedListsService(client: JellyfinClient(
            serverURL: try XCTUnwrap(URL(string: "http://stub.local")),
            accessToken: "token",
            userId: user
        ))
    }

    private func items(_ json: [String]) -> String {
        "{\"Items\":[\(json.joined(separator: ","))],\"TotalRecordCount\":\(json.count)}"
    }

    private func movie(_ id: String) -> String {
        "{\"Id\":\"\(id)\",\"Name\":\"\(id)\",\"Type\":\"Movie\",\"PlaylistItemId\":\"entry-\(id)\"}"
    }

    private func playlist(_ id: String) -> String {
        "{\"Id\":\"\(id)\",\"Name\":\"List \(id)\",\"Type\":\"Playlist\"}"
    }

    private func preferences(_ subscriptions: String, extra: String = "\"other\":\"keep\"") -> String {
        let escaped = subscriptions.replacingOccurrences(of: "\"", with: "\\\"")
        return "{\"Id\":\"p\",\"Client\":\"sashimi\",\"CustomPrefs\":{\(extra),\"subscriptions\":\"\(escaped)\"}}"
    }

    private func postedSubscriptions() throws -> [ListSubscription] {
        let body = try XCTUnwrap(JellyfinRouteStub.requests("POST", "/DisplayPreferences/sashimi-lists").last?.body)
        return SharedLists.subscriptions(inDisplayPreferences: body)
    }

    /// Subscribed to "L" and "good", both there and loading.
    private func subscribeToGoodAndL() {
        JellyfinRouteStub.routes["GET /DisplayPreferences/sashimi-lists"] =
            (200, preferences(#"[{"id":"L","seen":["m1"]},{"id":"good","seen":["m2"]}]"#))
        JellyfinRouteStub.routes["POST /DisplayPreferences/sashimi-lists"] = (204, "")
        JellyfinRouteStub.routes["GET /Users/\(user)/Items"] = (200, items([playlist("L"), playlist("good")]))
        JellyfinRouteStub.routes["GET /Items"] = (200, items([playlist("L"), playlist("good")]))
        for (list, title) in [("L", "m1"), ("good", "m2")] {
            JellyfinRouteStub.routes["GET /Users/\(user)/Items/\(list)"] = (200, playlist(list))
            JellyfinRouteStub.routes["GET /Playlists/\(list)"] = (200, #"{"OpenAccess":true,"Shares":[]}"#)
            JellyfinRouteStub.routes["GET /Playlists/\(list)/Items"] = (200, items([movie(title)]))
        }
    }

    private func assertLStays(_ store: SharedListsStore, _ why: String, line: UInt = #line) {
        XCTAssertTrue(JellyfinRouteStub.requests("POST", "/DisplayPreferences/sashimi-lists").isEmpty, why, line: line)
        XCTAssertEqual(store.subscriptions.map(\.id), ["L", "good"], why, line: line)
        XCTAssertEqual(store.subscribedLists.map(\.id), ["L", "good"], "\(why): its place on Home", line: line)
        XCTAssertEqual(store.rows["L"]?.contents.displayIds, ["m1"], "\(why): its row", line: line)
    }

    /// The server has the list, but looking it up fails, again and again.
    func testAListThatFailsToLoadStaysSubscribedWithItsRow() async throws {
        subscribeToGoodAndL()
        let store = SharedListsStore(service: try service())
        await store.refresh()
        JellyfinRouteStub.routes["GET /Playlists/L"] = (400, "")

        for _ in 0..<3 { await store.refresh() }

        assertLStays(store, "a failed lookup")
    }

    /// The first refresh after the app starts knows nothing about a list that
    /// doesn't load. Home keeps the row as the user left it: moved to the top,
    /// hidden, and under its full title.
    func testAListThatDoesNotLoadAtFirstKeepsItsHomeRowAsItWas() async throws {
        let suite = "SubscribedListStaysTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let saved = HomeScreenSettings(defaults: defaults)
        saved.updateWithLibraries([])
        saved.rowConfigs.insert(.list(id: "L", title: "From Marge: List L", visible: false), at: 0)
        saved.saveSettings()

        let byId = "/Users/\(user)/Items"
        let answers: [(what: String, routes: [String: (Int, String)])] = [
            ("its lookup fails", ["GET /Playlists/L": (400, "")]),
            ("its lookup answers 404", ["GET /Playlists/L": (404, "")]),
            ("it is missing from the answer", ["GET \(byId)": (200, items([playlist("good")]))]),
            // Its name is known here, so this one may change the title: last.
            ("its titles answer 404", ["GET /Playlists/L/Items": (404, "")])
        ]
        for (what, routes) in answers {
            JellyfinRouteStub.reset()
            subscribeToGoodAndL()
            for (route, answer) in routes { JellyfinRouteStub.routes[route] = answer }
            let store = SharedListsStore(service: try service())
            await store.refresh()

            let home = HomeScreenSettings(defaults: defaults)
            follow(store, home)

            let row = try XCTUnwrap(home.rowConfigs.first, what)
            XCTAssertEqual(row.listId, "L", "\(what): its place")
            XCTAssertFalse(row.isVisible, "\(what): hidden")
            if what != answers.last?.what { XCTAssertEqual(row.listTitle, "From Marge: List L", "\(what): its title") }
            XCTAssertEqual(home.rowConfigs.compactMap(\.listId), ["L", "good"], what)
        }
    }

    /// A list that is gone on that first refresh does lose its row.
    func testAListThatIsGoneAtFirstLosesItsHomeRow() async throws {
        let suite = "SubscribedListStaysTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        subscribeToGoodAndL()
        for path in ["/Items", "/Users/\(user)/Items"] {
            JellyfinRouteStub.routes["GET \(path)"] = (200, items([playlist("good")]))
        }
        JellyfinRouteStub.routes["GET /Users/\(user)/Items/L"] = nil
        let home = HomeScreenSettings(defaults: defaults)
        home.updateWithLibraries([])
        home.rowConfigs.insert(.list(id: "L", title: "List L", visible: true), at: 0)
        let store = SharedListsStore(service: try service())

        await store.refresh()
        follow(store, home)

        XCTAssertEqual(home.rowConfigs.compactMap(\.listId), ["good"])
    }

    /// What Home does when the lists change.
    private func follow(_ store: SharedListsStore, _ home: HomeScreenSettings) {
        home.updateWithLists(store.subscribedLists, titles: Dictionary(store.subscribedLists.map {
            ($0.id, store.rowTitle(of: $0))
        }, uniquingKeysWith: { first, _ in first }), keeping: store.unloadedListIds)
    }

    /// As something in front of the server can answer for one address.
    func testA404ForAListTheServerStillHasKeepsIt() async throws {
        for path in ["/Playlists/L", "/Playlists/L/Items"] {
            JellyfinRouteStub.reset()
            subscribeToGoodAndL()
            let store = SharedListsStore(service: try service())
            await store.refresh()
            JellyfinRouteStub.routes["GET \(path)"] = (404, "")

            for _ in 0..<3 { await store.refresh() }
            assertLStays(store, "404 for \(path), among the server's lists")

            JellyfinRouteStub.routes["GET /Items"] = (200, items([playlist("good")]))
            for _ in 0..<3 { await store.refresh() }
            assertLStays(store, "404 for \(path), still found by itself")
        }
    }

    func testWhileTheServerCannotSayWhetherAListIsThereItStays() async throws {
        subscribeToGoodAndL()
        let store = SharedListsStore(service: try service())
        await store.refresh()
        JellyfinRouteStub.routes["GET /Users/\(user)/Items"] = (200, items([playlist("good")]))
        JellyfinRouteStub.routes["GET /Users/\(user)/Items/L"] = nil
        for answer in [(404, ""), (400, ""), (200, "<html>Back soon</html>")] {
            JellyfinRouteStub.routes["GET /Items"] = answer
            for _ in 0..<2 { await store.refresh() }
            assertLStays(store, "the lists answer \(answer)")
        }
        JellyfinRouteStub.routes["GET /Items"] = (200, items([playlist("good")]))
        JellyfinRouteStub.routes["GET /Users/\(user)/Items/L"] = (400, "")
        for _ in 0..<2 { await store.refresh() }
        assertLStays(store, "the list itself fails")

        JellyfinRouteStub.routes["GET /Users/\(user)/Items/L"] = nil
        await store.refresh()
        XCTAssertNil(store.rows["L"], "now it can: gone")
        XCTAssertTrue(JellyfinRouteStub.requests("POST", "/DisplayPreferences/sashimi-lists").isEmpty, "once")
        await store.refresh()
        XCTAssertEqual(try postedSubscriptions().map(\.id), ["good"], "twice in a row")
    }

    /// A list that loads again is no longer remembered as gone.
    func testAListThatIsBackHasToGoMissingTwiceAgain() async throws {
        subscribeToGoodAndL()
        let store = SharedListsStore(service: try service())
        let everything = JellyfinRouteStub.routes
        for _ in 0..<2 {
            for path in ["/Items", "/Users/\(user)/Items"] {
                JellyfinRouteStub.routes["GET \(path)"] = (200, items([playlist("good")]))
            }
            JellyfinRouteStub.routes["GET /Users/\(user)/Items/L"] = nil
            await store.refresh()
            XCTAssertNil(store.rows["L"])
            JellyfinRouteStub.routes = everything
            await store.refresh()
        }

        assertLStays(store, "back each time")
    }

    /// Opening a subscribed list's page.
    func testOpeningAListThatAnswers404DropsItOnlyWhenItIsGone() async throws {
        subscribeToGoodAndL()
        let service = try service()
        let store = SharedListsStore(service: service)
        await store.refresh()
        JellyfinRouteStub.routes["GET /Playlists/L/Items"] = (404, "")
        let list = try XCTUnwrap(store.subscribedLists.first)

        let stillThere = ListDetailViewModel(list: list, service: service, store: store)
        await stillThere.load()
        XCTAssertFalse(stillThere.isGone)
        XCTAssertTrue(stillThere.failed, "it says the list couldn't be loaded")
        assertLStays(store, "opening it")

        JellyfinRouteStub.routes["GET /Items"] = (200, items([playlist("good")]))
        JellyfinRouteStub.routes["GET /Users/\(user)/Items/L"] = nil
        let deleted = ListDetailViewModel(list: list, service: service, store: store)
        await deleted.load()
        XCTAssertTrue(deleted.isGone)
        XCTAssertEqual(try postedSubscriptions().map(\.id), ["good"])
    }
}
