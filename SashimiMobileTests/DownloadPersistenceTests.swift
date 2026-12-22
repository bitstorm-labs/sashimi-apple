import SwiftData
import XCTest
@testable import SashimiMobile

/// `DownloadPersistence` is where the URLSession delegate and the offline
/// player write their results; nothing else tests it. Writes are async on the
/// persistence queue, so each test waits on a synchronous query (same serial
/// queue) before reading the store back.
final class DownloadPersistenceTests: XCTestCase {
    private var container: ModelContainer!
    private var persistence: DownloadPersistence!

    override func setUpWithError() throws {
        container = try ModelContainer(
            for: DownloadedItem.self, DownloadedSubtitle.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        persistence = DownloadPersistence()
        persistence.setModelContainer(container)
    }

    override func tearDown() {
        persistence = nil
        container = nil
    }

    private func insert(_ itemId: String, serverID: String?, status: DownloadStatus = .queued) throws {
        let context = ModelContext(container)
        let record = DownloadedItem(itemId: itemId, name: itemId, itemType: .movie, quality: .high, serverID: serverID)
        record.status = status
        context.insert(record)
        try context.save()
    }

    // MARK: - Subtitles

    /// Fetched twice, a track was stored twice. Rows an earlier build
    /// duplicated go when the track is written again.
    func testATrackHasOneRowHoweverOftenItIsWritten() throws {
        try insert("movie", serverID: "srv", status: .completed)
        let setup = ModelContext(container)
        let stored = try XCTUnwrap(setup.fetch(FetchDescriptor<DownloadedItem>()).first)
        for _ in 0..<2 {
            stored.subtitles.append(DownloadedSubtitle(language: "eng", displayTitle: "Old", subtitleIndex: 2, fileName: "2_eng.vtt"))
        }
        try setup.save()

        for index in [2, 3, 3] {
            persistence.addSubtitle(itemId: "movie", serverID: "srv", language: "eng", displayTitle: "English",
                                    subtitleIndex: index, fileName: "\(index)_eng.vtt")
        }
        persistence.flush()

        let rows = try ModelContext(container).fetch(FetchDescriptor<DownloadedSubtitle>())
        XCTAssertEqual(rows.map(\.subtitleIndex).sorted(), [2, 3])
        XCTAssertEqual(Set(rows.map(\.displayTitle)), ["English"])
    }

    // MARK: - Offline position sync

    func testASavedPositionIsPendingUntilItsFlagIsCleared() throws {
        try insert("movie", serverID: "srv")
        persistence.savePlaybackPosition(itemId: "movie", serverID: "srv", positionTicks: 100)
        let pending = persistence.fetchPendingSync()
        XCTAssertEqual(pending.map(\.itemID), ["movie"])
        XCTAssertEqual(pending.map(\.positionTicks), [100])
        XCTAssertEqual(pending.map(\.serverID), ["srv"])

        persistence.clearSyncFlag(itemId: "movie", serverID: "srv", reportedTicks: 100)
        XCTAssertTrue(persistence.fetchPendingSync().isEmpty)
    }

    /// The sync reports position 100, and while that request is in flight the
    /// player saves 200. Clearing unconditionally would drop the flag and the
    /// newer position would never reach the server.
    func testAPositionSavedDuringASyncStaysPending() throws {
        try insert("movie", serverID: "srv")
        persistence.savePlaybackPosition(itemId: "movie", serverID: "srv", positionTicks: 100)
        let reported = persistence.fetchPendingSync()
        XCTAssertEqual(reported.first?.positionTicks, 100)

        persistence.savePlaybackPosition(itemId: "movie", serverID: "srv", positionTicks: 200)
        persistence.clearSyncFlag(itemId: "movie", serverID: "srv", reportedTicks: reported.first?.positionTicks ?? -1)

        let stillPending = persistence.fetchPendingSync()
        XCTAssertEqual(stillPending.map(\.positionTicks), [200])
    }
}

/// "Delete All Downloads" has to end the "Keep next episodes" settings too, or
/// the next sync downloads the shows again.
@MainActor
final class DeleteAllDownloadsKeepNextTests: XCTestCase {
    func testKeepNextSettingsAreTurnedOffWithDeleteAll() async throws {
        let manager = DownloadManager.shared
        let store = KeepNextEpisodesStore.shared
        let previousContainer = manager.modelContainer
        let previousSettings = store.activeSettings
        // Delete All removes the Downloads folder: point it at a temporary
        // one so it can never run against the real (simulator or device) one.
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("delete-all-keep-next-\(UUID().uuidString)", isDirectory: true)
        DownloadFileManager.rootOverrideForTests = sandbox.appendingPathComponent("Downloads", isDirectory: true)
        XCTAssertTrue(DownloadFileManager.downloadsRoot.path.hasPrefix(sandbox.path), "Delete All would hit the real Downloads folder")
        manager.setModelContainer(try ModelContainer(
            for: DownloadedItem.self, DownloadedSubtitle.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        ))
        defer {
            DownloadFileManager.rootOverrideForTests = nil
            try? FileManager.default.removeItem(at: sandbox)
            if let previousContainer { manager.setModelContainer(previousContainer) }
            store.removeAll()
            for setting in previousSettings {
                store.set(count: setting.count, quality: setting.quality, serverID: setting.serverID, seriesId: setting.seriesId)
            }
        }
        store.set(count: 3, serverID: "keep-next-test-server", seriesId: "keep-next-test-series")
        XCTAssertEqual(store.count(serverID: "keep-next-test-server", seriesId: "keep-next-test-series"), 3)

        await manager.deleteAllDownloads()

        XCTAssertTrue(store.activeSettings.isEmpty)
    }
}
