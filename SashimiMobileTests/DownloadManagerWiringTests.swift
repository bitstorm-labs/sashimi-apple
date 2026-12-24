import SwiftData
import XCTest
@testable import SashimiMobile

/// #1070: the download manager's own handling of a task that ended with an
/// error and of a finished watch, against a real store and real files.
@MainActor
final class DownloadManagerWiringTests: XCTestCase {
    private let itemID = "wiring-item"
    private let serverID = "wiring-server"
    /// How the task map is stored, so tasks survive a relaunch.
    private let taskMapKeys = ["downloadTaskMap", "downloadTaskServerMap"]
    private var sandbox = FileManager.default.temporaryDirectory
    private var previousContainer: ModelContainer?
    private var previousDefaults: [String: Any?] = [:]
    private var container: ModelContainer?
    private let urlSession = URLSession(configuration: .ephemeral)
    private var manager: DownloadManager { .shared }

    override func setUp() async throws {
        try await super.setUp()
        sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("download-wiring-\(UUID().uuidString)", isDirectory: true)
        DownloadFileManager.rootOverrideForTests = sandbox
        for key in [DownloadWatchPolicy.deleteAfterWatchingKey, DownloadNetworkPolicy.allowCellularKey] {
            previousDefaults[key] = UserDefaults.standard.object(forKey: key)
        }
        // The runner's network may count as expensive: not what is tested here.
        UserDefaults.standard.set(true, forKey: DownloadNetworkPolicy.allowCellularKey)
        previousContainer = manager.modelContainer
        let container = try ModelContainer(
            for: DownloadedItem.self, DownloadedSubtitle.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        self.container = container
        manager.setModelContainer(container)
        // Signed in, at an address where nothing answers.
        let server = ServerConfig(id: serverID, name: "Stub", url: try XCTUnwrap(URL(string: "http://127.0.0.1:1")), username: "me", userId: "u")
        manager.signInForTesting = { _ in (server, "token") }
    }

    override func tearDown() async throws {
        await manager.deleteDownload(itemId: itemID, serverID: serverID, userInitiated: false)
        manager.signInForTesting = nil
        PlaybackReportStore.shared.removeReports(forServer: serverID)
        for (key, value) in previousDefaults { UserDefaults.standard.set(value, forKey: key) }
        if let previousContainer { manager.setModelContainer(previousContainer) }
        DownloadFileManager.rootOverrideForTests = nil
        try? FileManager.default.removeItem(at: sandbox)
        urlSession.invalidateAndCancel()
        try await super.tearDown()
    }

    // MARK: - A task that ended with an error

    /// The network dropped: not the download's fault, so back in the queue
    /// with no retry used.
    func testADroppedConnectionPutsTheDownloadBackInTheQueue() async throws {
        let item = try insert(.downloading)

        try await endTask(with: URLError(.networkConnectionLost))

        XCTAssertTrue([.queued, .downloading].contains(item.status), "\(item.status)")
        XCTAssertNil(item.errorMessage)
        XCTAssertNil(manager.retryStore.entry(itemId: itemID, serverID: serverID), "an interruption used a retry")
    }

    /// The app forgets a task before cancelling it, so a cancellation it
    /// still tracks came from the system.
    func testASystemCancellationPutsTheDownloadBackInTheQueue() async throws {
        let item = try insert(.downloading)

        try await endTask(with: URLError(.cancelled))

        XCTAssertTrue([.queued, .downloading].contains(item.status), "\(item.status)")
        XCTAssertNil(item.errorMessage)
    }

    func testAFailureIsShownAndRetriedLater() async throws {
        let item = try insert(.downloading)
        let error = URLError(.badServerResponse)

        try await endTask(with: error)

        XCTAssertEqual(item.status, .failed)
        XCTAssertEqual(item.errorMessage, error.localizedDescription)
        XCTAssertEqual(manager.retryStore.entry(itemId: itemID, serverID: serverID)?.failures, 1)
        XCTAssertNil(manager.activeDownloads[item.recordID], "no progress ring on a failed row")
    }

    /// Trying again cannot help: no retry is coming, and none is promised.
    func testAPermanentFailureIsNotRetried() async throws {
        let item = try insert(.downloading)

        try await endTask(with: URLError(.cannotWriteToFile))

        XCTAssertEqual(item.status, .failed)
        XCTAssertNil(manager.retryStore.entry(itemId: itemID, serverID: serverID)?.nextRetryAt)
    }

    /// Reports `error` for a task the manager tracks, through the session
    /// delegate method, and returns once it has been dealt with.
    private func endTask(with error: Error) async throws {
        // Past any identifier the real background session has given out.
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:1/video"))
        var task = urlSession.downloadTask(with: url)
        while task.taskIdentifier < 1_000 { task = urlSession.downloadTask(with: url) }
        let key = String(task.taskIdentifier)
        for (mapKey, value) in zip(taskMapKeys, [itemID, serverID]) {
            var map = taskMap(mapKey)
            map[key] = value
            UserDefaults.standard.set(map, forKey: mapKey)
        }

        manager.urlSession(urlSession, task: task, didCompleteWithError: error)
        // Handled in one main-actor turn, which ends with the task forgotten.
        for _ in 0..<10_000 where taskMap(taskMapKeys[0])[key] != nil { await Task.yield() }
        XCTAssertNil(taskMap(taskMapKeys[0])[key], "the task was never dealt with")
    }

    private func taskMap(_ key: String) -> [String: String] {
        UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
    }

    // MARK: - Delete downloads after watching

    /// The server must still learn it was watched, so the report is on disk
    /// before the download goes. No server is saved under this ID, so the
    /// report stays in the queue, where the test can read it.
    func testAWatchedDownloadIsReportedThenDeleted() async throws {
        UserDefaults.standard.set(true, forKey: DownloadWatchPolicy.deleteAfterWatchingKey)
        let folder = try insertCompleted()

        manager.savePlaybackPosition(
            itemId: itemID, serverID: serverID, userID: "u", playID: "play", positionTicks: 1_000, finished: true)
        await manager.handleOfflinePlaybackFinished(itemId: itemID, serverID: serverID, userID: "u")

        let saved = PlaybackReportStore(defaults: .standard).reports.filter { $0.serverID == serverID }
        XCTAssertEqual(saved.map(\.itemID), [itemID])
        XCTAssertEqual(saved.map(\.kind), [.completion])
        XCTAssertEqual(saved.map(\.positionTicks), [1_000])
        XCTAssertNil(manager.downloadStatus(for: itemID, serverID: serverID))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "the video is still on the device")
    }

    /// Left during the credits: the server may draw its line elsewhere.
    func testADownloadLeftNearItsEndIsReportedAsWatched() async throws {
        UserDefaults.standard.set(true, forKey: DownloadWatchPolicy.deleteAfterWatchingKey)
        _ = try insertCompleted()
        manager.savePlaybackPosition(
            itemId: itemID, serverID: serverID, userID: "u", playID: "play", positionTicks: 950, finished: false)

        await manager.handleOfflinePlaybackFinished(
            itemId: itemID, serverID: serverID, userID: "u",
            stopped: StoppedDownload(itemID: itemID, playID: "play", positionTicks: 950))

        let saved = PlaybackReportStore(defaults: .standard).reports.filter { $0.serverID == serverID }
        XCTAssertEqual(saved.map(\.kind), [.stopped, .completion])
        XCTAssertNil(manager.downloadStatus(for: itemID, serverID: serverID))
    }

    func testADownloadStoppedHalfwayIsKept() async throws {
        UserDefaults.standard.set(true, forKey: DownloadWatchPolicy.deleteAfterWatchingKey)
        let folder = try insertCompleted()

        await manager.handleOfflinePlaybackFinished(
            itemId: itemID, serverID: serverID,
            stopped: StoppedDownload(itemID: itemID, playID: "play", positionTicks: 500))

        assertKept(folder)
    }

    func testWithTheSettingOffAWatchedDownloadIsKept() async throws {
        UserDefaults.standard.set(false, forKey: DownloadWatchPolicy.deleteAfterWatchingKey)
        let folder = try insertCompleted()

        await manager.handleOfflinePlaybackFinished(itemId: itemID, serverID: serverID)

        assertKept(folder)
    }

    private func assertKept(_ folder: URL, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNotNil(manager.downloadStatus(for: itemID, serverID: serverID), file: file, line: line)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path), file: file, line: line)
        XCTAssertFalse(PlaybackReportStore.shared.reports.contains { $0.serverID == serverID }, file: file, line: line)
    }

    // MARK: - Helpers

    private func insertCompleted() throws -> URL {
        let item = try insert(.completed)
        item.videoFileName = "video.mp4"
        item.runTimeTicks = 1_000
        try XCTUnwrap(container).mainContext.save()
        try DownloadFileManager.createItemDirectory(for: itemID, serverID: serverID)
        let folder = DownloadFileManager.itemDirectory(for: itemID, serverID: serverID)
        try Data([1]).write(to: folder.appendingPathComponent("video.mp4"))
        return folder
    }

    @discardableResult
    private func insert(_ status: DownloadStatus) throws -> DownloadedItem {
        let context = try XCTUnwrap(container).mainContext
        let item = DownloadedItem(itemId: itemID, name: itemID, itemType: .movie, quality: .high, serverID: serverID)
        item.status = status
        context.insert(item)
        try context.save()
        DownloadOwner.set("u", recordID: item.recordID)
        return item
    }
}
