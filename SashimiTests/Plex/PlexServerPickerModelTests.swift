import Combine
import XCTest
@testable import Sashimi

/// Task 18: Sign in with Plex and the server picker. plex.tv PINs answer from
/// SeerrStubServer (PlexPinClient's session); the account is a fake; servers
/// are added to a real SessionManager whose connection probe always answers.
@MainActor
final class PlexServerPickerModelTests: XCTestCase {
    private let defaultsKeys = ["servers", "activeServerId", "defaultServerId", "serverURL", "userId", "userName",
                                "legacyAccessTokenServerID"]
    private var savedDefaults: [String: Any] = [:]
    private var savedLegacyToken: String?
    private var managers: [SessionManager] = []
    private var models: [PlexServerPickerModel] = []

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
        WatchlistStore.shared.reset()
    }

    override func tearDown() async throws {
        for model in models { model.cancel() }
        models = []
        for manager in managers {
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

    /// Keychain keys the manager under test saved a credential under.
    private var savedCredentialKeys: [String] = []

    // MARK: - Sign-in

    func testSignedInAccountSkipsCode() async {
        let account = FakePlexAccount(token: "REDACTED")
        account.serversResult = .success([choice("m1", name: "Home"), choice("m2", name: "Office")])
        let model = model(account: account)

        await model.start()

        XCTAssertEqual(choices(of: model).map(\.id), ["m1", "m2"])
        XCTAssertTrue(SeerrStubServer.requests("POST", "/api/v2/pins").isEmpty, "no code with a shared account")
        XCTAssertTrue(account.adoptedTokens.isEmpty)
    }

    func testCodeFlowAdoptsTokenThenLists() async {
        stubPin(token: "pin-token")
        let account = FakePlexAccount()
        account.serversResult = .success([choice("m1", name: "Home"), choice("m2", name: "Office")])
        let model = model(account: account)

        await model.start()

        XCTAssertEqual(account.adoptedTokens, ["pin-token"])
        XCTAssertEqual(choices(of: model).count, 2)
        XCTAssertEqual(model.accountName, "owner")
    }

    func testCodeIsShownWhileWaiting() async {
        stubPin(token: nil)
        let model = model(account: FakePlexAccount())
        let task = Task { await model.start() }
        await waitUntil { model.state == .awaitingCode("K7QF") }
        model.cancel()
        await task.value
    }

    func testRejectedSignInFailsWithoutListing() async {
        stubPin(token: "pin-token")
        let account = FakePlexAccount()
        account.adoptResult = .rejected
        let model = model(account: account)

        await model.start()

        XCTAssertEqual(model.state, .failed(PlexPickerText.rejected))
        XCTAssertEqual(account.serverLookups, 0)
    }

    func testRevokedSharedTokenFallsBackToCode() async {
        stubPin(token: nil)
        let account = FakePlexAccount(token: "REDACTED")
        account.serversResult = .failure(PlexError.unauthorized)
        let model = model(account: account)
        let task = Task { await model.start() }

        await waitUntil { model.state == .awaitingCode("K7QF") }
        model.cancel()
        await task.value
        XCTAssertNil(account.token())
    }

    // MARK: - Plex's own page (iPhone, iPad, Mac)

    func testWebSignInAsksForAStrongPinAndOpensPlexsPage() async throws {
        stubPin(token: nil)
        let model = model(account: FakePlexAccount(), signIn: .webPage)
        let task = Task { await model.start() }
        await waitUntil { model.isAwaitingWebPage }
        guard case .awaitingWebPage(let pin) = model.state else { return XCTFail("no page") }

        let request = try XCTUnwrap(SeerrStubServer.requests("POST", "/api/v2/pins").first)
        XCTAssertTrue(String(describing: request).contains("strong=true") || String(describing: request).contains("\"strong\": \"true\""),
                      "\(request)")
        XCTAssertEqual(model.webSignInURL(for: pin), PlexPinClient.webSignInURL(clientIdentifier: "test-client", code: "K7QF"))
        model.cancel()
        await task.value
    }

    func testWebSignInListsServersOnceLinkedAndClosesThePage() async {
        stubPin(token: "pin-token")
        let account = FakePlexAccount()
        account.serversResult = .success([choice("m1", name: "Home")])
        let model = model(account: account, signIn: .webPage)

        let start = Task { await model.start() }
        await waitUntil { model.state != .idle }
        // The page stays open until the app closes it.
        let (closed, close) = AsyncStream<Void>.makeStream()
        await PlexWebSignIn.run(
            poll: { await model.webPageFinished() },
            showPage: { for await _ in closed { break } },
            closePage: { close.yield() },
            isWaiting: { model.isAwaitingWebPage }, cancelWaiting: { model.cancel() },
            checksStarted: { model.pinChecks }
        )
        await start.value

        XCTAssertEqual(account.adoptedTokens, ["pin-token"])
        XCTAssertEqual(choices(of: model).map(\.id), ["m1"])
    }

    /// Closing Plex's page halfway leaves nothing behind: no account, no
    /// server, no spinner.
    func testClosingThePageHalfwaySavesNothing() async {
        stubPin(token: nil)
        let account = FakePlexAccount()
        let session = manager()
        let model = model(account: account, session: session, signIn: .webPage)
        let start = Task { await model.start() }
        await waitUntil { model.isAwaitingWebPage }

        await PlexWebSignIn.run(
            poll: { await model.webPageFinished() }, showPage: {}, closePage: {},
            isWaiting: { model.isAwaitingWebPage }, cancelWaiting: { model.cancel() },
            checksStarted: { model.pinChecks }, grace: .milliseconds(50), lastCheckCap: .seconds(2)
        )
        await start.value

        XCTAssertEqual(model.state, .idle)
        XCTAssertTrue(account.adoptedTokens.isEmpty)
        XCTAssertTrue(session.servers.isEmpty)
    }

    func testWebSignInSkipsThePageWhenSignedIn() async {
        let account = FakePlexAccount(token: "REDACTED")
        account.serversResult = .success([choice("m1", name: "Home")])
        let model = model(account: account, signIn: .webPage)
        await model.start()
        XCTAssertEqual(choices(of: model).count, 1)
        XCTAssertTrue(SeerrStubServer.requests("POST", "/api/v2/pins").isEmpty)
    }

    // MARK: - Choosing

    /// #958: owned servers and shared servers that are online start ticked;
    /// an offline shared server does not.
    func testOwnedAndOnlineSharedServersPreselected() async {
        let account = FakePlexAccount(token: "REDACTED")
        account.serversResult = .success([
            choice("m1", name: "Home"),
            choice("m2", name: "Movies", owned: false, owner: "friend"),
            choice("m3", name: "Away", owned: false, owner: "friend", online: false),
            choice("m4", name: "Spare", online: false)
        ])
        let model = model(account: account)

        await model.start()

        XCTAssertEqual(model.selected, ["m1", "m2", "m4"])
    }

    func testSharedLabelNamesOwner() {
        XCTAssertEqual(PlexServerPickerModel.label(for: choice("m2", name: "Movies", owned: false, owner: "friend")),
                       "Movies · Shared by friend")
        XCTAssertEqual(PlexServerPickerModel.label(for: choice("m1", name: "Home")), "Home")
    }

    func testAddTitleCountsWhenMoreThanOne() {
        XCTAssertEqual(PlexPickerText.addTitle(count: 1), "Add")
        XCTAssertEqual(PlexPickerText.addTitle(count: 2), "Add 2 servers")
    }

    func testNoServersShowsMessage() async {
        let account = FakePlexAccount(token: "REDACTED")
        account.serversResult = .success([])
        let model = model(account: account)

        await model.start()

        XCTAssertEqual(model.state, .failed("This Plex account has no servers you can use."))
    }

    func testAlreadyAddedServersAreLeftOut() async throws {
        let session = manager()
        let account = FakePlexAccount(token: "REDACTED")
        let owner = try XCTUnwrap(account.account)
        _ = try await session.addPlexServers([choice("m1", name: "Home")], account: owner)
        account.serversResult = .success([choice("m1", name: "Home"), choice("m2", name: "Office")])
        let model = model(account: account, session: session)

        await model.start()

        XCTAssertEqual(choices(of: model).map(\.id), ["m2"])
    }

    // MARK: - Adding

    func testAddAddsSelectedAndFinishes() async {
        let session = manager()
        let account = FakePlexAccount(token: "REDACTED")
        account.serversResult = .success([choice("m1", name: "Home"), choice("m22", name: "Office")])
        let model = model(account: account, session: session)
        await model.start()
        XCTAssertEqual(model.selected, ["m1", "m22"])

        await model.add()

        XCTAssertEqual(model.state, .done)
        XCTAssertEqual(session.servers.filter { $0.kind == .plex }.count, 2)
        XCTAssertTrue(session.isAuthenticated)
    }

    func testAddOnlyAddsChosenServers() async {
        let session = manager()
        let account = FakePlexAccount(token: "REDACTED")
        account.serversResult = .success([choice("m1", name: "Home"), choice("m22", name: "Office")])
        let model = model(account: account, session: session)
        await model.start()
        model.toggle(choice("m22", name: "Office"))

        await model.add()

        XCTAssertEqual(session.servers.compactMap(\.plex?.machineIdentifier), ["m1"])
    }

    func testAddWhenNoServerAnswersShowsError() async {
        let session = manager(alive: false)
        let account = FakePlexAccount(token: "REDACTED")
        account.serversResult = .success([choice("m1", name: "Home")])
        let model = model(account: account, session: session)
        await model.start()

        await model.add()

        XCTAssertEqual(model.state, .failed("Couldn't reach Home. Check that it's on and try again."))
        XCTAssertTrue(session.servers.isEmpty)
    }

    func testCancelDuringCodeAddsNothing() async {
        stubPin(token: nil)
        let session = manager()
        let account = FakePlexAccount()
        account.serversResult = .success([choice("m1", name: "Home")])
        let model = model(account: account, session: session)
        let task = Task { await model.start() }
        await waitUntil { model.state == .awaitingCode("K7QF") }

        model.cancel()
        // The person links the code after cancelling: nothing happens.
        stubPin(token: "pin-token")
        await task.value
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(model.state, .idle)
        XCTAssertTrue(account.adoptedTokens.isEmpty)
        XCTAssertEqual(account.serverLookups, 0)
        XCTAssertTrue(session.servers.isEmpty)
    }

    // MARK: - Re-authorizing a saved Plex server

    private func savedPlexServer(machine: String = "m1", accountUUID: String = "account-uuid") -> ServerConfig {
        let connection = PlexConnectionInfo(uri: url("https://192-0-2-2.abc.plex.example:32400"), isLocal: true, isRelay: false)
        return ServerConfig(
            id: "plex-saved", name: "Home", url: connection.uri, username: "owner", userId: "account-uuid", kind: .plex,
            plex: PlexServerInfo(machineIdentifier: machine, accountUUID: accountUUID, isOwned: true, sourceTitle: nil,
                                 connections: [connection], lastGoodURI: connection.uri)
        )
    }

    func testReauthRefreshesTheServersTokenAndActivatesIt() async {
        let server = savedPlexServer()
        let session = manager(servers: [server])
        let account = FakePlexAccount(token: "REDACTED")
        account.serversResult = .success([choice("m1", name: "Home"), choice("m2", name: "Office")])
        let model = model(account: account, session: session, reauth: server)
        session.reauthServer = server
        // What the signed-out root would show the moment the app goes signed in.
        var reauthWhenSignedIn: ServerConfig??
        let watch = session.$isAuthenticated.dropFirst().sink { signedIn in
            if signedIn, reauthWhenSignedIn == nil { reauthWhenSignedIn = .some(session.reauthServer) }
        }
        defer { watch.cancel() }

        await model.start()

        XCTAssertEqual(reauthWhenSignedIn??.id, "plex-saved", "cleared after activation, so no choice-screen flash")
        XCTAssertEqual(model.state, .done)
        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.plex-saved"), "REDACTED-m1")
        XCTAssertEqual(session.servers.count, 1, "nothing added")
        XCTAssertEqual(session.activeServerId, "plex-saved")
        XCTAssertTrue(session.isAuthenticated)
        XCTAssertEqual(session.currentClient.kind, .plex)
        XCTAssertNil(session.reauthServer)
    }

    func testReauthOfAServerNoLongerSharedAsksRemoveOrNotNow() async {
        let server = savedPlexServer(machine: "gone")
        let session = manager(servers: [server])
        session.reauthServer = server
        let account = FakePlexAccount(token: "REDACTED")
        account.serversResult = .success([choice("m1", name: "Home")])
        let model = model(account: account, session: session, reauth: server)

        await model.start()

        XCTAssertEqual(model.state, .done, "no Try Again")
        XCTAssertEqual(session.plexServerUnavailable?.id, "plex-saved", "the Remove / Not now alert")
        XCTAssertNil(session.reauthServer)
        XCTAssertNil(KeychainHelper.get(forKey: "accessToken.plex-saved"))
        XCTAssertFalse(session.isAuthenticated)
    }

    func testReauthWhenTheKeychainRefusesSavesAndActivatesNothing() async {
        let server = savedPlexServer()
        let session = manager(servers: [server], keychainWorks: false)
        session.reauthServer = server
        let account = FakePlexAccount(token: "REDACTED")
        account.serversResult = .success([choice("m1", name: "Home")])
        let model = model(account: account, session: session, reauth: server)

        await model.start()

        XCTAssertEqual(model.state, .failed(PlexPickerText.notSaved))
        XCTAssertNil(KeychainHelper.get(forKey: "accessToken.plex-saved"))
        XCTAssertFalse(session.isAuthenticated)
        XCTAssertEqual(session.reauthServer?.id, "plex-saved", "still asking")
    }

    func testReauthOfAServerRemovedMeanwhileSavesNothing() async {
        let session = manager()
        let removed = await session.reauthorizePlexServer(id: "plex-saved", from: [choice("m1", name: "Home")])

        XCTAssertFalse(removed)
        XCTAssertTrue(savedCredentialKeys.isEmpty)
        XCTAssertNil(KeychainHelper.get(forKey: "accessToken.plex-saved"))
        XCTAssertFalse(session.isAuthenticated)
    }

    // MARK: - Cancelling mid-flight

    func testCancelWhileAddingAddsNothing() async {
        // The probe answers only once the test opens the gate, after the
        // cancel: no timing decides which comes first.
        let gate = ProbeGate()
        let session = manager(probeGate: gate)
        let account = FakePlexAccount(token: "REDACTED")
        account.serversResult = .success([choice("m1", name: "Home"), choice("m22", name: "Office")])
        let model = model(account: account, session: session)
        await model.start()
        let adding = Task { await model.add() }
        await waitUntil { model.state == .adding }
        await waitUntilAsync { await gate.waiting > 0 }

        model.cancel()
        await gate.open()
        await adding.value

        XCTAssertEqual(model.state, .idle)
        XCTAssertTrue(session.servers.isEmpty)
        XCTAssertTrue(savedCredentialKeys.isEmpty, "no accessToken.* entries")
        XCTAssertFalse(session.isAuthenticated)
    }

    func testCancelWhilePlexChecksTheCodeKeepsNoSignIn() async {
        stubPin(token: "pin-token")
        let account = FakePlexAccount()
        account.serversResult = .success([choice("m1", name: "Home")])
        let model = model(account: account)
        account.onAdopt = { model.cancel() }

        await model.start()

        XCTAssertEqual(account.adoptedTokens, ["pin-token"])
        XCTAssertNil(account.token(), "the shared account isn't kept")
        XCTAssertEqual(account.serverLookups, 0)
        XCTAssertEqual(model.state, .idle)
    }
}

// Split for type_body_length; same class, same helpers.
extension PlexServerPickerModelTests {
    /// PR 2 review: a Plex-only setup whose saved server lost its token,
    /// after Cancel on its sign-in: Sign in with Plex signs back in to it
    /// instead of "Every server is already added" forever.
    func testSignedOutSignInWithEverySavedServerSignsBackIn() async {
        let server = savedPlexServer()
        let session = manager(servers: [server])
        XCTAssertFalse(session.isAuthenticated)
        XCTAssertNil(session.reauthServer)
        let account = FakePlexAccount(token: "REDACTED")
        account.serversResult = .success([choice("m1", name: "Home")])
        let model = model(account: account, session: session)

        await model.start()

        XCTAssertEqual(model.state, .done)
        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.plex-saved"), "REDACTED-m1")
        XCTAssertEqual(session.servers.count, 1, "nothing added")
        XCTAssertEqual(session.activeServerId, "plex-saved")
        XCTAssertTrue(session.isAuthenticated)
        XCTAssertEqual(session.currentClient.kind, .plex)
    }

    /// Signed in, every server already added is still just that.
    func testSignedInWithEveryServerAddedSaysSo() async throws {
        let session = manager()
        let account = FakePlexAccount(token: "REDACTED")
        let owner = try XCTUnwrap(account.account)
        _ = try await session.addPlexServers([choice("m1", name: "Home")], account: owner)
        XCTAssertTrue(session.isAuthenticated)
        account.serversResult = .success([choice("m1", name: "Home")])
        let model = model(account: account, session: session)

        await model.start()

        XCTAssertEqual(model.state, .failed(PlexPickerText.allAdded))
    }
}

// MARK: - Signing in again with another account (#1151)

extension PlexServerPickerModelTests {
    private var guest: PlexAccount { PlexAccount(uuid: "guest-uuid", username: "guest", thumb: nil) }

    /// The saved server, signed out, and a sign-in that turns out to be the guest's.
    private func signInAgainAsGuest(
        listing listed: [PlexServerChoice], alsoSaved: [ServerConfig] = [], alive: Bool = true
    ) async -> (session: SessionManager, model: PlexServerPickerModel) {
        stubPin(token: "pin-token")
        let server = savedPlexServer()
        let session = manager(alive: alive, servers: [server] + alsoSaved)
        session.reauthServer = server
        let account = FakePlexAccount()
        account.adoptedAccount = guest
        account.serversResult = .success(listed)
        let model = model(account: account, session: session, reauth: server)
        await model.start()
        return (session, model)
    }

    func testAnotherAccountIsAddedAsItsOwnServer() async throws {
        let store = PlaybackReportStore.shared
        defer { store.removeReports(forServer: "plex-saved") }
        store.enqueue(PendingPlaybackReport(
            serverID: "plex-saved", userID: "account-uuid", itemID: "1", playSessionID: nil, kind: .stopped, positionTicks: 1))

        let (session, model) = await signInAgainAsGuest(listing: [choice("m1", name: "Home"), choice("m2", name: "Office")])

        XCTAssertEqual(model.state, .done)
        XCTAssertEqual(session.servers.map(\.userId), ["account-uuid", "guest-uuid"], "only that server")
        let added = try XCTUnwrap(session.servers.last)
        XCTAssertEqual(session.activeServerId, added.id)
        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.\(added.id)"), "REDACTED-m1")
        XCTAssertNil(KeychainHelper.get(forKey: "accessToken.plex-saved"), "the old entry stays signed out")
        XCTAssertEqual(store.reports.filter { $0.serverID == "plex-saved" }.count, 1, "and keeps its reports")
        XCTAssertNil(session.reauthServer)
        XCTAssertEqual(session.plexServerAddedSeparately, "Home")
        XCTAssertEqual(
            PlexPickerText.addedSeparately("Home"),
            "“Home” was added as a separate server because this is a different Plex account.")
    }

    /// Plex's page can sign in with the browser's account unasked: with that
    /// account's server saved too, it says so and switches nothing.
    func testTheOtherSavedAccountComingBackIsNamed() async {
        let (session, model) = await signInAgainAsGuest(listing: [choice("m1", name: "Home")], alsoSaved: [guestsServer()])

        XCTAssertEqual(model.state, .failed("You signed in to Plex as guest, but “Home · owner” uses another account."))
        XCTAssertTrue(model.needsAnotherAccount, "Plex's page then asks who is signing in")
        XCTAssertEqual(session.servers.map(\.id), ["plex-saved", "plex-guest"])
        XCTAssertEqual(session.activeServerId, "plex-saved", "nothing switched")
        XCTAssertTrue(savedCredentialKeys.isEmpty)
        XCTAssertEqual(session.reauthServer?.id, "plex-saved", "still asking")
        XCTAssertNil(session.plexServerAddedSeparately)

        await model.start()
        XCTAssertEqual(codesAskedFor, 2, "Try Again asks for another sign-in")
    }

    /// Both entries signed out: the sign-in just made can still be used.
    func testTheOtherSavedServerCanBeUsedInstead() async {
        let (session, model) = await signInAgainAsGuest(listing: [choice("m1", name: "Home")], alsoSaved: [guestsServer()])
        XCTAssertEqual(model.otherSavedServer.map(PlexPickerText.use), "Use Home · guest")

        await model.useOtherSavedServer()

        XCTAssertEqual(model.state, .done)
        XCTAssertEqual(session.activeServerId, "plex-guest")
        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.plex-guest"), "REDACTED-m1")
        XCTAssertNil(KeychainHelper.get(forKey: "accessToken.plex-saved"), "the other stays signed out")
        XCTAssertNil(session.reauthServer)
        XCTAssertEqual(codesAskedFor, 1)
    }

    func testAnotherAccountsServerNotAnsweringKeepsTheSignInForTryAgain() async {
        let (session, model) = await signInAgainAsGuest(listing: [choice("m1", name: "Home")], alive: false)
        XCTAssertEqual(model.state, .failed(PlexPickerText.couldntReach([choice("m1", name: "Home")])))
        XCTAssertEqual(session.servers.map(\.id), ["plex-saved"])
        XCTAssertEqual(session.reauthServer?.id, "plex-saved")
        XCTAssertNil(session.plexServerAddedSeparately)

        session.plexConnectionPicker = PlexConnectionPicker(budget: .seconds(30)) { _ in true }
        await model.start()

        XCTAssertEqual(codesAskedFor, 1, "the person has just signed in")
        XCTAssertEqual(model.state, .done)
        XCTAssertEqual(session.servers.map(\.userId), ["account-uuid", "guest-uuid"])
        XCTAssertEqual(session.plexServerAddedSeparately, "Home")
    }

    /// The guest's sign-in, cancelled while plex.tv checks it, leaves the
    /// account that worked.
    func testCancellingKeepsTheAccountThatWasSignedIn() async {
        stubPin(token: "pin-token")
        let account = FakePlexAccount(token: "REDACTED")
        account.adoptedAccount = guest
        let server = guestsServer()
        let model = model(account: account, session: manager(servers: [server]), reauth: server)
        account.onAdopt = { model.cancel() }

        await model.start()

        XCTAssertEqual(account.adoptedTokens, ["pin-token"])
        XCTAssertEqual(account.token(), "REDACTED")
        XCTAssertEqual(account.account?.uuid, "account-uuid")
        XCTAssertEqual(model.state, .idle)
    }

    /// Saved without its account's id: whoever signs in, it is that entry.
    func testAnEntryWithoutAnAccountIsSignedInAgain() async {
        stubPin(token: "pin-token")
        let server = savedPlexServer(accountUUID: "")
        let session = manager(servers: [server])
        session.reauthServer = server
        let account = FakePlexAccount()
        account.adoptedAccount = guest
        account.serversResult = .success([choice("m1", name: "Home")])
        let model = model(account: account, session: session, reauth: server)

        await model.start()

        XCTAssertEqual(model.state, .done)
        XCTAssertEqual(session.servers.map(\.id), ["plex-saved"], "nothing added")
        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.plex-saved"), "REDACTED-m1")
        XCTAssertNil(session.plexServerAddedSeparately)
    }

    /// The titles name the account only where the server is saved for two.
    func testTheTitleNamesTheAccountWhereTheServerIsSavedTwice() {
        let (owners, guests) = (savedPlexServer(), guestsServer())
        XCTAssertEqual(model(account: FakePlexAccount(), session: manager(servers: [owners]), reauth: owners).reauthServerName,
                       "Home")
        let both = manager(servers: [owners, guests])
        XCTAssertEqual(model(account: FakePlexAccount(), session: both, reauth: owners).reauthServerName, "Home · owner")
        XCTAssertEqual(model(account: FakePlexAccount(), session: both, reauth: guests).reauthServerName, "Home · guest")
        XCTAssertEqual(ServersSettingsView.rowName(of: guests), "Home · guest", "the list always does")
    }

    private var codesAskedFor: Int { SeerrStubServer.requests("POST", "/api/v2/pins").count }

    private func guestsServer() -> ServerConfig {
        let connection = PlexConnectionInfo(uri: url("https://192-0-2-2.abc.plex.example:32400"), isLocal: true, isRelay: false)
        return ServerConfig(
            id: "plex-guest", name: "Home", url: connection.uri, username: "guest", userId: "guest-uuid", kind: .plex,
            plex: PlexServerInfo(machineIdentifier: "m1", accountUUID: "guest-uuid", isOwned: false, sourceTitle: "owner",
                                 connections: [connection], lastGoodURI: connection.uri))
    }

    /// Not "no longer shared with you", which offers to remove the entry: that
    /// is about the other account.
    func testAnotherAccountWithoutThatServer() async {
        let (session, model) = await signInAgainAsGuest(listing: [choice("m2", name: "Office")])

        XCTAssertEqual(model.state, .failed("This Plex account doesn't have access to “Home”."))
        XCTAssertNil(session.plexServerUnavailable)
        XCTAssertEqual(session.servers.map(\.id), ["plex-saved"])
        XCTAssertEqual(session.reauthServer?.id, "plex-saved", "still asking")
        XCTAssertTrue(model.needsAnotherAccount)
    }

    /// The app is signed in to Plex as the guest: the owner's entry asks for a
    /// sign-in, or there would be no way back into it.
    func testAnEntryOfAnotherAccountAsksForASignIn() async {
        stubPin(token: "pin-token")
        let server = savedPlexServer()
        let session = manager(servers: [server])
        session.reauthServer = server
        let account = FakePlexAccount()
        account.adoptedAccount = guest
        _ = await account.adopt(token: "REDACTED")
        account.adoptedAccount = PlexAccount(uuid: "account-uuid", username: "owner", thumb: nil)
        account.serversResult = .success([choice("m1", name: "Home")])

        await model(account: account, session: session, reauth: server).start()

        XCTAssertEqual(account.adoptedTokens, ["REDACTED", "pin-token"])
        XCTAssertEqual(session.servers.map(\.id), ["plex-saved"])
        XCTAssertEqual(session.activeServerId, "plex-saved")
        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.plex-saved"), "REDACTED-m1")
        XCTAssertNil(session.plexServerAddedSeparately)
    }

    /// Without an account to compare with, it counts as the same one.
    func testAnUnknownAccountCountsAsTheSame() {
        let nameless = PlexAccount(uuid: "", username: "owner", thumb: nil)
        XCTAssertTrue(SessionManager.isAccount(nil, of: savedPlexServer()))
        XCTAssertTrue(SessionManager.isAccount(nameless, of: savedPlexServer()))
        XCTAssertFalse(SessionManager.isAccount(guest, of: savedPlexServer()))
    }
}

// MARK: - Helpers

extension PlexServerPickerModelTests {
    private func url(_ string: String) -> URL { URL(string: string) ?? URL(fileURLWithPath: "/") }

    private func choice(_ id: String, name: String, owned: Bool = true, owner: String? = nil,
                        online: Bool = true) -> PlexServerChoice {
        PlexServerChoice(
            id: id, name: name, isOwned: owned, sourceTitle: owner, accessToken: "REDACTED-\(id)",
            connections: [PlexConnectionInfo(uri: url("https://192-0-2-\(id.count).abc.plex.example:32400"),
                                             isLocal: true, isRelay: false)],
            presence: online
        )
    }

    private func manager(alive: Bool = true, probeGate: ProbeGate? = nil, servers: [ServerConfig] = [],
                         keychainWorks: Bool = true) -> SessionManager {
        let manager = SessionManager(restoreOnLaunch: false, initialServers: servers,
                                     initialActiveServerId: servers.first?.id, initialDefaultServerId: servers.first?.id)
        manager.plexConnectionPicker = PlexConnectionPicker(budget: .seconds(30)) { _ in
            await probeGate?.pass()
            return alive
        }
        manager.saveCredential = { [weak self] value, server in
            guard keychainWorks else { return false }
            self?.savedCredentialKeys.append("accessToken.\(server.id)")
            return ServerToken.save(value, for: server)
        }
        manager.plexAccountStore = PlexAccountStore.testStore(token: "REDACTED")
        managers.append(manager)
        return manager
    }

    private func model(account: FakePlexAccount, session: SessionManager? = nil,
                       reauth: ServerConfig? = nil,
                       signIn: PlexServerPickerModel.SignInStyle = .code) -> PlexServerPickerModel {
        let model = PlexServerPickerModel(
            account: account, session: session ?? manager(),
            pinClient: PlexPinClient(clientIdentifier: "test-client"),
            pollInterval: .milliseconds(10), pinLifetime: .seconds(30), reauthServer: reauth, signIn: signIn
        )
        models.append(model)
        return model
    }

    private func stubPin(token: String?) {
        SeerrStubServer.on("POST", "/api/v2/pins", status: 201, body: "{\"id\":42,\"code\":\"K7QF\"}")
        let value = token.map { "\"\($0)\"" } ?? "null"
        SeerrStubServer.on("GET", "/api/v2/pins/42", body: "{\"id\":42,\"code\":\"K7QF\",\"authToken\":\(value)}")
    }

    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<500 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("condition never held", file: file, line: line)
    }

    private func waitUntilAsync(_ condition: () async -> Bool, file: StaticString = #filePath,
                                line: UInt = #line) async {
        for _ in 0..<500 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("condition never held", file: file, line: line)
    }

    private func choices(of model: PlexServerPickerModel) -> [PlexServerChoice] {
        if case .choosing(let choices) = model.state { return choices }
        return []
    }
}

/// Holds connection probes until the test opens it. Deliberately ignores
/// cancellation, so a cancelled add can't slip past it early.
actor ProbeGate {
    private var isOpen = false
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private(set) var waiting = 0

    func pass() async {
        guard !isOpen else { return }
        waiting += 1
        await withCheckedContinuation { continuations.append($0) }
    }

    func open() {
        isOpen = true
        let pending = continuations
        continuations = []
        pending.forEach { $0.resume() }
    }
}
