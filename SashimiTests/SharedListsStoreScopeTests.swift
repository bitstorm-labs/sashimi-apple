import XCTest
@testable import Sashimi

/// `SharedListsStore.refresh()` awaits several requests. What it learns must
/// only land for the user and server it asked about, and an older refresh
/// must not replace a newer one's rows (#994), as `WatchlistStore` already
/// guarantees.
@MainActor
final class SharedListsStoreScopeTests: XCTestCase {
    private let user = "me"
    private let serverURL = URL(string: "http://stub.local")

    override func setUp() {
        super.setUp()
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
    }

    override func tearDown() {
        JellyfinClient.testURLProtocolClasses = []
        super.tearDown()
    }

    private func items(_ json: [String]) -> String {
        "{\"Items\":[\(json.joined(separator: ","))],\"TotalRecordCount\":\(json.count)}"
    }

    private func movie(_ id: String) -> String {
        "{\"Id\":\"\(id)\",\"Name\":\"\(id)\",\"Type\":\"Movie\",\"PlaylistItemId\":\"entry-\(id)\"}"
    }

    private func preferences(_ subscriptions: String) -> String {
        let escaped = subscriptions.replacingOccurrences(of: "\"", with: "\\\"")
        return "{\"Id\":\"p\",\"Client\":\"sashimi\",\"CustomPrefs\":{\"subscriptions\":\"\(escaped)\"}}"
    }

    /// One subscribed list "L" for `user`, holding `m1`.
    private func serveOneList() {
        JellyfinRouteStub.routes["GET /DisplayPreferences/sashimi-lists"] = (200, preferences(#"[{"id":"L","seen":[]}]"#))
        JellyfinRouteStub.routes["GET /Users/\(user)/Items"] = (200, items([#"{"Id":"L","Name":"List L","Type":"Playlist"}"#]))
        JellyfinRouteStub.routes["GET /Playlists/L"] = (200, #"{"OpenAccess":true,"Shares":[]}"#)
        JellyfinRouteStub.routes["GET /Playlists/L/Items"] = (200, items([movie("m1")]))
    }

    private func client() throws -> JellyfinClient {
        JellyfinClient(serverURL: try XCTUnwrap(serverURL), accessToken: "token", userId: user)
    }

    /// A switch to another user while a refresh is on its way: the last
    /// user's rows must not appear for the new one.
    func testARefreshThatLandsAfterAUserSwitchIsDropped() async throws {
        serveOneList()
        JellyfinRouteStub.delays["GET /Playlists/L/Items"] = 0.4
        let client = try client()
        let store = SharedListsStore(service: SharedListsService(client: client))

        let refresh = Task { await store.refresh() }
        try await Task.sleep(for: .milliseconds(150))
        await client.configure(serverURL: try XCTUnwrap(serverURL), accessToken: "token", userId: "someone-else")
        await refresh.value

        XCTAssertTrue(store.rows.isEmpty, "the previous user's list must not show")
        XCTAssertTrue(store.subscribedLists.isEmpty)
    }

    /// The same user id on another server is another account: nothing of the
    /// first server's lists may stay, even when the second one fails to load.
    func testAnotherServerWithTheSameUserIdStartsEmpty() async throws {
        serveOneList()
        let client = try client()
        let store = SharedListsStore(service: SharedListsService(client: client))
        await store.refresh()
        XCTAssertNotNil(store.rows["L"])

        JellyfinRouteStub.routes["GET /DisplayPreferences/sashimi-lists"] = (500, "")
        await client.configure(serverURL: try XCTUnwrap(URL(string: "http://other.local")), accessToken: "token", userId: user)
        await store.refresh()

        XCTAssertTrue(store.rows.isEmpty)
        XCTAssertFalse(store.hasLoaded)
    }

    /// Two refreshes, the first answering last: the second's rows stay.
    func testAnOlderRefreshCannotReplaceANewerOne() async throws {
        serveOneList()
        JellyfinRouteStub.sequences["GET /Playlists/L/Items"] = [(200, items([movie("old")])), (200, items([movie("new")]))]
        JellyfinRouteStub.delays["GET /Playlists/L/Items"] = 0.4
        let store = SharedListsStore(service: SharedListsService(client: try client()))

        let older = Task { await store.refresh() }
        try await Task.sleep(for: .milliseconds(150))
        JellyfinRouteStub.delays["GET /Playlists/L/Items"] = 0
        await store.refresh()
        await older.value

        XCTAssertEqual(store.rows["L"]?.contents.displayIds, ["new"])
    }
}
