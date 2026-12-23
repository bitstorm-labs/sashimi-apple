import XCTest
@testable import Sashimi

// Task 20b (Bedroom device check): a connection added on the server after
// sign-in was never seen, and a switch to a Plex server never re-picked.
struct StalePlexSetup {
    let manager: SessionManager
    let jellyfin: ServerConfig
    let plex: ServerConfig
    let probes: ProbeCounter
}

extension SessionManagerPlexTests {
    private var publicURI: String { "https://198-51-100-7.f00dcafe.plex.direct:32400" }
    private var lanURI: String { "https://192-168-1-20.f00dcafe.plex.direct:32400" }

    /// A Jellyfin server (active) and a Plex server saved with only its
    /// public connection, as it was at sign-in.
    private func jellyfinThenStalePlex(accountUUID: String? = nil) async -> StalePlexSetup {
        let info = PlexServerInfo(
            machineIdentifier: machineID, accountUUID: accountUUID ?? account.uuid, isOwned: true, sourceTitle: nil,
            connections: [PlexConnectionInfo(uri: url(publicURI), isLocal: false, isRelay: false)],
            lastGoodURI: url(publicURI)
        )
        let plex = ServerConfig(id: "plex-stale", name: "Home", url: url(publicURI), username: "owner",
                                userId: info.accountUUID, kind: .plex, plex: info)
        let jellyfin = ServerConfig(id: "jf-active", name: "jf", url: url("https://jf.example:8920"),
                                    username: "tester", userId: "user-jf")
        saveToken("plex-server-token", for: plex.id)
        saveToken("jf-token", for: jellyfin.id)
        let manager = makeManager(servers: [jellyfin, plex])
        let counter = ProbeCounter()
        manager.plexConnectionPicker = PlexConnectionPicker(budget: .milliseconds(500)) { _ in
            counter.bump()
            return true
        }
        await manager.switchServer(to: jellyfin.id)
        return StalePlexSetup(manager: manager, jellyfin: jellyfin, plex: plex, probes: counter)
    }

    /// plex.tv now lists the server's LAN address too (`local=false`).
    private func serveResourcesWithLAN() {
        JellyfinRouteStub.routes["GET /api/v2/resources"] = (200, """
        [{"name":"Home","clientIdentifier":"\(machineID)","provides":"server","owned":true,
          "accessToken":"plex-server-token",
          "connections":[{"uri":"\(publicURI)","local":false,"relay":false},
                         {"uri":"\(lanURI)","local":false,"relay":false}]}]
        """)
    }

    func testSwitchToPlexRefreshesTheConnectionsAndPicksTheLANAddress() async throws {
        let setup = await jellyfinThenStalePlex()
        let (manager, plex, counter) = (setup.manager, setup.plex, setup.probes)
        serveResourcesWithLAN()

        await manager.switchServer(to: plex.id)
        await manager.plexLaunchResolveTask?.value

        XCTAssertGreaterThan(counter.count, 0, "switching to a Plex server runs the picker")
        let saved = try XCTUnwrap(manager.servers.first { $0.id == plex.id })
        XCTAssertEqual(saved.plex?.connections.map(\.uri.absoluteString), [publicURI, lanURI], "the list plex.tv gives now")
        XCTAssertEqual(saved.url.absoluteString, lanURI)
        let client = try XCTUnwrap(manager.currentClient as? PlexClient)
        XCTAssertEqual(client.baseURL.absoluteString, lanURI)
    }

    func testPlexTVFailureKeepsTheSavedConnections() async throws {
        let setup = await jellyfinThenStalePlex()
        let (manager, plex, counter) = (setup.manager, setup.plex, setup.probes)
        JellyfinRouteStub.routes["GET /api/v2/resources"] = (500, "")

        await manager.switchServer(to: plex.id)
        await manager.plexLaunchResolveTask?.value

        XCTAssertGreaterThan(counter.count, 0, "the pick still runs on the saved list")
        let saved = try XCTUnwrap(manager.servers.first { $0.id == plex.id })
        XCTAssertEqual(saved.plex?.connections.map(\.uri.absoluteString), [publicURI])
        XCTAssertEqual(saved.url.absoluteString, publicURI)
        XCTAssertNotNil(manager.plexAccountStore.token(), "a plex.tv error signs nothing out")
    }

    func testSwitchToJellyfinRunsNoPlexPick() async throws {
        let setup = await jellyfinThenStalePlex()
        let (manager, jellyfin, plex) = (setup.manager, setup.jellyfin, setup.plex)
        let counter = setup.probes
        serveResourcesWithLAN()
        await manager.switchServer(to: plex.id)
        await manager.plexLaunchResolveTask?.value
        let probes = counter.count
        let lookups = JellyfinRouteStub.requests("GET", "/api/v2/resources").count

        await manager.switchServer(to: jellyfin.id)
        await manager.plexLaunchResolveTask?.value

        XCTAssertEqual(manager.activeServerId, jellyfin.id)
        XCTAssertEqual(counter.count, probes)
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/api/v2/resources").count, lookups)
        XCTAssertTrue((manager.currentClient as AnyObject) === JellyfinClient.shared)
    }

    /// A real plex.tv 401 in the background refresh: the account token is
    /// revoked, so the device signs out of Plex (as on the 401 path) and,
    /// with this server still active, asks to sign in again instead of
    /// staying silent. The saved list is kept.
    func testRevokedAccountDuringTheRefreshAsksToSignInAgain() async throws {
        let setup = await jellyfinThenStalePlex()
        let (manager, plex) = (setup.manager, setup.plex)
        JellyfinRouteStub.routes["GET /api/v2/resources"] = (401, "")

        await manager.switchServer(to: plex.id)
        await manager.plexLaunchResolveTask?.value

        XCTAssertNil(manager.plexAccountStore.token(), "a revoked account token is dropped")
        XCTAssertEqual(manager.reauthServer?.id, plex.id, "the sign-in expiry is surfaced")
        let saved = try XCTUnwrap(manager.servers.first { $0.id == plex.id })
        XCTAssertEqual(saved.plex?.connections.map(\.uri.absoluteString), [publicURI])
    }

    /// The revoked account isn't this entry's (#1151): its own sign-in still works.
    func testAnotherAccountRevokedDuringTheRefreshAsksNothing() async throws {
        let setup = await jellyfinThenStalePlex(accountUUID: "guest-uuid")
        JellyfinRouteStub.routes["GET /api/v2/resources"] = (401, "")

        await setup.manager.switchServer(to: setup.plex.id)
        await setup.manager.plexLaunchResolveTask?.value

        XCTAssertNil(setup.manager.plexAccountStore.token(), "a revoked account token is dropped")
        XCTAssertNil(setup.manager.reauthServer)
    }

    func testAnotherAccountsAddressesAreNotSaved() async throws {
        let setup = await jellyfinThenStalePlex(accountUUID: "guest-uuid")
        serveResourcesWithLAN()

        await setup.manager.switchServer(to: setup.plex.id)
        await setup.manager.plexLaunchResolveTask?.value

        XCTAssertFalse(JellyfinRouteStub.requests("GET", "/api/v2/resources").isEmpty)
        let saved = try XCTUnwrap(setup.manager.servers.first { $0.id == setup.plex.id })
        XCTAssertEqual(saved.plex?.connections.map(\.uri.absoluteString), [publicURI])
    }

    /// Review M3: a switch to Jellyfin while the Plex re-pick is still
    /// waiting on plex.tv cancels it, so no probe runs for a server that is
    /// no longer active.
    func testSwitchToJellyfinCancelsARunningPlexRepick() async throws {
        let setup = await jellyfinThenStalePlex()
        let (manager, jellyfin, plex) = (setup.manager, setup.jellyfin, setup.plex)
        serveResourcesWithLAN()
        JellyfinRouteStub.delays["GET /api/v2/resources"] = 0.5

        await manager.switchServer(to: plex.id)
        let repick = try XCTUnwrap(manager.plexLaunchResolveTask)
        await manager.switchServer(to: jellyfin.id)
        await repick.value

        XCTAssertTrue(repick.isCancelled)
        XCTAssertEqual(setup.probes.count, 0, "no probe for a server that is no longer active")
    }

    /// Review M4: a re-pick cancelled while plex.tv answers doesn't write
    /// the answer into the saved server.
    func testCancelledRefreshWritesNothing() async throws {
        let setup = await jellyfinThenStalePlex()
        let (manager, jellyfin, plex) = (setup.manager, setup.jellyfin, setup.plex)
        serveResourcesWithLAN()
        JellyfinRouteStub.delays["GET /api/v2/resources"] = 0.5

        await manager.switchServer(to: plex.id)
        let repick = try XCTUnwrap(manager.plexLaunchResolveTask)
        await manager.switchServer(to: jellyfin.id)
        await repick.value

        let saved = try XCTUnwrap(manager.servers.first { $0.id == plex.id })
        XCTAssertEqual(saved.plex?.connections.map(\.uri.absoluteString), [publicURI])
    }

    /// Review M2 (#942): plex.tv hangs (the internet is down, the LAN is
    /// fine). The re-pick gives up on plex.tv at its deadline (5 s; shortened
    /// here) and picks from the saved list, rather than waiting out the 20 s
    /// request timeout.
    func testHangingPlexTVHoldsTheRepickOnlyUntilItsDeadline() async throws {
        let setup = await jellyfinThenStalePlex()
        XCTAssertEqual(setup.manager.plexTVRefreshDeadline, .seconds(5))
        setup.manager.plexTVRefreshDeadline = .milliseconds(300)
        serveResourcesWithLAN()
        JellyfinRouteStub.delays["GET /api/v2/resources"] = 4

        let started = Date()
        await setup.manager.switchServer(to: setup.plex.id)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1, "the switch itself never waits for plex.tv")
        await setup.manager.plexLaunchResolveTask?.value

        XCTAssertLessThan(Date().timeIntervalSince(started), 3, "plex.tv gets only its deadline")
        XCTAssertGreaterThan(setup.probes.count, 0, "the saved list is still picked from")
        XCTAssertEqual(savedConnections(setup.manager, setup.plex), [publicURI], "no answer, no change")
    }

    // MARK: Review M5: what the refresh does with odd plex.tv answers

    private func serveResources(_ entries: String) {
        JellyfinRouteStub.routes["GET /api/v2/resources"] = (200, "[\(entries)]")
    }

    private func savedConnections(_ manager: SessionManager, _ plex: ServerConfig) -> [String]? {
        manager.servers.first { $0.id == plex.id }?.plex?.connections.map(\.uri.absoluteString)
    }

    func testServerMissingFromPlexTVKeepsTheSavedList() async throws {
        let setup = await jellyfinThenStalePlex()
        serveResources("""
        {"name":"Other","clientIdentifier":"another-machine","provides":"server","owned":true,"accessToken":"t",
         "connections":[{"uri":"\(lanURI)","local":false,"relay":false}]}
        """)
        await setup.manager.switchServer(to: setup.plex.id)
        await setup.manager.plexLaunchResolveTask?.value
        XCTAssertEqual(savedConnections(setup.manager, setup.plex), [publicURI])
        XCTAssertNil(setup.manager.reauthServer)
    }

    func testEmptyConnectionListKeepsTheSavedList() async throws {
        let setup = await jellyfinThenStalePlex()
        serveResources("""
        {"name":"Home","clientIdentifier":"\(machineID)","provides":"server","owned":true,"accessToken":"plex-server-token",
         "connections":[]}
        """)
        await setup.manager.switchServer(to: setup.plex.id)
        await setup.manager.plexLaunchResolveTask?.value
        XCTAssertEqual(savedConnections(setup.manager, setup.plex), [publicURI])
        XCTAssertEqual(setup.manager.activeServer?.url.absoluteString, publicURI)
    }

    /// An http entry plex.tv lists beside https ones is saved but never
    /// probed or picked: the token only travels over https.
    func testHTTPEntryBesideHTTPSIsNeverProbed() async throws {
        let setup = await jellyfinThenStalePlex()
        let httpLAN = "http://192-168-1-20.f00dcafe.plex.direct:32400"
        let probed = ProbedURLs()
        setup.manager.plexConnectionPicker = PlexConnectionPicker(budget: .milliseconds(500)) { uri in
            probed.add(uri.absoluteString)
            return true
        }
        serveResources("""
        {"name":"Home","clientIdentifier":"\(machineID)","provides":"server","owned":true,"accessToken":"plex-server-token",
         "connections":[{"uri":"\(httpLAN)","local":false,"relay":false},
                        {"uri":"\(publicURI)","local":false,"relay":false}]}
        """)
        await setup.manager.switchServer(to: setup.plex.id)
        await setup.manager.plexLaunchResolveTask?.value
        XCTAssertEqual(savedConnections(setup.manager, setup.plex), [httpLAN, publicURI])
        XCTAssertFalse(probed.all.contains(httpLAN))
        XCTAssertEqual(setup.manager.activeServer?.url.absoluteString, publicURI)
    }
}

/// URLs a fake probe was asked about.
final class ProbedURLs: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [String] = []
    func add(_ url: String) { lock.withLock { urls.append(url) } }
    var all: [String] { lock.withLock { urls } }
}
