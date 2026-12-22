import os
import XCTest
@testable import SashimiMobile

/// Answers for `auto.stub` only and keeps what was asked.
private final class AutoQualityStub: URLProtocol {
    nonisolated(unsafe) static var requests: [URLRequest] = []
    private static let lock = NSLock()

    static func reset() { lock.withLock { requests = [] } }
    static func request(endingIn suffix: String) -> URLRequest? {
        lock.withLock { requests.last { $0.url?.path.hasSuffix(suffix) == true } }
    }

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "auto.stub" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        var kept = request
        kept.httpBody = request.httpBody ?? request.httpBodyStream.map(Self.read)
        Self.lock.withLock { Self.requests.append(kept) }
        // Plex reads the item first: a 4K remux, about 68 Mbps.
        let body = url.path.hasPrefix("/library/metadata/") ? #"""
        {"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"7","type":"movie","title":"Remux","Media":[
          {"id":1,"bitrate":68000,"width":3840,"height":2160,"videoCodec":"hevc","container":"mkv",
           "Part":[{"id":2,"key":"/library/parts/2/1/file.mkv","container":"mkv","Stream":[
             {"id":3,"streamType":1,"codec":"hevc","width":3840,"height":2160,"index":0}]}]}]}]}}
        """# : #"{"MediaSources":[],"MediaContainer":{"size":0}}"#
        if let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { return data }
            data.append(buffer, count: count)
        }
    }
}

/// An iPhone that measured its server at home must not ask for that speed on
/// cellular: Auto once requested a full 4K remux there. Checked on the request
/// each server receives.
@MainActor
final class AutoQualityCellularTests: XCTestCase {
    private var suite = ""
    private var store = BandwidthMeasurementStore()
    private let monitor = NetworkConnectionMonitor.shared

    private func server() throws -> URL { try XCTUnwrap(URL(string: "https://auto.stub")) }

    override func setUpWithError() throws {
        try super.setUpWithError()
        AutoQualityStub.reset()
        JellyfinClient.testURLProtocolClasses = [AutoQualityStub.self]
        PlexHTTP.testURLProtocolClasses = [AutoQualityStub.self]
        suite = "auto-cellular-\(UUID().uuidString)"
        store = BandwidthMeasurementStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        // 300 Mbps measured on Wi-Fi: Auto asks for the 100 Mbps maximum.
        store.record(bitsPerSecond: 300_000_000, for: try server())
    }

    override func tearDown() {
        monitor.setMeteredForTesting(nil)
        JellyfinClient.testURLProtocolClasses = []
        PlexHTTP.testURLProtocolClasses = []
        UserDefaults().removePersistentDomain(forName: suite)
        super.tearDown()
    }

    /// `MaxStreamingBitrate` of an Auto request to Jellyfin.
    private func jellyfinAutoBitrate() async throws -> Int {
        let client = JellyfinClient(serverURL: try server(), accessToken: "t", userId: "u1", bandwidthStore: store)
        _ = try? await client.getPlaybackInfo(itemId: "7", engine: .avFoundation)
        let body = try XCTUnwrap(AutoQualityStub.request(endingIn: "/PlaybackInfo")?.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        return try XCTUnwrap(json["MaxStreamingBitrate"] as? Int)
    }

    /// `maxVideoBitrate` (kbps) and `directPlay` of an Auto request to Plex.
    private func plexAutoDecision() async throws -> [String: String] {
        let client = PlexClient(
            serverID: "s", baseURL: try server(), token: "t", accountUUID: "a", machineIdentifier: "m",
            defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), bandwidthStore: store
        )
        _ = try? await client.getPlaybackInfo(itemId: "7", itemType: .movie, engine: .avFoundation)
        let url = try XCTUnwrap(AutoQualityStub.request(endingIn: "/decision")?.url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    }

    func testJellyfinAutoOnCellularIgnoresTheWiFiMeasurement() async throws {
        monitor.setMeteredForTesting(true)
        let bitrate = try await jellyfinAutoBitrate()
        XCTAssertEqual(bitrate, 4_000_000)
    }

    func testPlexAutoOnCellularIgnoresTheWiFiMeasurement() async throws {
        monitor.setMeteredForTesting(true)
        let query = try await plexAutoDecision()
        XCTAssertEqual(query["maxVideoBitrate"], "4000")
        XCTAssertEqual(query["directPlay"], "0")
    }

    /// Back on Wi-Fi the measurement counts again.
    func testWiFiStillUsesTheMeasurement() async throws {
        monitor.setMeteredForTesting(false)
        let bitrate = try await jellyfinAutoBitrate()
        XCTAssertEqual(bitrate, 100_000_000)
        let query = try await plexAutoDecision()
        XCTAssertEqual(query["maxVideoBitrate"], "100000")
    }

    // MARK: Moving between networks

    private final class Attempts: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func add() { lock.withLock { count += 1 } }
    }

    private func bandwidth() throws -> ServerBandwidth {
        ServerBandwidth(store: store, serverURL: try server(), isLocalServer: false)
    }

    /// Runs one probe round to its end; `reading` is each attempt's answer.
    private func probe(_ reading: @escaping @Sendable (NetworkConnectionMonitor) -> Int?) async throws -> Int {
        let attempts = Attempts()
        let bandwidth = try bandwidth()
        bandwidth.startMeasuring(logger: Logger(subsystem: "tests", category: "probe")) { _ in
            attempts.add()
            return SustainedBandwidthProbe.Outcome(bitsPerSecond: reading(.shared), bytesReceived: 1_000)
        }
        await store.probe(for: try server())?.value
        return attempts.value
    }

    func testAProbeThatCrossesOntoCellularIsNotStored() async throws {
        monitor.setMeteredForTesting(false)
        store.clearMeasurement(for: try server())
        let attempts = try await probe { monitor in
            monitor.setMeteredForTesting(true)
            return 200_000_000
        }
        XCTAssertEqual(attempts, 1)
        XCTAssertNil(store.measurement(for: try server()))
        // Back on Wi-Fi before the sample ended is no better.
        monitor.setMeteredForTesting(false)
        _ = try await probe { monitor in
            monitor.setMeteredForTesting(true)
            monitor.setMeteredForTesting(false)
            return 200_000_000
        }
        XCTAssertNil(store.measurement(for: try server()))
        XCTAssertTrue(try bandwidth().hasNeverProbed, "nothing was measured: Wi-Fi gets a round of its own")
    }

    /// A failed attempt is retried after a wait; on cellular by then, it isn't.
    func testNoRetryIsDownloadedOverCellular() async throws {
        monitor.setMeteredForTesting(false)
        let attempts = try await probe { _ in
            Task.detached {
                try? await Task.sleep(for: .milliseconds(300))
                NetworkConnectionMonitor.shared.setMeteredForTesting(true)
            }
            return nil
        }
        XCTAssertEqual(attempts, 1)
    }

    /// A round skipped on cellular threw the Wi-Fi measurement away.
    func testTheWiFiMeasurementSurvivesCellular() async throws {
        monitor.setMeteredForTesting(true)
        let attempts = try await probe { _ in 1 }
        XCTAssertEqual(attempts, 0)
        XCTAssertNil(try bandwidth().measuredBitrate)
        monitor.setMeteredForTesting(false)
        XCTAssertEqual(try bandwidth().measuredBitrate, 300_000_000)
    }

    func testAStreamThatWasOnCellularIsNotRememberedAsTheWiFiLink() async throws {
        let client = JellyfinClient(serverURL: try server(), accessToken: "t", userId: "u1", bandwidthStore: store)
        let player = PlayerViewModel(client: client)
        monitor.setMeteredForTesting(false)
        player.streamStartedAt = Date()
        monitor.setMeteredForTesting(true)
        monitor.setMeteredForTesting(false)
        await player.noteSustainedReading(bitsPerSecond: 5_000_000, bytesTransferred: 50_000_000)
        let mixed = await client.bandwidthStatus.sustainedBitrate
        XCTAssertNil(mixed)

        try await Task.sleep(for: .milliseconds(10))
        player.streamStartedAt = Date()
        await player.noteSustainedReading(bitsPerSecond: 90_000_000, bytesTransferred: 50_000_000)
        let onWiFi = await client.bandwidthStatus.sustainedBitrate
        XCTAssertEqual(onWiFi, 90_000_000)
        monitor.setMeteredForTesting(true)
        let onCellular = await client.bandwidthStatus.sustainedBitrate
        XCTAssertNil(onCellular)
    }

    /// 5G with "Allow More Data" reports itself as not expensive.
    func testAnyCellularPathIsMetered() {
        XCTAssertTrue(NetworkConnectionMonitor.isMetered(isExpensive: false, isConstrained: false, usesCellular: true))
        XCTAssertTrue(NetworkConnectionMonitor.isMetered(isExpensive: true, isConstrained: false, usesCellular: false))
        XCTAssertTrue(NetworkConnectionMonitor.isMetered(isExpensive: false, isConstrained: true, usesCellular: false))
        XCTAssertFalse(NetworkConnectionMonitor.isMetered(isExpensive: false, isConstrained: false, usesCellular: false))
    }

    /// Rates saved before this build may be cellular's: dropped once.
    func testWirelessRatesFromEarlierBuildsAreDroppedOnce() throws {
        let name = "auto-cellular-old-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let key = BandwidthMeasurementStore.key(for: try server())
        defaults.set([key + "|wireless": [5_000_000], key + "|wired": [400_000_000]], forKey: BandwidthMeasurementStore.sustainedDefaultsKey)

        let upgraded = BandwidthMeasurementStore(defaults: defaults)
        XCTAssertNil(upgraded.sustainedBitrate(for: try server(), isWired: false))
        XCTAssertEqual(upgraded.sustainedBitrate(for: try server(), isWired: true), 400_000_000)

        upgraded.recordSustained(bitsPerSecond: 90_000_000, bytesTransferred: 50_000_000, for: try server(), isWired: false)
        let relaunched = BandwidthMeasurementStore(defaults: defaults)
        XCTAssertEqual(relaunched.sustainedBitrate(for: try server(), isWired: false), 90_000_000)
    }

    /// Rates are remembered per server as wired or wireless: a slow stretch on
    /// cellular used to hold Wi-Fi quality down for the next five readings.
    func testCellularPlaybackIsNotRememberedAsTheWiFiLink() async throws {
        let client = JellyfinClient(serverURL: try server(), accessToken: "t", userId: "u1", bandwidthStore: store)
        monitor.setMeteredForTesting(true)
        await client.recordSustainedThroughput(bitsPerSecond: 5_000_000, bytesTransferred: 50_000_000)
        monitor.setMeteredForTesting(false)
        let onWiFi = await client.bandwidthStatus.sustainedBitrate
        XCTAssertNil(onWiFi)
    }
}
