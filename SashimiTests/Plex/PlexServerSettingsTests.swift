import XCTest
@testable import Sashimi

/// Task 18: what surrounds Sign in with Plex in Settings and the player —
/// Plex servers have no edit form, their rows say "Plex", Home & Side Menu
/// hides SashimiTV and Lists on Plex without touching the saved order, a
/// Plex-only install gets its Requests address back, and Plex's paywall
/// answer offers no Try Again.
@MainActor
final class PlexServerSettingsTests: XCTestCase {
    private let defaultsKeys = ["servers", "activeServerId", "defaultServerId", "serverURL", "userId", "userName",
                                "legacyAccessTokenServerID"]
    private var savedDefaults: [String: Any] = [:]
    private var credentials = InMemorySeerrCredentials()

    override func setUp() async throws {
        try await super.setUp()
        for key in defaultsKeys {
            if let value = UserDefaults.standard.object(forKey: key) { savedDefaults[key] = value }
            UserDefaults.standard.removeObject(forKey: key)
        }
        JellyfinRouteStub.reset()
        SeerrStubServer.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        SeerrClient.testURLProtocolClasses = [SeerrStubServer.self]
        credentials = InMemorySeerrCredentials()
    }

    override func tearDown() async throws {
        for key in defaultsKeys {
            if let value = savedDefaults[key] {
                UserDefaults.standard.set(value, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        savedDefaults = [:]
        JellyfinClient.testURLProtocolClasses = []
        SeerrClient.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
        SeerrStubServer.reset()
        try await super.tearDown()
    }

    // MARK: Fixtures

    private func url(_ string: String) -> URL { URL(string: string) ?? URL(fileURLWithPath: "/") }

    private func plexServer(owned: Bool = true, owner: String? = nil) -> ServerConfig {
        let connection = PlexConnectionInfo(uri: url("https://192-0-2-2.abc.plex.example:32400"), isLocal: true, isRelay: false)
        return ServerConfig(
            id: "plex-1", name: "Movies", url: connection.uri, username: "owner", userId: "account-uuid", kind: .plex,
            plex: PlexServerInfo(machineIdentifier: "m1", accountUUID: "account-uuid", isOwned: owned, sourceTitle: owner,
                                 connections: [connection], lastGoodURI: connection.uri)
        )
    }

    private let jellyfinServer = ServerConfig(
        id: "jf-1", name: "Home", url: URL(string: "https://jf.example:8920") ?? URL(fileURLWithPath: "/"),
        username: "tester", userId: "user-1"
    )

    // MARK: Servers list

    func testServerEditRefusesPlexServers() async {
        let server = plexServer()
        let manager = SessionManager(restoreOnLaunch: false, initialServers: [server],
                                     initialActiveServerId: nil, initialDefaultServerId: server.id)

        do {
            try await manager.updateServer(id: server.id, nameOverride: "Renamed", serverURL: url("https://plex.example"),
                                           username: "someone", password: nil)
            XCTFail("a Plex server has no edit form")
        } catch SessionError.serverNotEditable {
        } catch {
            XCTFail("unexpected \(error)")
        }
        XCTAssertEqual(manager.servers, [server], "nothing changed")
        XCTAssertFalse(ServerListRow.canEdit(server), "no pencil")
        XCTAssertTrue(ServerListRow.canEdit(jellyfinServer))
    }

    func testServerRowSubtitles() {
        XCTAssertEqual(ServerListRow.subtitle(for: jellyfinServer), "tester • https://jf.example:8920", "Jellyfin as before")
        XCTAssertEqual(ServerListRow.subtitle(for: plexServer()), "Plex")
        XCTAssertEqual(ServerListRow.subtitle(for: plexServer(owned: false, owner: "friend")), "Plex · Shared by friend")
    }

    // MARK: Home & Side Menu

    private let rows: [HomeRowConfig] = [
        .builtIn(.hero), .builtIn(.channels), .list(id: "a", title: "Picks"), .library(id: "m", name: "Movies")
    ]
    private var all: [SideMenuOrder.Entry] {
        [.row("hero"), .row("channels"), .row("list_a"), .row("library_m"), .menuOnly(.lists), .menuOnly(.search)]
    }

    private func displayed(_ capabilities: ServerCapabilities) -> [SideMenuOrder.Entry] {
        all.filter { $0.isListed(in: rows, capabilities: capabilities) }
    }

    func testHomeSettingsHidesSashimiTVAndListsOnPlex() {
        XCTAssertEqual(displayed(.plex), [.row("hero"), .row("library_m"), .menuOnly(.search)])
        XCTAssertEqual(displayed(.jellyfin), all, "Jellyfin lists everything, as before")
    }

    func testMovingOnPlexKeepsHiddenEntriesInTheSavedOrder() throws {
        let shown = displayed(.plex)
        let moved = try XCTUnwrap(SideMenuOrder.movingDisplayed(all, displayed: shown, from: 1, by: -1))

        XCTAssertEqual(moved, [.row("library_m"), .row("hero"), .row("channels"), .row("list_a"),
                               .menuOnly(.lists), .menuOnly(.search)])
        XCTAssertNil(SideMenuOrder.movingDisplayed(all, displayed: shown, from: 0, by: -1), "nothing above the first")
    }

    func testMovingOnJellyfinIsUnchanged() {
        for index in all.indices {
            for offset in [-1, 1] where all.indices.contains(index + offset) {
                let target = index + offset
                XCTAssertEqual(
                    SideMenuOrder.movingDisplayed(all, displayed: all, from: index, by: offset),
                    SideMenuOrder.moving(all, from: [index], to: offset > 0 ? target + 1 : target)
                )
            }
        }
    }

    // MARK: Requests address on a Plex-only install

    func testLastJellyfinServerGoneReleasesTheRequestsAddress() async throws {
        credentials.setCookie(SeerrFixtures.sessionCookie, forKey: SeerrSession.cookieKey(for: SeerrFixtures.server))
        SeerrStubServer.on("GET", "/api/v1/auth/me", body: SeerrFixtures.user())
        let defaults = SeerrFixtures.defaults()
        let seerr = SeerrSession(defaults: defaults, credentials: credentials, pollInterval: .zero,
                                 plexAccount: FakePlexAccount())
        var capabilities = ServerCapabilities.jellyfin
        var hasJellyfin = true
        let client = JellyfinClient(serverURL: url("http://lists.stub"), accessToken: "token", userId: "me")
        JellyfinRouteStub.routes["GET /SashimiLists/Config"] = (200, #"{"requestsUrl":"\#(SeerrFixtures.server.absoluteString)"}"#)
        let features = SashimiListsFeatures(service: WatchlistService(client: client), seerr: seerr,
                                            capabilities: { capabilities }, hasJellyfinServer: { hasJellyfin })
        await features.refresh()
        XCTAssertTrue(seerr.isServerAddressManaged)

        // On Plex with a Jellyfin server still saved: kept, as Task 17 has it.
        capabilities = .plex
        await features.refresh()
        XCTAssertTrue(seerr.isServerAddressManaged)

        // The last Jellyfin server removed: the address becomes this device's own.
        hasJellyfin = false
        await features.refresh()
        XCTAssertFalse(seerr.isServerAddressManaged, "Requests unlocks")
        XCTAssertEqual(seerr.serverURL, SeerrFixtures.server)
        XCTAssertEqual(seerr.state.user?.name, "mom", "still signed in")

        let relaunched = SeerrSession(defaults: defaults, credentials: credentials, pollInterval: .zero,
                                      plexAccount: FakePlexAccount())
        XCTAssertFalse(relaunched.isServerAddressManaged)
        XCTAssertEqual(relaunched.serverURL, SeerrFixtures.server)
    }

    // MARK: Player

    func testRefusedRemotePlaybackOffersNoRetry() {
        XCTAssertFalse(PlayerScreenPhase.offersRetry(for: PlexError.remotePlaybackRefused(message: "Get Plex Pass")))
        XCTAssertTrue(PlayerScreenPhase.offersRetry(for: PlexError.network))
        XCTAssertTrue(PlayerScreenPhase.offersRetry(for: URLError(.timedOut)), "Jellyfin failures keep Try Again")
        XCTAssertTrue(PlayerScreenPhase.offersRetry(for: nil))
    }
}
