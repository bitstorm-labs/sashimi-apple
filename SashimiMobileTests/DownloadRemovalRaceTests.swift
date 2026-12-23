import SwiftData
import XCTest
@testable import SashimiMobile

/// Answers with whatever a test sets.
private final class BodyServer: URLProtocol {
    nonisolated(unsafe) static var contentType = "video/mp4"

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "race.stub" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        if let url = request.url, let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": Self.contentType]) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: Data("body".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// #1141: a download that finishes while it, or its server, is being removed.
/// The session hands a file over on its own thread and the main thread deals
/// with it afterwards, so a removal can come before, between and after. The
/// tests call the session's real delegate method from the main thread: what
/// it leaves for the main thread then waits until the test lets go of it.
@MainActor
final class DownloadRemovalRaceTests: XCTestCase {
    private let serverID = "race-server"
    private let itemID = "ep"
    private let taskMaps = ["downloadTaskMap", "downloadTaskServerMap", "downloadTaskAttemptMap"]
    private let serversKey = "servers"
    private var savedDefaults: [String: Any] = [:]
    private var sandbox = FileManager.default.temporaryDirectory
    private var previousContainer: ModelContainer?
    private var container: ModelContainer?
    private var session = URLSession.shared
    private var manager: DownloadManager { .shared }

    override func setUp() async throws {
        try await super.setUp()
        savedDefaults = UserDefaults.standard.dictionaryWithValues(forKeys: taskMaps + [serversKey])
        sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("removal-race-\(UUID().uuidString)", isDirectory: true)
        DownloadFileManager.rootOverrideForTests = sandbox
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BodyServer.self]
        session = URLSession(configuration: configuration)
        BodyServer.contentType = "video/mp4"
        previousContainer = manager.modelContainer
        let container = try ModelContainer(
            for: DownloadedItem.self, DownloadedSubtitle.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        self.container = container
        manager.setModelContainer(container)
        // Signed out: what is queued again stays queued, without a new task.
        manager.signInForTesting = { _ in nil }
    }

    override func tearDown() async throws {
        try? setWritable(true)
        for item in try items() {
            await manager.deleteDownload(itemId: item.itemId, serverID: item.serverID, userInitiated: false)
        }
        manager.signInForTesting = nil
        manager.storeRecovery = .none
        if let previousContainer { manager.setModelContainer(previousContainer) }
        DownloadFileManager.rootOverrideForTests = nil
        for (key, value) in savedDefaults { UserDefaults.standard.set(value is NSNull ? nil : value, forKey: key) }
        session.invalidateAndCancel()
        try? FileManager.default.removeItem(at: sandbox)
        try await super.tearDown()
    }

    // MARK: - Removed by the user

    /// The task finished while the app was gone, so the session no longer
    /// lists it: only the saved map knows. The video used to come in after
    /// the download was cancelled and stay, with nothing to delete it by.
    func testAVideoThatComesInAfterCancellingLeavesNothing() async throws {
        try insert(.downloading)
        let task = try trackedTask()

        await manager.cancelDownload(itemId: itemID, serverID: serverID)
        try finish(task)
        await settle()

        XCTAssertEqual(try items().count, 0)
        assertNoFiles()
        XCTAssertNil(taskMap(0)[String(task.taskIdentifier)])
    }

    func testCancellingWhileAVideoIsOnItsWayInLeavesNothing() async throws {
        try insert(.downloading)
        try finish(trackedTask())

        await manager.cancelDownload(itemId: itemID, serverID: serverID)
        await settle()

        XCTAssertEqual(try items().count, 0)
        assertNoFiles()
    }

    /// Retry starts from nothing: the video of the task before it is not its.
    func testRetryingIgnoresTheTaskBefore() async throws {
        let item = try insert(.failed)
        let task = try trackedTask()

        await manager.retryDownload(itemId: itemID, serverID: serverID)
        try finish(task)
        await settle()

        XCTAssertEqual(item.status, .queued)
        assertNoFiles()
    }

    /// The number of a stopped task can come round again.
    func testAVideoOfAnEarlierTaskWithTheSameNumberIsThrownAway() async throws {
        let item = try insert(.downloading)
        let task = try trackedTask()
        set(2, "first", for: task)
        try finish(task)
        set(2, "second", for: task)
        await settle()

        XCTAssertEqual(item.status, .downloading)
        assertNoFiles()
    }

    func testDeletingAllWhileAVideoIsOnItsWayInLeavesNothing() async throws {
        try insert(.downloading)
        try finish(trackedTask())

        await manager.deleteAllDownloads()
        await settle()

        XCTAssertEqual(try items().count, 0)
        assertNoFiles()
    }

    /// Its files would take up space with nothing to delete them by.
    func testADownloadWhoseFilesCannotBeDeletedStaysInTheList() async throws {
        let item = try insert(.downloading)
        try write("poster.jpg")
        try setWritable(false)

        await manager.cancelDownload(itemId: itemID, serverID: serverID)

        XCTAssertEqual(try items().count, 1)
        XCTAssertEqual(item.status, .failed)
        XCTAssertNotNil(item.errorMessage)

        try setWritable(true)
        await manager.cancelDownload(itemId: itemID, serverID: serverID)
        XCTAssertEqual(try items().count, 0)
        assertNoFiles()
    }

    // MARK: - Finished

    func testRemovingAServerSparesAVideoOnItsWayIn() async throws {
        let item = try insert(.downloading)
        try finish(trackedTask())

        await manager.cancelDownload(itemId: itemID, serverID: serverID, unlessComplete: true)
        await settle()

        try assertFinished(item)
    }

    /// The app may be suspended as soon as this handler has run.
    func testIOSHearsOfItOnlyOnceTheVideoIsInPlace() async throws {
        let item = try insert(.downloading)
        let task = try trackedTask()
        var statusWhenDone: DownloadStatus?
        manager.setBackgroundCompletionHandler { statusWhenDone = item.status }

        try finish(task)
        manager.urlSessionDidFinishEvents(forBackgroundURLSession: session)
        try await wait("the handler runs") { statusWhenDone != nil }

        XCTAssertEqual(statusWhenDone, .completed)
        try assertFinished(item)
    }

    /// A proxy's sign-in page, with a 200: it used to count as the video.
    func testAWebPageIsNotAVideo() async throws {
        BodyServer.contentType = "text/html; charset=utf-8"
        let item = try insert(.downloading)
        let task = try await answeredTask()

        try finish(task)
        await settle()

        XCTAssertEqual(item.status, .failed)
        XCTAssertNotNil(manager.retryStore.entry(itemId: itemID, serverID: serverID)?.nextRetryAt)
        assertNoFiles()
    }

    func testAnEmptyFileIsNotAVideo() async throws {
        let item = try insert(.downloading)
        try finish(trackedTask(), body: "")
        await settle()

        XCTAssertEqual(item.status, .failed)
        assertNoFiles()
    }

    /// The app was killed after the video was in place and before the list
    /// said so. It used to be downloaded again from the start.
    func testAVideoInPlaceIsNotDownloadedAgain() async throws {
        for status in [DownloadStatus.queued, .preparing, .downloading, .failed] {
            let item = try insert(status)
            try write("video.mkv")

            manager.reconnectTasks()
            try await wait("\(status) is finished") { item.status == .completed }

            XCTAssertEqual(item.videoFileName, "video.mkv")
            XCTAssertTrue(exists("video.mkv"))
            await manager.deleteDownload(itemId: itemID, serverID: serverID, userInitiated: false)
        }
    }

    func testRetryingADownloadWhoseVideoIsThereFinishesIt() async throws {
        let item = try insert(.failed)
        try write("video.mp4")
        await manager.retryDownload(itemId: itemID, serverID: serverID)
        try assertFinished(item)
    }

    // MARK: - At launch

    /// It said Finished and did not play.
    func testAFinishedDownloadWithoutItsVideoSaysSo() async throws {
        let item = try insert(.completed)
        item.videoFileName = "video.mp4"
        try save()

        manager.reconnectTasks()
        try await wait("it says so") { item.status == .failed }

        XCTAssertNotNil(item.errorMessage)
        XCTAssertEqual(try items().count, 1)
    }

    /// The app was killed while a removed server's downloads were going.
    func testWhatARemovedServerLeftUnfinishedGoes() async throws {
        try insert(.queued)
        try write("poster.jpg")
        let finished = try insert(.completed, id: "finished")
        finished.videoFileName = "video.mp4"
        try save()
        try write("video.mp4", of: "finished")
        saveServers(try JSONEncoder().encode([server(id: "another")]))

        manager.reconnectTasks()
        try await wait("it goes") { (try? self.items().count) == 1 }

        XCTAssertEqual(try items().map(\.itemId), ["finished"])
        XCTAssertEqual(finished.status, .completed)
        XCTAssertFalse(exists("poster.jpg"))
    }

    /// None of these says that the server was removed.
    func testNothingGoesUnlessTheServerIsKnownToBeRemoved() async throws {
        let lists = [nil, Data("broken".utf8), try JSONEncoder().encode([server(id: serverID)])]
        for (number, list) in lists.enumerated() {
            let item = try insert(.queued, id: "queued-\(number)")
            // Dealt with in the same pass: says when the pass is over.
            let marker = try insert(.completed, id: "marker-\(number)")
            saveServers(list)

            manager.reconnectTasks()
            try await wait("the pass is over") { marker.status == .failed }

            XCTAssertEqual(item.status, .queued)
            XCTAssertTrue(try items().contains { $0.itemId == item.itemId }, "gone with list \(number)")
        }
    }

    /// The list could not be opened, so this launch had an empty one.
    func testAVideoThatComesInWithoutTheListIsFoundLater() async throws {
        manager.storeRecovery = .inMemory
        try finish(trackedTask())
        await settle()
        XCTAssertTrue(exists("video.mp4"))

        manager.storeRecovery = .none
        let item = try insert(.downloading)
        manager.reconnectTasks()
        try await wait("it is finished") { item.status == .completed }
        try assertFinished(item)
    }

    // MARK: - Helpers

    /// The session hands a finished file over, as its delegate method.
    private func finish(_ task: URLSessionDownloadTask, body: String = "video") throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(body.utf8).write(to: file)
        manager.urlSession(session, downloadTask: task, didFinishDownloadingTo: file)
        try? FileManager.default.removeItem(at: file)
    }

    /// Everything the delegate method left for the main thread is done.
    private func settle() async {
        for _ in 0..<3 {
            await withCheckedContinuation { done in Task { @MainActor in done.resume() } }
        }
    }

    /// A task the app has started for the download. The session behind the
    /// app does not list it.
    private func trackedTask() throws -> URLSessionDownloadTask {
        let url = try videoURL()
        return track(session.downloadTask(with: url))
    }

    /// The same, with the server's answer.
    private func answeredTask() async throws -> URLSessionDownloadTask {
        let url = try videoURL()
        let answered = expectation(description: "answered")
        let task = track(session.downloadTask(with: url) { _, _, _ in answered.fulfill() })
        task.resume()
        await fulfillment(of: [answered], timeout: 60)
        XCTAssertNotNil(task.response)
        return task
    }

    /// Past any task number the app's own session has given out.
    private func videoURL() throws -> URL {
        let url = try XCTUnwrap(URL(string: "http://race.stub/video"))
        while session.downloadTask(with: url).taskIdentifier < 1_000 {}
        return url
    }

    private func track(_ task: URLSessionDownloadTask) -> URLSessionDownloadTask {
        set(0, itemID, for: task)
        set(1, serverID, for: task)
        return task
    }

    private func set(_ map: Int, _ value: String, for task: URLSessionTask) {
        var changed = taskMap(map)
        changed[String(task.taskIdentifier)] = value
        UserDefaults.standard.set(changed, forKey: taskMaps[map])
    }

    private func taskMap(_ map: Int) -> [String: String] {
        UserDefaults.standard.dictionary(forKey: taskMaps[map]) as? [String: String] ?? [:]
    }

    private func wait(_ what: String, until done: () -> Bool) async throws {
        for _ in 0..<1_200 where !done() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(done(), "never: \(what)")
    }

    private func saveServers(_ list: Data?) { UserDefaults.standard.set(list, forKey: serversKey) }

    private func server(id: String) throws -> ServerConfig {
        let url = try XCTUnwrap(URL(string: "http://race.stub"))
        return ServerConfig(id: id, name: "Stub", url: url, username: "me", userId: "u1")
    }

    @discardableResult
    private func insert(_ status: DownloadStatus, id: String? = nil) throws -> DownloadedItem {
        let item = DownloadedItem(
            itemId: id ?? itemID, name: "Pilot", itemType: .episode, quality: .high, serverID: serverID)
        item.status = status
        try XCTUnwrap(container).mainContext.insert(item)
        try save()
        return item
    }

    private func save() throws { try XCTUnwrap(container).mainContext.save() }

    private func items() throws -> [DownloadedItem] {
        try XCTUnwrap(container).mainContext.fetch(FetchDescriptor<DownloadedItem>())
    }

    private func folder(of id: String? = nil) -> URL {
        DownloadFileManager.itemDirectory(for: id ?? itemID, serverID: serverID)
    }

    private func write(_ name: String, of id: String? = nil) throws {
        try FileManager.default.createDirectory(at: folder(of: id), withIntermediateDirectories: true)
        try Data("file".utf8).write(to: folder(of: id).appendingPathComponent(name))
    }

    private func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: folder().appendingPathComponent(name).path)
    }

    /// Whether the download's folder can be deleted.
    private func setWritable(_ writable: Bool) throws {
        for url in [folder(), folder().deletingLastPathComponent()].reversed()
        where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.setAttributes([.posixPermissions: writable ? 0o755 : 0o555], ofItemAtPath: url.path)
        }
    }

    private func assertFinished(_ item: DownloadedItem, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(item.status, .completed, file: file, line: line)
        XCTAssertEqual(item.videoFileName, "video.mp4", file: file, line: line)
        XCTAssertTrue(exists("video.mp4"), file: file, line: line)
        assertNoIncoming(file: file, line: line)
    }

    /// Nothing that takes up space.
    private func assertNoFiles(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder().path), "a folder stayed", file: file, line: line)
        assertNoIncoming(file: file, line: line)
    }

    private func assertNoIncoming(file: StaticString, line: UInt) {
        let incoming = try? FileManager.default.contentsOfDirectory(
            atPath: sandbox.appendingPathComponent(".incoming").path)
        XCTAssertEqual(incoming ?? [], [], file: file, line: line)
    }
}
