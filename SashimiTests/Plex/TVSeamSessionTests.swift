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

        let outcome = await ActiveServerSearch.search(query: "title", session: manager)
        let results = outcome.results
        XCTAssertFalse(outcome.failed)

        XCTAssertEqual(results.count, 4, "movie and show hubs, like Jellyfin")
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
        func signedIn(as account: PlexAccount) throws -> PlexAccountStore {
            let defaults = try XCTUnwrap(UserDefaults(suiteName: "TVSeamSessionTests.\(UUID().uuidString)"))
            defaults.set(try JSONEncoder().encode(account), forKey: "plex.account")
            return PlexAccountStore(defaults: defaults, keychain: InMemoryPlexTokenStore("account-token"))
        }
        let owner = PlexAccount(uuid: "account-uuid", username: "owner", thumb: thumb)
        manager.plexAccountStore = try signedIn(as: owner)
        _ = try await addPlex(manager)

        XCTAssertEqual(manager.avatarURL, thumb)

        // The owner's server is still active: its name, so not the guest's picture (#1151).
        let guest = PlexAccount(uuid: "other-uuid", username: "guest", thumb: url("https://plex.example/users/guest/avatar"))
        manager.plexAccountStore = try signedIn(as: guest)
        XCTAssertEqual(manager.plexAccountStore.account?.username, "guest")
        XCTAssertNil(manager.avatarURL)

        await manager.switchServer(to: jellyfin.id)
        let userId = try XCTUnwrap(manager.currentUser?.id)
        let jellyfinImage = JellyfinClient.shared.userImageURL(userId: userId)
        XCTAssertNotNil(jellyfinImage)
        XCTAssertEqual(manager.avatarURL, jellyfinImage, "the Jellyfin user image")
    }

    /// A Plex server that doesn't answer a search is an error, not "No
    /// results", and the failure goes through the client's normal path: one
    /// re-resolve.
    func testPlexSearchFailureIsAnErrorAndReresolves() async throws {
        let (manager, _) = await jellyfinSession()
        _ = try await addPlex(manager)
        let counter = ProbeCounter()
        manager.plexConnectionPicker = PlexConnectionPicker(budget: .milliseconds(300)) { _ in
            counter.bump()
            return true
        }
        JellyfinRouteStub.transportFailures.insert("GET /hubs/search")

        let outcome = await ActiveServerSearch.search(query: "title", session: manager)

        XCTAssertTrue(outcome.failed)
        XCTAssertTrue(outcome.results.isEmpty)
        let deadline = Date().addingTimeInterval(5)
        while counter.count < 1, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertGreaterThanOrEqual(counter.count, 1, "the network failure re-resolved the connection")
    }

    /// A Plex search result opens on the active server with no client scope
    /// (scopes repoint the Jellyfin client and refuse Plex); another
    /// Jellyfin server still opens in a scope.
    func testPlexSearchResultOpensWithoutAScopeJellyfinStillScopes() async throws {
        let (manager, jellyfin) = await jellyfinSession()
        let plex = try await addPlex(manager)

        let plexOpening = await ServerScopedMediaDetailView.openScope(for: plex.id, session: manager)
        XCTAssertEqual(plexOpening, .activeServer)
        XCTAssertTrue(manager.currentClient is PlexClient, "no scope begun: still the Plex client")

        let jellyfinOpening = await ServerScopedMediaDetailView.openScope(for: jellyfin.id, session: manager)
        guard case .scoped(let scope) = jellyfinOpening else { return XCTFail("Jellyfin opens in a scope") }
        await manager.endServerScope(scope)
    }
}
