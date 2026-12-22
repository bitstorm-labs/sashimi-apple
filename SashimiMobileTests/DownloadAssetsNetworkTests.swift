import SwiftData
import XCTest
@testable import SashimiMobile

/// Answers for `assets.stub`: artwork, a text subtitle and playback info.
private final class AssetStub: URLProtocol {
    nonisolated(unsafe) private static var asked: [String] = []
    nonisolated(unsafe) private static var statuses: [String: Int] = [:]
    private static let lock = NSLock()

    static func reset() { lock.withLock { asked = []; statuses = [:] } }
    /// Paths ending in `suffix` answer `status` from now on.
    static func answer(_ suffix: String, with status: Int?) { lock.withLock { statuses[suffix] = status } }
    static var requests: [String] { lock.withLock { asked } }

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "assets.stub" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let status = Self.lock.withLock {
            Self.asked.append(url.path)
            return Self.statuses.first { url.path.hasSuffix($0.key) }?.value ?? 200
        }
        let body = url.path.hasSuffix("/PlaybackInfo") ? #"""
        {"MediaSources":[{"Id":"m1","MediaStreams":[
          {"Type":"Subtitle","Index":2,"Codec":"subrip","Language":"eng","DisplayTitle":"English"}]}]}
        """# : "DATA"
        if let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// With "Download over Cellular" off, a download's artwork and subtitles wait
/// for Wi-Fi like its video (they used to be fetched at once, on any network).
@MainActor
final class DownloadAssetsNetworkTests: XCTestCase {
    private let serverID = "assets-server"
    private var sandbox = FileManager.default.temporaryDirectory
    private var previousContainer: ModelContainer?
    private var previousCellular: Any?
    private var previousPath = (true, false, false)
    private var container: ModelContainer?
    private var manager: DownloadManager { .shared }

    override func setUp() async throws {
        try await super.setUp()
        AssetStub.reset()
        JellyfinClient.testURLProtocolClasses = [AssetStub.self]
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AssetStub.self]
        DownloadAssetFetcher.sessionForTesting = URLSession(configuration: configuration)
        sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("assets-network-\(UUID().uuidString)", isDirectory: true)
        DownloadFileManager.rootOverrideForTests = sandbox
        previousContainer = manager.modelContainer
        let container = try ModelContainer(
            for: DownloadedItem.self, DownloadedSubtitle.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        self.container = container
        manager.setModelContainer(container)
        let url = try XCTUnwrap(URL(string: "http://assets.stub"))
        let server = ServerConfig(id: serverID, name: "Stub", url: url, username: "me", userId: "u1")
        manager.signInForTesting = { _ in (server, "token") }
        let monitor = NetworkMonitor.shared
        previousPath = (monitor.isConnected, monitor.isExpensive, monitor.isConstrained)
        previousCellular = UserDefaults.standard.object(forKey: DownloadNetworkPolicy.allowCellularKey)
        UserDefaults.standard.set(false, forKey: DownloadNetworkPolicy.allowCellularKey)
    }

    override func tearDown() async throws {
        await manager.deleteDownload(itemId: "ep", serverID: serverID, userInitiated: false)
        NetworkMonitor.shared.pathDidChange(satisfied: previousPath.0, expensive: previousPath.1, constrained: previousPath.2)
        UserDefaults.standard.set(previousCellular, forKey: DownloadNetworkPolicy.allowCellularKey)
        manager.signInForTesting = nil
        if let previousContainer { manager.setModelContainer(previousContainer) }
        DownloadFileManager.rootOverrideForTests = nil
        DownloadAssetFetcher.sessionForTesting = nil
        JellyfinClient.testURLProtocolClasses = []
        try? FileManager.default.removeItem(at: sandbox)
        try await super.tearDown()
    }

    func testStartingADownloadOnCellularFetchesNoArtworkOrSubtitles() async throws {
        onCellular()
        try insert(.failed)

        await manager.retryDownload(itemId: "ep", serverID: serverID)
        try await Task.sleep(for: .seconds(1))

        XCTAssertEqual(AssetStub.requests, [], "everything waits for Wi-Fi, not only the video")
    }

    // MARK: - Helpers

    private func onCellular() {
        NetworkMonitor.shared.pathDidChange(satisfied: true, expensive: true, constrained: false)
    }

    @discardableResult
    private func insert(_ status: DownloadStatus) throws -> DownloadedItem {
        let context = try XCTUnwrap(container).mainContext
        let item = DownloadedItem(itemId: "ep", name: "Pilot", itemType: .episode, quality: .high, serverID: serverID, seriesId: "show")
        item.status = status
        context.insert(item)
        try context.save()
        return item
    }
}
