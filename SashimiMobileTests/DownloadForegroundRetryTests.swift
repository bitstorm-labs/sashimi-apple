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
        for id in ["exhausted", "waiting", "refused"] {
            DownloadManager.shared.retryStore.clear(itemId: id, serverID: serverID)
        }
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

        returnToForeground()

        // The retry has no such server to go to, which ends it with another
        // message: the proof that it was started.
        for _ in 0..<50 where item.errorMessage == Self.message {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertNotEqual(item.errorMessage, Self.message, "the failed download was never tried again")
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

    private func returnToForeground() {
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: UIApplication.shared)
    }

    private func fail(_ itemId: String, times: Int, at date: Date) {
        for _ in 0..<times {
            DownloadManager.shared.retryStore.recordFailure(itemId: itemId, serverID: serverID, kind: .transient, now: date)
        }
    }

    private func insertFailed(_ itemId: String) throws -> DownloadedItem {
        let context = try XCTUnwrap(container).mainContext
        let item = DownloadedItem(itemId: itemId, name: itemId, itemType: .movie, quality: .high, serverID: serverID)
        item.status = .failed
        item.errorMessage = Self.message
        context.insert(item)
        try context.save()
        return item
    }
}
