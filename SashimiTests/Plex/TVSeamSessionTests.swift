import XCTest
@testable import Sashimi

// Task 15: Search and the sidebar avatar follow the active server's kind.
extension SessionManagerPlexTests {
    func testSearchOnAPlexServerCoversThatServerOnly() async throws {
        let (manager, _) = await jellyfinSession()
        let plex = try await addPlex(manager)
        XCTAssertEqual(manager.activeServerId, plex.id)
        let body = try XCTUnwrap(String(bytes: PlexFixture.load("hubs-search"), encoding: .utf8))
        JellyfinRouteStub.routes["GET /hubs/search"] = (200, body)

        let results = await ActiveServerSearch.search(query: "title", session: manager)

        XCTAssertEqual(results.count, 7, "movie, show and episode hubs")
        XCTAssertEqual(Set(results.map(\.serverID)), [plex.id])
        XCTAssertEqual(Set(results.map(\.serverURL)), [plex.url])
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/hubs/search").count, 1)
        XCTAssertTrue(JellyfinRouteStub.requests("GET", "/Items").isEmpty, "no Jellyfin search")
    }

    /// The sidebar avatar on Plex is the Plex account's picture; back on
    /// Jellyfin it is the Jellyfin user image again.
    func testSidebarAvatarFollowsTheActiveServerKind() async throws {
        let (manager, jellyfin) = await jellyfinSession()
        let thumb = url("https://plex.example/users/owner/avatar")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "TVSeamSessionTests.\(UUID().uuidString)"))
        let saved = PlexAccount(uuid: "account-uuid", username: "owner", thumb: thumb)
        defaults.set(try JSONEncoder().encode(saved), forKey: "plex.account")
        manager.plexAccountStore = PlexAccountStore(defaults: defaults, keychain: InMemoryPlexTokenStore("account-token"))
        _ = try await addPlex(manager)

        XCTAssertEqual(manager.avatarURL, thumb)
        await manager.switchServer(to: jellyfin.id)
        XCTAssertNotEqual(manager.avatarURL, thumb)
        XCTAssertNotNil(manager.avatarURL, "the Jellyfin user image")
    }
}
