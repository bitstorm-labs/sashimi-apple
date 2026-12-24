import Foundation
import XCTest
@testable import SashimiMobile

/// Counts what a Spotlight refresh asks for (thread-safe: fetches run in a
/// task group).
private final class RefreshRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var fetched: [String] = []
    private var plans: [SashimiSpotlightRefreshPlan] = []
    private var connectionReads = 0

    func noteConnections() { lock.withLock { connectionReads += 1 } }
    func noteFetch(_ id: String) { lock.withLock { fetched.append(id) } }
    func noteApply(_ plan: SashimiSpotlightRefreshPlan) { lock.withLock { plans.append(plan) } }

    var fetches: [String] { lock.withLock { fetched } }
    var applied: [SashimiSpotlightRefreshPlan] { lock.withLock { plans } }
    var reads: Int { lock.withLock { connectionReads } }
}

/// #997: launch asks for a Spotlight refresh five times; each used to fetch
/// every server again.
@available(iOS 18.0, *)
@MainActor
final class SashimiSpotlightRefreshTests: XCTestCase {
    private func connection(_ id: String) -> SashimiMediaSpotlightIndexer.ServerConnection {
        .init(id: id, name: id, url: URL(fileURLWithPath: "/"), accessToken: "t", userID: "u", deviceID: "device")
    }

    private func indexer(
        _ recorder: RefreshRecorder,
        servers: [String] = ["a", "b"],
        fetchDelay: Duration = .zero
    ) -> SashimiMediaSpotlightIndexer {
        let connections = servers.map(connection)
        return SashimiMediaSpotlightIndexer(dependencies: .init(
            isIndexingAvailable: { true },
            connections: {
                recorder.noteConnections()
                return connections
            },
            fetchServer: { connection in
                recorder.noteFetch(connection.id)
                try? await Task.sleep(for: fetchDelay)
                return SashimiSpotlightServerFetch(entities: [], succeeded: true)
            },
            apply: { recorder.noteApply($0) },
            coalescingDelay: .milliseconds(50)
        ))
    }

    func testFiveLaunchRequestsFetchEachServerOnce() async {
        let recorder = RefreshRecorder()
        let indexer = indexer(recorder)

        for _ in 0..<5 { indexer.refresh() }
        await indexer.waitForRefresh()

        XCTAssertEqual(recorder.fetches.sorted(), ["a", "b"])
        XCTAssertEqual(recorder.reads, 1)
        XCTAssertEqual(recorder.applied, [.replace([])])
    }

    /// A sign-in or server change that lands while a refresh is fetching is
    /// not lost: exactly one more refresh follows.
    func testARequestDuringAFetchRunsOneMoreRefresh() async throws {
        let recorder = RefreshRecorder()
        let indexer = indexer(recorder, fetchDelay: .milliseconds(300))

        indexer.refresh()
        let deadline = Date().addingTimeInterval(5)
        while recorder.fetches.isEmpty, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        for _ in 0..<3 { indexer.refresh() }
        await indexer.waitForRefresh()

        XCTAssertEqual(recorder.fetches.sorted(), ["a", "a", "b", "b"])
        XCTAssertEqual(recorder.applied.count, 2)
    }

    func testClearCancelsAWaitingRefresh() async {
        let recorder = RefreshRecorder()
        let indexer = indexer(recorder)

        indexer.refresh()
        indexer.clear()
        await indexer.waitForRefresh()
        try? await Task.sleep(for: .milliseconds(150))

        XCTAssertEqual(recorder.fetches, [])
        XCTAssertEqual(recorder.applied, [.clear])
    }
}

/// #411: what Siri and Spotlight are given carries no credential.
final class SashimiIndexedMetadataTests: XCTestCase {
    func testThePosterURLCarriesNoToken() throws {
        let server = try XCTUnwrap(URL(string: "https://media.example/jellyfin"))
        let url = try XCTUnwrap(SashimiMediaEntity.posterURL(itemID: "m1", serverURL: server))
        let names = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.map { $0.name.lowercased() }
        XCTAssertEqual(names, ["maxwidth", "quality"])
        XCTAssertEqual(url.path, "/jellyfin/Items/m1/Images/Primary")
    }

    func testTheIndexedEntityHoldsNoAddressOrCredential() throws {
        let entity = SashimiMediaEntity(id: "s1:m1", title: "Dune", serverID: "s1", serverName: "Home",
                                        itemID: "m1", mediaType: "Movie", year: 2021)
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(entity), encoding: .utf8))
        for word in ["http", "token", "api_key", "url"] {
            XCTAssertFalse(json.lowercased().contains(word), json)
        }
    }

    func testParseDateReadsJellyfinsSevenDigitFractions() throws {
        let date = try XCTUnwrap(SashimiMediaPlaybackResolver.parseDate("2026-03-01T20:00:00.1234567Z"))
        XCTAssertEqual(date.timeIntervalSince1970, 1_772_395_200.1234567, accuracy: 0.001)
        XCTAssertNotNil(SashimiMediaPlaybackResolver.parseDate("2026-03-01T20:00:00Z"))
        XCTAssertNil(SashimiMediaPlaybackResolver.parseDate("next Tuesday"))
    }
}
