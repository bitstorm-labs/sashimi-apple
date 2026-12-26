import SwiftData
import XCTest
@testable import SashimiMobile

/// Playback info for `original.stub`: a source this device can keep as it is,
/// or one it can't play.
private final class OriginalStub: URLProtocol {
    nonisolated(unsafe) private static var asked: [String] = []
    nonisolated(unsafe) private static var codec = "h264"
    private static let lock = NSLock()

    static func reset(videoCodec: String = "h264") { lock.withLock { asked = []; codec = videoCodec } }
    static var playbackInfoRequests: Int { lock.withLock { asked.filter { $0.hasSuffix("/PlaybackInfo") }.count } }

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "original.stub" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let codec = Self.lock.withLock { Self.asked.append(url.path); return Self.codec }
        let body = """
        {"MediaSources":[{"Id":"m1","Container":"mkv","Bitrate":9000000,"MediaStreams":[
          {"Type":"Video","Codec":"\(codec)","BitRate":8000000},{"Type":"Audio","Codec":"aac"}]}]}
        """
        if let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// #1069: tapping Download asked for playback info to offer Original, and the
/// queue asked for the same thing again before starting it.
@MainActor
final class OriginalDownloadCheckTests: XCTestCase {
    private let serverID = "original-check-server"
    private let itemID = "original-check-movie"
    private var sandbox = FileManager.default.temporaryDirectory
    private var previousContainer: ModelContainer?
    private var previousCellular: Any?
    private var previousPath = (true, false, false)
    private var manager: DownloadManager { .shared }
    private var key: String { DownloadRecordKey.make(itemId: itemID, serverID: serverID) }

    override func setUp() async throws {
        try await super.setUp()
        OriginalStub.reset()
        JellyfinClient.testURLProtocolClasses = [OriginalStub.self]
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OriginalStub.self]
        DownloadAssetFetcher.sessionForTesting = URLSession(configuration: configuration)
        sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("original-check-\(UUID().uuidString)", isDirectory: true)
        DownloadFileManager.rootOverrideForTests = sandbox
        previousContainer = manager.modelContainer
        manager.setModelContainer(try ModelContainer(
            for: DownloadedItem.self, DownloadedSubtitle.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        ))
        let url = try XCTUnwrap(URL(string: "http://original.stub"))
        let server = ServerConfig(id: serverID, name: "Stub", url: url, username: "me", userId: "u1")
        manager.signInForTesting = { _ in (server, "token") }
        // On cellular with "Download over Cellular" off, artwork and subtitles
        // wait, so every playback info request seen here is the Original check.
        let monitor = NetworkMonitor.shared
        previousPath = (monitor.isConnected, monitor.isExpensive, monitor.isConstrained)
        previousCellular = UserDefaults.standard.object(forKey: DownloadNetworkPolicy.allowCellularKey)
        UserDefaults.standard.set(false, forKey: DownloadNetworkPolicy.allowCellularKey)
        monitor.pathDidChange(satisfied: true, expensive: true, constrained: false)
        let cellular = DownloadNetworkStatus(isConnected: true, isExpensive: true, isConstrained: false)
        try await wait("the downloads see cellular") { self.manager.settledNetwork == cellular }
    }

    override func tearDown() async throws {
        await manager.deleteDownload(itemId: itemID, serverID: serverID, userInitiated: false)
        DownloadEstimateStore.forget(recordID: key)
        NetworkMonitor.shared.pathDidChange(satisfied: previousPath.0, expensive: previousPath.1, constrained: previousPath.2)
        UserDefaults.standard.set(previousCellular, forKey: DownloadNetworkPolicy.allowCellularKey)
        manager.signInForTesting = nil
        if let previousContainer { manager.setModelContainer(previousContainer) }
        DownloadFileManager.rootOverrideForTests = nil
        JellyfinClient.testURLProtocolClasses = []
        DownloadAssetFetcher.sessionForTesting = nil
        try? FileManager.default.removeItem(at: sandbox)
        try await super.tearDown()
    }

    func testTheButtonsAnswerIsNotAskedForAgain() async throws {
        let check = try await manager.checkOriginal(itemID: itemID, itemType: .movie, serverID: serverID)
        XCTAssertTrue(check.isAllowed)

        manager.enqueueDownload(item: try movie(), quality: .original, serverID: serverID, originalCheck: check)
        try await wait("it is handed to the background session") {
            DownloadEstimateStore.input(recordID: self.key)?.quality == DownloadQuality.original.rawValue
        }

        XCTAssertEqual(OriginalStub.playbackInfoRequests, 1)
        XCTAssertEqual(manager.downloadStatus(for: itemID, serverID: serverID)?.downloadQuality, .original)
        let estimate = DownloadEstimateStore.input(recordID: key)
        XCTAssertEqual(estimate?.sourceBitrate, 9_000_000, "the size estimate still knows the source")
        XCTAssertEqual(estimate?.sourceVideoBitrate, 8_000_000)
    }

    /// The bulk menu, and an Original found again after a relaunch.
    func testWithoutAnAnswerTheQueueAsksAndFallsBackToHigh() async throws {
        OriginalStub.reset(videoCodec: "av1")
        manager.enqueueDownload(item: try movie(), quality: .original, serverID: serverID)

        try await wait("the queue's own check downgrades it") {
            self.manager.downloadStatus(for: self.itemID, serverID: self.serverID)?.downloadQuality == .high
        }
        XCTAssertEqual(OriginalStub.playbackInfoRequests, 1)
    }

    /// A button reused for another title must not vouch for that one.
    func testAnAnswerForAnotherTitleDoesNotCount() async throws {
        let other = try await manager.checkOriginal(itemID: "another-movie", itemType: .movie, serverID: serverID)
        XCTAssertTrue(other.isAllowed)
        OriginalStub.reset(videoCodec: "av1")

        manager.enqueueDownload(item: try movie(), quality: .original, serverID: serverID, originalCheck: other)

        try await wait("the queue asks about this title") {
            self.manager.downloadStatus(for: self.itemID, serverID: self.serverID)?.downloadQuality == .high
        }
    }

    // MARK: - Helpers

    private func movie() throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"\#(itemID)","Name":"Movie","Type":"Movie"}"#.utf8))
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Timed out: \(what)")
    }
}
