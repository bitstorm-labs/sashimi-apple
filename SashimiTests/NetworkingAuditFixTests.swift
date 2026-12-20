import XCTest
@testable import Sashimi

/// #999, tests of API the fix adds: client lifecycle, the image credential
/// snapshot, Quick Connect availability and report purging.
@MainActor
final class NetworkingAuditFixTests: XCTestCase {
    private let defaultsKeys = ["servers", "activeServerId", "defaultServerId", "serverURL"]
    private var savedDefaults: [String: Any] = [:]
    private var keychainToClean: [String] = []

    override func setUp() {
        super.setUp()
        for key in defaultsKeys {
            if let value = UserDefaults.standard.object(forKey: key) { savedDefaults[key] = value }
        }
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
    }

    override func tearDown() {
        for key in defaultsKeys {
            if let value = savedDefaults[key] {
                UserDefaults.standard.set(value, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        savedDefaults = [:]
        for key in keychainToClean { _ = KeychainHelper.delete(forKey: key) }
        keychainToClean = []
        JellyfinClient.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
        super.tearDown()
    }

    private func uniqueHost() -> String { "audit-\(UUID().uuidString.lowercased()).local" }

    private func server(_ id: String, host: String) throws -> ServerConfig {
        ServerConfig(id: id, name: id, url: try XCTUnwrap(URL(string: "http://\(host)")), username: "tester", userId: "user-\(id)")
    }

    private func saveToken(_ token: String, for serverID: String) {
        XCTAssertTrue(KeychainHelper.save(token, forKey: "accessToken.\(serverID)"))
        keychainToClean.append("accessToken.\(serverID)")
    }

    /// Closing runs in a task; wait for it rather than for a fixed time.
    private func waitUntilClosed(_ client: JellyfinClient, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<200 {
            if await client.isClosed { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("client was never closed", file: file, line: line)
    }

    // MARK: - Client lifecycle

    func testAClosedClientRefusesRequestsWithoutTouchingTheNetwork() async throws {
        let host = uniqueHost()
        let client = JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://\(host)")), accessToken: "t", userId: "u")
        await client.close()

        do {
            _ = try await client.getItem(itemId: "i")
            XCTFail("a closed client must refuse")
        } catch JellyfinError.notConfigured {
        }
        XCTAssertTrue(JellyfinRouteStub.requests(host: host).isEmpty)
    }

    /// A player keeps its scoped client across a token change, so a quality,
    /// audio or subtitle switch can resolve a stream on a closed client. Its
    /// session may be invalidated, where creating a task raises an ObjC
    /// exception that would take the app (and this test run) down.
    func testAClosedClientResolvesNoHLSStreamAndSendsNothing() async throws {
        let host = uniqueHost()
        let client = JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://\(host)")), accessToken: "t", userId: "u")
        JellyfinRouteStub.routes["GET /videos/i/master.m3u8"] = (200, "#EXTM3U\n")
        await client.close()
        await waitUntilClosed(client)

        let resolution = await client.resolveHLSStreamURL(transcodingPath: "/videos/i/master.m3u8?MediaSourceId=m")

        XCTAssertNil(resolution, "no stream from a closed client")
        XCTAssertTrue(JellyfinRouteStub.requests(host: host).isEmpty)
    }

    func testAnOpenClientStillResolvesItsHLSStream() async throws {
        let host = uniqueHost()
        let client = JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://\(host)")), accessToken: "t", userId: "u")

        let resolution = await client.resolveHLSStreamURL(transcodingPath: "/videos/i/master.m3u8?MediaSourceId=m")

        XCTAssertEqual(resolution?.url.lastPathComponent, "master.m3u8", "falls back to the master URL")
        await client.close()
    }

    func testAClosedClientOpensNoRemoteControlSocket() async throws {
        let client = JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://\(uniqueHost())")), accessToken: "t", userId: "u")
        let maybeRequest = await client.remoteControlSocketRequest()
        let request = try XCTUnwrap(maybeRequest)
        await client.close()
        await waitUntilClosed(client)

        let socket = await client.makeRemoteControlSocket(request)

        XCTAssertNil(socket, "no task on an invalidated session")
    }

    func testAnOpenClientStillOpensItsRemoteControlSocket() async throws {
        let client = JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://\(uniqueHost())")), accessToken: "t", userId: "u")
        let maybeRequest = await client.remoteControlSocketRequest()
        let request = try XCTUnwrap(maybeRequest)

        let maybeSocket = await client.makeRemoteControlSocket(request)
        let socket = try XCTUnwrap(maybeSocket)

        socket.cancel()
        await client.close()
    }

    /// The client `ScopedJellyfinClients` hands out is shared by every
    /// caller of its server, so it must never be repointed.
    func testASharedScopedClientIsNeverRepointed() async throws {
        let url = try XCTUnwrap(URL(string: "http://\(uniqueHost())"))
        let id = "audit-\(UUID().uuidString)"
        let client = ScopedJellyfinClients.client(serverID: id, url: url, token: "t", userId: "u")
        defer { ScopedJellyfinClients.remove(serverID: id) }

        await client.configure(serverURL: try XCTUnwrap(URL(string: "http://elsewhere.local")), accessToken: "x", userId: "y")
        await client.clearCredentials()

        let current = await client.currentServerURL
        XCTAssertEqual(current, url)
    }

    func testANewTokenReplacesAndClosesTheServersClient() async throws {
        let url = try XCTUnwrap(URL(string: "http://\(uniqueHost())"))
        let id = "audit-\(UUID().uuidString)"
        let first = ScopedJellyfinClients.client(serverID: id, url: url, token: "a", userId: "u")
        XCTAssertTrue(first === ScopedJellyfinClients.client(serverID: id, url: url, token: "a", userId: "u"))

        let second = ScopedJellyfinClients.client(serverID: id, url: url, token: "b", userId: "u")

        XCTAssertFalse(first === second)
        await waitUntilClosed(first)
        let secondClosed = await second.isClosed
        XCTAssertFalse(secondClosed)
        ScopedJellyfinClients.remove(serverID: id)
        await waitUntilClosed(second)
    }

    /// Removing a server closes its client (after its sign-out request) and
    /// drops its queued playback reports.
    func testRemovingAServerClosesItsClientAndPurgesItsReports() async throws {
        let kept = try server("audit-kept-\(UUID().uuidString)", host: uniqueHost())
        let removed = try server("audit-gone-\(UUID().uuidString)", host: uniqueHost())
        saveToken("k", for: kept.id)
        saveToken("g", for: removed.id)
        let manager = SessionManager(restoreOnLaunch: false, initialServers: [kept, removed],
                                     initialActiveServerId: kept.id, initialDefaultServerId: kept.id)
        let client = try XCTUnwrap(manager.makeClient(for: removed.id))
        let store = PlaybackReportStore.shared
        store.enqueue(PendingPlaybackReport(serverID: removed.id, itemID: "i", playSessionID: "s", kind: .stopped, positionTicks: 1))
        store.enqueue(PendingPlaybackReport(serverID: kept.id, itemID: "i", playSessionID: "s", kind: .stopped, positionTicks: 1))
        defer { store.removeReports(forServer: kept.id) }

        await manager.removeServer(id: removed.id)
        await manager.lastSessionRevocation?.value

        XCTAssertFalse(JellyfinRouteStub.requests("POST", "/Sessions/Logout", host: removed.url.host ?? "").isEmpty,
                       "the sign-out still went out before the client closed")
        await waitUntilClosed(client)
        XCTAssertNil(ScopedJellyfinClients.cached(serverID: removed.id))
        XCTAssertFalse(store.reports.contains { $0.serverID == removed.id })
        XCTAssertTrue(store.reports.contains { $0.serverID == kept.id }, "another server's reports stay")
    }

    // MARK: - Image credentials

    /// The credential lookup used to decode the server list and ask the
    /// Keychain on every image request; now once, until something changes.
    func testImageCredentialsAreReadOnceUntilAServerOrTokenChanges() throws {
        let saved = try server("audit-snap-\(UUID().uuidString)", host: "snap.example")
        UserDefaults.standard.set(try JSONEncoder().encode([saved]), forKey: "servers")
        saveToken("one", for: saved.id)
        let url = try XCTUnwrap(URL(string: "http://snap.example/Items/a/Images/Primary"))

        XCTAssertEqual(SashimiImagePipeline.request(url: url).urlRequest?.jellyfinImageToken, "one")
        let builds = SashimiImagePipeline.snapshotBuilds
        for _ in 0..<50 { _ = SashimiImagePipeline.request(url: url) }
        // Any UserDefaults write drops the snapshot, and other tests' tasks
        // may write meanwhile; the point is not one rebuild per request.
        XCTAssertLessThan(SashimiImagePipeline.snapshotBuilds - builds, 5, "no rebuild per request")

        saveToken("two", for: saved.id)
        XCTAssertEqual(SashimiImagePipeline.request(url: url).urlRequest?.jellyfinImageToken, "two",
                       "a token change is seen at once")
    }

    // MARK: - Quick Connect: off vs. unreachable

    func testQuickConnectTellsOffFromUnreachable() async throws {
        let host = uniqueHost()
        let client = JellyfinClient()
        await client.configure(serverURL: try XCTUnwrap(URL(string: "http://\(host)")))
        defer { Task { await client.close() } }

        JellyfinRouteStub.routes["GET /QuickConnect/Enabled"] = (200, "true")
        let enabled = await client.quickConnectAvailability()
        XCTAssertEqual(enabled, .enabled)

        JellyfinRouteStub.routes["GET /QuickConnect/Enabled"] = (401, "")
        let disabled = await client.quickConnectAvailability()
        XCTAssertEqual(disabled, .disabled)

        JellyfinRouteStub.transportFailures = ["GET /QuickConnect/Enabled"]
        let unreachable = await client.quickConnectAvailability()
        guard case .unreachable(let message) = unreachable else {
            return XCTFail("a server that couldn't be asked is not 'off': \(unreachable)")
        }
        XCTAssertFalse(message.isEmpty)
    }

    func testTheLoginFormSaysWhyQuickConnectIsMissing() async throws {
        let model = QuickConnectViewModel(service: UnreachableQuickConnect())
        await model.refreshAvailability(for: URL(string: "https://jf.example"))
        XCTAssertFalse(model.isAvailable)
        XCTAssertEqual(model.unavailableReason, String(localized: "Couldn't check Quick Connect: \("certificate")"))

        await model.refreshAvailability(for: nil)
        XCTAssertNil(model.unavailableReason)
    }

    // MARK: - Settings sync never follows a repointed shared client

    /// Reconcile used `JellyfinClient.shared`, which a server-scoped route or
    /// an Add Server probe repoints; it now uses the active server's own
    /// scoped client, or skips when there is none.
    func testSettingsSyncReconcilesThroughTheActiveServersOwnClient() {
        let client = SettingsSyncService.activeServerClient()
        XCTAssertFalse(client === JellyfinClient.shared)
        if let active = SessionManager.shared.activeServerId,
           let scoped = SessionManager.shared.makeClient(for: active) {
            XCTAssertTrue(client === scoped)
        } else {
            XCTAssertNil(client)
        }
    }

    // MARK: - Seerr says when it was the certificate

    func testSeerrNamesARejectedCertificate() throws {
        let request = URLRequest(url: try XCTUnwrap(URL(string: "https://requests.example")))
        XCTAssertEqual(SeerrClient.networkMessage(for: URLError(.serverCertificateUntrusted), request: request),
                       TransportFailure.certificateRejected.message)
        XCTAssertEqual(SeerrClient.networkMessage(for: URLError(.timedOut), request: request),
                       String(localized: "Couldn't reach the request server."))
    }
}

/// #999: report queue writes and purging.
@MainActor
final class PlaybackReportPurgeTests: XCTestCase {
    private final class CountingDefaults: UserDefaults {
        var queueWrites = 0
        override func set(_ value: Any?, forKey defaultName: String) {
            if defaultName == "pendingPlaybackReports.v1" { queueWrites += 1 }
            super.set(value, forKey: defaultName)
        }
    }

    private var suiteName = ""

    override func setUp() {
        super.setUp()
        suiteName = "PlaybackReportPurgeTests.\(UUID().uuidString)"
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func report(_ server: String, _ kind: PlaybackReportKind = .stopped) -> PendingPlaybackReport {
        PendingPlaybackReport(serverID: server, itemID: "item", playSessionID: "s", kind: kind, positionTicks: 1)
    }

    func testRemoveReportsForAServerKeepsTheOthers() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let store = PlaybackReportStore(defaults: defaults)
        store.enqueue(report("a"))
        store.enqueue(report("b"))

        store.removeReports(forServer: "a")

        XCTAssertEqual(store.reports.map(\.serverID), ["b"])
        XCTAssertEqual(PlaybackReportStore(defaults: defaults).reports.map(\.serverID), ["b"], "and it is persisted")
    }

    /// A server that stays unreachable: each tick fails. The first failure is
    /// written at once; newer samples are coalesced, not written every tick.
    func testRepeatedFailuresAreWrittenOnce() async throws {
        let defaults = try XCTUnwrap(CountingDefaults(suiteName: suiteName))
        let store = PlaybackReportStore(defaults: defaults, coalescingDelay: .seconds(60))
        let delivery = PlaybackReportDelivery(store: store)
        let client = FailingReporter()

        for tick in 1...5 {
            await delivery.sendProgress(PendingPlaybackReport(serverID: "a", itemID: "item", playSessionID: "s",
                                                              kind: .progress, positionTicks: Int64(tick)), client: client)
        }

        XCTAssertEqual(defaults.queueWrites, 1)
        XCTAssertEqual(PlaybackReportStore(defaults: defaults).reports.count, 1, "the failed sample survives a relaunch")
    }
}

private struct UnreachableQuickConnect: QuickConnectService {
    func isEnabled(serverURL: URL) async -> Bool { false }
    func availability(serverURL: URL) async -> QuickConnectAvailability { .unreachable(message: "certificate") }
    func initiate(serverURL: URL) async throws -> QuickConnectResult { throw URLError(.cancelled) }
    func state(serverURL: URL, secret: String) async throws -> QuickConnectResult { throw URLError(.cancelled) }
    func signIn(serverURL: URL, secret: String) async throws {}
}

private actor FailingReporter: PlaybackReportingClient {
    func reportPlaybackStart(itemId: String, positionTicks: Int64, playSessionId: String?, playMethod: String) async throws {
        throw URLError(.timedOut)
    }
    func reportPlaybackProgress(itemId: String, positionTicks: Int64, isPaused: Bool, playSessionId: String?) async throws {
        throw URLError(.timedOut)
    }
    func reportPlaybackStopped(itemId: String, positionTicks: Int64, playSessionId: String?) async throws {
        throw URLError(.timedOut)
    }
    func markPlayed(itemId: String) async throws {
        throw URLError(.timedOut)
    }
}
