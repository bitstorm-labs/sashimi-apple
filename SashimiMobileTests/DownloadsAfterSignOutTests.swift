import SwiftData
import SwiftUI
import XCTest
@testable import SashimiMobile

/// Signs anyone in and knows nothing else.
private final class SignInServer: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) static var nextUser = "u1"
    nonisolated(unsafe) private static var userRequests = 0
    static var userRequestCount: Int { lock.withLock { userRequests } }

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "signout.stub" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        var status = 200
        var body = ""
        switch url.path {
        case "/Users/AuthenticateByName":
            let user = Self.nextUser
            body = #"{"User":{"Id":"\#(user)","Name":"\#(user)"},"AccessToken":"\#(user)-token","ServerId":"s"}"#
        case "/Users/u1", "/Users/u2":
            Self.lock.withLock { Self.userRequests += 1 }
            body = #"{"Id":"\#(url.lastPathComponent)","Name":"me"}"#
        case "/Playback/BitrateTest":
            // A complete sample, so the bandwidth probe doesn't come back for more.
            body = String(repeating: "0", count: 1_100_000)
        default:
            status = 404
        }
        if let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// #1116: signing in again makes a new server entry, so the unfinished
/// downloads of a removed one could never go on. They go with it.
@MainActor
final class DownloadsAfterSignOutTests: XCTestCase {
    private let defaultsKeys = ["servers", "activeServerId", "defaultServerId", "serverURL", "userId", "userName"]
    private let unfinished: [DownloadStatus] = [.queued, .preparing, .downloading, .failed]
    private var sandbox = FileManager.default.temporaryDirectory
    private var previousContainer: ModelContainer?
    private var container: ModelContainer?
    private var prepared = false
    private var manager: DownloadManager { .shared }
    private var sessions: SessionManager { .shared }

    override func setUp() async throws {
        try await super.setUp()
        JellyfinClient.testURLProtocolClasses = [SignInServer.self]
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SignInServer.self]
        DownloadAssetFetcher.sessionForTesting = URLSession(configuration: configuration)
        sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("after-sign-out-\(UUID().uuidString)", isDirectory: true)
        DownloadFileManager.rootOverrideForTests = sandbox
        previousContainer = manager.modelContainer
        let container = try ModelContainer(
            for: DownloadedItem.self, DownloadedSubtitle.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        self.container = container
        manager.setModelContainer(container)
    }

    override func tearDown() async throws {
        for item in try items() {
            await manager.deleteDownload(itemId: item.itemId, serverID: item.serverID, userInitiated: false)
        }
        if let previousContainer { manager.setModelContainer(previousContainer) }
        DownloadFileManager.rootOverrideForTests = nil
        DownloadAssetFetcher.sessionForTesting = nil
        JellyfinClient.testURLProtocolClasses = []
        try? FileManager.default.removeItem(at: sandbox)
        try await super.tearDown()
    }

    func testSigningOutRemovesOnlyThatServersUnfinishedDownloads() async throws {
        let other = try await signIn("u2")
        let active = try await signIn("u1")
        for status in unfinished { try add(status, to: active) }
        try add(.completed, to: active)
        try add(.queued, to: other)

        sessions.logout()
        await sessions.pendingTeardown?.value
        try await assertLeft(["completed": active, "queued": other])
    }

    func testRemovingAServerRemovesItsUnfinishedDownloads() async throws {
        let removed = try await signIn("u2")
        let active = try await signIn("u1")
        for status in unfinished { try add(status, to: removed) }
        try add(.completed, to: removed)
        try add(.failed, to: active)

        await sessions.removeServer(id: removed.id)
        try await assertLeft(["completed": removed, "failed": active])
    }

    /// The server is still saved: they wait for the next sign-in.
    func testAnExpiredSessionKeepsThem() async throws {
        let server = try await signIn("u1")
        for status in unfinished { try add(status, to: server) }

        sessions.logout(reason: .sessionExpired)
        await sessions.pendingTeardown?.value
        // The downloads hear of it on the main queue's next turn.
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        XCTAssertEqual(try items().count, unfinished.count)
        XCTAssertTrue(unfinished.allSatisfy { FileManager.default.fileExists(atPath: file(of: $0.rawValue, server).path) })
    }

    /// Finished in the moment between the list being read and its task being
    /// stopped: it stays.
    func testADownloadThatFinishesMeanwhileStays() async throws {
        let server = try await signIn("u1")
        try add(.completed, to: server)
        await manager.cancelDownload(itemId: "completed", serverID: server.id, unlessComplete: true)
        try await assertLeft(["completed": server])
    }

    /// A saved list that can't be read is left alone at launch, but it must not
    /// keep the next sign-in from being saved.
    func testSigningInOverAnUnreadableServerListLasts() async throws {
        await prepareSessions()
        UserDefaults.standard.set(Data("broken".utf8), forKey: "servers")
        UserDefaults.standard.set("gone", forKey: "activeServerId")
        let launched = SessionManager()
        await launched.restoreSession()
        XCTAssertFalse(launched.isAuthenticated)
        let server = try await signIn("u1", to: launched)

        let relaunched = SessionManager()
        addTeardownBlock { @MainActor in
            await relaunched.removeServer(id: server.id)
            await relaunched.lastSessionRevocation?.value
        }
        await relaunched.restoreSession()
        XCTAssertEqual(relaunched.servers.map(\.id), [server.id])
        XCTAssertEqual(relaunched.activeServerId, server.id)
        XCTAssertTrue(relaunched.isAuthenticated)
    }

    /// The question is only asked when there is something to lose.
    func testAsksOnlyWhenUnfinishedDownloadsWouldGo() async throws {
        let other = try await signIn("u2")
        let active = try await signIn("u1")
        try add(.completed, to: active)
        try add(.failed, to: other)
        XCTAssertNil(ServerRemoval.signOut.question)
        XCTAssertNil(ServerRemoval.remove([active.id]).question)
        XCTAssertEqual(ServerRemoval.remove([other.id]).question?.unfinishedDownloads, 1)

        var shown: ServerRemovalQuestion?
        try add(.queued, to: active)
        try add(.failed, to: active)
        ServerRemoval.signOut.request(asking: Binding(get: { shown }, set: { shown = $0 }))
        XCTAssertEqual(shown, ServerRemovalQuestion(removal: .signOut, unfinishedDownloads: 2))
        XCTAssertTrue(sessions.isAuthenticated, "nothing happens before the answer")
    }

    func testTheQuestionSaysWhatIsLostAndWhatStays() async throws {
        try await assertAsks(
            ServerRemovalQuestion(removal: .signOut, unfinishedDownloads: 3), title: "Sign Out?", confirm: "Sign Out",
            message: "3 unfinished downloads will be removed. Finished downloads stay on your device.")
        try await assertAsks(
            ServerRemovalQuestion(removal: .remove(["s"]), unfinishedDownloads: 1), title: "Remove Server?", confirm: "Remove Server",
            message: "1 unfinished download will be removed. Finished downloads stay on your device.")
    }

    // MARK: - Helpers

    /// Settings shows this alert. Its picture is attached, and written to
    /// `$SNAPSHOT_DIR` when set.
    private func assertAsks(
        _ question: ServerRemovalQuestion, title: String, confirm: String, message: String
    ) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let root = UIHostingController(
            rootView: NavigationStack { MobileSettingsView(removalQuestion: question) }.preferredColorScheme(.dark))
        window.rootViewController = root
        window.makeKeyAndVisible()
        for _ in 0..<400 where !Self.isUp(root.presentedViewController) {
            try await Task.sleep(for: .milliseconds(50))
        }
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["SNAPSHOT_DIR"] {
            try image.pngData()?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(title.prefix(4)).png"))
        }

        let alert = try XCTUnwrap(root.presentedViewController as? UIAlertController)
        XCTAssertEqual(alert.title, title)
        XCTAssertEqual(alert.message, message)
        XCTAssertEqual(Set(alert.actions.map(\.title)), [confirm, "Cancel"])
        await withCheckedContinuation { done in root.dismiss(animated: false) { done.resume() } }
        window.isHidden = true
        window.rootViewController = nil
    }

    private static func isUp(_ controller: UIViewController?) -> Bool {
        controller.map { !$0.isBeingPresented && $0.transitionCoordinator == nil } ?? false
    }

    /// Exactly these downloads, by item and server, with their files.
    private func assertLeft(_ expected: [String: ServerConfig]) async throws {
        for _ in 0..<400 where try items().count > expected.count {
            try await Task.sleep(for: .milliseconds(50))
        }
        let left = try items()
        XCTAssertEqual(
            left.map(\.recordID).sorted(),
            expected.map { DownloadRecordKey.make(itemId: $0.key, serverID: $0.value.id) }.sorted()
        )
        for (itemId, server) in expected {
            XCTAssertTrue(FileManager.default.fileExists(atPath: file(of: itemId, server).path), itemId)
        }
        for server in Set(expected.values.map(\.id)) {
            for status in unfinished where expected[status.rawValue]?.id != server {
                let folder = DownloadFileManager.videoPath(for: status.rawValue, container: "mp4", serverID: server)
                    .deletingLastPathComponent()
                XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "\(status) left files behind")
            }
        }
    }

    private func items() throws -> [DownloadedItem] {
        try XCTUnwrap(container).mainContext.fetch(FetchDescriptor<DownloadedItem>())
    }

    private func file(of itemId: String, _ server: ServerConfig) -> URL {
        // Only a finished download has a video in its folder.
        DownloadFileManager.itemDirectory(for: itemId, serverID: server.id)
            .appendingPathComponent(itemId == DownloadStatus.completed.rawValue ? "video.mp4" : "poster.jpg")
    }

    /// A download named after its status, with a file on disk.
    private func add(_ status: DownloadStatus, to server: ServerConfig) throws {
        let context = try XCTUnwrap(container).mainContext
        let item = DownloadedItem(
            itemId: status.rawValue, name: "Pilot", itemType: .episode, quality: .high, serverID: server.id)
        item.status = status
        if status == .completed { item.videoFileName = "video.mp4" }
        context.insert(item)
        try context.save()
        let url = file(of: status.rawValue, server)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("file".utf8).write(to: url)
    }

    /// The saved session and its settings are put back after the test.
    private func prepareSessions() async {
        guard !prepared else { return }
        prepared = true
        let saved = UserDefaults.standard.dictionaryWithValues(forKeys: defaultsKeys)
        await JellyfinClient.shared.remakeSessionsForTesting()
        addTeardownBlock { @MainActor in
            let sessions = SessionManager.shared
            // The active one last, so that no other takes over from it.
            for server in sessions.servers.sorted(by: { $1.id == sessions.activeServerId && $0.id != $1.id }) {
                await sessions.removeServer(id: server.id)
                await sessions.lastSessionRevocation?.value
            }
            JellyfinClient.testURLProtocolClasses = []
            await JellyfinClient.shared.remakeSessionsForTesting()
            for (key, value) in saved { UserDefaults.standard.set(value is NSNull ? nil : value, forKey: key) }
        }
    }

    /// Signs in through the app's own session manager; undone after the test.
    private func signIn(_ user: String, to manager: SessionManager? = nil) async throws -> ServerConfig {
        await prepareSessions()
        let sessions = manager ?? self.sessions
        SignInServer.nextUser = user
        let asked = SignInServer.userRequestCount
        try await sessions.login(
            serverURL: XCTUnwrap(URL(string: "http://signout.stub")), username: user, password: "pw")
        for _ in 0..<400 where SignInServer.userRequestCount == asked {
            try await Task.sleep(for: .milliseconds(50))
        }
        return try XCTUnwrap(sessions.activeServer)
    }
}
