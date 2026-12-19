import XCTest
@testable import Sashimi

extension URLRequest {
    /// The Jellyfin token an artwork request carries, whichever header it
    /// travels in (the legacy `X-Emby-Token`, or `Token="…"` inside the
    /// client's `Authorization: MediaBrowser …`).
    var jellyfinImageToken: String? {
        if let legacy = value(forHTTPHeaderField: "X-Emby-Token") { return legacy }
        guard let header = value(forHTTPHeaderField: "Authorization"), header.hasPrefix("MediaBrowser "),
              let start = header.range(of: "Token=\"") else { return nil }
        let rest = header[start.upperBound...]
        return rest.firstIndex(of: "\"").map { String(rest[..<$0]) }
    }
}

/// #999: the shared networking layer.
@MainActor
final class NetworkingAuditTests: XCTestCase {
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

    private func server(_ id: String, host: String? = nil) throws -> ServerConfig {
        ServerConfig(id: id, name: id, url: try XCTUnwrap(URL(string: "https://\(host ?? "\(id).example")")),
                     username: "tester", userId: "user-\(id)")
    }

    private func saveToken(_ token: String, for serverID: String) {
        XCTAssertTrue(KeychainHelper.save(token, forKey: "accessToken.\(serverID)"))
        keychainToClean.append("accessToken.\(serverID)")
    }

    // MARK: - One scoped client per server

    /// Every per-server client used to be new (four URLSessions each, never
    /// invalidated): one per search, per App Intent, per queued report.
    func testMakeClientReturnsTheSameClientForAServer() throws {
        let saved = try server("audit-one")
        saveToken("tok", for: saved.id)
        let manager = SessionManager(restoreOnLaunch: false, initialServers: [saved],
                                     initialActiveServerId: saved.id, initialDefaultServerId: saved.id)

        let first = try XCTUnwrap(manager.makeClient(for: saved.id))
        let second = try XCTUnwrap(manager.makeClient(for: saved.id))

        XCTAssertTrue(first === second, "one client per saved server, not one per call")
    }

    /// A scoped client resolves its artwork against its own server, not the
    /// global `serverURL` key (the active server).
    func testAScopedClientBuildsImageURLsForItsOwnServer() throws {
        UserDefaults.standard.set("https://active.example", forKey: "serverURL")
        let client = JellyfinClient(serverURL: try XCTUnwrap(URL(string: "https://scoped.example")),
                                    accessToken: "t", userId: "u")

        XCTAssertEqual(client.syncImageURL(itemId: "i", maxWidth: 100)?.host, "scoped.example")
        XCTAssertEqual(client.personImageURL(personId: "p", maxWidth: 100)?.host, "scoped.example")
        XCTAssertEqual(client.userImageURL(userId: "u")?.host, "scoped.example")
        // The shared client still follows the active server.
        XCTAssertEqual(JellyfinClient.shared.syncImageURL(itemId: "i", maxWidth: 100)?.host, "active.example")
    }

    // MARK: - Transport errors say what failed

    func testTransportFailuresReadAsWhatHappened() {
        func message(_ code: URLError.Code) -> String? {
            JellyfinError.networkError(URLError(code)).errorDescription
        }
        let offline = "No internet connection. Check your network."
        XCTAssertEqual(message(.serverCertificateUntrusted),
                       "The server's security certificate was rejected. Check the server's HTTPS certificate.")
        XCTAssertEqual(message(.secureConnectionFailed), message(.serverCertificateUntrusted))
        XCTAssertEqual(message(.cannotFindHost), "Can't find the server. Check the server address.")
        XCTAssertEqual(message(.dnsLookupFailed), message(.cannotFindHost))
        XCTAssertEqual(message(.appTransportSecurityRequiresSecureConnection),
                       "This server needs a secure (https://) address.")
        XCTAssertEqual(message(.timedOut), "The server took too long to answer. Try again.")
        XCTAssertEqual(message(.cannotConnectToHost), "Couldn't reach the server. Check that it's running and try again.")
        XCTAssertEqual(message(.notConnectedToInternet), offline, "only a missing connection says so")
    }

    // MARK: - A retried DELETE that finds nothing left

    /// The first DELETE was applied but its answer was lost; the retry
    /// finds nothing to delete. That is success, not "Content not found".
    func testARetriedDeleteThatFindsNothingSucceeds() async throws {
        let host = "delete-\(UUID().uuidString.lowercased()).local"
        let route = "DELETE /Users/u/FavoriteItems/item"
        JellyfinRouteStub.sequences[route] = [(JellyfinRouteStub.transportFailure, ""), (404, "")]
        let client = JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://\(host)")), accessToken: "t", userId: "u")

        try await client.removeFavorite(itemId: "item")

        XCTAssertEqual(JellyfinRouteStub.requests("DELETE", "/Users/u/FavoriteItems/item", host: host).count, 2)
    }

    /// A DELETE whose very first answer is 404 is still an error.
    func testAFirstDelete404IsStillAnError() async throws {
        let host = "delete-\(UUID().uuidString.lowercased()).local"
        let client = JellyfinClient(serverURL: try XCTUnwrap(URL(string: "http://\(host)")), accessToken: "t", userId: "u")
        do {
            try await client.removeFavorite(itemId: "missing")
            XCTFail("a 404 on the first attempt is an error")
        } catch JellyfinError.httpError(statusCode: 404) {
        }
    }

    // MARK: - Image credentials

    /// Jellyfin 12 rejects `X-Emby-Token` on authorized routes: artwork goes
    /// with the client's own `Authorization: MediaBrowser …` header.
    func testArtworkUsesTheClientsAuthorizationHeader() throws {
        let saved = try server("audit-art", host: "art.example:8920")
        UserDefaults.standard.set(try JSONEncoder().encode([saved]), forKey: "servers")
        saveToken("art-tok", for: saved.id)
        let url = try XCTUnwrap(URL(string: "https://art.example:8920/Items/a/Images/Primary"))

        for request in [SashimiImagePipeline.request(url: url), SashimiImagePipeline.request(url: url, serverID: saved.id)] {
            let urlRequest = try XCTUnwrap(request.urlRequest)
            XCTAssertNil(urlRequest.value(forHTTPHeaderField: "X-Emby-Token"))
            let header = try XCTUnwrap(urlRequest.value(forHTTPHeaderField: "Authorization"))
            XCTAssertTrue(header.hasPrefix("MediaBrowser "), header)
            XCTAssertEqual(urlRequest.jellyfinImageToken, "art-tok")
        }
    }

    // MARK: - Sessions outside JellyfinClient share the trust policy

    func testSeerrPlexAndThemeSessionsCarryTheTrustPolicy() {
        XCTAssertTrue(SeerrClient.makeSession().delegate is CredentialRedirectGuard)
        XCTAssertTrue(PlexHTTP.session.delegate is CredentialRedirectGuard)
        XCTAssertTrue(ThemeSongDownload.session.delegate is CredentialRedirectGuard)
    }

    /// Every `SeerrClient` used to make (and never invalidate) a session.
    func testSeerrClientsShareOneSession() {
        XCTAssertTrue(SeerrClient.makeSession() === SeerrClient.makeSession())
    }

    // MARK: - Home-network names are local

    func testHomeNetworkSuffixesAreLocal() {
        for host in ["media.lan", "nas.home.arpa", "jellyfin.internal", "box.local"] {
            XCTAssertTrue(PlaybackSelection.isLocalServer(URL(string: "http://\(host):8096")), host)
        }
        for host in ["lan.example.com", "internal.example.com", "100.64.0.7", "100.100.1.2"] {
            XCTAssertFalse(PlaybackSelection.isLocalServer(URL(string: "http://\(host):8096")), host)
        }
    }

    // MARK: - Settings sync never follows a repointed shared client

    /// With no active server, reconcile must not reach whatever server the
    /// shared client points at (a scoped route, an Add Server probe).
    func testSettingsSyncDoesNotUseTheRepointableSharedClient() async throws {
        let suite = "NetworkingAuditTests.sync.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: SettingsSyncService.enabledKey)
        let host = "probe-\(UUID().uuidString.lowercased()).local"
        await JellyfinClient.shared.configure(serverURL: try XCTUnwrap(URL(string: "http://\(host)")),
                                              accessToken: "t", userId: "u")
        defer { Task { await JellyfinClient.shared.clearCredentials() } }

        let service = SettingsSyncService(defaults: defaults, capabilities: { .jellyfin })
        await service.reconcile()

        XCTAssertTrue(JellyfinRouteStub.requests(host: host).isEmpty,
                      "sync read another server's DisplayPreferences through the shared client")
    }
}

/// #999: report persistence and the Continue Watching hide.
@MainActor
final class PlaybackReportPersistenceTests: XCTestCase {
    /// Counts writes of the report queue.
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
        suiteName = "PlaybackReportPersistenceTests.\(UUID().uuidString)"
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func progress(_ ticks: Int64, item: String = "item") -> PendingPlaybackReport {
        PendingPlaybackReport(serverID: "server", itemID: item, playSessionID: "session", kind: .progress, positionTicks: ticks)
    }

    /// Every five-second tick wrote the whole queue twice on the main actor.
    func testDeliveredProgressTicksWriteNothing() async throws {
        let defaults = try XCTUnwrap(CountingDefaults(suiteName: suiteName))
        let store = PlaybackReportStore(defaults: defaults)
        let delivery = PlaybackReportDelivery(store: store)
        let client = ReportingStub()

        for tick in 1...10 { await delivery.sendProgress(progress(Int64(tick)), client: client) }

        XCTAssertEqual(defaults.queueWrites, 0)
        XCTAssertTrue(store.reports.isEmpty)
    }

    /// A report whose send failed must survive a relaunch.
    func testAFailedProgressReportSurvivesARelaunch() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let delivery = PlaybackReportDelivery(store: PlaybackReportStore(defaults: defaults))

        await delivery.sendProgress(progress(500), client: ReportingStub(fails: true))

        XCTAssertEqual(PlaybackReportStore(defaults: defaults).reports.map(\.positionTicks), [500])
    }

    /// A stop is written before its network attempt: a kill mid-send keeps it.
    func testAStopIsWrittenBeforeItsAttempt() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let store = PlaybackReportStore(defaults: defaults)
        store.enqueue(PendingPlaybackReport(serverID: "server", itemID: "item", playSessionID: "s",
                                            kind: .stopped, positionTicks: 9))

        XCTAssertEqual(PlaybackReportStore(defaults: defaults).reports.map(\.kind), [.stopped])
    }
}

/// Answers every report, or fails every one.
private actor ReportingStub: PlaybackReportingClient {
    private let fails: Bool
    init(fails: Bool = false) { self.fails = fails }

    private func answer() throws {
        if fails { throw URLError(.timedOut) }
    }

    func reportPlaybackStart(itemId: String, positionTicks: Int64, playSessionId: String?, playMethod: String) async throws {
        try answer()
    }
    func reportPlaybackProgress(itemId: String, positionTicks: Int64, isPaused: Bool, playSessionId: String?) async throws {
        try answer()
    }
    func reportPlaybackStopped(itemId: String, positionTicks: Int64, playSessionId: String?) async throws {
        try answer()
    }
    func markPlayed(itemId: String) async throws {
        try answer()
    }
}
