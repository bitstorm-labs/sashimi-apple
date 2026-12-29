import os
import XCTest
@testable import Sashimi

/// #1090: once every attempt of a probe round had failed, no play started
/// another, so a router reboot at launch held Auto on its default all session.
@MainActor
final class BandwidthRetryAfterFailureTests: XCTestCase {
    private let suite = "bandwidth-retry-\(UUID().uuidString)"
    private lazy var store = BandwidthMeasurementStore(defaults: UserDefaults(suiteName: suite) ?? .standard)
    private let monitor = NetworkConnectionMonitor.shared
    private var longAgo: Date { Date(timeIntervalSinceNow: -ServerBandwidth.failedRoundRetryInterval - 1) }

    private func server() throws -> URL { try XCTUnwrap(URL(string: "https://probe-retry.example")) }
    private func bandwidth() throws -> ServerBandwidth {
        ServerBandwidth(store: store, serverURL: try server(), isLocalServer: false)
    }

    override func setUp() {
        super.setUp()
        JellyfinRouteStub.reset()
        JellyfinClient.testURLProtocolClasses = [JellyfinRouteStub.self]
        PlexHTTP.testURLProtocolClasses = [JellyfinRouteStub.self]
        monitor.setMeteredForTesting(false)
    }

    override func tearDown() {
        store.cancelAllProbes()
        monitor.setMeteredForTesting(nil)
        JellyfinClient.testURLProtocolClasses = []
        PlexHTTP.testURLProtocolClasses = []
        JellyfinRouteStub.reset()
        UserDefaults().removePersistentDomain(forName: suite)
        super.tearDown()
    }

    /// A round whose one attempt uses the whole data budget and reads nothing.
    private func runFailingRound() async throws {
        try bandwidth().startMeasuring(logger: Logger(subsystem: "tests", category: "probe")) { _ in
            SustainedBandwidthProbe.Outcome(bitsPerSecond: nil, bytesReceived: ServerBandwidth.probeByteBudget)
        }
        await store.probe(for: try server())?.value
    }

    func testAFailedRoundMayRunAgainSomeMinutesLater() async throws {
        try await runFailingRound()
        XCTAssertNotNil(store.roundFailedAt(for: try server()), "the failure is remembered")
        XCTAssertFalse(try bandwidth().isRoundDue, "not on the very next play")

        store.noteRoundFailed(for: try server(), at: longAgo)
        XCTAssertTrue(try bandwidth().isRoundDue)

        try await runFailingRound()
        XCTAssertFalse(try bandwidth().isRoundDue, "the second failure starts the wait again")
    }

    func testNoNewRoundOnAMeteredNetworkOrWithAMeasurement() throws {
        store.replaceProbe(for: try server(), with: Task {})
        store.noteRoundFailed(for: try server(), at: longAgo)
        monitor.setMeteredForTesting(true)
        XCTAssertFalse(try bandwidth().isRoundDue)
        monitor.setMeteredForTesting(false)
        XCTAssertTrue(try bandwidth().isRoundDue)
        store.record(bitsPerSecond: 50_000_000, for: try server())
        XCTAssertFalse(try bandwidth().isRoundDue)
    }

    /// A cancelled round (a server switch, a network change) didn't fail.
    func testACancelledRoundIsNotAFailedOne() async throws {
        try bandwidth().startMeasuring(logger: Logger(subsystem: "tests", category: "probe")) { _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return SustainedBandwidthProbe.Outcome(bitsPerSecond: nil, bytesReceived: ServerBandwidth.probeByteBudget)
        }
        await store.probe(for: try server())?.value
        XCTAssertNil(store.roundFailedAt(for: try server()))
    }

    func testBothServerKindsStartTheNewRound() async throws {
        let jellyfin = JellyfinClient(serverURL: try server(), accessToken: "t", userId: "u", bandwidthStore: store)
        let plex = PlexClient(
            serverID: "s", baseURL: try server(), token: "t", accountUUID: "a", machineIdentifier: "m",
            defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), bandwidthStore: store
        )
        let clients: [any PlayerServerClient] = [jellyfin, plex]
        var wrong: [String] = []
        for client in clients {
            let failed = Task<Void, Never> {}
            store.replaceProbe(for: try server(), with: failed)
            store.noteRoundFailed(for: try server(), at: Date())
            await client.startBandwidthMeasurementIfDue()
            if try store.probe(for: server()) != failed { wrong.append("\(type(of: client)): a new round just after one failed") }

            store.noteRoundFailed(for: try server(), at: longAgo)
            await client.startBandwidthMeasurementIfDue()
            if try store.probe(for: server()) == failed { wrong.append("\(type(of: client)): no new round later") }
        }
        XCTAssertEqual(wrong, [])
    }

    /// A probe downloads up to 25 MB: not over a stream that just stalled.
    @MainActor
    func testAStreamThatStalledStartsNoRound() async throws {
        for stalled in [false, true] {
            let client = FakeMediaServerClient(kind: .jellyfin)
            let vm = PlayerViewModel(client: client)
            vm.qualityStepDowns = stalled ? 1 : 0
            vm.watchForMeasuredBandwidth(generation: .init(itemID: "x", attempt: 0))
            await vm.bandwidthUpgradeTask?.value
            let started = await client.calls.contains("startBandwidthMeasurementIfDue")
            XCTAssertEqual(started, !stalled)
        }
    }
}
