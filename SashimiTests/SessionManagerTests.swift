import Combine
import XCTest
@testable import Sashimi

final class SessionManagerTests: XCTestCase {
    let twoServerKeys = ["servers", "activeServerId", "defaultServerId", "serverURL", "userId", "userName",
                         "legacyAccessTokenServerID"]
    var twoServerSnapshot: [String: Any] = [:]
    var twoServerLegacyToken: String?
    /// Every request these tests cause is answered in-process (#874). Activating
    /// a server starts a bandwidth probe and an admin-flag lookup; both used to
    /// reach the real network and only "passed" after timing out.
    override func setUp() {
        super.setUp()
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        // A complete, >1 MB sample: the probe records a reading and stops, so
        // no retry outlives the test.
        JellyfinRouteStub.routes["GET /Playback/BitrateTest"] = (200, String(repeating: "0", count: 1_100_000))
    }

    override func tearDown() {
        JellyfinClient.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
        super.tearDown()
    }

    // MARK: - Temporary Client Scope Tests

    func testScopeStackRelinksOutOfOrderTeardownToOriginalParent() {
        var stack = ServerClientScopeStack()
        let scopeA = stack.begin(previousServerID: "server0")
        let scopeB = stack.begin(previousServerID: "serverA")
        let scopeC = stack.begin(previousServerID: "serverB")

        let removedB = stack.end(scopeB)
        XCTAssertFalse(removedB?.wasTop ?? true)
        XCTAssertEqual(stack.entries.first?.token, scopeA)
        XCTAssertEqual(stack.entries.last?.previousScopeToken, scopeA)
        XCTAssertEqual(stack.entries.last?.previousServerID, "serverA")

        let removedA = stack.end(scopeA)
        XCTAssertFalse(removedA?.wasTop ?? true)
        XCTAssertNil(stack.entries.first?.previousScopeToken)
        XCTAssertEqual(stack.entries.first?.previousServerID, "server0")

        let removedC = stack.end(scopeC)
        XCTAssertTrue(removedC?.wasTop ?? false)
        XCTAssertEqual(removedC?.entry.previousServerID, "server0")
        XCTAssertNil(removedC?.entry.previousScopeToken)
        XCTAssertTrue(stack.isEmpty)
    }

    func testScopeStackLifoTeardownRestoresImmediateParent() {
        var stack = ServerClientScopeStack()
        let parent = stack.begin(previousServerID: "server0")
        let child = stack.begin(previousServerID: "serverA")

        let removedChild = stack.end(child)
        XCTAssertTrue(removedChild?.wasTop ?? false)
        XCTAssertEqual(removedChild?.entry.previousServerID, "serverA")

        let removedParent = stack.end(parent)
        XCTAssertTrue(removedParent?.wasTop ?? false)
        XCTAssertEqual(removedParent?.entry.previousServerID, "server0")
        XCTAssertTrue(stack.isEmpty)
    }

    // MARK: - Default Server Tests

    @MainActor
    func testSingleServerHidesDefaultBadgeAndSetDefaultControl() {
        let server = makeServer(id: "server-one")
        let manager = SessionManager(
            restoreOnLaunch: false,
            initialServers: [server],
            initialActiveServerId: server.id,
            initialDefaultServerId: server.id
        )

        XCTAssertFalse(manager.shouldShowDefaultServerBadge)
        XCTAssertFalse(manager.shouldShowSetAsDefault(for: server.id))
    }

    @MainActor
    func testMultipleServersShowBadgeOnlyForDefaultAndOfferReassignmentForOtherServers() {
        let defaultServer = makeServer(id: "server-default")
        let otherServer = makeServer(id: "server-other")
        let manager = SessionManager(
            restoreOnLaunch: false,
            initialServers: [defaultServer, otherServer],
            initialActiveServerId: defaultServer.id,
            initialDefaultServerId: defaultServer.id
        )

        XCTAssertTrue(manager.shouldShowDefaultServerBadge)
        XCTAssertTrue(manager.isDefaultServer(defaultServer.id))
        XCTAssertFalse(manager.shouldShowSetAsDefault(for: defaultServer.id))
        XCTAssertTrue(manager.shouldShowSetAsDefault(for: otherServer.id))
    }

    @MainActor
    func testSetDefaultServerReassignsAndPersistsWithoutChangingActiveServer() {
        let defaults = UserDefaults.standard
        let keys = ["servers", "activeServerId", "defaultServerId"]
        let previousValues = snapshotDefaults(for: keys)
        defer { restoreDefaults(previousValues, for: keys) }

        let currentServer = makeServer(id: "server-current")
        let newDefault = makeServer(id: "server-new-default")
        let manager = SessionManager(
            restoreOnLaunch: false,
            initialServers: [currentServer, newDefault],
            initialActiveServerId: currentServer.id,
            initialDefaultServerId: currentServer.id
        )
        guard let persistedData = try? JSONEncoder().encode([currentServer, newDefault]) else {
            XCTFail("Could not encode test servers")
            return
        }
        defaults.set(persistedData, forKey: "servers")
        defaults.set(currentServer.id, forKey: "activeServerId")
        defaults.set(currentServer.id, forKey: "defaultServerId")

        XCTAssertTrue(manager.setDefaultServer(to: newDefault.id))
        XCTAssertEqual(manager.defaultServerId, newDefault.id)
        XCTAssertEqual(manager.activeServerId, currentServer.id)
        XCTAssertEqual(defaults.string(forKey: "defaultServerId"), newDefault.id)
        XCTAssertFalse(manager.setDefaultServer(to: "missing-server"))
    }

    /// #958: launch reopens the server the user was on, not the default.
    @MainActor
    func testRestoreSessionReopensLastActiveServer() async {
        let keys = ["servers", "activeServerId", "defaultServerId", "serverURL", "userId", "userName",
                    "legacyAccessTokenServerID"]
        let previousValues = snapshotDefaults(for: keys)
        let previousToken = KeychainHelper.get(forKey: "accessToken")
        defer {
            restoreDefaults(previousValues, for: keys)
            if let previousToken { _ = KeychainHelper.save(previousToken, forKey: "accessToken") }
            _ = KeychainHelper.delete(forKey: "accessToken.server-last-active")
        }

        let defaultServer = makeServer(id: "server-default-at-launch")
        let lastActive = makeServer(id: "server-last-active")
        _ = KeychainHelper.save("token-last-active", forKey: "accessToken.server-last-active")
        persist([defaultServer, lastActive], active: lastActive.id, default: defaultServer.id)

        let manager = SessionManager(restoreOnLaunch: false)
        await manager.restoreSession()
        await awaitBandwidthMeasurement(for: lastActive.url)
        BandwidthMeasurementStore.shared.clearMeasurement(for: lastActive.url)

        XCTAssertEqual(manager.defaultServerId, defaultServer.id, "the default server is left alone")
        XCTAssertEqual(manager.activeServerId, lastActive.id)
        XCTAssertTrue(manager.isAuthenticated)
        XCTAssertEqual(manager.serverURL, lastActive.url)
        XCTAssertNil(manager.reauthServer)
    }

    /// #958 review: Siri and Shortcuts use the default server. An intent that
    /// cold-starts the session (the app's UI never showed it) restores the
    /// default, without forgetting the last active server for the app's own
    /// next launch; the app then reopens the last active one.
    @MainActor
    func testColdIntentRestoresDefaultAndAppLaunchStillReopensLastActive() async {
        let (defaultServer, lastActive) = persistTwoSignedInServers()
        defer { cleanUpTwoSignedInServers() }

        let manager = SessionManager(restoreOnLaunch: false)
        await manager.restoreSessionForIntent()
        await awaitBandwidthMeasurement(for: defaultServer.url)

        XCTAssertEqual(manager.activeServerId, defaultServer.id)
        XCTAssertEqual(manager.serverURL, defaultServer.url)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "activeServerId"), lastActive.id,
                       "the app still reopens the last active server")

        await manager.restoreSessionForApp()
        await awaitBandwidthMeasurement(for: lastActive.url)
        XCTAssertEqual(manager.activeServerId, lastActive.id)
        XCTAssertEqual(manager.serverURL, lastActive.url)
    }

    /// The singleton begins the launch restore as it is created, so an intent
    /// usually finds that restore (on the last active server) in flight.
    @MainActor
    func testIntentDuringLaunchRestoreEndsOnDefaultServer() async {
        let (defaultServer, lastActive) = persistTwoSignedInServers()
        defer { cleanUpTwoSignedInServers() }

        let manager = SessionManager(restoreOnLaunch: true)
        await manager.restoreSessionForIntent()
        await awaitBandwidthMeasurement(for: defaultServer.url)

        XCTAssertEqual(manager.activeServerId, defaultServer.id)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "activeServerId"), lastActive.id)
    }

    /// #958 re-review: an intent opened the app (.foreground(.immediate)).
    /// The root view claims the session while the intent's move onto the
    /// default server is still activating: the app must end on the last
    /// active server, not on the default the move publishes afterwards.
    @MainActor
    func testAppClaimingDuringTheIntentsMoveEndsOnLastActiveServer() async throws {
        let (defaultServer, lastActive) = persistTwoSignedInServers()
        defer { cleanUpTwoSignedInServers() }

        let manager = SessionManager(restoreOnLaunch: false)
        let intent = Task { await manager.restoreSessionForIntent() }
        let deadline = Date().addingTimeInterval(5)
        while manager.intentMoveTask == nil, Date() < deadline { await Task.yield() }
        XCTAssertNotNil(manager.intentMoveTask, "the intent's move is in flight")

        await manager.restoreSessionForApp()
        await intent.value
        await awaitBandwidthMeasurement(for: defaultServer.url)
        await awaitBandwidthMeasurement(for: lastActive.url)

        XCTAssertEqual(manager.activeServerId, lastActive.id)
        XCTAssertEqual(manager.serverURL, lastActive.url)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "activeServerId"), lastActive.id)
        XCTAssertNil(manager.reauthServer)
    }

    /// #958 round 3: the user's own pick while an intent's move is in flight
    /// wins: neither the move nor the app's switch-back overrides it.
    @MainActor
    func testUserPickDuringTheIntentsMoveWins() async {
        let (defaultServer, lastActive) = persistTwoSignedInServers()
        let picked = makeServer(id: "server-intent-picked")
        _ = KeychainHelper.save("token-picked", forKey: "accessToken.\(picked.id)")
        defer {
            cleanUpTwoSignedInServers()
            _ = KeychainHelper.delete(forKey: "accessToken.\(picked.id)")
            BandwidthMeasurementStore.shared.clearMeasurement(for: picked.url)
        }
        persist([defaultServer, lastActive, picked], active: lastActive.id, default: defaultServer.id)

        let manager = SessionManager(restoreOnLaunch: false)
        let intent = Task { await manager.restoreSessionForIntent() }
        let deadline = Date().addingTimeInterval(5)
        while manager.intentMoveTask == nil, Date() < deadline { await Task.yield() }
        XCTAssertNotNil(manager.intentMoveTask, "the intent's move is in flight")

        await manager.switchServer(to: picked.id)
        await manager.restoreSessionForApp()
        await intent.value
        await awaitBandwidthMeasurement(for: picked.url)

        XCTAssertEqual(manager.activeServerId, picked.id)
        XCTAssertEqual(manager.serverURL, picked.url)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "activeServerId"), picked.id)
    }

    /// #958: a user action that leaves the server unchanged (tapping the
    /// current one) during an intent's move: the move's activation emptied
    /// the Watchlist and Wrapped, so the session is marked changed and the
    /// app's content (and those stores) reload for the server it shows.
    @MainActor
    func testNoOpUserPickDuringTheIntentsMoveReloadsTheSession() async {
        let (defaultServer, lastActive) = persistTwoSignedInServers()
        defer { cleanUpTwoSignedInServers() }

        let manager = SessionManager(restoreOnLaunch: false)
        let intent = Task { await manager.restoreSessionForIntent() }
        let deadline = Date().addingTimeInterval(5)
        while manager.intentMoveTask == nil, Date() < deadline { await Task.yield() }
        XCTAssertNotNil(manager.intentMoveTask, "the intent's move is in flight")
        let revision = manager.serverConnectionRevision

        await manager.switchServer(to: lastActive.id)
        await intent.value
        await awaitBandwidthMeasurement(for: defaultServer.url)

        XCTAssertEqual(manager.activeServerId, lastActive.id)
        XCTAssertEqual(manager.serverURL, lastActive.url)
        XCTAssertGreaterThan(manager.serverConnectionRevision, revision, "the shown session reloads")
    }

    /// A cold intent activates only the default server when the last active
    /// one has no credential: launch already fell back to the default.
    @MainActor
    func testColdIntentWithLastActiveWithoutCredentialStaysOnDefault() async {
        let (defaultServer, lastActive) = persistTwoSignedInServers()
        defer { cleanUpTwoSignedInServers() }
        _ = KeychainHelper.delete(forKey: "accessToken.\(lastActive.id)")

        let manager = SessionManager(restoreOnLaunch: false)
        await manager.restoreSessionForIntent()
        await awaitBandwidthMeasurement(for: defaultServer.url)

        XCTAssertEqual(manager.activeServerId, defaultServer.id)
        XCTAssertNil(manager.intentMoveTask)
        XCTAssertNil(manager.reauthServer)
    }

    /// A session the app is showing is left alone: Siri doesn't switch it.
    @MainActor
    func testIntentLeavesTheAppsWarmSessionAlone() async {
        let (_, lastActive) = persistTwoSignedInServers()
        defer { cleanUpTwoSignedInServers() }

        let manager = SessionManager(restoreOnLaunch: false)
        await manager.restoreSessionForApp()
        await awaitBandwidthMeasurement(for: lastActive.url)
        await manager.restoreSessionForIntent()

        XCTAssertEqual(manager.activeServerId, lastActive.id)
        XCTAssertEqual(manager.serverURL, lastActive.url)
    }

    /// #958: a last active server with no credential falls back to the default.
    @MainActor
    func testRestoreSessionFallsBackToDefaultWhenLastActiveHasNoCredential() async {
        let keys = ["servers", "activeServerId", "defaultServerId"]
        let previousValues = snapshotDefaults(for: keys)
        defer { restoreDefaults(previousValues, for: keys) }

        let defaultServer = makeServer(id: "server-default-at-launch")
        let previouslyActiveServer = makeServer(id: "server-previous-active")
        persist([defaultServer, previouslyActiveServer], active: previouslyActiveServer.id, default: defaultServer.id)

        let manager = SessionManager(restoreOnLaunch: false)
        await manager.restoreSession()

        XCTAssertEqual(manager.defaultServerId, defaultServer.id)
        XCTAssertEqual(manager.activeServerId, defaultServer.id)
        XCTAssertEqual(manager.reauthServer, defaultServer)
    }

    /// #958: a last active server that was removed falls back to the default.
    @MainActor
    func testRestoreSessionFallsBackToDefaultWhenLastActiveWasRemoved() async {
        let keys = ["servers", "activeServerId", "defaultServerId"]
        let previousValues = snapshotDefaults(for: keys)
        defer { restoreDefaults(previousValues, for: keys) }

        let defaultServer = makeServer(id: "server-default-at-launch")
        let otherServer = makeServer(id: "server-other")
        persist([defaultServer, otherServer], active: "server-removed", default: defaultServer.id)

        let manager = SessionManager(restoreOnLaunch: false)
        await manager.restoreSession()

        XCTAssertEqual(manager.defaultServerId, defaultServer.id)
        XCTAssertEqual(manager.activeServerId, defaultServer.id)
        XCTAssertEqual(manager.reauthServer, defaultServer)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "activeServerId"), defaultServer.id)
    }

    /// #958: Set as Default sits in the server list only for servers with no
    /// edit form (Plex), and only where the edit form would offer it.
    @MainActor
    func testListSetAsDefaultOnlyForNonEditableNonDefaultServers() {
        let jellyfinDefault = makeServer(id: "server-default")
        let jellyfinOther = makeServer(id: "server-other")
        let plex = makePlexServer(id: "server-plex")
        let manager = SessionManager(
            restoreOnLaunch: false,
            initialServers: [jellyfinDefault, jellyfinOther, plex],
            initialActiveServerId: jellyfinDefault.id,
            initialDefaultServerId: jellyfinDefault.id
        )

        XCTAssertTrue(manager.shouldOfferSetAsDefaultInList(for: plex))
        XCTAssertFalse(manager.shouldOfferSetAsDefaultInList(for: jellyfinOther), "the edit form offers it")
        XCTAssertFalse(manager.shouldOfferSetAsDefaultInList(for: jellyfinDefault))

        XCTAssertTrue(manager.setDefaultServer(to: plex.id))
        XCTAssertFalse(manager.shouldOfferSetAsDefaultInList(for: plex), "already the default")

        let onlyPlex = SessionManager(restoreOnLaunch: false, initialServers: [plex],
                                      initialActiveServerId: plex.id, initialDefaultServerId: plex.id)
        XCTAssertFalse(onlyPlex.shouldOfferSetAsDefaultInList(for: plex), "one server: nothing to choose")
    }

    @MainActor
    func testRestoreSessionCreatesDefaultFromFirstSavedServerWhenMissing() async {
        let defaults = UserDefaults.standard
        let keys = ["servers", "activeServerId", "defaultServerId"]
        let previousValues = snapshotDefaults(for: keys)
        defer { restoreDefaults(previousValues, for: keys) }

        let firstServer = makeServer(id: "server-first")
        let secondServer = makeServer(id: "server-second")
        guard let persistedData = try? JSONEncoder().encode([firstServer, secondServer]) else {
            XCTFail("Could not encode test servers")
            return
        }
        defaults.set(persistedData, forKey: "servers")
        defaults.removeObject(forKey: "activeServerId")
        defaults.removeObject(forKey: "defaultServerId")

        let manager = SessionManager(restoreOnLaunch: false)
        await manager.restoreSession()

        XCTAssertEqual(manager.defaultServerId, firstServer.id)
        XCTAssertEqual(manager.activeServerId, firstServer.id)
        XCTAssertEqual(manager.reauthServer, firstServer)
    }

    @MainActor
    func testRemovingDefaultPromotesFirstRemainingServerWithoutChangingActiveServer() async {
        let keys = ["servers", "activeServerId", "defaultServerId"]
        let previousValues = snapshotDefaults(for: keys)
        defer { restoreDefaults(previousValues, for: keys) }

        let removedDefault = makeServer(id: "server-removed-default")
        let promotedServer = makeServer(id: "server-promoted")
        let activeServer = makeServer(id: "server-active")
        let manager = SessionManager(
            restoreOnLaunch: false,
            initialServers: [removedDefault, promotedServer, activeServer],
            initialActiveServerId: activeServer.id,
            initialDefaultServerId: removedDefault.id
        )

        await manager.removeServer(id: removedDefault.id)

        XCTAssertEqual(manager.defaultServerId, promotedServer.id)
        XCTAssertEqual(manager.activeServerId, activeServer.id)
        XCTAssertEqual(manager.servers, [promotedServer, activeServer])
    }

    // MARK: - Server-side sign-out

    private func sessionLogouts() -> [JellyfinRouteStub.Recorded] {
        JellyfinRouteStub.requests("POST", "/Sessions/Logout")
    }

    /// Removing a server ends its session on that server too: the token stops
    /// working there instead of staying valid after it is forgotten here.
    @MainActor
    func testRemovingAServerEndsItsSessionOnTheServer() async {
        let keys = ["servers", "activeServerId", "defaultServerId"]
        let previousValues = snapshotDefaults(for: keys)
        defer {
            restoreDefaults(previousValues, for: keys)
            _ = KeychainHelper.delete(forKey: "accessToken.server-revoked")
        }
        let kept = makeServer(id: "server-kept")
        let removed = makeServer(id: "server-revoked")
        _ = KeychainHelper.save("token-revoked", forKey: "accessToken.server-revoked")
        JellyfinRouteStub.routes["POST /Sessions/Logout"] = (204, "")
        let manager = SessionManager(restoreOnLaunch: false, initialServers: [kept, removed],
                                     initialActiveServerId: kept.id, initialDefaultServerId: kept.id)

        await manager.removeServer(id: removed.id)
        await manager.lastSessionRevocation?.value

        let logouts = sessionLogouts()
        XCTAssertEqual(logouts.count, 1)
        XCTAssertEqual(logouts.first?.host, "server-revoked.example")
        XCTAssertTrue(logouts.first?.headers["Authorization"]?.contains("Token=\"token-revoked\"") ?? false,
                      "the removed server's own token is the one ended")
        XCTAssertNil(KeychainHelper.get(forKey: "accessToken.server-revoked"))
    }

    /// A removed server's certificate exceptions and pin go with it, unless
    /// another saved server is on the same host, and cached artwork is
    /// dropped.
    @MainActor
    func testRemovingAServerForgetsItsCertificateExceptionsAndArtwork() async throws {
        let keys = ["servers", "activeServerId", "defaultServerId", CertificateTrustKeys.selfSignedHosts,
                    CertificateTrustKeys.expiredHosts, CertificateTrustKeys.trustedHosts]
        let previousValues = snapshotDefaults(for: keys)
        defer {
            restoreDefaults(previousValues, for: keys)
            CertificateTrustSettings.shared.reloadFromDefaults()
            for host in ["server-gone.example", "server-stays.example"] { CertificatePins.set(nil, for: host) }
        }
        let kept = makeServer(id: "server-stays")
        let removed = makeServer(id: "server-gone")
        let defaults = UserDefaults.standard
        defaults.set(["Server-Gone.example", "server-stays.example"], forKey: CertificateTrustKeys.selfSignedHosts)
        defaults.set(["server-gone.example"], forKey: CertificateTrustKeys.trustedHosts)
        defaults.removeObject(forKey: CertificateTrustKeys.expiredHosts)
        CertificatePins.set("pin-gone", for: "server-gone.example")
        CertificatePins.set("pin-stays", for: "server-stays.example")
        let cacheClears = SashimiImagePipeline.removeAllCount
        let manager = SessionManager(restoreOnLaunch: false, initialServers: [kept, removed],
                                     initialActiveServerId: kept.id, initialDefaultServerId: kept.id)

        await manager.removeServer(id: removed.id)

        XCTAssertEqual(defaults.array(forKey: CertificateTrustKeys.selfSignedHosts) as? [String], ["server-stays.example"])
        XCTAssertEqual(defaults.array(forKey: CertificateTrustKeys.trustedHosts) as? [String], [])
        XCTAssertNil(CertificatePins.pin(for: "server-gone.example"))
        XCTAssertEqual(CertificatePins.pin(for: "server-stays.example"), "pin-stays")
        XCTAssertFalse(CertificateTrustSettings.shared.selfSignedAllowedHosts.contains("Server-Gone.example"))
        XCTAssertEqual(SashimiImagePipeline.removeAllCount, cacheClears + 1, "cached artwork is dropped")
    }

    @MainActor
    func testSigningOutEndsTheSessionButAnExpiredOneSendsNothing() async {
        let keys = ["servers", "activeServerId", "defaultServerId"]
        let previousValues = snapshotDefaults(for: keys)
        defer {
            restoreDefaults(previousValues, for: keys)
            _ = KeychainHelper.delete(forKey: "accessToken.server-signout")
        }
        let server = makeServer(id: "server-signout")
        JellyfinRouteStub.routes["POST /Sessions/Logout"] = (204, "")

        _ = KeychainHelper.save("token-expired", forKey: "accessToken.server-signout")
        let expired = SessionManager(restoreOnLaunch: false, initialServers: [server],
                                     initialActiveServerId: server.id, initialDefaultServerId: server.id)
        expired.logout(reason: .sessionExpired)
        await expired.pendingTeardown?.value
        await expired.lastSessionRevocation?.value
        XCTAssertTrue(sessionLogouts().isEmpty, "a token the server already refused needs no sign-out")

        _ = KeychainHelper.save("token-signout", forKey: "accessToken.server-signout")
        let manager = SessionManager(restoreOnLaunch: false, initialServers: [server],
                                     initialActiveServerId: server.id, initialDefaultServerId: server.id)
        manager.logout(reason: .userInitiated)
        await manager.pendingTeardown?.value
        await manager.lastSessionRevocation?.value

        XCTAssertEqual(sessionLogouts().count, 1)
        XCTAssertEqual(sessionLogouts().first?.host, "server-signout.example")
        XCTAssertTrue(sessionLogouts().first?.headers["Authorization"]?.contains("Token=\"token-signout\"") ?? false)
    }

    /// Removing the active server hands over to the first remaining server
    /// that can sign in, not to the first one in the list, whose session may
    /// have expired. That used to sign the person out with a usable server saved.
    @MainActor
    func testRemovingTheActiveServerSkipsAnExpiredOneForAUsableOne() async {
        let keys = ["servers", "activeServerId", "defaultServerId", "serverURL", "userId", "userName",
                    "legacyAccessTokenServerID"]
        let previousValues = snapshotDefaults(for: keys)
        let previousToken = KeychainHelper.get(forKey: "accessToken")
        defer {
            restoreDefaults(previousValues, for: keys)
            if let previousToken { _ = KeychainHelper.save(previousToken, forKey: "accessToken") }
            _ = KeychainHelper.delete(forKey: "accessToken.server-usable")
            _ = KeychainHelper.delete(forKey: "accessToken.server-removed")
        }
        let removed = makeServer(id: "server-removed")
        let expired = makeServer(id: "server-expired")
        let usable = makeServer(id: "server-usable")
        _ = KeychainHelper.delete(forKey: "accessToken.server-expired")
        _ = KeychainHelper.save("token-removed", forKey: "accessToken.server-removed")
        _ = KeychainHelper.save("token-usable", forKey: "accessToken.server-usable")
        JellyfinRouteStub.routes["GET /Users/user-server-usable"] = (200, #"{"Id":"user-server-usable","Name":"tester"}"#)
        JellyfinRouteStub.routes["POST /Sessions/Logout"] = (204, "")
        let manager = SessionManager(restoreOnLaunch: false, initialServers: [removed, expired, usable],
                                     initialActiveServerId: removed.id, initialDefaultServerId: removed.id)

        await manager.removeServer(id: removed.id)
        await manager.lastSessionRevocation?.value
        await awaitBandwidthMeasurement(for: usable.url)
        BandwidthMeasurementStore.shared.clearMeasurement(for: usable.url)

        XCTAssertEqual(manager.activeServerId, usable.id)
        XCTAssertNil(manager.logoutReason, "not a sign-out")
        XCTAssertEqual(manager.servers.map(\.id), [expired.id, usable.id], "the expired server stays saved for re-auth")
        // Removing it also ended its session on that server (#982), and only that one.
        XCTAssertEqual(sessionLogouts().map(\.host), ["server-removed.example"])
    }

    // MARK: - LogoutReason Tests

    func testLogoutReasonEnum() {
        // Test enum cases exist and are distinct
        let userInitiated = LogoutReason.userInitiated
        let sessionExpired = LogoutReason.sessionExpired

        XCTAssertNotNil(userInitiated)
        XCTAssertNotNil(sessionExpired)

        // They should be different
        switch userInitiated {
        case .userInitiated:
            XCTAssertTrue(true)
        case .sessionExpired:
            XCTFail("Should be userInitiated")
        }

        switch sessionExpired {
        case .sessionExpired:
            XCTAssertTrue(true)
        case .userInitiated:
            XCTFail("Should be sessionExpired")
        }
    }

    // MARK: - Logout Tests

    @MainActor
    func testLogoutClearsState() async {
        let manager = SessionManager.shared
        WatchlistStore.shared.notice = "Your Watchlist now syncs with Plex"

        // Perform logout
        manager.logout(reason: .userInitiated)
        XCTAssertNil(WatchlistStore.shared.notice, "the Watchlist forgets the signed-out session at once")

        // Verify state is cleared
        XCTAssertFalse(manager.isAuthenticated)
        XCTAssertNil(manager.currentUser)
        XCTAssertNil(manager.serverURL)
        XCTAssertEqual(manager.logoutReason, .userInitiated)
        // Finish the async teardown here, not inside the next test.
        await manager.pendingTeardown?.value
    }

    @MainActor
    func testLogoutWithSessionExpiredReason() async {
        let manager = SessionManager.shared

        manager.logout(reason: .sessionExpired)

        XCTAssertEqual(manager.logoutReason, .sessionExpired)
        XCTAssertFalse(manager.isAuthenticated)
        await manager.pendingTeardown?.value
    }

    /// Regression: signing out with a second server saved used to silently
    /// switch to that server instead of signing out, because logout() delegated
    /// to removeServer(id:), whose successor-activation behaviour is only right
    /// for "remove this server" in Settings.
    ///
    /// The teardown is async, so this drives it to completion before asserting.
    @MainActor
    func testLogoutWithMultipleServersDoesNotSwitchToAnother() async throws {
        let manager = SessionManager.shared

        manager.logout(reason: .userInitiated)
        await manager.pendingTeardown?.value

        XCTAssertFalse(manager.isAuthenticated,
                       "Sign-out must not leave the app authenticated against a successor server")
        XCTAssertNil(manager.activeServerId,
                     "Sign-out must clear the active server rather than activating another")
        XCTAssertNil(manager.serverURL)
        XCTAssertNil(manager.currentUser)
    }

    /// Regression (apple#422): switching servers published the new
    /// activeServerId, which rebuilds the authenticated root, before the client
    /// was pointed at that server. The rebuilt Home loaded against the old
    /// server and nothing reloaded it once the switch finished.
    @MainActor
    func testSwitchServerPublishesNewServerOnlyOnceTheClientPointsAtIt() async {
        let keys = ["servers", "activeServerId", "defaultServerId", "serverURL", "userId", "userName",
                    "legacyAccessTokenServerID"]
        let previousValues = snapshotDefaults(for: keys)
        let previousToken = KeychainHelper.get(forKey: "accessToken")
        defer {
            restoreDefaults(previousValues, for: keys)
            if let previousToken { _ = KeychainHelper.save(previousToken, forKey: "accessToken") }
            _ = KeychainHelper.delete(forKey: "accessToken.server-next")
        }

        let current = makeServer(id: "server-current")
        let next = makeServer(id: "server-next")
        _ = KeychainHelper.save("token-next", forKey: "accessToken.server-next")
        let manager = SessionManager(
            restoreOnLaunch: false,
            initialServers: [current, next],
            initialActiveServerId: current.id,
            initialDefaultServerId: current.id
        )

        var urlWhenPublished: URL?
        let observation = manager.$activeServerId.dropFirst().sink { _ in
            urlWhenPublished = manager.serverURL
        }
        defer { observation.cancel() }

        JellyfinRouteStub.routes["GET /Users/user-server-next"] = (
            200, #"{"Id":"user-server-next","Name":"tester","Policy":{"IsAdministrator":true}}"#
        )
        let adminFlagLoaded = expectation(description: "admin flag answered in-process")
        let adminObservation = manager.$isAdministrator.first(where: { $0 }).sink { _ in
            adminFlagLoaded.fulfill()
        }
        defer { adminObservation.cancel() }

        WatchlistStore.shared.notice = "Your Watchlist now syncs with Plex"
        await manager.switchServer(to: next.id)
        await awaitBandwidthMeasurement(for: next.url)
        await fulfillment(of: [adminFlagLoaded], timeout: 5)

        // #874: the switch's bandwidth probe and admin lookup stay in-process.
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/Playback/BitrateTest").count, 1,
                       "the bandwidth probe must go through the test URLProtocol, not the network")
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/Users/user-server-next").count, 1)
        XCTAssertNotNil(BandwidthMeasurementStore.shared.measurement(for: next.url))
        BandwidthMeasurementStore.shared.clearMeasurement(for: next.url)

        XCTAssertEqual(manager.activeServerId, next.id)
        XCTAssertNil(WatchlistStore.shared.notice, "the Watchlist forgets the last server's session")
        XCTAssertEqual(urlWhenPublished, next.url,
                       "The root rebuilds on activeServerId; the client must already be on the new server")
    }

    // MARK: - UserDto Tests

    func testUserDtoDecoding() throws {
        let json = Data("""
        {
            "Id": "user-123",
            "Name": "TestUser",
            "ServerId": "server-456",
            "PrimaryImageTag": "image-tag-789"
        }
        """.utf8)

        let decoder = JSONDecoder()
        let user = try decoder.decode(UserDto.self, from: json)

        XCTAssertEqual(user.id, "user-123")
        XCTAssertEqual(user.name, "TestUser")
        XCTAssertEqual(user.serverID, "server-456")
        XCTAssertEqual(user.primaryImageTag, "image-tag-789")
    }

    func testUserDtoMinimalDecoding() throws {
        let json = Data("""
        {
            "Id": "user-minimal",
            "Name": "MinimalUser"
        }
        """.utf8)

        let decoder = JSONDecoder()
        let user = try decoder.decode(UserDto.self, from: json)

        XCTAssertEqual(user.id, "user-minimal")
        XCTAssertEqual(user.name, "MinimalUser")
        XCTAssertNil(user.serverID)
        XCTAssertNil(user.primaryImageTag)
    }

    // MARK: - SessionError Tests

    func testCredentialStorageFailedErrorDescription() {
        let error: LocalizedError = SessionError.credentialStorageFailed
        XCTAssertEqual(error.errorDescription, "Could not save credentials securely. Please try signing in again.")
    }

    // MARK: - UserDefaults Key Tests

    func testUserDefaultsKeysAreConsistent() {
        // These keys should match what SessionManager uses internally
        // Testing that the expected keys work with UserDefaults

        let testServerURL = "http://test.local:8096"
        let testUserId = "test-user-id"

        UserDefaults.standard.set(testServerURL, forKey: "serverURL")
        UserDefaults.standard.set(testUserId, forKey: "userId")

        XCTAssertEqual(UserDefaults.standard.string(forKey: "serverURL"), testServerURL)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "userId"), testUserId)

        // Clean up
        UserDefaults.standard.removeObject(forKey: "serverURL")
        UserDefaults.standard.removeObject(forKey: "userId")
    }
}

// MARK: - Helpers

private extension SessionManagerTests {
    /// Waits (bounded) for the server's bandwidth probe to start and record a
    /// reading. Polls: awaiting the probe task itself is not bounded, because
    /// `Task.value` ignores cancellation and a failing round retries for ~80 s.
    func awaitBandwidthMeasurement(for url: URL) async {
        let deadline = Date().addingTimeInterval(5)
        while BandwidthMeasurementStore.shared.measurement(for: url) == nil, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(BandwidthMeasurementStore.shared.probe(for: url),
                        "activating the server should start a bandwidth probe")
    }

    func persistTwoSignedInServers() -> (defaultServer: ServerConfig, lastActive: ServerConfig) {
        twoServerSnapshot = snapshotDefaults(for: twoServerKeys)
        twoServerLegacyToken = KeychainHelper.get(forKey: "accessToken")
        let defaultServer = makeServer(id: "server-intent-default")
        let lastActive = makeServer(id: "server-intent-last")
        _ = KeychainHelper.save("token-default", forKey: "accessToken.\(defaultServer.id)")
        _ = KeychainHelper.save("token-last", forKey: "accessToken.\(lastActive.id)")
        persist([defaultServer, lastActive], active: lastActive.id, default: defaultServer.id)
        return (defaultServer, lastActive)
    }

    func cleanUpTwoSignedInServers() {
        restoreDefaults(twoServerSnapshot, for: twoServerKeys)
        if let twoServerLegacyToken {
            _ = KeychainHelper.save(twoServerLegacyToken, forKey: "accessToken")
        } else {
            _ = KeychainHelper.delete(forKey: "accessToken")
        }
        for id in ["server-intent-default", "server-intent-last"] {
            _ = KeychainHelper.delete(forKey: "accessToken.\(id)")
            if let url = URL(string: "https://\(id).example") {
                BandwidthMeasurementStore.shared.clearMeasurement(for: url)
            }
        }
    }

    func persist(_ servers: [ServerConfig], active: String?, default defaultID: String?) {
        UserDefaults.standard.set(try? JSONEncoder().encode(servers), forKey: "servers")
        UserDefaults.standard.set(active, forKey: "activeServerId")
        UserDefaults.standard.set(defaultID, forKey: "defaultServerId")
    }

    func makePlexServer(id: String) -> ServerConfig {
        ServerConfig(
            id: id, name: id, url: URL(string: "https://\(id).plex.example:32400") ?? URL(fileURLWithPath: "/"),
            username: "plex-account", userId: "account-uuid", kind: .plex,
            plex: PlexServerInfo(machineIdentifier: "machine-\(id)", accountUUID: "account-uuid", isOwned: true,
                                 sourceTitle: nil, connections: [], lastGoodURI: nil)
        )
    }

    func makeServer(id: String) -> ServerConfig {
        ServerConfig(
            id: id,
            name: id,
            url: URL(string: "https://\(id).example") ?? URL(fileURLWithPath: "/"),
            username: "tester",
            userId: "user-\(id)"
        )
    }

    func snapshotDefaults(for keys: [String]) -> [String: Any] {
        keys.reduce(into: [String: Any]()) { snapshot, key in
            if let value = UserDefaults.standard.object(forKey: key) {
                snapshot[key] = value
            }
        }
    }

    func restoreDefaults(_ values: [String: Any], for keys: [String]) {
        for key in keys {
            if let value = values[key] {
                UserDefaults.standard.set(value, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }
}
