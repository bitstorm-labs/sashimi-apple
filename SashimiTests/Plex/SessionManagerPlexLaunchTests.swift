import XCTest
@testable import Sashimi

// PR 1 fix wave: launch never waits on the picker, and a token refresh
// reaches every holder of the live client. Same class, same helpers.
extension SessionManagerPlexTests {
    /// Fix wave item 1: an unreachable server must not hold the launch for
    /// the picker's budget + grace (~10 s). Activation lands on the last good
    /// address at once; the re-resolve runs behind it.
    func testLaunchWithSilentServerActivatesPromptlyOnLastGoodURI() async throws {
        let info = PlexServerInfo(
            machineIdentifier: machineID, accountUUID: account.uuid, isOwned: true, sourceTitle: nil,
            connections: [PlexConnectionInfo(uri: url(remoteURI), isLocal: false, isRelay: false)],
            lastGoodURI: url(localURI)
        )
        let server = ServerConfig(id: "plex-launch-silent", name: "Home", url: url(remoteURI), username: "owner",
                                  userId: account.uuid, kind: .plex, plex: info)
        saveToken("plex-server-token", for: server.id)
        UserDefaults.standard.set(try JSONEncoder().encode([server]), forKey: "servers")
        UserDefaults.standard.set(server.id, forKey: "defaultServerId")

        let manager = SessionManager(restoreOnLaunch: false)
        managers.append(manager)
        // The app's own budget; the probe never answers (until cancelled).
        manager.plexConnectionPicker = PlexConnectionPicker { _ in
            try? await Task.sleep(for: .seconds(60))
            return false
        }
        let started = Date()
        await manager.restoreSession()
        let elapsed = Date().timeIntervalSince(started)
        manager.plexLaunchResolveTask?.cancel()

        XCTAssertLessThan(elapsed, 1.5, "activation does not wait for the picker")
        XCTAssertTrue(manager.isAuthenticated)
        let client = try XCTUnwrap(manager.currentClient as? PlexClient)
        XCTAssertEqual(client.baseURL.absoluteString, localURI)
        await manager.plexLaunchResolveTask?.value
    }

    /// #958: a Plex server the user was on reopens at launch, even though a
    /// Jellyfin server is the default.
    func testLaunchReopensLastActivePlexServerOverJellyfinDefault() async throws {
        let info = PlexServerInfo(
            machineIdentifier: machineID, accountUUID: account.uuid, isOwned: false, sourceTitle: "friend",
            connections: [PlexConnectionInfo(uri: url(localURI), isLocal: true, isRelay: false)],
            lastGoodURI: url(localURI)
        )
        let plex = ServerConfig(id: "plex-last-active", name: "Shared", url: url(localURI), username: "owner",
                                userId: account.uuid, kind: .plex, plex: info)
        let jellyfin = ServerConfig(id: "jellyfin-default", name: "Jellyfin", url: url("https://jf.example:8920"),
                                    username: "viewer", userId: "jf-user")
        saveToken("plex-server-token", for: plex.id)
        UserDefaults.standard.set(try JSONEncoder().encode([jellyfin, plex]), forKey: "servers")
        UserDefaults.standard.set(jellyfin.id, forKey: "defaultServerId")
        UserDefaults.standard.set(plex.id, forKey: "activeServerId")

        let manager = SessionManager(restoreOnLaunch: false)
        managers.append(manager)
        manager.plexConnectionPicker = PlexConnectionPicker(budget: .milliseconds(300)) { _ in true }
        await manager.restoreSession()
        await manager.plexLaunchResolveTask?.value

        XCTAssertEqual(manager.activeServerId, plex.id)
        XCTAssertEqual(manager.defaultServerId, jellyfin.id, "the default server is left alone")
        XCTAssertTrue(manager.isAuthenticated)
        XCTAssertNil(manager.reauthServer)
        XCTAssertTrue(manager.currentClient is PlexClient)
    }

    /// A screen holding the client (the player captures it at init) sees the
    /// refreshed token, and failures still reach SessionManager.
    func testHolderOfClientSeesRefreshedTokenAndKeepsFailureHandler() async throws {
        let manager = makeManager()
        let plex = try await addPlex(manager, token: "old-token")
        let held = try XCTUnwrap(manager.currentClient as? PlexClient)
        JellyfinRouteStub.routes["GET /api/v2/resources"] = (200, resourcesJSON(machineIdentifier: machineID, token: "fresh-token"))

        await manager.handlePlexFailure(.unauthorized, serverID: plex.id)

        XCTAssertTrue((manager.currentClient as AnyObject) === held, "refreshed in place, not replaced")
        XCTAssertEqual(held.token, "fresh-token")
        let handler = await held.onFailure
        XCTAssertNotNil(handler, "the held client still reports failures")
        JellyfinRouteStub.routes["GET /library/metadata/5"] = (200, #"{"MediaContainer":{"size":0}}"#)
        _ = try? await held.getItem(itemId: "5")
        let sent = JellyfinRouteStub.requests("GET", "/library/metadata/5")
        XCTAssertEqual(sent.last?.headers["X-Plex-Token"], "fresh-token")
    }

    /// Fix wave item 6: Plex activation empties the Top Shelf even if Home
    /// never loads (an unreachable server), so no Jellyfin rows linger.
    func testPlexActivationEmptiesTheTopShelf() async throws {
        let group = UserDefaults(suiteName: "group.com.mondominator.sashimi")
        let saved = group?.object(forKey: "continueWatchingItems")
        defer {
            if let saved { group?.set(saved, forKey: "continueWatchingItems") } else { group?.removeObject(forKey: "continueWatchingItems") }
        }
        group?.set([["id": "stale-jellyfin-row"]], forKey: "continueWatchingItems")
        let manager = makeManager()

        _ = try await addPlex(manager)

        XCTAssertEqual(group?.array(forKey: "continueWatchingItems")?.count, 0)
    }
}
