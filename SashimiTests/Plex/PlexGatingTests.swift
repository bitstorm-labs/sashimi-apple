import XCTest
@testable import Sashimi

/// Task 17: what a Plex server can't do is hidden, and the services that
/// would otherwise call Jellyfin-only routes don't run. Jellyfin keeps every
/// entry exactly as before.
///
/// The Plex-only cold launch (Review Focus 1) is pinned by
/// `SessionManagerPlexTests.testPlexOnlyLaunchMakesNoJellyfinRequests`, which
/// needs that class's server helpers. The Top Shelf clearing on Plex is
/// `PlexTopShelfTests` and `testPlexActivationEmptiesTheTopShelf`.
@MainActor
final class PlexGatingTests: XCTestCase {
    private var credentials = InMemorySeerrCredentials()

    override func setUp() {
        super.setUp()
        JellyfinRouteStub.reset()
        SeerrStubServer.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        SeerrClient.testURLProtocolClasses = [SeerrStubServer.self]
        credentials = InMemorySeerrCredentials()
    }

    override func tearDown() {
        JellyfinClient.testURLProtocolClasses = []
        SeerrClient.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
        super.tearDown()
    }

    // MARK: Fixtures

    private let host = "gating.stub"

    private func jellyfinClient() throws -> JellyfinClient {
        JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://\(host)")), accessToken: "token", userId: "me")
    }

    private func signedOutSeerr() -> SeerrSession {
        SeerrSession(defaults: SeerrFixtures.defaults(), credentials: credentials, pollInterval: .zero,
                     plexAccount: FakePlexAccount())
    }

    private func library(_ id: String) throws -> JellyfinLibrary {
        try JSONDecoder().decode(JellyfinLibrary.self, from: Data(#"{"Id":"\#(id)","Name":"\#(id)"}"#.utf8))
    }

    private let rows: [HomeRowConfig] = [
        .builtIn(.hero), .builtIn(.continueWatching), .builtIn(.requests), .builtIn(.channels),
        .library(id: "movies", name: "Movies")
    ]

    // MARK: Rail

    func testPlexHidesWatchlistDashboardChannelsAndLists() throws {
        let available = RailOrder.conditionalDestinations(
            seerr: .signedIn(SeerrUser(id: 1)), canViewDashboard: true, hasWatchlist: true, capabilities: .plex
        )
        XCTAssertEqual(available, [.requests], "Seerr stays; Watchlist and Dashboard go")

        let navIds = MainTabView.navRows(
            rowConfigs: rows, libraries: [try library("movies")], hidden: [], available: available, capabilities: .plex
        ).map(\.id)
        XCTAssertEqual(navIds, [.home, .search, .requests, .library("movies"), .settings], "Requests sits where its Home row is")

        XCTAssertEqual(
            RailOrder.gatedNavDestinations(
                [.search, .watchlist, .finTV, .library("a"), .lists, .requests, .dashboard, .downloads],
                capabilities: .plex
            ),
            [.search, .library("a"), .requests, .downloads]
        )
    }

    func testJellyfinMenuUnchangedWithCapabilities() throws {
        let states: [SeerrAuthState] = [.notConfigured, .signedIn(SeerrUser(id: 1)), .expired, .awaitingPlex(code: "K7QF")]
        for seerr in states {
            for dashboard in [false, true] {
                for watchlist in [false, true] {
                    for downloads in [false, true] {
                        XCTAssertEqual(
                            RailOrder.conditionalDestinations(seerr: seerr, canViewDashboard: dashboard, hasWatchlist: watchlist,
                                                              hasDownloads: downloads, capabilities: .jellyfin),
                            RailOrder.conditionalDestinations(seerr: seerr, canViewDashboard: dashboard, hasWatchlist: watchlist,
                                                              hasDownloads: downloads)
                        )
                    }
                }
            }
        }
        let every: [RailOrder.Destination] = [.search, .watchlist, .finTV, .library("a"), .lists, .requests, .dashboard, .downloads]
        XCTAssertEqual(RailOrder.gatedNavDestinations(every, capabilities: .jellyfin), every)

        let available: [RailOrder.Destination] = [.watchlist, .requests, .dashboard]
        let libraries = [try library("movies")]
        XCTAssertEqual(
            MainTabView.navRows(rowConfigs: rows, libraries: libraries, hidden: [], available: available, capabilities: .jellyfin),
            MainTabView.navRows(rowConfigs: rows, libraries: libraries, hidden: [], available: available)
        )
    }

    // MARK: Launch services

    func testListsFeaturesBecomeUnavailableOnPlex() async throws {
        var capabilities = ServerCapabilities.jellyfin
        JellyfinRouteStub.routes["GET /SashimiLists/Config"] = (200, #"{"requestsUrl":null}"#)
        let features = SashimiListsFeatures(service: WatchlistService(client: try jellyfinClient()), seerr: signedOutSeerr(),
                                            capabilities: { capabilities })
        await features.refresh()
        XCTAssertEqual(features.availability, .available)

        capabilities = .plex
        JellyfinRouteStub.reset()
        await features.refresh()

        XCTAssertEqual(features.availability, .unavailable, "never the last Jellyfin server's answer")
        XCTAssertTrue(JellyfinRouteStub.recorded.isEmpty, "no request on Plex")
    }

    /// Seerr stays when configured: an address the Jellyfin server's Lists
    /// plugin set keeps working on Plex, signed in, and Jellyfin is as today.
    func testSeerrKeepsThePluginsAddressAndSessionOnPlex() async throws {
        credentials.setCookie(SeerrFixtures.sessionCookie, forKey: SeerrSession.cookieKey(for: SeerrFixtures.server))
        SeerrStubServer.on("GET", "/api/v1/auth/me", body: SeerrFixtures.user())
        let seerr = signedOutSeerr()
        var capabilities = ServerCapabilities.jellyfin
        JellyfinRouteStub.routes["GET /SashimiLists/Config"] = (200, #"{"requestsUrl":"\#(SeerrFixtures.server.absoluteString)"}"#)
        // A Jellyfin server stays saved while Plex is active.
        let features = SashimiListsFeatures(service: WatchlistService(client: try jellyfinClient()), seerr: seerr,
                                            capabilities: { capabilities }, hasJellyfinServer: { true })

        func assertSignedInOnPluginAddress(_ when: String, line: UInt = #line) {
            XCTAssertEqual(seerr.serverURL, SeerrFixtures.server, when, line: line)
            XCTAssertTrue(seerr.isServerAddressManaged, when, line: line)
            XCTAssertEqual(seerr.state.user?.name, "mom", when, line: line)
            XCTAssertNotNil(seerr.client, when, line: line)
        }

        await features.refresh()
        assertSignedInOnPluginAddress("on Jellyfin")

        capabilities = .plex
        JellyfinRouteStub.reset()
        await features.refresh()
        assertSignedInOnPluginAddress("on Plex")
        XCTAssertTrue(JellyfinRouteStub.recorded.isEmpty)

        capabilities = .jellyfin
        JellyfinRouteStub.routes["GET /SashimiLists/Config"] = (200, #"{"requestsUrl":"\#(SeerrFixtures.server.absoluteString)"}"#)
        await features.refresh()
        assertSignedInOnPluginAddress("back on Jellyfin")

        // A Jellyfin plugin that sets no address still hands it back, as today.
        JellyfinRouteStub.routes["GET /SashimiLists/Config"] = (200, #"{"requestsUrl":null}"#)
        await features.refresh()
        XCTAssertFalse(seerr.isServerAddressManaged)
    }

    func testWrappedLoadsNothingOnPlex() async throws {
        var capabilities = ServerCapabilities.jellyfin
        JellyfinRouteStub.routes["GET /SashimiLists/Wrapped"] = (200, WrappedFixtures.fullJSON)
        let suite = "PlexGatingTests.wrapped"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WrappedStore(service: WrappedService(client: try jellyfinClient()),
                                 dismissals: WrappedDismissals(defaults: defaults), capabilities: { capabilities })
        await store.refresh()
        XCTAssertTrue(store.showsEntry)

        capabilities = .plex
        JellyfinRouteStub.reset()
        await store.refresh()
        await store.refreshOnReturn()

        XCTAssertNil(store.wrapped, "never the last Jellyfin user's year")
        XCTAssertFalse(store.showsEntry)
        XCTAssertFalse(store.showsHomeRow)
        XCTAssertTrue(JellyfinRouteStub.recorded.isEmpty)
    }

    func testWatchlistBecomesUnavailableOnPlexWithoutARequest() async throws {
        var capabilities = ServerCapabilities.jellyfin
        let store = WatchlistStore(service: WatchlistService(client: try jellyfinClient()), capabilities: { capabilities })
        JellyfinRouteStub.routes["GET /SashimiLists/Watchlist"] = (200, #"{"entries":[]}"#)
        await store.refresh()
        let jellyfinRequests = JellyfinRouteStub.recorded.count
        XCTAssertGreaterThan(jellyfinRequests, 0)

        capabilities = .plex
        JellyfinRouteStub.reset()
        await store.refresh()

        XCTAssertEqual(store.availability, .unavailable)
        XCTAssertNil(store.watchlist)
        XCTAssertFalse(RailOrder.hasWatchlist(store.availability))
        XCTAssertTrue(JellyfinRouteStub.recorded.isEmpty)
    }

    func testSettingsSyncHasNoIdentityAndSendsNothingOnPlex() async throws {
        XCTAssertNil(SettingsSyncService.syncIdentity(isAuthenticated: true, session: "plex-1:0", userId: "u",
                                                      capabilities: .plex))
        XCTAssertEqual(SettingsSyncService.syncIdentity(isAuthenticated: true, session: "jf-1:0", userId: "u",
                                                        capabilities: .jellyfin), "jf-1:0:u")
        XCTAssertNil(SettingsSyncService.syncIdentity(isAuthenticated: false, session: "none:0", userId: nil,
                                                      capabilities: .jellyfin))

        let suite = "PlexGatingTests.sync"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = try jellyfinClient()
        let service = SettingsSyncService(defaults: defaults, client: { client }, capabilities: { .plex },
                                          account: { SettingsSyncAccount(serverID: "plex-1", userID: "u") }, savedAccounts: { [] })
        await service.reconcile()
        XCTAssertTrue(JellyfinRouteStub.recorded.isEmpty)
    }

    /// A path change re-probes the active server's own client: Plex measures
    /// its link too now, and the shared Jellyfin client (unconfigured while
    /// Plex is active) is never the one asked.
    func testBandwidthReprobeGoesToTheActiveServersClient() async throws {
        XCTAssertTrue(ServerCapabilities.plex.adaptiveQuality, "Plex Auto is measured")
        let plex = FakeMediaServerClient(kind: .plex)
        await NetworkConnectionMonitor.reprobeBandwidth(capabilities: .plex, client: plex)
        let plexCalls = await plex.calls
        XCTAssertEqual(plexCalls, ["startBandwidthMeasurement"])

        var fixedCap = ServerCapabilities.jellyfin
        fixedCap.adaptiveQuality = false
        let fixed = FakeMediaServerClient(kind: .jellyfin, capabilities: fixedCap)
        await NetworkConnectionMonitor.reprobeBandwidth(capabilities: fixedCap, client: fixed)
        let fixedCalls = await fixed.calls
        XCTAssertTrue(fixedCalls.isEmpty, "no probe where Auto doesn't adapt")

        JellyfinRouteStub.routes["GET /Playback/BitrateTest"] = (200, String(repeating: "0", count: 1000))
        let jellyfinSide = try jellyfinClient()
        await NetworkConnectionMonitor.reprobeBandwidth(capabilities: .jellyfin, client: jellyfinSide)
        await jellyfinSide.waitForAnyBandwidthMeasurement(upTo: .seconds(2))
        XCTAssertFalse(JellyfinRouteStub.requests("GET", "/Playback/BitrateTest").isEmpty, "Jellyfin still probes")
    }

    func testPendingConnectPlexWaitsOnPlexAndIsKept() async throws {
        let suite = "PlexGatingTests.connect"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let expires = Date().addingTimeInterval(600).timeIntervalSinceReferenceDate
        let pending = #"{"pinId":42,"code":"K7QF","expiresAt":\#(expires),"userId":"me","serverURL":"http://\#(host)"}"#
        defaults.set(Data(pending.utf8), forKey: PlexConnectModel.pendingPinKey)
        let store = WatchlistStore(service: WatchlistService(client: try jellyfinClient()), capabilities: { .plex })
        let model = PlexConnectModel(store: store, defaults: defaults, plexAccount: nil, capabilities: { .plex })

        await model.resumePendingIfAny()

        XCTAssertEqual(model.state, .idle)
        XCTAssertNotNil(defaults.data(forKey: PlexConnectModel.pendingPinKey), "kept for the Jellyfin server it belongs to")
        XCTAssertTrue(SeerrStubServer.requests("GET", "/api/v2/pins/42").isEmpty, "plex.tv not asked")
        XCTAssertTrue(JellyfinRouteStub.recorded.isEmpty)
    }

    func testRemoteControlHasNoIdentityOnPlex() {
        XCTAssertNil(SessionManager.remoteControlIdentity(isAuthenticated: true, session: "plex-1:0", capabilities: .plex))
        XCTAssertEqual(SessionManager.remoteControlIdentity(isAuthenticated: true, session: "jf-1:0", capabilities: .jellyfin),
                       "jf-1:0")
        XCTAssertNil(SessionManager.remoteControlIdentity(isAuthenticated: false, session: "none:0", capabilities: .jellyfin))
    }

    /// The detail page's menus follow the server the page shows.
    func testDetailCapabilitiesFollowThePagesServer() throws {
        let jellyfin = try server("jf-detail", url: "http://jf.gating", kind: .jellyfin)
        let plex = try server("px-detail", url: "http://px.gating", kind: .plex)
        let manager = SessionManager(restoreOnLaunch: false, initialServers: [jellyfin, plex],
                                     initialActiveServerId: nil, initialDefaultServerId: nil)
        XCTAssertEqual(manager.capabilities(forServerID: nil), .jellyfin, "signed out: today's menus")
        XCTAssertEqual(manager.capabilities(forServerID: jellyfin.id), .jellyfin)
        XCTAssertEqual(manager.capabilities(forServerID: plex.id), .plex)
        XCTAssertEqual(manager.capabilities(forServerID: "gone"), .jellyfin)
    }

    // MARK: Cross-server search and discovery

    private func server(_ id: String, url: String, kind: ServerKind) throws -> ServerConfig {
        ServerConfig(id: id, name: id, url: try XCTUnwrap(URL(string: url)), username: "tester", userId: "user-\(id)",
                     kind: kind, plex: nil)
    }

    func testCrossServerSearchSkipsPlexServers() async throws {
        let jellyfin = try server("jf", url: "http://jf.gating", kind: .jellyfin)
        let plex = try server("px", url: "http://px.gating", kind: .plex)
        JellyfinRouteStub.routes["GET /Users/user-jf/Items"] = (200, #"{"Items":[],"TotalRecordCount":0}"#)

        _ = await MultiServerSearchService.searchWithStatus(query: "dune", servers: [jellyfin, plex], tokenProvider: { _ in "t" })

        XCTAssertFalse(JellyfinRouteStub.requests(host: "jf.gating").isEmpty)
        XCTAssertTrue(JellyfinRouteStub.requests(host: "px.gating").isEmpty, "Plex is Jellyfin-only search in v1")
    }

    func testTitleDiscoveryAndFilmographySkipPlexServers() async throws {
        let jellyfin = try server("jf", url: "http://jf.gating", kind: .jellyfin)
        let plex = try server("px", url: "http://px.gating", kind: .plex)

        _ = try? await MultiServerTitleDiscoveryService.search(query: "dune", limit: 5, servers: [jellyfin, plex],
                                                               tokenProvider: { _ in "t" })
        XCTAssertFalse(JellyfinRouteStub.requests(host: "jf.gating").isEmpty)
        XCTAssertTrue(JellyfinRouteStub.requests(host: "px.gating").isEmpty)

        do {
            _ = try await MultiServerTitleDiscoveryService.search(query: "dune", limit: 5, serverID: plex.id,
                                                                  servers: [jellyfin, plex], tokenProvider: { _ in "t" })
            XCTFail("a Plex server is not a discovery server")
        } catch {
            XCTAssertEqual(error as? MultiServerTitleDiscoveryError, .serverNotFound)
        }

        JellyfinRouteStub.reset()
        let person = try JSONDecoder().decode(PersonInfo.self, from: Data(#"{"Id":"p1","Name":"Someone"}"#.utf8))
        _ = try? await MultiServerPeopleService.search(person: person, originatingServerID: nil, servers: [jellyfin, plex],
                                                       tokenProvider: { _ in "t" })
        XCTAssertFalse(JellyfinRouteStub.requests(host: "jf.gating").isEmpty)
        XCTAssertTrue(JellyfinRouteStub.requests(host: "px.gating").isEmpty)
    }
}

// MARK: - Library filter (task 20)

extension PlexGatingTests {
    /// Plex has no favorites: the library filter menu doesn't offer them.
    func testLibraryFilterHidesFavoritesOnPlex() {
        XCTAssertEqual(LibraryFilterOption.available(for: .plex), [.all, .unwatched, .watched])
        XCTAssertEqual(LibraryFilterOption.available(for: .jellyfin), LibraryFilterOption.allCases)
    }
}
