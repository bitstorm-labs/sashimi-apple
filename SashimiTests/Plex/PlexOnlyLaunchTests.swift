import XCTest
@testable import Sashimi

/// Fake remote-control connection: counts what the coordinator opens.
@MainActor
private final class CountingConnection: RemoteControlConnection {
    static var opened = 0
    func start() { Self.opened += 1 }
    func stop() {}
}

/// Task 17, Review Focus 1: a Plex-only install (no Jellyfin server) at cold
/// launch. Every launch service runs and none calls a Jellyfin route, throws
/// or lands in an error state. In SessionManagerPlexTests for its server
/// helpers and its UserDefaults/Keychain restore.
extension SessionManagerPlexTests {
    /// Paths only a Jellyfin server answers.
    private static let jellyfinPaths = ["/Users", "/Items", "/SashimiLists", "/System", "/Sessions",
                                        "/Playback/BitrateTest", "/DisplayPreferences", "/VirtualChannels", "/socket"]

    // The test drives each launch service in turn; splitting it would hide
    // that they all run against the same Plex-only session.
    // swiftlint:disable:next function_body_length
    func testPlexOnlyLaunchMakesNoJellyfinRequests() async throws {
        // A Plex server, and nothing else, saved from an earlier run.
        let info = PlexServerInfo(
            machineIdentifier: machineID, accountUUID: account.uuid, isOwned: true, sourceTitle: nil,
            connections: [PlexConnectionInfo(uri: url(localURI), isLocal: true, isRelay: false)], lastGoodURI: url(localURI)
        )
        let server = ServerConfig(id: "plex-only-launch", name: "Home", url: url(localURI), username: "owner",
                                  userId: account.uuid, kind: .plex, plex: info)
        saveToken("plex-server-token", for: server.id)
        UserDefaults.standard.set(try JSONEncoder().encode([server]), forKey: "servers")
        UserDefaults.standard.set(server.id, forKey: "defaultServerId")
        let group = UserDefaults(suiteName: "group.com.mondominator.sashimi")
        let savedShelf = group?.object(forKey: "continueWatchingItems")
        group?.set([["id": "stale-jellyfin-row"]], forKey: "continueWatchingItems")
        let suiteName = "PlexOnlyLaunch.\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        SeerrClient.testURLProtocolClasses = [SeerrStubServer.self]
        SeerrStubServer.reset()
        defer {
            if let savedShelf { group?.set(savedShelf, forKey: "continueWatchingItems") } else { group?.removeObject(forKey: "continueWatchingItems") }
            suite.removePersistentDomain(forName: suiteName)
            SeerrClient.testURLProtocolClasses = []
            SeerrStubServer.reset()
        }

        // restoreSession
        let manager = SessionManager(restoreOnLaunch: false)
        managers.append(manager)
        manager.plexConnectionPicker = PlexConnectionPicker(budget: .milliseconds(300)) { _ in true }
        manager.plexAccountStore = PlexAccountStore.testStore(token: "account-token")
        await manager.restoreSession()
        await manager.plexLaunchResolveTask?.value
        XCTAssertTrue(manager.isAuthenticated)
        XCTAssertEqual(manager.currentClient.kind, .plex)
        let capabilities = { @MainActor in manager.activeCapabilities }

        // Jellyfin-only services get a configured Jellyfin client, so a missing
        // gate shows up as a recorded request rather than a quiet notConfigured.
        let jellyfin = JellyfinClient(serverURL: url("https://jf.example:8920"), accessToken: "jf-token", userId: "me")
        let watchlistService = WatchlistService(client: jellyfin)

        // Settings sync: no identity, no read or write.
        XCTAssertNil(SettingsSyncService.syncIdentity(
            isAuthenticated: manager.isAuthenticated, session: manager.activeSessionIdentity,
            userId: manager.currentUser?.id, capabilities: manager.activeCapabilities))
        await SettingsSyncService(defaults: suite, client: { jellyfin }, capabilities: capabilities,
                                  account: { manager.activeServer.map(SettingsSyncAccount.init) }, savedAccounts: { [] }).reconcile()

        // Seerr: an address the last Jellyfin server's Lists plugin set, with a
        // saved session. Restore checks it with Seerr (not Jellyfin), and the
        // Lists refresh on Plex leaves it signed in on that address.
        suite.set(SeerrFixtures.server.absoluteString, forKey: "seerr.managedServerURL")
        let seerrCredentials = InMemorySeerrCredentials()
        seerrCredentials.setCookie(SeerrFixtures.sessionCookie, forKey: SeerrSession.cookieKey(for: SeerrFixtures.server))
        SeerrStubServer.on("GET", "/api/v1/auth/me", body: SeerrFixtures.user())
        let seerr = SeerrSession(defaults: suite, credentials: seerrCredentials, pollInterval: .zero,
                                 plexAccount: FakePlexAccount())
        await seerr.restore()
        XCTAssertEqual(SeerrStubServer.requests("GET", "/api/v1/auth/me").count, 1, "restore ran")
        let features = SashimiListsFeatures(service: watchlistService, seerr: seerr, capabilities: capabilities)
        await features.refresh()
        XCTAssertEqual(features.availability, .unavailable)
        XCTAssertEqual(seerr.serverURL, SeerrFixtures.server)
        XCTAssertEqual(seerr.state.user?.name, "mom", "Requests still signed in")
        XCTAssertNil(seerr.errorMessage)

        // Watchlist: unavailable, so no rail entry.
        let watchlist = WatchlistStore(service: watchlistService, capabilities: capabilities)
        await watchlist.refresh()
        XCTAssertEqual(watchlist.availability, .unavailable)
        XCTAssertNil(watchlist.notice)

        // Wrapped: nothing to load.
        let wrapped = WrappedStore(service: WrappedService(client: jellyfin), dismissals: WrappedDismissals(defaults: suite),
                                   capabilities: capabilities)
        await wrapped.refresh()
        XCTAssertNil(wrapped.wrapped)

        // resumingPlexConnect: a saved Connect Plex PIN waits.
        let expires = Date().addingTimeInterval(600).timeIntervalSinceReferenceDate
        suite.set(Data(#"{"pinId":42,"code":"K7QF","expiresAt":\#(expires),"userId":"me","serverURL":"https://jf.example:8920"}"#.utf8),
                  forKey: PlexConnectModel.pendingPinKey)
        let connect = PlexConnectModel(store: watchlist, defaults: suite, plexAccount: nil, capabilities: capabilities)
        await connect.resumePendingIfAny()
        XCTAssertEqual(connect.state, .idle)

        // Durable playback reports: none queued, nothing sent.
        await PlaybackReportDelivery(store: PlaybackReportStore(defaults: suite), sessionManager: manager).flush()

        // Remote control: no socket.
        CountingConnection.opened = 0
        let coordinator = RemoteControlCoordinator { CountingConnection() }
        coordinator.setForeground(true)
        coordinator.setSession(isAuthenticated: manager.remoteControlIdentity != nil, identity: manager.remoteControlIdentity ?? "")
        XCTAssertFalse(coordinator.isConnected)
        XCTAssertEqual(CountingConnection.opened, 0)

        // Network path change: the Plex client re-probes its own link; no
        // Jellyfin BitrateTest.
        await NetworkConnectionMonitor.reprobeBandwidth(capabilities: manager.activeCapabilities, client: manager.currentClient)
        await manager.currentClient.waitForAnyBandwidthMeasurement(upTo: .milliseconds(300))

        // Top Shelf: the last Jellyfin rows are gone.
        XCTAssertEqual(group?.array(forKey: "continueWatchingItems")?.count, 0)

        let jellyfinRequests = JellyfinRouteStub.recorded.filter { request in
            request.host == "jf.example" || Self.jellyfinPaths.contains { request.path.hasPrefix($0) }
                || request.headers["Authorization"]?.hasPrefix("MediaBrowser") == true || request.headers["X-Emby-Token"] != nil
        }
        XCTAssertEqual(jellyfinRequests.map(\.path), [], "a Plex-only launch calls no Jellyfin route")
        XCTAssertTrue(SeerrStubServer.requests("GET", "/api/v2/pins/42").isEmpty, "Connect Plex waits")
        XCTAssertTrue(manager.servers.allSatisfy { $0.kind == .plex })
        XCTAssertNil(manager.reauthServer)
    }
}
