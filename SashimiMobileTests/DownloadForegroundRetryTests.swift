import SwiftData
import UIKit
import XCTest
@testable import SashimiMobile

/// #1070: a failed download is retried when the app comes back to the
/// foreground, through the real notification and download manager.
@MainActor
final class DownloadForegroundRetryTests: XCTestCase {
    private let serverID = "foreground-retry-server"
    private var sandbox = FileManager.default.temporaryDirectory
    private var previousContainer: ModelContainer?
    private var previousRecovered: [String]?
    private var previousCellular: Any?
    private var container: ModelContainer?

    override func setUp() async throws {
        try await super.setUp()
        sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("foreground-retry-\(UUID().uuidString)", isDirectory: true)
        DownloadFileManager.rootOverrideForTests = sandbox
        let manager = DownloadManager.shared
        previousContainer = manager.modelContainer
        let container = try ModelContainer(
            for: DownloadedItem.self, DownloadedSubtitle.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        self.container = container
        manager.setModelContainer(container)
        previousRecovered = UserDefaults.standard.stringArray(forKey: DownloadManager.recoveredKey)
        previousCellular = UserDefaults.standard.object(forKey: DownloadNetworkPolicy.allowCellularKey)
        // The runner's network may count as expensive: not what is tested here.
        UserDefaults.standard.set(true, forKey: DownloadNetworkPolicy.allowCellularKey)
    }

    override func tearDown() async throws {
        for id in ["exhausted", "waiting", "refused", "signed-out", "due", "interrupted", "backing-off"] {
            await DownloadManager.shared.deleteDownload(itemId: id, serverID: serverID, userInitiated: false)
        }
        DownloadManager.shared.signInForTesting = nil
        UserDefaults.standard.set(previousRecovered, forKey: DownloadManager.recoveredKey)
        UserDefaults.standard.set(previousCellular, forKey: DownloadNetworkPolicy.allowCellularKey)
        if let previousContainer { DownloadManager.shared.setModelContainer(previousContainer) }
        DownloadFileManager.rootOverrideForTests = nil
        try? FileManager.default.removeItem(at: sandbox)
        try await super.tearDown()
    }

    /// It used to be put back in the queue once in its life: after that, a
    /// download whose automatic retries were used up waited for a tap forever.
    func testEveryReturnToTheForegroundRetriesADownloadThatRanOutOfRetries() async throws {
        let item = try insertFailed("exhausted")
        fail("exhausted", times: 4, at: Date().addingTimeInterval(-3_600))
        UserDefaults.standard.set([item.recordID], forKey: DownloadManager.recoveredKey)
        try signIn()

        returnToForeground()

        try await waitUntilRetried(item)
        // Nothing listens there, so it fails again: still a retry to come on
        // a later return, not a permanent failure.
        XCTAssertGreaterThanOrEqual(entry("exhausted")?.failures ?? 0, 4)
    }

    /// Trying it while signed out failed it for good: with no token to send,
    /// its retry entry was deleted and no later return brought it back.
    func testSignedOutItWaitsAndIsRetriedAfterSigningIn() async throws {
        let exhausted = try insertFailed("signed-out")
        fail("signed-out", times: 4, at: Date().addingTimeInterval(-3_600))
        let due = try insertFailed("due")
        fail("due", times: 1, at: Date().addingTimeInterval(-3_600))
        DownloadManager.shared.signInForTesting = { _ in nil }

        returnToForeground()
        try await Task.sleep(for: .milliseconds(500))

        for item in [exhausted, due] {
            XCTAssertEqual(item.status, .failed)
            XCTAssertEqual(item.errorMessage, Self.message)
            XCTAssertNil(DownloadManager.shared.retryLabel(for: item, now: Date(), waitReason: nil), "nothing is retrying it")
        }
        XCTAssertEqual(entry("signed-out")?.failures, 4)
        XCTAssertEqual(entry("due")?.failures, 1)

        try signIn()
        returnToForeground()
        try await waitUntilRetried(exhausted)
        try await waitUntilRetried(due)
    }

    /// Failed under a build that counted a sleeping device as a failure and
    /// kept no retry entry: queued again by itself, and noted so that it is
    /// only once.
    func testADownloadAnOldBuildFailedForSleepingIsQueuedAgain() async throws {
        let message = try XCTUnwrap(DownloadRelaunchReconciler.interruptionMessages.first)
        let item = try insertFailed("interrupted", message: message)
        try signIn()

        returnToForeground()

        for _ in 0..<50 where item.errorMessage == message { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertNotEqual(item.errorMessage, message, "the interrupted download was never queued again")
        let recovered = UserDefaults.standard.stringArray(forKey: DownloadManager.recoveredKey) ?? []
        XCTAssertTrue(recovered.contains(item.recordID))
    }

    /// The same message on a download with a retry coming: its back-off
    /// decides, not that recovery. Both are looked at in one go, so once the
    /// first is queued again the second has been passed over.
    func testAnInterruptedDownloadWithARetryComingWaitsForIt() async throws {
        let message = try XCTUnwrap(DownloadRelaunchReconciler.interruptionMessages.first)
        let interrupted = try insertFailed("interrupted", message: message)
        let backingOff = try insertFailed("backing-off", message: message)
        fail("backing-off", times: 2, at: Date())
        try signIn()

        returnToForeground()

        for _ in 0..<50 where interrupted.errorMessage == message { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertNotEqual(interrupted.errorMessage, message)
        XCTAssertEqual(backingOff.status, .failed)
        XCTAssertEqual(backingOff.errorMessage, message)
        XCTAssertEqual(entry("backing-off")?.failures, 2)
    }

    func testARetryStillWaitingForItsBackOffIsLeftAlone() async throws {
        let item = try insertFailed("waiting")
        fail("waiting", times: 2, at: Date())

        returnToForeground()
        try await Task.sleep(for: .milliseconds(500))

        XCTAssertEqual(item.status, .failed)
        XCTAssertEqual(item.errorMessage, Self.message)
    }

    /// Deleted on the server, or not permitted: it would fail the same way.
    func testAPermanentFailureIsLeftAlone() async throws {
        let item = try insertFailed("refused")
        DownloadManager.shared.retryStore.recordFailure(itemId: "refused", serverID: serverID, kind: .permanent)

        returnToForeground()
        try await Task.sleep(for: .milliseconds(500))

        XCTAssertEqual(item.status, .failed)
        XCTAssertEqual(item.errorMessage, Self.message)
    }

    // MARK: - Helpers

    private static let message = "The request timed out."

    /// A saved server with a token, at an address where nothing answers.
    private func signIn() throws {
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:1"))
        let server = ServerConfig(id: serverID, name: "Stub", url: url, username: "me", userId: "u")
        DownloadManager.shared.signInForTesting = { _ in (server, "token") }
    }

    private func entry(_ itemId: String) -> DownloadRetryEntry? {
        DownloadManager.shared.retryStore.entry(itemId: itemId, serverID: serverID)
    }

    /// Queueing it again clears the message it failed with.
    private func waitUntilRetried(_ item: DownloadedItem) async throws {
        for _ in 0..<50 where item.errorMessage == Self.message {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertNotEqual(item.errorMessage, Self.message, "the failed download was never tried again")
    }

    private func returnToForeground() {
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: UIApplication.shared)
    }

    private func fail(_ itemId: String, times: Int, at date: Date) {
        for _ in 0..<times {
            DownloadManager.shared.retryStore.recordFailure(itemId: itemId, serverID: serverID, kind: .transient, now: date)
        }
    }

    private func insertFailed(_ itemId: String, message: String = DownloadForegroundRetryTests.message) throws -> DownloadedItem {
        let context = try XCTUnwrap(container).mainContext
        let item = DownloadedItem(itemId: itemId, name: itemId, itemType: .movie, quality: .high, serverID: serverID)
        item.status = .failed
        item.errorMessage = message
        context.insert(item)
        try context.save()
        DownloadOwner.set("u", recordID: item.recordID)
        return item
    }
}
