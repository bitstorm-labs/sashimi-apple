import XCTest
@testable import Sashimi

/// Kinds of `currentClient` seen while a switch is in flight.
@MainActor
private final class KindLog {
    var kinds: [ServerKind] = []
}

// Review fixes: in-flight switches, client swap, overlapping failures.
extension SessionManagerPlexTests {
    private func resourcesRequestCount() -> Int {
        JellyfinRouteStub.requests("GET", "/api/v2/resources").count
    }

    /// Waits until the account check has reached plex.tv (its answer is
    /// held by the stub's delay), so the test acts while it is in flight.
    private func waitForResourcesRequest(after baseline: Int) async throws {
        let deadline = Date().addingTimeInterval(5)
        while resourcesRequestCount() <= baseline {
            guard Date() < deadline else { return XCTFail("the resources request was never sent") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testRevokedAccountAnswerAfterSwitchShowsNoPromptOverOtherServer() async throws {
        let (manager, jellyfin) = await jellyfinSession()
        let plex = try await addPlex(manager)
        JellyfinRouteStub.routes["GET /api/v2/resources"] = (401, "")
        JellyfinRouteStub.delays["GET /api/v2/resources"] = 0.5

        let baseline = resourcesRequestCount()
        let failure = Task { await manager.handlePlexFailure(.unauthorized, serverID: plex.id) }
        try await waitForResourcesRequest(after: baseline)
        await manager.switchServer(to: jellyfin.id)
        await failure.value

        XCTAssertEqual(manager.activeServerId, jellyfin.id)
        XCTAssertNil(manager.reauthServer, "no Plex sign-in prompt over the Jellyfin server")
        // Task 16 (carried from the Task 13 review): the revoked account is
        // signed out on this device whichever server is active.
        XCTAssertNil(manager.plexAccountStore.token())
    }

    func testServerGoneAnswerAfterSwitchShowsNoPromptOverOtherServer() async throws {
        let (manager, jellyfin) = await jellyfinSession()
        let plex = try await addPlex(manager)
        JellyfinRouteStub.routes["GET /api/v2/resources"] = (200, resourcesJSON(machineIdentifier: "another", token: "t"))
        JellyfinRouteStub.delays["GET /api/v2/resources"] = 0.5

        let baseline = resourcesRequestCount()
        let failure = Task { await manager.handlePlexFailure(.unauthorized, serverID: plex.id) }
        try await waitForResourcesRequest(after: baseline)
        await manager.switchServer(to: jellyfin.id)
        await failure.value

        XCTAssertEqual(manager.activeServerId, jellyfin.id)
        XCTAssertNil(manager.plexServerUnavailable)
        XCTAssertTrue((manager.currentClient as AnyObject) === JellyfinClient.shared)
    }

    func testSwitchingPlexToPlexNeverFallsBackToJellyfinClient() async throws {
        let manager = makeManager()
        let second = choice(id: "machine-2", token: "second-token")
        let added = try await manager.addPlexServers([choice(), second], account: account)
        XCTAssertEqual(added, 2)
        let first = try XCTUnwrap(manager.activeServer)
        let other = try XCTUnwrap(manager.servers.first(where: { $0.id != first.id }))

        let log = KindLog()
        manager.plexClientFactory = { [weak manager] config, token in
            // Runs on the main actor at the swap's next suspension point.
            Task { @MainActor in
                if let manager { log.kinds.append(manager.currentClient.kind) }
            }
            return SessionManager.makePlexClient(config: config, token: token)
        }
        await manager.switchServer(to: other.id)
        await Task.yield()

        XCTAssertEqual(log.kinds, [.plex], "currentClient stays a PlexClient throughout the swap")
        let client = try XCTUnwrap(manager.currentClient as? PlexClient)
        XCTAssertEqual(client.serverID, other.id)
    }

    func testOverlappingNetworkFailuresRunOneReresolve() async throws {
        let manager = makeManager()
        let plex = try await addPlex(manager)
        let counter = ProbeCounter()
        manager.plexConnectionPicker = PlexConnectionPicker(budget: .seconds(1)) { _ in
            counter.bump()
            try? await Task.sleep(for: .milliseconds(300))
            return false
        }

        async let first: Void = manager.handlePlexFailure(.network, serverID: plex.id)
        async let second: Void = manager.handlePlexFailure(.network, serverID: plex.id)
        _ = await (first, second)

        XCTAssertEqual(counter.count, 1)
    }

    /// The test host's own singleton must not sign in from a session the
    /// simulator has saved (a legacy one here): it would share these keys and
    /// JellyfinClient.shared with the tests and log out mid-test.
    func testHostedTestSingletonNeverRestoresSavedSession() async throws {
        let info = ProcessInfo.processInfo
        XCTAssertTrue(SessionManager.suppressesHostedRestore(environment: info.environment, arguments: info.arguments))
        UserDefaults.standard.set("https://legacy.example", forKey: "serverURL")
        UserDefaults.standard.set("legacy-user", forKey: "userId")
        XCTAssertTrue(KeychainHelper.save("legacy-token", forKey: "accessToken"))

        let manager = SessionManager(restoreOnLaunch: true, suppressRestore: true)
        managers.append(manager)
        await manager.restoreSession()
        await manager.restoreSessionForIntent()

        XCTAssertFalse(manager.isAuthenticated)
        XCTAssertTrue(manager.servers.isEmpty)
        XCTAssertNil(UserDefaults.standard.data(forKey: "servers"), "no legacy migration ran")
        XCTAssertEqual(UserDefaults.standard.string(forKey: "serverURL"), "https://legacy.example")
        let shared = await JellyfinClient.shared.currentServerURL
        XCTAssertNil(shared)
    }

    func testRefreshedTokenIsSavedEvenAfterSwitchingAway() async throws {
        let (manager, jellyfin) = await jellyfinSession()
        let plex = try await addPlex(manager, token: "old-token")
        JellyfinRouteStub.routes["GET /api/v2/resources"] = (200, resourcesJSON(machineIdentifier: machineID, token: "fresh-token"))
        JellyfinRouteStub.delays["GET /api/v2/resources"] = 0.5

        let baseline = resourcesRequestCount()
        let failure = Task { await manager.handlePlexFailure(.unauthorized, serverID: plex.id) }
        try await waitForResourcesRequest(after: baseline)
        await manager.switchServer(to: jellyfin.id)
        await failure.value

        XCTAssertEqual(KeychainHelper.get(forKey: "accessToken.\(plex.id)"), "fresh-token")
        XCTAssertTrue((manager.currentClient as AnyObject) === JellyfinClient.shared, "no Plex client over Jellyfin")
        XCTAssertNil(manager.reauthServer)
        XCTAssertNil(manager.plexServerUnavailable)
    }

    func testServerRemovedDuringRefreshLeavesNoOrphanedToken() async throws {
        let (manager, _) = await jellyfinSession()
        let plex = try await addPlex(manager, token: "old-token")
        JellyfinRouteStub.routes["GET /api/v2/resources"] = (200, resourcesJSON(machineIdentifier: machineID, token: "fresh-token"))
        JellyfinRouteStub.delays["GET /api/v2/resources"] = 0.5

        let baseline = resourcesRequestCount()
        let failure = Task { await manager.handlePlexFailure(.unauthorized, serverID: plex.id) }
        try await waitForResourcesRequest(after: baseline)
        await manager.removeServer(id: plex.id)
        await failure.value

        XCTAssertNil(KeychainHelper.get(forKey: "accessToken.\(plex.id)"), "a removed server keeps no token")
        XCTAssertFalse(manager.servers.contains(where: { $0.id == plex.id }))
    }

    /// PR 2 review: the authenticated root is keyed on activeServerId, so it
    /// must publish only once `currentClient` is the new server's client.
    func testAddingPlexPublishesTheServerOnlyOnceThePlexClientIsActive() async throws {
        let (manager, _) = await jellyfinSession()
        let log = KindLog()
        let watch = manager.$activeServerId.dropFirst().sink { _ in log.kinds.append(manager.currentClient.kind) }
        defer { watch.cancel() }

        _ = try await addPlex(manager)

        XCTAssertEqual(log.kinds, [.plex], "Home must not rebuild against the Jellyfin client")
    }

    func testRemovingTheActivePlexServerPublishesJellyfinOnlyOnceItsClientIsActive() async throws {
        let (manager, jellyfin) = await jellyfinSession()
        let plex = try await addPlex(manager)
        XCTAssertEqual(manager.activeServerId, plex.id)
        let log = KindLog()
        let watch = manager.$activeServerId.dropFirst().sink { _ in log.kinds.append(manager.currentClient.kind) }
        defer { watch.cancel() }

        await manager.removeServer(id: plex.id)

        XCTAssertEqual(manager.activeServerId, jellyfin.id)
        XCTAssertEqual(log.kinds, [.jellyfin], "Home must not rebuild against the removed server's Plex client")
    }

    /// A removed server must not reappear if the app dies while the next
    /// server is still being activated: the removal is persisted first.
    func testRemovalIsPersistedBeforeTheNextServerActivates() async throws {
        let manager = makeManager()
        let added = try await manager.addPlexServers([choice(), choice(id: "machine-2", token: "second-token")], account: account)
        XCTAssertEqual(added, 2)
        let removed = try XCTUnwrap(manager.activeServer)
        var persistedDuringActivation: [String]?
        manager.plexClientFactory = { config, token in
            // Runs inside activate(next), before removeServer resumes.
            let data = UserDefaults.standard.data(forKey: "servers") ?? Data()
            persistedDuringActivation = ((try? JSONDecoder().decode([ServerConfig].self, from: data)) ?? []).map(\.id)
            return SessionManager.makePlexClient(config: config, token: token)
        }

        await manager.removeServer(id: removed.id)

        let persisted = try XCTUnwrap(persistedDuringActivation, "the next server was activated")
        XCTAssertFalse(persisted.contains(removed.id), "removal saved before the hand-over suspends")
        XCTAssertNotEqual(manager.activeServerId, removed.id)
    }

    /// Removing the active Jellyfin server hands over to a Plex successor the
    /// way launch does: last good address first, re-resolve behind it.
    func testRemovingActiveJellyfinHandsOverToPlexOnLastGoodURIAndReresolves() async throws {
        let info = PlexServerInfo(
            machineIdentifier: machineID, accountUUID: account.uuid, isOwned: true, sourceTitle: nil,
            connections: [PlexConnectionInfo(uri: url(remoteURI), isLocal: false, isRelay: false)],
            lastGoodURI: url(localURI)
        )
        let plex = ServerConfig(id: "plex-next", name: "Home", url: url(remoteURI), username: "owner",
                                userId: account.uuid, kind: .plex, plex: info)
        let jf = ServerConfig(id: "jf-active", name: "jf", url: url("https://jf.example:8920"), username: "tester", userId: "user-jf")
        saveToken("plex-server-token", for: plex.id)
        saveToken("jf-token", for: jf.id)
        let manager = makeManager(servers: [plex, jf])
        let counter = ProbeCounter()
        manager.plexConnectionPicker = PlexConnectionPicker(budget: .milliseconds(300)) { _ in
            counter.bump()
            return false
        }
        await manager.switchServer(to: jf.id)
        XCTAssertEqual(manager.activeServerId, jf.id)

        await manager.removeServer(id: jf.id)
        await manager.plexLaunchResolveTask?.value

        XCTAssertEqual(manager.activeServerId, plex.id)
        let client = try XCTUnwrap(manager.currentClient as? PlexClient)
        XCTAssertEqual(client.baseURL.absoluteString, localURI)
        XCTAssertGreaterThan(counter.count, 0, "the launch re-resolve ran")
    }

    func testHostedRestoreGateHonoursLiveIntegrationOptIn() {
        let hosted = ["XCTestConfigurationFilePath": "/tmp/x.xctestconfiguration"]
        XCTAssertFalse(SessionManager.suppressesHostedRestore(environment: [:], arguments: []), "the app itself restores")
        XCTAssertTrue(SessionManager.suppressesHostedRestore(environment: hosted, arguments: []))
        XCTAssertTrue(SessionManager.suppressesHostedRestore(
            environment: hosted.merging(["SASHIMI_RUN_LIVE_INT_TESTS": "0"]) { $1 }, arguments: []
        ))
        XCTAssertFalse(SessionManager.suppressesHostedRestore(
            environment: hosted.merging(["SASHIMI_RUN_LIVE_INT_TESTS": "1"]) { $1 }, arguments: []
        ), "live Siri integration tests keep the real session")
        XCTAssertFalse(SessionManager.suppressesHostedRestore(
            environment: hosted, arguments: ["Sashimi", "--sashimi-run-live-int-tests"]
        ))
    }
}
