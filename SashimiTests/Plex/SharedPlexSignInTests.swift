import XCTest
@testable import Sashimi

/// Task 16: one Plex account token, shared by Plex servers, the Watchlist's
/// Connect Plex and Seerr's Plex login. plex.tv PINs and Seerr answer from
/// SeerrStubServer; plex.tv's account API and the lists plugin from
/// JellyfinRouteStub.
@MainActor
final class SharedPlexSignInTests: XCTestCase {
    private let plexPath = "/SashimiLists/Watchlist/Plex"
    private let defaultsKeys = ["servers", "activeServerId", "defaultServerId", "serverURL", "userId", "userName",
                                "legacyAccessTokenServerID"]
    private var savedDefaults: [String: Any] = [:]
    private var savedLegacyToken: String?
    private var keychainToClean: Set<String> = []
    private var managers: [SessionManager] = []
    private var defaults = SeerrFixtures.defaults()
    private let credentials = InMemorySeerrCredentials()

    override func setUp() async throws {
        try await super.setUp()
        for key in defaultsKeys {
            if let value = UserDefaults.standard.object(forKey: key) { savedDefaults[key] = value }
            UserDefaults.standard.removeObject(forKey: key)
        }
        savedLegacyToken = KeychainHelper.get(forKey: "accessToken")
        SeerrStubServer.reset()
        JellyfinRouteStub.reset()
        SeerrClient.testURLProtocolClasses = [SeerrStubServer.self]
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        PlexHTTP.testURLProtocolClasses = [JellyfinRouteStub.self]
        JellyfinRouteStub.routes["GET /Playback/BitrateTest"] = (200, String(repeating: "0", count: 1_100_000))
        defaults = SeerrFixtures.defaults()
    }

    override func tearDown() async throws {
        for manager in managers {
            for server in manager.servers { keychainToClean.insert("accessToken.\(server.id)") }
        }
        managers = []
        await JellyfinClient.shared.clearCredentials()
        for key in keychainToClean { _ = KeychainHelper.delete(forKey: key) }
        keychainToClean = []
        for key in defaultsKeys {
            if let value = savedDefaults[key] {
                UserDefaults.standard.set(value, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        savedDefaults = [:]
        if let savedLegacyToken {
            _ = KeychainHelper.save(savedLegacyToken, forKey: "accessToken")
        } else {
            _ = KeychainHelper.delete(forKey: "accessToken")
        }
        WatchlistStore.shared.reset()
        SeerrClient.testURLProtocolClasses = []
        JellyfinClient.testURLProtocolClasses = []
        PlexHTTP.testURLProtocolClasses = []
        SeerrStubServer.reset()
        JellyfinRouteStub.reset()
        try await super.tearDown()
    }

    // MARK: - Helpers

    private func url(_ string: String) -> URL { URL(string: string) ?? URL(fileURLWithPath: "/") }

    private func stubPin() {
        SeerrStubServer.on("POST", "/api/v2/pins", status: 201, body: "{\"id\":42,\"code\":\"K7QF\"}")
        SeerrStubServer.on("GET", "/api/v2/pins/42", body: "{\"id\":42,\"code\":\"K7QF\",\"authToken\":\"pin-token\"}")
    }

    private func stubSeerrPlexAuth() {
        SeerrStubServer.on("POST", "/api/v1/auth/plex", body: SeerrFixtures.user(),
                           headers: ["Set-Cookie": SeerrFixtures.setCookie])
    }

    private func seerr(account: PlexAccountProviding) -> SeerrSession {
        let session = SeerrSession(defaults: defaults, credentials: credentials, pollInterval: .zero,
                                   plexAccount: account)
        _ = session.setServerAddress(SeerrFixtures.server.absoluteString)
        return session
    }

    private func watchlistStore() -> WatchlistStore {
        let client = JellyfinClient(serverURL: url("http://stub.local"), accessToken: "token", userId: "me")
        return WatchlistStore(service: WatchlistService(client: client))
    }

    private func connectModel(store: WatchlistStore, account: PlexAccountProviding) -> PlexConnectModel {
        PlexConnectModel(store: store, defaults: defaults, pollInterval: .zero, plexAccount: account)
    }

    private func linkedBodyToken(_ index: Int = 0) throws -> String? {
        let requests = JellyfinRouteStub.requests("POST", plexPath)
        let data = try XCTUnwrap(requests.indices.contains(index) ? requests[index].body : nil)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])["token"] as? String
    }

    /// Polls `condition` on the main actor for up to 5 s.
    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<500 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("condition never held", file: file, line: line)
    }

    private func jellyfinServer() -> ServerConfig {
        ServerConfig(id: "jf-1", name: "jf", url: url("https://jf.example:8920"), username: "tester", userId: "user-jf")
    }

    private func choice(id: String, name: String) -> PlexServerChoice {
        PlexServerChoice(
            id: id, name: name, isOwned: true, sourceTitle: nil, accessToken: "server-token-\(id)",
            connections: [PlexConnectionInfo(uri: url("https://192-0-2-2.\(id).plex.example:32400"),
                                             isLocal: true, isRelay: false)]
        )
    }

    /// A Jellyfin server plus `plexCount` Plex servers (the first Plex one
    /// active), with `account` as the shared Plex account.
    private func manager(plexCount: Int, account: PlexAccountStore) async throws -> (SessionManager, ServerConfig) {
        let jellyfin = jellyfinServer()
        XCTAssertTrue(KeychainHelper.save("jf-token", forKey: "accessToken.\(jellyfin.id)"))
        keychainToClean.insert("accessToken.\(jellyfin.id)")
        let manager = SessionManager(restoreOnLaunch: false, initialServers: [jellyfin],
                                     initialActiveServerId: nil, initialDefaultServerId: jellyfin.id)
        manager.plexConnectionPicker = PlexConnectionPicker(budget: .milliseconds(300)) { _ in true }
        manager.plexAccountStore = account
        managers.append(manager)
        if plexCount > 0 {
            let choices = (1...plexCount).map { choice(id: "machine-\($0)", name: "Plex \($0)") }
            let owner = PlexAccount(uuid: "account-uuid", username: "owner", thumb: nil)
            let added = try await manager.addPlexServers(choices, account: owner)
            XCTAssertEqual(added, plexCount)
        }
        return (manager, jellyfin)
    }

    // MARK: - The shared token skips the code

    func testSeerrPlexSignInSkipsCodeWhenAccountExists() async {
        stubSeerrPlexAuth()
        let session = seerr(account: FakePlexAccount(token: "shared-token"))

        session.startPlexCodeSignIn()
        await waitUntil { session.isActive }

        XCTAssertTrue(SeerrStubServer.requests("POST", "/api/v2/pins").isEmpty, "no code with a shared account")
        XCTAssertEqual(SeerrStubServer.requests("POST", "/api/v1/auth/plex").first?.json?["authToken"] as? String,
                       "shared-token")
        XCTAssertTrue(session.signedInWithPlex)
    }

    func testWatchlistConnectSkipsCodeWhenAccountExists() async throws {
        JellyfinRouteStub.routes["POST \(plexPath)"] = (200, "{\"username\":\"owner\",\"needsReconnect\":false}")
        let model = connectModel(store: watchlistStore(), account: FakePlexAccount(token: "shared-token"))

        model.startCodeFlow()
        await waitUntil { model.state == .linked }

        XCTAssertTrue(SeerrStubServer.requests("POST", "/api/v2/pins").isEmpty, "no code with a shared account")
        XCTAssertEqual(try linkedBodyToken(), "shared-token")
    }

    /// A revoked shared token is dropped and the code shows instead.
    func testRevokedSharedTokenFallsBackToTheCode() async {
        stubPin()
        SeerrStubServer.on("POST", "/api/v1/auth/plex", status: 401, body: "{}")
        let account = FakePlexAccount(token: "revoked")
        account.revalidateResult = .rejected
        account.adoptResult = .rejected
        let session = seerr(account: account)

        session.startPlexCodeSignIn()
        await waitUntil { !SeerrStubServer.requests("POST", "/api/v2/pins").isEmpty }

        XCTAssertNil(account.token())
    }

    // MARK: - A PIN sign-in fills the slot

    func testPinSignInFromSeerrFillsSharedSlot() async throws {
        stubPin()
        stubSeerrPlexAuth()
        let account = FakePlexAccount()
        let session = seerr(account: account)

        let pin = await session.beginPlexSignIn(strong: false)
        await session.completePlexSignIn(pin: try XCTUnwrap(pin))

        XCTAssertTrue(session.isActive)
        XCTAssertEqual(account.token(), "pin-token")
        XCTAssertEqual(account.adoptedTokens, ["pin-token"])
    }

    func testPinSignInFromWatchlistFillsSharedSlot() async throws {
        stubPin()
        JellyfinRouteStub.routes["POST \(plexPath)"] = (200, "{\"username\":\"owner\",\"needsReconnect\":false}")
        let account = FakePlexAccount()
        let model = connectModel(store: watchlistStore(), account: account)

        let pin = await model.begin(strong: false)
        await model.complete(pin: try XCTUnwrap(pin))

        XCTAssertEqual(model.state, .linked)
        XCTAssertEqual(account.token(), "pin-token")
        XCTAssertEqual(try linkedBodyToken(), "pin-token")
    }

    /// The real store, end to end: plex.tv verifies the PIN's token and the
    /// Keychain slot (here in memory) holds it.
    func testPinSignInFillsTheRealAccountStore() async throws {
        stubPin()
        stubSeerrPlexAuth()
        JellyfinRouteStub.routes["GET /api/v2/user"] = (200, try XCTUnwrap(String(bytes: PlexFixture.load("user"),
                                                                                   encoding: .utf8)))
        let store = PlexAccountStore.testStore(token: nil)
        let session = seerr(account: store)

        let pin = await session.beginPlexSignIn(strong: false)
        await session.completePlexSignIn(pin: try XCTUnwrap(pin))

        XCTAssertEqual(store.token(), "pin-token")
        XCTAssertEqual(store.account?.username, "owner")
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/api/v2/user").last?.headers["X-Plex-Token"], "pin-token")
    }

    // MARK: - Sign out everywhere

    func testSignOutImpactListsServersWatchlistAndRequests() throws {
        let store = PlexAccountStore.testStore(token: "t")
        let plexA = ServerConfig(id: "p1", name: "Movies", url: url("https://a.plex.example"), username: "owner",
                                 userId: "u", kind: .plex)
        let plexB = ServerConfig(id: "p2", name: "Shows", url: url("https://b.plex.example"), username: "owner",
                                 userId: "u", kind: .plex)

        let impact = store.impact(servers: [jellyfinServer(), plexA, plexB], watchlistLinked: true,
                                  seerrSignedInWithPlex: true)

        XCTAssertEqual(impact, SignOutImpact(plexServerNames: ["Movies", "Shows"], unlinksWatchlist: true,
                                             signsOutOfRequests: true))
        XCTAssertEqual(PlexAccountText.impactLines(impact), [
            "Removes 2 Plex servers", "Disconnects your Watchlist from Plex", "Signs you out of Requests"
        ])
        let none = store.impact(servers: [jellyfinServer()], watchlistLinked: false, seerrSignedInWithPlex: false)
        XCTAssertEqual(PlexAccountText.impactLines(none), [])
        XCTAssertEqual(PlexAccountText.impactLines(SignOutImpact(plexServerNames: ["Movies"], unlinksWatchlist: false,
                                                                 signsOutOfRequests: false)),
                       ["Removes 1 Plex server"])
    }

    func testSignOutEverywhereRemovesOnlyPlexThings() async throws {
        let store = PlexAccountStore.testStore(token: "shared-token")
        let (manager, jellyfin) = try await manager(plexCount: 2, account: store)
        XCTAssertEqual(manager.servers.count, 3)

        // The Watchlist syncs with Plex.
        JellyfinRouteStub.routes["GET /SashimiLists/Watchlist"] = (
            200, "{\"plex\":{\"username\":\"owner\",\"needsReconnect\":false},\"cardDismissed\":false,\"entries\":[]}"
        )
        JellyfinRouteStub.routes["DELETE \(plexPath)"] = (204, "")
        let watchlist = watchlistStore()
        await watchlist.refresh()
        XCTAssertTrue(PlexAccountStore.isWatchlistLinked(watchlist))

        // Requests came from the shared Plex account.
        stubSeerrPlexAuth()
        SeerrStubServer.on("POST", "/api/v1/auth/logout", body: "{}")
        let session = seerr(account: store)
        _ = await session.signInWithSharedPlexAccount()
        XCTAssertTrue(session.signedInWithPlex)

        let model = PlexSettingsModel(store: watchlist, account: store)
        XCTAssertEqual(model.signOutImpact(servers: manager.servers, seerr: session),
                       SignOutImpact(plexServerNames: ["Plex 1", "Plex 2"], unlinksWatchlist: true,
                                     signsOutOfRequests: true))

        await model.signOutEverywhere(session: manager, seerr: session)

        XCTAssertEqual(manager.servers.map(\.id), [jellyfin.id], "only the Jellyfin server is left")
        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.\(jellyfin.id)"), "jf-token")
        XCTAssertEqual(JellyfinRouteStub.requests("DELETE", plexPath).count, 1, "the Watchlist was unlinked")
        XCTAssertFalse(session.isActive)
        XCTAssertFalse(session.signedInWithPlex)
        XCTAssertNil(store.token())
        XCTAssertNil(store.account)
    }

    /// A Requests session made with a Seerr username is not Plex's to end.
    func testSignOutEverywhereLeavesALocalRequestsSession() async throws {
        SeerrStubServer.on("POST", "/api/v1/auth/local", body: SeerrFixtures.user(),
                           headers: ["Set-Cookie": SeerrFixtures.setCookie])
        let store = PlexAccountStore.testStore(token: "shared-token")
        let (manager, _) = try await manager(plexCount: 0, account: store)
        let session = seerr(account: store)
        await session.signInLocal(email: "mom@example.com", password: "pw")
        XCTAssertTrue(session.isActive)
        XCTAssertFalse(session.signedInWithPlex)

        await store.signOutEverywhere(session: manager, watchlist: watchlistStore(), seerr: session)

        XCTAssertTrue(session.isActive)
        XCTAssertTrue(SeerrStubServer.requests("POST", "/api/v1/auth/logout").isEmpty)
        XCTAssertNil(store.token())
    }

    func testSignedInWithPlexSurvivesRelaunchAndClearsWithTheSession() async {
        stubSeerrPlexAuth()
        SeerrStubServer.on("POST", "/api/v1/auth/logout", body: "{}")
        let account = FakePlexAccount(token: "shared-token")
        let session = seerr(account: account)
        _ = await session.signInWithSharedPlexAccount()
        XCTAssertTrue(seerr(account: account).signedInWithPlex, "persisted")

        await session.signOut()

        XCTAssertFalse(session.signedInWithPlex)
        XCTAssertFalse(seerr(account: account).signedInWithPlex)
    }
}

// Split for type_body_length; same class, same helpers.
extension SharedPlexSignInTests {
    // MARK: - Review Focus 5

    /// F15: a revoked account token signs out of Plex on this device only.
    /// Plex servers stay (sent to re-sign-in), Jellyfin is untouched, the
    /// Plex account row stops saying "Signed in as", and Seerr's own cookie
    /// keeps its session.
    func testRevokedAccountTokenSignsOutLocallyKeepsServersAndJellyfin() async throws {
        let store = PlexAccountStore.testStore(token: "shared-token")
        let (manager, jellyfin) = try await manager(plexCount: 1, account: store)
        let plex = try XCTUnwrap(manager.servers.first { $0.kind == .plex })
        XCTAssertEqual(manager.activeServerId, plex.id)

        stubSeerrPlexAuth()
        let session = seerr(account: store)
        _ = await session.signInWithSharedPlexAccount()
        XCTAssertTrue(session.isActive)

        let row = PlexSettingsModel(store: watchlistStore(), account: store)
        XCTAssertEqual(row.row, .account(username: "owner", watchlist: .hidden))
        XCTAssertEqual(row.status, "Signed in as owner")

        JellyfinRouteStub.routes["GET /api/v2/resources"] = (401, "")
        await manager.handlePlexFailure(.unauthorized, serverID: plex.id)

        XCTAssertNil(store.token())
        XCTAssertNil(store.account)
        XCTAssertEqual(row.row, .hidden, "no \"Signed in as\" once the account is gone")
        XCTAssertEqual(manager.reauthServer?.id, plex.id)
        XCTAssertEqual(Set(manager.servers.map(\.id)), [jellyfin.id, plex.id], "Plex server kept for re-sign-in")
        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.\(jellyfin.id)"), "jf-token")
        XCTAssertTrue(session.isActive, "Seerr's own cookie stays valid")
    }

    /// The account sign-out runs even when the user switched servers while
    /// plex.tv answered; only the re-sign-in prompt waits for that server.
    func testRevokedAccountTokenSignsOutEvenAfterSwitchingAway() async throws {
        let store = PlexAccountStore.testStore(token: "shared-token")
        let (manager, jellyfin) = try await manager(plexCount: 1, account: store)
        let plex = try XCTUnwrap(manager.servers.first { $0.kind == .plex })
        JellyfinRouteStub.routes["GET /api/v2/resources"] = (401, "")
        JellyfinRouteStub.delays["GET /api/v2/resources"] = 0.5

        let failure = Task { await manager.handlePlexFailure(.unauthorized, serverID: plex.id) }
        await waitUntil { !JellyfinRouteStub.requests("GET", "/api/v2/resources").isEmpty }
        await manager.switchServer(to: jellyfin.id)
        await failure.value

        XCTAssertEqual(manager.activeServerId, jellyfin.id)
        XCTAssertNil(store.token(), "the revoked account is signed out whichever server is active")
        XCTAssertNil(manager.reauthServer, "no prompt over the server the user switched to")
        XCTAssertNotNil(manager.servers.first { $0.id == plex.id })
    }

    // MARK: - Cancel

    func testCancelledPlexSignInLeavesNoServersOrToken() async throws {
        SeerrStubServer.on("POST", "/api/v2/pins", status: 201, body: "{\"id\":42,\"code\":\"K7QF\"}")
        SeerrStubServer.on("GET", "/api/v2/pins/42", body: "{\"id\":42,\"code\":\"K7QF\",\"authToken\":null}")
        let store = PlexAccountStore.testStore(token: nil)
        let (manager, jellyfin) = try await manager(plexCount: 0, account: store)

        // Requests: cancel while the code is on screen.
        let session = seerr(account: store)
        session.startPlexCodeSignIn()
        await waitUntil { session.state == .awaitingPlex(code: "K7QF") }
        session.cancelPlexSignIn()
        XCTAssertEqual(session.state, .notConfigured)

        // Watchlist: the same.
        let model = connectModel(store: watchlistStore(), account: store)
        model.startCodeFlow()
        await waitUntil { model.state == .awaitingPlex(code: "K7QF") }
        model.cancel()
        XCTAssertEqual(model.state, .idle)

        XCTAssertNil(store.token())
        XCTAssertNil(store.account)
        XCTAssertEqual(manager.servers.map(\.id), [jellyfin.id])
        XCTAssertTrue(JellyfinRouteStub.requests("GET", "/api/v2/user").isEmpty, "nothing was adopted")
    }

    // MARK: - Fix round 1

    /// The confirmation promised to disconnect the Watchlist: if the plugin
    /// refuses, nothing is signed out, so the person can try again.
    func testSignOutEverywhereKeepsEverythingWhenTheWatchlistUnlinkFails() async throws {
        let store = PlexAccountStore.testStore(token: "shared-token")
        let (manager, _) = try await manager(plexCount: 1, account: store)
        JellyfinRouteStub.routes["GET /SashimiLists/Watchlist"] = (
            200, "{\"plex\":{\"username\":\"owner\",\"needsReconnect\":false},\"cardDismissed\":false,\"entries\":[]}"
        )
        // A refusal the client doesn't retry (a 5xx would be retried with backoff).
        JellyfinRouteStub.routes["DELETE \(plexPath)"] = (403, "")
        let watchlist = watchlistStore()
        await watchlist.refresh()
        stubSeerrPlexAuth()
        SeerrStubServer.on("POST", "/api/v1/auth/logout", body: "{}")
        let session = seerr(account: store)
        _ = await session.signInWithSharedPlexAccount()
        let model = PlexSettingsModel(store: watchlist, account: store)

        let signedOut = await model.signOutEverywhere(session: manager, seerr: session)

        XCTAssertFalse(signedOut)
        XCTAssertEqual(JellyfinRouteStub.requests("DELETE", plexPath).count, 1, "the unlink was tried once")
        XCTAssertEqual(store.token(), "shared-token", "still signed in, so a retry can finish it")
        XCTAssertEqual(manager.servers.filter { $0.kind == .plex }.count, 1, "no Plex server removed")
        XCTAssertTrue(session.isActive, "Requests not signed out")
        XCTAssertTrue(PlexAccountStore.isWatchlistLinked(watchlist))
    }

    /// iOS in v1 (no shared account): Requests shows the code every time and
    /// a code sign-in fills nothing.
    func testWithoutASharedAccountRequestsShowsTheCodeEachTime() async throws {
        stubPin()
        stubSeerrPlexAuth()
        SeerrStubServer.on("POST", "/api/v1/auth/logout", body: "{}")
        let session = SeerrSession(defaults: defaults, credentials: credentials, pollInterval: .zero, plexAccount: nil)
        _ = session.setServerAddress(SeerrFixtures.server.absoluteString)

        let shortcut = await session.signInWithSharedPlexAccount()
        XCTAssertFalse(shortcut)
        let first = await session.beginPlexSignIn(strong: true)
        await session.completePlexSignIn(pin: try XCTUnwrap(first))
        XCTAssertTrue(session.isActive)
        await session.signOut()
        let second = await session.beginPlexSignIn(strong: true)
        XCTAssertNotNil(second)

        XCTAssertEqual(SeerrStubServer.requests("POST", "/api/v2/pins").count, 2, "a code each time")
        XCTAssertTrue(JellyfinRouteStub.requests("GET", "/api/v2/user").isEmpty, "nothing adopted")
    }

    /// iOS in v1: Connect Plex shows the code every time and fills nothing.
    func testWithoutASharedAccountConnectPlexShowsTheCodeEachTime() async throws {
        stubPin()
        JellyfinRouteStub.routes["POST \(plexPath)"] = (200, "{\"username\":\"owner\",\"needsReconnect\":false}")
        let model = PlexConnectModel(store: watchlistStore(), defaults: defaults, pollInterval: .zero, plexAccount: nil)

        let shortcut = await model.connectWithSharedAccountIfAvailable()
        XCTAssertFalse(shortcut)
        let first = await model.begin(strong: true)
        await model.complete(pin: try XCTUnwrap(first))
        XCTAssertEqual(model.state, .linked)
        model.cancel()
        model.startCodeFlow()
        await waitUntil { SeerrStubServer.requests("POST", "/api/v2/pins").count == 2 }
        await waitUntil { model.state == .linked }

        XCTAssertEqual(SeerrStubServer.requests("POST", "/api/v2/pins").count, 2, "a code each time")
        XCTAssertTrue(JellyfinRouteStub.requests("GET", "/api/v2/user").isEmpty, "nothing adopted")
    }

    /// PR 2 review: removing the active Plex server first used to activate
    /// the next Plex server (probes, gold flash) only to remove it too.
    func testSignOutEverywhereNeverActivatesAnotherPlexServer() async throws {
        let store = PlexAccountStore.testStore(token: "shared-token")
        let manager = SessionManager(restoreOnLaunch: false)
        manager.plexConnectionPicker = PlexConnectionPicker(budget: .milliseconds(300)) { _ in true }
        manager.plexAccountStore = store
        managers.append(manager)
        let owner = PlexAccount(uuid: "account-uuid", username: "owner", thumb: nil)
        _ = try await manager.addPlexServers([choice(id: "machine-1", name: "Plex 1"),
                                              choice(id: "machine-2", name: "Plex 2")], account: owner)
        XCTAssertEqual(manager.activeServerId, manager.servers.first?.id)
        var clientsMade = 0
        manager.plexClientFactory = { config, token in
            clientsMade += 1
            return SessionManager.makePlexClient(config: config, token: token)
        }

        await store.signOutEverywhere(session: manager, watchlist: watchlistStore(), seerr: seerr(account: store))

        XCTAssertEqual(clientsMade, 0, "no other Plex server is activated on the way out")
        XCTAssertTrue(manager.servers.isEmpty)
        XCTAssertNil(manager.activeServerId)
        XCTAssertFalse(manager.isAuthenticated)
    }

    /// A Jellyfin server saved after the Plex ones takes over, with no Plex
    /// server activated in between.
    func testSignOutEverywhereHandsOverToJellyfinSavedAfterPlex() async throws {
        let store = PlexAccountStore.testStore(token: "shared-token")
        let (seed, jellyfin) = try await manager(plexCount: 2, account: store)
        let plexServers = seed.servers.filter { $0.kind == .plex }
        let manager = SessionManager(restoreOnLaunch: false, initialServers: plexServers + [jellyfin],
                                     initialActiveServerId: nil, initialDefaultServerId: jellyfin.id)
        manager.plexConnectionPicker = PlexConnectionPicker(budget: .milliseconds(300)) { _ in true }
        manager.plexAccountStore = store
        managers.append(manager)
        await manager.switchServer(to: plexServers[0].id)
        XCTAssertEqual(manager.currentClient.kind, .plex)
        var clientsMade = 0
        manager.plexClientFactory = { config, token in
            clientsMade += 1
            return SessionManager.makePlexClient(config: config, token: token)
        }

        await store.signOutEverywhere(session: manager, watchlist: watchlistStore(), seerr: seerr(account: store))

        XCTAssertEqual(clientsMade, 0, "no other Plex server is activated on the way out")
        XCTAssertEqual(manager.servers.map(\.id), [jellyfin.id])
        XCTAssertEqual(manager.activeServerId, jellyfin.id)
        XCTAssertTrue(manager.isAuthenticated)
        XCTAssertTrue((manager.currentClient as AnyObject) === JellyfinClient.shared)
    }

    /// The confirmation lists what signing out removes, or says it only
    /// signs out here when it removes nothing else.
    func testSignOutConfirmationAlwaysSaysSomething() async throws {
        let store = PlexAccountStore.testStore(token: "t")
        let watchlist = watchlistStore()
        let model = PlexSettingsModel(store: watchlist, account: store)
        let session = seerr(account: store)

        XCTAssertEqual(model.signOutMessage(servers: [jellyfinServer()], seerr: session),
                       "Signs you out of Plex on this Apple TV.")

        let plex = ServerConfig(id: "p1", name: "Movies", url: url("https://a.plex.example"), username: "owner",
                                userId: "u", kind: .plex)
        JellyfinRouteStub.routes["GET /SashimiLists/Watchlist"] = (
            200, "{\"plex\":{\"username\":\"owner\",\"needsReconnect\":false},\"cardDismissed\":false,\"entries\":[]}"
        )
        await watchlist.refresh()
        XCTAssertEqual(model.signOutMessage(servers: [jellyfinServer(), plex], seerr: session),
                       "Removes 1 Plex server\nDisconnects your Watchlist from Plex")

        let noAccount = PlexSettingsModel(store: watchlist, account: nil)
        XCTAssertEqual(noAccount.signOutMessage(servers: [plex], seerr: session), "")
    }
}
