import XCTest
@testable import Sashimi

private final class InMemoryPlexTokenStore: PlexTokenStore {
    var token: String?
    init(_ token: String?) { self.token = token }
    func get() -> String? { token }
    func set(_ token: String?) { self.token = token }
}

/// Counts probe calls (one connection per server here, so probes == picker runs).
final class ProbeCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func bump() { lock.withLock { value += 1 } }
    var count: Int { lock.withLock { value } }
}

/// Task 13: SessionManager owns the active client. With a Jellyfin server (or
/// none) `currentClient` is `JellyfinClient.shared` itself; only while a Plex
/// server is active is it that server's `PlexClient`.
@MainActor
final class SessionManagerPlexTests: XCTestCase {
    private let defaultsKeys = ["servers", "activeServerId", "defaultServerId", "serverURL", "userId", "userName",
                                "legacyAccessTokenServerID", "activeServerKind"]
    private var savedDefaults: [String: Any] = [:]
    private var savedLegacyToken: String?
    private var keychainToClean: Set<String> = []
    var managers: [SessionManager] = []

    private let jellyfinURL = "https://jf.example:8920"
    private let localURI = "https://192-0-2-2.abc.plex.example:32400"
    private let remoteURI = "https://192-0-2-1.abc.plex.example:32400"
    let machineID = "machine-1"

    override func setUp() async throws {
        try await super.setUp()
        for key in defaultsKeys {
            if let value = UserDefaults.standard.object(forKey: key) { savedDefaults[key] = value }
            UserDefaults.standard.removeObject(forKey: key)
        }
        savedLegacyToken = KeychainHelper.get(forKey: "accessToken")
        _ = KeychainHelper.delete(forKey: "accessToken")
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        PlexHTTP.testURLProtocolClasses = [JellyfinRouteStub.self]
        JellyfinRouteStub.routes["GET /Playback/BitrateTest"] = (200, String(repeating: "0", count: 1_100_000))
        WatchlistStore.shared.reset()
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
        JellyfinClient.testURLProtocolClasses = []
        PlexHTTP.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
        try await super.tearDown()
    }

    // MARK: - Helpers

    private func url(_ string: String) -> URL { URL(string: string) ?? URL(fileURLWithPath: "/") }

    private func jellyfinServer(id: String = "jf-1") -> ServerConfig {
        ServerConfig(id: id, name: id, url: url(jellyfinURL), username: "tester", userId: "user-\(id)")
    }

    private func saveToken(_ token: String, for id: String) {
        XCTAssertTrue(KeychainHelper.save(token, forKey: "accessToken.\(id)"))
        keychainToClean.insert("accessToken.\(id)")
    }

    func choice(
        id: String? = nil, token: String = "plex-server-token", connections: [PlexConnectionInfo]? = nil
    ) -> PlexServerChoice {
        PlexServerChoice(
            id: id ?? machineID, name: "Home", isOwned: true, sourceTitle: nil, accessToken: token,
            connections: connections ?? [PlexConnectionInfo(uri: url(localURI), isLocal: true, isRelay: false)]
        )
    }

    let account = PlexAccount(uuid: "account-uuid", username: "owner", thumb: nil)

    /// A picker whose probe answers `alive` for every connection, counting calls.
    private func picker(alive: Bool = true, counter: ProbeCounter? = nil) -> PlexConnectionPicker {
        PlexConnectionPicker(budget: .milliseconds(300)) { _ in
            counter?.bump()
            return alive
        }
    }

    func makeManager(
        servers: [ServerConfig] = [], active: String? = nil, accountToken: String? = "account-token"
    ) -> SessionManager {
        let manager = SessionManager(
            restoreOnLaunch: false, initialServers: servers,
            initialActiveServerId: active, initialDefaultServerId: servers.first?.id
        )
        manager.plexConnectionPicker = picker()
        let suite = "SessionManagerPlexTests.\(UUID().uuidString)"
        manager.plexAccountStore = PlexAccountStore(
            defaults: UserDefaults(suiteName: suite) ?? .standard,
            keychain: InMemoryPlexTokenStore(accountToken)
        )
        managers.append(manager)
        return manager
    }

    /// Signed in to one Jellyfin server, shared client configured.
    func jellyfinSession() async -> (SessionManager, ServerConfig) {
        let server = jellyfinServer()
        saveToken("jf-token", for: server.id)
        let manager = makeManager(servers: [server])
        await manager.switchServer(to: server.id)
        return (manager, server)
    }

    func addPlex(_ manager: SessionManager, token: String = "plex-server-token") async throws -> ServerConfig {
        let added = try await manager.addPlexServers([choice(token: token)], account: account)
        XCTAssertEqual(added, 1)
        let plex = try XCTUnwrap(manager.servers.first(where: { $0.kind == .plex }))
        keychainToClean.insert("accessToken.\(plex.id)")
        return plex
    }

    func resourcesJSON(machineIdentifier: String, token: String) -> String {
        """
        [{"name":"Home","clientIdentifier":"\(machineIdentifier)","provides":"server","owned":true,
          "accessToken":"\(token)",
          "connections":[{"uri":"\(localURI)","local":true,"relay":false}]}]
        """
    }

    /// The token JellyfinClient.shared would send now. Built, not sent: the
    /// shared client's URLSession predates the test stub.
    private func sharedJellyfinToken() async -> String? {
        await JellyfinClient.shared.subtitleRequest(itemId: "i", mediaSourceId: nil, subtitleIndex: 0)?
            .value(forHTTPHeaderField: "X-Emby-Token")
    }

    // MARK: - currentClient identity

    func testCurrentClientIsSharedJellyfinClientForJellyfin() async {
        let (manager, _) = await jellyfinSession()
        XCTAssertTrue((manager.currentClient as AnyObject) === JellyfinClient.shared)
        XCTAssertEqual(manager.activeCapabilities, .jellyfin)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "activeServerKind"), "jellyfin")
    }

    func testCurrentClientIsSharedJellyfinClientWhenSignedOut() {
        let manager = makeManager()
        XCTAssertTrue((manager.currentClient as AnyObject) === JellyfinClient.shared)
        XCTAssertEqual(manager.activeCapabilities, .jellyfin)
    }

    // MARK: - Adding Plex servers

    func testAddPlexServersActivatesFirstAndStoresPerServerToken() async throws {
        let manager = makeManager()
        let plex = try await addPlex(manager)

        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.\(plex.id)"), "plex-server-token")
        XCTAssertEqual(manager.activeServerId, plex.id)
        XCTAssertEqual(manager.defaultServerId, plex.id)
        XCTAssertTrue(manager.isAuthenticated)
        XCTAssertEqual(manager.currentClient.kind, .plex)
        XCTAssertEqual(manager.activeCapabilities, .plex)
        XCTAssertEqual(plex.url.absoluteString, localURI)
        XCTAssertEqual(plex.plex?.lastGoodURI?.absoluteString, localURI)
        XCTAssertEqual(plex.plex?.machineIdentifier, machineID)
        XCTAssertEqual(plex.plex?.accountUUID, account.uuid)
        XCTAssertEqual(plex.userId, account.uuid)
        XCTAssertEqual(plex.username, account.username)
        XCTAssertFalse(manager.isAdministrator)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "activeServerKind"), "plex")
        let client = try XCTUnwrap(manager.currentClient as? PlexClient)
        XCTAssertEqual(client.serverID, plex.id)
        XCTAssertEqual(client.machineIdentifier, machineID)
        XCTAssertEqual(client.baseURL.absoluteString, localURI)
        XCTAssertEqual(PlexLiveAddresses.url(for: plex.id)?.absoluteString, localURI)
        // No Jellyfin route was called for the Plex activation (no probe, no admin lookup).
        XCTAssertTrue(JellyfinRouteStub.requests(host: "jf.example").isEmpty)
    }

    func testUnreachablePlexServerIsNotAdded() async throws {
        let manager = makeManager()
        manager.plexConnectionPicker = picker(alive: false)
        let added = try await manager.addPlexServers([choice()], account: account)
        XCTAssertEqual(added, 0)
        XCTAssertTrue(manager.servers.isEmpty)
        XCTAssertFalse(manager.isAuthenticated)
    }

    func testPlexActivationClearsJellyfinSharedClientAndLegacyToken() async throws {
        let (manager, _) = await jellyfinSession()
        let configured = await JellyfinClient.shared.currentServerURL
        XCTAssertNotNil(configured)
        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken"), "jf-token")

        let plex = try await addPlex(manager)

        let cleared = await JellyfinClient.shared.currentServerURL
        XCTAssertNil(cleared)
        XCTAssertNil(KeychainHelper.get(forKey: "accessToken"))
        XCTAssertNil(UserDefaults.standard.string(forKey: "legacyAccessTokenServerID"))
        XCTAssertEqual(manager.activeServerId, plex.id)
    }

    /// Task 9 carry: the image pipeline sends the legacy token as X-Emby-Token
    /// to the legacy origin, so neither mirror may ever hold a Plex URL or token.
    func testLegacyMirrorsNeverHoldPlexURLOrToken() async throws {
        let (manager, jellyfin) = await jellyfinSession()
        let plex = try await addPlex(manager, token: "plex-secret")

        func assertNoPlexInMirrors(_ step: String) {
            let mirrorURL = UserDefaults.standard.string(forKey: "serverURL")
            XCTAssertFalse(mirrorURL?.contains("plex") ?? false, step)
            XCTAssertNotEqual(KeychainHelper.get(forKey: "accessToken"), "plex-secret", step)
            XCTAssertNotEqual(UserDefaults.standard.string(forKey: "legacyAccessTokenServerID"), plex.id, step)
        }
        assertNoPlexInMirrors("after add")

        await manager.switchServer(to: jellyfin.id)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "serverURL"), jellyfinURL)
        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken"), "jf-token")

        await manager.switchServer(to: plex.id)
        assertNoPlexInMirrors("after switch")
        XCTAssertNil(KeychainHelper.get(forKey: "accessToken"))

        manager.plexConnectionPicker = PlexConnectionPicker(budget: .milliseconds(300)) { _ in true }
        _ = await manager.reresolvePlexConnection(serverID: plex.id)
        assertNoPlexInMirrors("after re-resolve")

        await manager.restoreActiveClient()
        assertNoPlexInMirrors("after restoreActiveClient")
    }

    func testMakeClientIsNilForPlexServer() async throws {
        let manager = makeManager()
        let plex = try await addPlex(manager)
        XCTAssertNil(manager.makeClient(for: plex.id))
        let media = try XCTUnwrap(manager.makeMediaClient(for: plex.id))
        XCTAssertEqual(media.kind, .plex)
    }

    func testMakeMediaClientForJellyfinIsBoundJellyfinClient() async throws {
        let server = jellyfinServer()
        saveToken("jf-token", for: server.id)
        let manager = makeManager(servers: [server])
        let media = try XCTUnwrap(manager.makeMediaClient(for: server.id))
        XCTAssertEqual(media.kind, .jellyfin)
        XCTAssertFalse((media as AnyObject) === JellyfinClient.shared)
        let bound = try XCTUnwrap(media as? JellyfinClient)
        let boundURL = await bound.currentServerURL
        XCTAssertEqual(boundURL?.absoluteString, jellyfinURL)
    }

    func testDuplicatePlexServerRefused() async throws {
        let manager = makeManager()
        _ = try await addPlex(manager)
        do {
            _ = try await manager.addPlexServers([choice()], account: account)
            XCTFail("a second add of the same server must throw")
        } catch SessionError.duplicateServer {
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertEqual(manager.servers.count, 1)
    }

    // MARK: - Review Focus 2

    func testSwitchJellyfinPlexJellyfinRestoresSharedClient() async throws {
        let (manager, jellyfin) = await jellyfinSession()
        let jellyfinToken = await sharedJellyfinToken()
        XCTAssertEqual(jellyfinToken, "jf-token")

        WatchlistStore.shared.notice = "from jellyfin"
        let plex = try await addPlex(manager)
        XCTAssertNil(WatchlistStore.shared.notice, "switching to Plex resets the Watchlist")
        XCTAssertFalse((manager.currentClient as AnyObject) === JellyfinClient.shared)
        let onPlexURL = await JellyfinClient.shared.currentServerURL
        XCTAssertNil(onPlexURL)
        let onPlexToken = await sharedJellyfinToken()
        XCTAssertNil(onPlexToken)
        XCTAssertFalse(manager.isAdministrator)

        WatchlistStore.shared.notice = "from plex"
        await manager.switchServer(to: jellyfin.id)

        XCTAssertTrue((manager.currentClient as AnyObject) === JellyfinClient.shared)
        XCTAssertEqual(manager.activeServerId, jellyfin.id)
        XCTAssertEqual(manager.activeCapabilities, .jellyfin)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "activeServerKind"), "jellyfin")
        XCTAssertNil(WatchlistStore.shared.notice, "switching back resets the Watchlist again")
        let backURL = await JellyfinClient.shared.currentServerURL
        XCTAssertEqual(backURL?.absoluteString, jellyfinURL)
        let backToken = await sharedJellyfinToken()
        XCTAssertEqual(backToken, "jf-token")
        XCTAssertEqual(UserDefaults.standard.string(forKey: "serverURL"), jellyfinURL)
        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken"), "jf-token")
        XCTAssertEqual(UserDefaults.standard.string(forKey: "legacyAccessTokenServerID"), jellyfin.id)
        XCTAssertNotNil(manager.servers.first(where: { $0.id == plex.id }))
    }
}

extension SessionManagerPlexTests {
    // MARK: - Review Focus 4

    func testNetworkFailureReresolvesOnceThenReportsUnreachable() async throws {
        let manager = makeManager()
        let plex = try await addPlex(manager)
        let counter = ProbeCounter()
        manager.plexConnectionPicker = picker(alive: false, counter: counter)

        await manager.handlePlexFailure(.network, serverID: plex.id)
        await manager.handlePlexFailure(.network, serverID: plex.id)

        XCTAssertEqual(counter.count, 1, "two failures inside 30 s run the picker once")
        let after = try XCTUnwrap(manager.servers.first(where: { $0.id == plex.id }))
        XCTAssertEqual(after.url, plex.url, "nothing answered: the address stays")
        let client = try XCTUnwrap(manager.currentClient as? PlexClient)
        XCTAssertEqual(client.baseURL, plex.url)
        XCTAssertTrue(manager.isAuthenticated)
    }

    func testNetworkFailureAfterDebounceWindowReresolvesAgain() async throws {
        let manager = makeManager()
        let plex = try await addPlex(manager)
        let counter = ProbeCounter()
        manager.plexConnectionPicker = picker(alive: false, counter: counter)
        var clock = Date(timeIntervalSince1970: 1_000_000)
        manager.plexNow = { clock }

        await manager.handlePlexFailure(.network, serverID: plex.id)
        clock.addTimeInterval(31)
        await manager.handlePlexFailure(.network, serverID: plex.id)
        XCTAssertEqual(counter.count, 2)
    }

    func testClientTransportFailureTriggersReresolveAndRepoints() async throws {
        let manager = makeManager()
        let both = [PlexConnectionInfo(uri: url(localURI), isLocal: true, isRelay: false),
                    PlexConnectionInfo(uri: url(remoteURI), isLocal: false, isRelay: false)]
        _ = try await manager.addPlexServers([choice(connections: both)], account: account)
        let plex = try XCTUnwrap(manager.servers.first)
        XCTAssertEqual(plex.url.absoluteString, localURI)
        // The local address stops answering; only the remote one does now.
        let remote = remoteURI
        manager.plexConnectionPicker = PlexConnectionPicker(budget: .milliseconds(300)) { uri in
            uri.absoluteString == remote
        }

        JellyfinRouteStub.transportFailures.insert("GET /library/metadata/5")
        let client = try XCTUnwrap(manager.currentClient as? PlexClient)
        _ = try? await client.getItem(itemId: "5")

        let deadline = Date().addingTimeInterval(5)
        while manager.servers.first(where: { $0.id == plex.id })?.url.absoluteString != remoteURI, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let after = try XCTUnwrap(manager.servers.first(where: { $0.id == plex.id }))
        XCTAssertEqual(after.url.absoluteString, remoteURI)
        XCTAssertEqual(after.plex?.lastGoodURI?.absoluteString, remoteURI)
        XCTAssertEqual(client.baseURL.absoluteString, remoteURI, "the same client is repointed")
        XCTAssertEqual(PlexLiveAddresses.url(for: plex.id)?.absoluteString, remoteURI)
        let saved = try XCTUnwrap(UserDefaults.standard.data(forKey: "servers"))
        let decoded = try JSONDecoder().decode([ServerConfig].self, from: saved)
        XCTAssertEqual(decoded.first(where: { $0.id == plex.id })?.url.absoluteString, remoteURI)
    }

    func testLaunchReresolvesActivePlexServer() async throws {
        let info = PlexServerInfo(
            machineIdentifier: machineID, accountUUID: account.uuid, isOwned: true, sourceTitle: nil,
            connections: [PlexConnectionInfo(uri: url(localURI), isLocal: true, isRelay: false),
                          PlexConnectionInfo(uri: url(remoteURI), isLocal: false, isRelay: false)],
            lastGoodURI: url(localURI)
        )
        let server = ServerConfig(id: "plex-launch", name: "Home", url: url(localURI), username: "owner",
                                  userId: account.uuid, kind: .plex, plex: info)
        saveToken("plex-server-token", for: server.id)
        UserDefaults.standard.set(try JSONEncoder().encode([server]), forKey: "servers")
        UserDefaults.standard.set(server.id, forKey: "defaultServerId")

        let manager = SessionManager(restoreOnLaunch: false)
        managers.append(manager)
        let remote = remoteURI
        manager.plexConnectionPicker = PlexConnectionPicker(budget: .milliseconds(300)) { uri in
            uri.absoluteString == remote
        }
        await manager.restoreSession()

        XCTAssertTrue(manager.isAuthenticated)
        XCTAssertEqual(manager.activeServer?.url.absoluteString, remoteURI)
        let client = try XCTUnwrap(manager.currentClient as? PlexClient)
        XCTAssertEqual(client.baseURL.absoluteString, remoteURI)
    }

    func testLaunchWithNoAnsweringConnectionUsesLastGoodURI() async throws {
        let info = PlexServerInfo(
            machineIdentifier: machineID, accountUUID: account.uuid, isOwned: true, sourceTitle: nil,
            connections: [PlexConnectionInfo(uri: url(remoteURI), isLocal: false, isRelay: false)],
            lastGoodURI: url(localURI)
        )
        let server = ServerConfig(id: "plex-launch-dead", name: "Home", url: url(localURI), username: "owner",
                                  userId: account.uuid, kind: .plex, plex: info)
        saveToken("plex-server-token", for: server.id)
        UserDefaults.standard.set(try JSONEncoder().encode([server]), forKey: "servers")
        UserDefaults.standard.set(server.id, forKey: "defaultServerId")

        let manager = SessionManager(restoreOnLaunch: false)
        managers.append(manager)
        manager.plexConnectionPicker = picker(alive: false)
        await manager.restoreSession()

        XCTAssertTrue(manager.isAuthenticated)
        let client = try XCTUnwrap(manager.currentClient as? PlexClient)
        XCTAssertEqual(client.baseURL.absoluteString, localURI)
    }
}

// Split for type_body_length; same class, same helpers.
extension SessionManagerPlexTests {
    // MARK: - Unauthorized

    func testUnauthorizedWithServerStillSharedRefreshesToken() async throws {
        let manager = makeManager()
        let plex = try await addPlex(manager, token: "old-token")
        JellyfinRouteStub.routes["GET /api/v2/resources"] = (200, resourcesJSON(machineIdentifier: machineID, token: "fresh-token"))

        await manager.handlePlexFailure(.unauthorized, serverID: plex.id)

        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.\(plex.id)"), "fresh-token")
        let client = try XCTUnwrap(manager.currentClient as? PlexClient)
        XCTAssertEqual(client.token, "fresh-token")
        XCTAssertNil(manager.plexServerUnavailable)
        XCTAssertNil(manager.reauthServer)
        let resources = JellyfinRouteStub.requests("GET", "/api/v2/resources")
        XCTAssertEqual(resources.last?.headers["X-Plex-Token"], "account-token")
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

    func testUnauthorizedWithServerGoneMarksUnavailable() async throws {
        let manager = makeManager()
        let plex = try await addPlex(manager)
        JellyfinRouteStub.routes["GET /api/v2/resources"] = (200, resourcesJSON(machineIdentifier: "another", token: "t"))

        await manager.handlePlexFailure(.unauthorized, serverID: plex.id)

        XCTAssertEqual(manager.plexServerUnavailable?.id, plex.id)
        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.\(plex.id)"), "plex-server-token")
    }

    func testUnauthorizedAccountTokenSignsOutLocallyAndAsksForReauth() async throws {
        let (manager, jellyfin) = await jellyfinSession()
        let plex = try await addPlex(manager)
        JellyfinRouteStub.routes["GET /api/v2/resources"] = (401, "")

        await manager.handlePlexFailure(.unauthorized, serverID: plex.id)

        XCTAssertNil(manager.plexAccountStore.token())
        XCTAssertEqual(manager.reauthServer?.id, plex.id)
        XCTAssertNotNil(manager.servers.first(where: { $0.id == plex.id }), "the Plex server is kept")
        XCTAssertNotNil(manager.servers.first(where: { $0.id == jellyfin.id }))
        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.\(jellyfin.id)"), "jf-token")
    }

    // MARK: - Remove / scopes

    func testRemovingLastPlexServerSignsOut() async throws {
        let manager = makeManager()
        let plex = try await addPlex(manager)
        await manager.removeServer(id: plex.id)

        XCTAssertFalse(manager.isAuthenticated)
        XCTAssertTrue(manager.servers.isEmpty)
        XCTAssertNil(KeychainHelper.get(forKey: "accessToken.\(plex.id)"))
        XCTAssertTrue((manager.currentClient as AnyObject) === JellyfinClient.shared)
        XCTAssertNil(PlexLiveAddresses.url(for: plex.id))
    }

    func testLogoutFromPlexDropsPlexClient() async throws {
        let manager = makeManager()
        let plex = try await addPlex(manager)
        manager.logout()
        XCTAssertFalse(manager.isAuthenticated)
        XCTAssertTrue((manager.currentClient as AnyObject) === JellyfinClient.shared)
        await manager.pendingTeardown?.value
        XCTAssertNil(UserDefaults.standard.string(forKey: "activeServerKind"))
        XCTAssertNil(PlexLiveAddresses.url(for: plex.id))
    }

    func testServerScopeRefusesPlexServer() async throws {
        let manager = makeManager()
        let plex = try await addPlex(manager)
        let scope = await manager.beginServerScope(for: plex.id)
        XCTAssertNil(scope)
        await manager.restoreActiveClient()
        let sharedURL = await JellyfinClient.shared.currentServerURL
        XCTAssertNil(sharedURL, "restoreActiveClient never points the Jellyfin client at a Plex server")
    }

    // MARK: - Real /identity probe (Task 7 carry)

    func testIdentityProbeChecksMachineIdentifier() async throws {
        let body = #"{"MediaContainer":{"size":0,"machineIdentifier":"machine-1"}}"#
        JellyfinRouteStub.routes["GET /identity"] = (200, body)
        let right = PlexConnectionPicker.identityProbe(machineIdentifier: "machine-1", session: PlexHTTP.session)
        let wrong = PlexConnectionPicker.identityProbe(machineIdentifier: "machine-2", session: PlexHTTP.session)
        let rightAnswer = await right(url(localURI))
        let wrongAnswer = await wrong(url(localURI))
        XCTAssertTrue(rightAnswer)
        XCTAssertFalse(wrongAnswer, "a different server at that address is not this one")
        let probeRequest = try XCTUnwrap(JellyfinRouteStub.requests("GET", "/identity").last)
        XCTAssertNil(probeRequest.headers["X-Plex-Token"], "no token before the machine is verified")
        XCTAssertNotNil(probeRequest.headers["X-Plex-Client-Identifier"])
        XCTAssertEqual(probeRequest.headers["X-Plex-Product"], PlexPinClient.product)
    }

    func testPickReturnsWithinBudgetWhenLosingProbeIsSlow() async throws {
        let body = #"{"MediaContainer":{"size":0,"machineIdentifier":"machine-1"}}"#
        JellyfinRouteStub.routes["GET /identity"] = (200, body)
        JellyfinRouteStub.routes["GET /slow/identity"] = (200, body)
        JellyfinRouteStub.delays["GET /slow/identity"] = 20
        let probe = PlexConnectionPicker.identityProbe(machineIdentifier: "machine-1", session: PlexHTTP.session)
        let picker = PlexConnectionPicker(budget: .seconds(1), probe: probe)
        // The slow one is the better tier, so the picker waits out the budget,
        // takes the remote one, then must not wait 20 s for the local probe.
        let connections = [
            PlexConnectionInfo(uri: url("https://192-0-2-2.abc.plex.example:32400/slow"), isLocal: true, isRelay: false),
            PlexConnectionInfo(uri: url(remoteURI), isLocal: false, isRelay: false)
        ]
        let started = Date()
        let picked = await picker.pick(connections)
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertEqual(picked?.uri.absoluteString, remoteURI)
        XCTAssertLessThan(elapsed, 4, "a slow losing probe is cancelled, not awaited")
    }
}
