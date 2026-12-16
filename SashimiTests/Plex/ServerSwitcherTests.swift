import XCTest
@testable import Sashimi

/// #958: Switch Server names the account on each saved server and lists the
/// signed-in Plex account's servers that aren't saved yet.
@MainActor
final class ServerSwitcherTests: XCTestCase {
    private let defaultsKeys = ["servers", "activeServerId", "defaultServerId", "serverURL", "userId", "userName",
                                "legacyAccessTokenServerID"]
    private var savedDefaults: [String: Any] = [:]
    private var managers: [SessionManager] = []

    override func setUp() async throws {
        try await super.setUp()
        for key in defaultsKeys {
            if let value = UserDefaults.standard.object(forKey: key) { savedDefaults[key] = value }
            UserDefaults.standard.removeObject(forKey: key)
        }
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        PlexHTTP.testURLProtocolClasses = [JellyfinRouteStub.self]
        WatchlistStore.shared.reset()
    }

    override func tearDown() async throws {
        for manager in managers {
            manager.plexLaunchResolveTask?.cancel()
            for server in manager.servers { _ = KeychainHelper.delete(forKey: "accessToken.\(server.id)") }
        }
        managers = []
        await JellyfinClient.shared.clearCredentials()
        for key in defaultsKeys {
            if let value = savedDefaults[key] {
                UserDefaults.standard.set(value, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        savedDefaults = [:]
        WatchlistStore.shared.reset()
        JellyfinClient.testURLProtocolClasses = []
        PlexHTTP.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
        try await super.tearDown()
    }

    // MARK: - Labels

    func testSavedServerLabelNamesTheAccount() {
        var jellyfin = ServerConfig(id: "jf", name: "Media", url: url("https://media.example"),
                                    username: "viewer", userId: "u1")
        XCTAssertEqual(ServerSwitcherText.label(for: jellyfin), "Media · viewer")
        jellyfin.nameOverride = "Living Room"
        XCTAssertEqual(ServerSwitcherText.label(for: jellyfin), "Living Room · viewer", "the alias, as elsewhere")

        let plex = savedPlex(id: "p1", machine: "m1", username: "plex-account")
        XCTAssertEqual(ServerSwitcherText.label(for: plex), "Library · plex-account")

        let nameless = ServerConfig(id: "jf2", name: "Media", url: url("https://media.example"),
                                    username: "  ", userId: "u2")
        XCTAssertEqual(ServerSwitcherText.label(for: nameless), "Media", "no dangling separator")
    }

    func testPlexChoiceLabelNamesSharerYoursAndOffline() {
        XCTAssertEqual(ServerSwitcherText.label(for: choice("m1", name: "Movies", owner: "friend")), "Movies · friend")
        XCTAssertEqual(ServerSwitcherText.label(for: choice("m2", name: "Away", owner: "friend", online: false)),
                       "Away · friend (offline)")
        XCTAssertEqual(ServerSwitcherText.label(for: choice("m3", name: "Home", owned: true)), "Home · Your server")
        XCTAssertEqual(ServerSwitcherText.label(for: choice("m4", name: "Odd", owner: nil)), "Odd")
    }

    // MARK: - Which choices are new

    func testUnsavedChoicesLeaveOutServersThisAccountAlreadySaved() {
        let saved = [
            savedPlex(id: "p1", machine: "m1"),
            savedPlex(id: "p2", machine: "m2", accountUUID: "someone-else"),
            ServerConfig(id: "jf", name: "m3", url: url("https://media.example"), username: "viewer", userId: "m3")
        ]
        let choices = [choice("m1", name: "A"), choice("m2", name: "B"), choice("m3", name: "C")]

        let unsaved = PlexServerChoice.unsaved(choices, saved: saved, accountUUID: "account-uuid")

        XCTAssertEqual(unsaved.map(\.id), ["m2", "m3"])
    }

    // MARK: - plex.tv presence

    func testResourcesCarryPresence() async throws {
        JellyfinRouteStub.routes["GET /api/v2/resources"] = (200, """
        [{"name":"On","clientIdentifier":"m1","provides":"server","owned":false,"accessToken":"t1","presence":true},
         {"name":"Off","clientIdentifier":"m2","provides":"server","owned":false,"accessToken":"t2","presence":false},
         {"name":"Unknown","clientIdentifier":"m3","provides":"server","owned":true,"accessToken":"t3"}]
        """)

        let servers = try await PlexTVClient(accountToken: "account-token").servers()

        XCTAssertEqual(servers.map(\.presence), [true, false, true], "missing presence is not shown as offline")
    }

    // MARK: - The switcher's model

    func testNoPlexAccountMakesNoPlexCall() async {
        let account = FakePlexAccount(token: nil)
        let model = ServerSwitcherModel(account: account, session: manager())

        await model.refresh()

        XCTAssertEqual(account.serverLookups, 0)
        XCTAssertTrue(model.sharedPlexChoices.isEmpty)
    }

    func testRefreshListsUnsavedServersAndKeepsThemForTheNextOpen() async {
        let session = manager(servers: [savedPlex(id: "p1", machine: "m1")])
        let account = FakePlexAccount(token: "account-token")
        account.serversResult = .success([choice("m1", name: "Saved"), choice("m2", name: "New", owner: "friend")])
        let model = ServerSwitcherModel(account: account, session: session)

        await model.refresh()
        XCTAssertEqual(model.sharedPlexChoices.map(\.id), ["m2"])

        // The next open shows the last answer while plex.tv is asked again.
        let reopened = model.sharedPlexChoices
        XCTAssertEqual(reopened.map(\.id), ["m2"])
    }

    func testRefreshFailureShowsNoExtraRows() async {
        let account = FakePlexAccount(token: "account-token")
        account.serversResult = .success([choice("m2", name: "New", owner: "friend")])
        let model = ServerSwitcherModel(account: account, session: manager())
        await model.refresh()

        account.serversResult = .failure(PlexError.decoding)
        await model.refresh()

        XCTAssertTrue(model.sharedPlexChoices.isEmpty)
    }

    func testSignedOutOfPlexDropsTheCachedServers() async {
        let account = FakePlexAccount(token: "account-token")
        account.serversResult = .success([choice("m2", name: "New", owner: "friend")])
        let model = ServerSwitcherModel(account: account, session: manager())
        await model.refresh()

        account.signOutLocally()

        XCTAssertTrue(model.sharedPlexChoices.isEmpty)
    }

    func testPickingASharedServerAddsItAndSwitchesToIt() async {
        let jellyfin = ServerConfig(id: "jf", name: "Media", url: url("https://media.example"),
                                    username: "viewer", userId: "u1")
        let session = manager(servers: [jellyfin])
        let account = FakePlexAccount(token: "account-token")
        let shared = choice("m2", name: "New", owner: "friend")
        account.serversResult = .success([shared])
        let model = ServerSwitcherModel(account: account, session: session)
        await model.refresh()

        let added = await model.add(shared)

        XCTAssertTrue(added)
        let saved = session.servers.first { $0.plex?.machineIdentifier == "m2" }
        XCTAssertNotNil(saved)
        XCTAssertEqual(session.activeServerId, saved?.id)
        XCTAssertEqual(saved?.username, "owner", "saved under the Plex account's name")
        XCTAssertTrue(model.sharedPlexChoices.isEmpty, "a saved server leaves the shared list")
        XCTAssertNil(model.failure)
    }

    func testPickingAnUnreachableServerSaysSo() async {
        let session = manager(alive: false)
        let account = FakePlexAccount(token: "account-token")
        let shared = choice("m2", name: "Away", owner: "friend", online: false)
        account.serversResult = .success([shared])
        let model = ServerSwitcherModel(account: account, session: session)
        await model.refresh()

        let added = await model.add(shared)

        XCTAssertFalse(added)
        XCTAssertTrue(session.servers.isEmpty)
        XCTAssertEqual(model.failure, PlexPickerText.couldntReach([shared]))
    }

    // MARK: - Helpers

    private func url(_ string: String) -> URL { URL(string: string) ?? URL(fileURLWithPath: "/") }

    private func choice(_ id: String, name: String, owned: Bool = false, owner: String? = nil,
                        online: Bool = true) -> PlexServerChoice {
        PlexServerChoice(
            id: id, name: name, isOwned: owned, sourceTitle: owner, accessToken: "REDACTED-\(id)",
            connections: [PlexConnectionInfo(uri: url("https://192-0-2-\(id.count).abc.plex.example:32400"),
                                             isLocal: true, isRelay: false)],
            presence: online
        )
    }

    private func savedPlex(id: String, machine: String, accountUUID: String = "account-uuid",
                           username: String = "owner") -> ServerConfig {
        ServerConfig(
            id: id, name: "Library", url: url("https://192-0-2-9.abc.plex.example:32400"),
            username: username, userId: accountUUID, kind: .plex,
            plex: PlexServerInfo(machineIdentifier: machine, accountUUID: accountUUID, isOwned: false,
                                 sourceTitle: "friend", connections: [], lastGoodURI: nil)
        )
    }

    private func manager(alive: Bool = true, servers: [ServerConfig] = []) -> SessionManager {
        let manager = SessionManager(restoreOnLaunch: false, initialServers: servers,
                                     initialActiveServerId: servers.first?.id,
                                     initialDefaultServerId: servers.first?.id)
        manager.plexConnectionPicker = PlexConnectionPicker(budget: .milliseconds(300)) { _ in alive }
        managers.append(manager)
        return manager
    }
}

extension ServerSwitcherTests {
    func testDetailLineNeverShowsAPlexAddress() {
        let jellyfin = ServerConfig(id: "jf", name: "Media", url: URL(fileURLWithPath: "/"), username: "viewer", userId: "u1")
        XCTAssertEqual(ServerSwitcherText.detail(for: jellyfin), jellyfin.url.absoluteString)
        let shared = ServerConfig(
            id: "p", name: "Library", url: URL(fileURLWithPath: "/plex"), username: "owner", userId: "account-uuid",
            kind: .plex,
            plex: PlexServerInfo(machineIdentifier: "m", accountUUID: "account-uuid", isOwned: false,
                                 sourceTitle: "friend", connections: [], lastGoodURI: nil)
        )
        XCTAssertEqual(ServerSwitcherText.detail(for: shared), "Plex · Shared by friend")
    }
}
