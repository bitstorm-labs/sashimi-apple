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
        XCTAssertEqual(ServerSwitcherText.morePlexServers, "More Plex servers", "neutral: owned ones sit there too")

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
        account.serversResult = .success([choice("m2", name: "New", owner: "friend"), choice("m3", name: "Newer")])
        var whileLoading: [String] = []
        account.whileAnswering = { whileLoading = model.sharedPlexChoices.map(\.id) }
        await model.refresh()
        XCTAssertEqual(whileLoading, ["m2"], "the last answer stays up while plex.tv answers")
        XCTAssertEqual(model.sharedPlexChoices.map(\.id), ["m2", "m3"])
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
        XCTAssertTrue(KeychainHelper.save("jellyfin-token", forKey: "accessToken.jf"))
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
        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.\(saved?.id ?? "")"), "REDACTED-m2",
                       "saved with the choice's own server token")
        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.jf"), "jellyfin-token", "other servers untouched")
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

// #958 review fixes.
extension ServerSwitcherTests {
    func testWarmAfterLaunchAsksPlexOnceTheSessionIsRestored() async {
        let account = FakePlexAccount(token: "account-token")
        account.serversResult = .success([choice("m2", name: "New", owner: "friend")])
        let model = ServerSwitcherModel(account: account, session: manager())

        await model.warmAfterLaunch()

        XCTAssertEqual(account.serverLookups, 1)
        XCTAssertEqual(model.sharedPlexChoices.map(\.id), ["m2"], "ready before the switcher first opens")
    }

    func testWarmAfterLaunchWithoutPlexAccountMakesNoCall() async {
        let account = FakePlexAccount(token: nil)
        let model = ServerSwitcherModel(account: account, session: manager())

        await model.warmAfterLaunch()

        XCTAssertEqual(account.serverLookups, 0)
    }

    func testWarmSkipsPlexWhileTheLastAnswerIsFresh() async {
        let account = FakePlexAccount(token: "account-token")
        account.serversResult = .success([choice("m2", name: "New", owner: "friend")])
        let model = ServerSwitcherModel(account: account, session: manager())
        var now = Date(timeIntervalSince1970: 1_000)
        model.now = { now }

        await model.warm()
        await model.warm()
        XCTAssertEqual(account.serverLookups, 1, "focus moving over the avatar doesn't hammer plex.tv")
        now = now.addingTimeInterval(61)
        await model.warm()
        XCTAssertEqual(account.serverLookups, 2)
    }

    func testAccountChangeMidRefreshDropsTheOldAnswer() async {
        let account = FakePlexAccount(token: "account-token")
        account.serversResult = .success([choice("m2", name: "New", owner: "friend")])
        let model = ServerSwitcherModel(account: account, session: manager())
        account.whileAnswering = { account.signOutLocally() }

        await model.refresh()
        account.switchAccount(uuid: "account-uuid", token: "account-token")

        XCTAssertTrue(model.sharedPlexChoices.isEmpty, "an answer for a signed-out account is not kept")
    }

    func testRefreshDuringAnotherAccountsRefreshRunsForTheNewAccount() async {
        let account = FakePlexAccount(token: "account-token")
        account.serversResult = .success([choice("m2", name: "First", owner: "friend")])
        let model = ServerSwitcherModel(account: account, session: manager())
        let second = choice("m3", name: "Second", owner: "friend")
        account.whileAnswering = {
            account.switchAccount(uuid: "second-account")
            account.serversResult = .success([second])
            await model.refresh()
        }

        await model.refresh()

        XCTAssertEqual(account.serverLookups, 2)
        XCTAssertEqual(model.sharedPlexChoices.map(\.id), ["m3"])
    }

    func testSecondAddWhileOneIsUnderWayIsRefused() async {
        let session = manager()
        session.plexConnectionPicker = PlexConnectionPicker(budget: .seconds(5)) { _ in
            try? await Task.sleep(for: .milliseconds(300))
            return true
        }
        let account = FakePlexAccount(token: "account-token")
        let first = choice("m2", name: "First", owner: "friend")
        let second = choice("m3", name: "Second", owner: "friend")
        let model = ServerSwitcherModel(account: account, session: session)

        let firstAdd = Task { await model.add(first) }
        while !model.isAdding { await Task.yield() }
        let secondAdded = await model.add(second)
        let firstAdded = await firstAdd.value

        XCTAssertFalse(secondAdded)
        XCTAssertTrue(firstAdded)
        XCTAssertEqual(session.servers.compactMap(\.plex?.machineIdentifier), ["m2"])
    }

    func testPickingAnAlreadySavedServerSwitchesToItWithoutAnAlert() async {
        let jellyfin = ServerConfig(id: "jf", name: "Media", url: url("https://media.example"),
                                    username: "viewer", userId: "u1")
        let saved = savedPlex(id: "p2", machine: "m2")
        XCTAssertTrue(KeychainHelper.save("plex-server-token", forKey: "accessToken.p2"))
        let session = manager(servers: [jellyfin, saved])
        let account = FakePlexAccount(token: "account-token")
        let model = ServerSwitcherModel(account: account, session: session)

        let added = await model.add(choice("m2", name: "Library", owner: "friend"))

        XCTAssertTrue(added)
        XCTAssertEqual(session.activeServerId, "p2")
        XCTAssertNil(model.failure)
        XCTAssertEqual(session.servers.count, 2)
    }
}

extension ServerSwitcherTests {
    /// Offline: focus on the avatar must not ask plex.tv every time.
    func testWarmBacksOffForHalfAMinuteAfterAFailure() async {
        let account = FakePlexAccount(token: "account-token")
        account.serversResult = .failure(PlexError.decoding)
        let model = ServerSwitcherModel(account: account, session: manager())
        var now = Date(timeIntervalSince1970: 1_000)
        model.now = { now }

        await model.warm()
        await model.warm()
        XCTAssertEqual(account.serverLookups, 1)
        now = now.addingTimeInterval(31)
        await model.warm()
        XCTAssertEqual(account.serverLookups, 2)
        await model.refresh()
        XCTAssertEqual(account.serverLookups, 3, "opening the switcher still asks")
    }
}

extension ServerSwitcherTests {
    /// The back-off is the failing account's: another account asks at once.
    func testFailureBackOffIsPerAccount() async {
        let account = FakePlexAccount(token: "account-token")
        account.serversResult = .failure(PlexError.decoding)
        let model = ServerSwitcherModel(account: account, session: manager())
        model.now = { Date(timeIntervalSince1970: 1_000) }
        await model.warm()

        account.switchAccount(uuid: "second-account")
        account.serversResult = .success([choice("m3", name: "Second", owner: "friend")])
        await model.warm()

        XCTAssertEqual(account.serverLookups, 2)
        XCTAssertEqual(model.sharedPlexChoices.map(\.id), ["m3"])
    }
}
