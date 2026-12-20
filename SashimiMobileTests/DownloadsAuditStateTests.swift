import SwiftData
import XCTest
@testable import SashimiMobile

/// #995: queue, retry, persistence and Keep Next state that went wrong.
@MainActor
final class DownloadsAuditStateTests: XCTestCase {
    private static let suiteName = "DownloadsAuditStateTests"
    private var defaults: UserDefaults!
    private var storeDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        defaults = try XCTUnwrap(UserDefaults(suiteName: Self.suiteName))
        defaults.removePersistentDomain(forName: Self.suiteName)
        storeDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DownloadsAuditStateTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: storeDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: Self.suiteName)
        try? FileManager.default.removeItem(at: storeDirectory)
        try super.tearDownWithError()
    }

    /// An on-disk store, so two contexts really are two contexts over one file.
    private func makeContainer() throws -> ModelContainer {
        try ModelContainer(
            for: DownloadedItem.self, DownloadedSubtitle.self,
            configurations: ModelConfiguration(url: storeDirectory.appendingPathComponent("downloads.store"))
        )
    }

    private func insertRecord(_ itemId: String = "item", serverID: String? = "srv", in container: ModelContainer) throws {
        let record = DownloadedItem(itemId: itemId, name: itemId, itemType: .movie, quality: .high, serverID: serverID)
        record.status = .downloading
        container.mainContext.insert(record)
        try container.mainContext.save()
    }

    // MARK: 4 / 16. Delete All and server removal

    func testDeleteAllClearsEveryKeepNextSetting() {
        let store = KeepNextEpisodesStore(defaults: defaults)
        store.set(count: 3, serverID: "srv", seriesId: "show")
        store.set(count: 1, serverID: "other", seriesId: "show2")

        store.removeAll()

        XCTAssertTrue(store.activeSettings.isEmpty)
        XCTAssertTrue(KeepNextEpisodesStore(defaults: defaults).activeSettings.isEmpty)
    }

    /// Only the removed server's shows go; another server's stay.
    func testRemovingAServerClearsOnlyItsKeepNextSettings() {
        let store = KeepNextEpisodesStore(defaults: defaults)
        store.set(count: 3, serverID: "srv", seriesId: "show")
        store.set(count: 1, serverID: "other", seriesId: "show2")
        store.noteRemoved(itemId: "e1", serverID: "srv", seriesId: "show")

        store.removeAll(serverID: "srv")

        XCTAssertEqual(store.activeSettings.map(\.serverID), ["other"])
        XCTAssertTrue(store.removedEpisodes(serverID: "srv", seriesId: "show").isEmpty)
        XCTAssertEqual(KeepNextEpisodesStore(defaults: defaults).activeSettings.map(\.serverID), ["other"])
    }

    func testDeleteAllClearsThePerDownloadStores() {
        defaults.set(["srv:item"], forKey: DownloadEncodingAudit.fixedRecordsKey)
        DownloadSubtitleCompletion.markComplete(recordID: "srv:item", defaults: defaults)

        DownloadEncodingAudit.clearAll(defaults: defaults)
        DownloadSubtitleCompletion.clearAll(defaults: defaults)

        XCTAssertTrue(DownloadEncodingAudit.fixedRecordIDs(defaults: defaults).isEmpty)
        XCTAssertTrue(DownloadSubtitleCompletion.completed(defaults: defaults).isEmpty)
    }

    // MARK: 22. Keep Next leaves a deliberately deleted episode alone

    func testKeepNextDoesNotQueueAnEpisodeTheUserDeleted() {
        let episodes = (1...4).map {
            KeepNextEpisodesPlanner.Episode(id: "e\($0)", isSpecial: false, isPlayed: false, lastPlayedDate: nil)
        }

        let plan = KeepNextEpisodesPlanner.plan(episodes: episodes, downloads: [], count: 3, removedByUser: ["e2"])

        // e2 keeps its place in the window (no e4 instead) but isn't queued.
        XCTAssertEqual(plan.enqueue, ["e1", "e3"])
    }

    func testTheRemovalMemoryIsKeptPerShowAndClearedByDownloadingAgain() {
        let store = KeepNextEpisodesStore(defaults: defaults)
        store.noteRemoved(itemId: "e1", serverID: "srv", seriesId: "show")
        XCTAssertTrue(store.removedEpisodes(serverID: "srv", seriesId: "show").isEmpty, "Not remembered without Keep Next")

        store.set(count: 3, serverID: "srv", seriesId: "show")
        store.noteRemoved(itemId: "e1", serverID: "srv", seriesId: "show")
        XCTAssertEqual(KeepNextEpisodesStore(defaults: defaults).removedEpisodes(serverID: "srv", seriesId: "show"), ["e1"])

        store.clearRemoved(itemId: "e1", serverID: "srv")
        XCTAssertTrue(KeepNextEpisodesStore(defaults: defaults).removedEpisodes(serverID: "srv", seriesId: "show").isEmpty)

        store.noteRemoved(itemId: "e2", serverID: "srv", seriesId: "show")
        store.set(count: 0, serverID: "srv", seriesId: "show")
        XCTAssertTrue(store.removedEpisodes(serverID: "srv", seriesId: "show").isEmpty, "Turning Keep Next off forgets it")
    }

    // MARK: 5. Disk space for a batch

    func testABatchThatDoesNotFitWaitsInsteadOfFailing() {
        let gigabyte: Int64 = 1_024 * 1_024 * 1_024
        var budget = DownloadDiskBudget(freeBytes: 5 * gigabyte, inFlightRemainingBytes: 0)

        XCTAssertTrue(budget.admit(estimatedBytes: 2 * gigabyte))
        XCTAssertTrue(budget.admit(estimatedBytes: 2 * gigabyte))
        XCTAssertFalse(budget.admit(estimatedBytes: 2 * gigabyte), "No room beside the first two")
    }

    func testWithNothingInFlightADownloadIsNeverHeldOnAnEstimate() {
        let gigabyte: Int64 = 1_024 * 1_024 * 1_024
        var budget = DownloadDiskBudget(freeBytes: 2 * gigabyte, inFlightRemainingBytes: 0)

        // The estimate is a tier's ceiling: it is tried rather than refused.
        XCTAssertTrue(budget.admit(estimatedBytes: 10 * gigabyte))
        XCTAssertFalse(budget.admit(estimatedBytes: gigabyte))
    }

    func testWhatIsStillDownloadingCountsAgainstTheBudget() {
        let gigabyte: Int64 = 1_024 * 1_024 * 1_024
        var budget = DownloadDiskBudget(freeBytes: 4 * gigabyte, inFlightRemainingBytes: 3 * gigabyte)

        XCTAssertFalse(budget.admit(estimatedBytes: gigabyte))
        var roomy = DownloadDiskBudget(freeBytes: 10 * gigabyte, inFlightRemainingBytes: 0)
        XCTAssertTrue(roomy.admit(estimatedBytes: nil), "No estimate: nothing to hold it on")
    }

    // MARK: 6. A scheduled retry is not recovered early

    func testAFailureWithARetryComingIsLeftToTheBackOff() {
        let scheduled = DownloadRelaunchReconciler.Record(
            recordID: "srv:a", status: .failed, errorMessage: "Timed out", hasRetryEntry: true, retryScheduled: true
        )
        let exhausted = DownloadRelaunchReconciler.Record(
            recordID: "srv:b", status: .failed, errorMessage: "Timed out", hasRetryEntry: true, retryScheduled: false
        )

        let plan = DownloadRelaunchReconciler.plan(records: [scheduled, exhausted], tasks: [], alreadyRecovered: [])

        XCTAssertEqual(plan.recover, ["srv:b"])
    }

    // MARK: 7. A position saved during the sync is kept

    func testAPositionSavedWhileTheSyncWasInFlightStaysPending() throws {
        let container = try makeContainer()
        try insertRecord(in: container)
        let persistence = DownloadPersistence()
        persistence.setModelContainer(container)

        persistence.savePlaybackPosition(itemId: "item", serverID: "srv", positionTicks: 100)
        let reported = try XCTUnwrap(persistence.fetchPendingSync().first)
        // The report is in flight; the viewer keeps watching.
        persistence.savePlaybackPosition(itemId: "item", serverID: "srv", positionTicks: 200)
        persistence.clearSyncFlag(itemId: "item", serverID: "srv", reportedTicks: reported.positionTicks)
        persistence.flush()

        XCTAssertEqual(persistence.fetchPendingSync().map(\.positionTicks), [200])

        persistence.clearSyncFlag(itemId: "item", serverID: "srv", reportedTicks: 200)
        persistence.flush()
        XCTAssertTrue(persistence.fetchPendingSync().isEmpty)
    }

    // MARK: 8. Original downloads in flight at relaunch

    func testADownloadPastQueuedAtRelaunchKeepsItsOriginalCheck() {
        XCTAssertTrue(DownloadHandOff.originalVerifiedAfterRelaunch(storedStatus: .downloading))
        XCTAssertTrue(DownloadHandOff.originalVerifiedAfterRelaunch(storedStatus: .preparing))
        XCTAssertFalse(DownloadHandOff.originalVerifiedAfterRelaunch(storedStatus: .queued))
    }

    // MARK: 9. One context for status writes

    /// The failure path wrote `.failed` on the second context and then read
    /// the status on the main one, which still said `.downloading`, so a due
    /// retry was skipped. Written on the main context, the very next read
    /// sees it, and so does any other context.
    func testAStatusWriteIsSeenByTheNextReadOnEveryContext() throws {
        let container = try makeContainer()
        try insertRecord(in: container)

        DownloadRecordWriter.setStatus(itemId: "item", serverID: "srv", status: .failed, errorMessage: "x", in: container.mainContext)

        XCTAssertEqual(DownloadPersistence.record(itemId: "item", serverID: "srv", in: container.mainContext)?.status, .failed)
        XCTAssertEqual(DownloadPersistence.record(itemId: "item", serverID: "srv", in: ModelContext(container))?.status, .failed)
        XCTAssertEqual(DownloadManager.failedCount(in: container.mainContext), 1)
    }

    /// The second context still writes progress. A progress write from a
    /// context holding the record from before the status change must not
    /// put the old status back.
    func testAProgressWriteFromTheOtherContextLeavesTheStatusAlone() throws {
        let container = try makeContainer()
        try insertRecord(in: container)
        let persistence = DownloadPersistence()
        persistence.setModelContainer(container)
        persistence.updateProgress(itemId: "item", serverID: "srv", progress: 0.1, downloadedBytes: 10, totalBytes: 100)
        persistence.flush()

        DownloadRecordWriter.setStatus(itemId: "item", serverID: "srv", status: .queued, in: container.mainContext)
        persistence.updateProgress(itemId: "item", serverID: "srv", progress: 0.5, downloadedBytes: 50, totalBytes: 100)
        persistence.flush()

        let fresh = try XCTUnwrap(DownloadPersistence.record(itemId: "item", serverID: "srv", in: ModelContext(container)))
        XCTAssertEqual(fresh.status, .queued)
        XCTAssertEqual(fresh.downloadedBytes, 50)
    }

    func testCompletionIsWrittenOnTheMainContext() throws {
        let container = try makeContainer()
        try insertRecord(in: container)

        DownloadRecordWriter.markCompleted(
            itemId: "item", serverID: "srv", videoFileName: "video.mp4", totalBytes: 9, in: container.mainContext
        )

        let record = try XCTUnwrap(DownloadPersistence.record(itemId: "item", serverID: "srv", in: container.mainContext))
        XCTAssertEqual(record.status, .completed)
        XCTAssertEqual(record.videoFileName, "video.mp4")
        XCTAssertEqual(record.progress, 1)
        XCTAssertNotNil(record.dateCompleted)
    }

    // MARK: 12. Subtitle backfill

    func testTheSubtitleBackfillSkipsCompletedDownloadsAndAsksNothingOffline() {
        DownloadSubtitleCompletion.markComplete(recordID: "srv:done", defaults: defaults)
        let completed = DownloadSubtitleCompletion.completed(defaults: defaults)

        XCTAssertEqual(
            DownloadSubtitleCompletion.toCheck(recordIDs: ["srv:done", "srv:new"], completed: completed, isOnline: true),
            ["srv:new"]
        )
        XCTAssertEqual(
            DownloadSubtitleCompletion.toCheck(recordIDs: ["srv:done", "srv:new"], completed: completed, isOnline: false),
            []
        )
        DownloadSubtitleCompletion.forget(recordID: "srv:done", defaults: defaults)
        XCTAssertFalse(DownloadSubtitleCompletion.isComplete(recordID: "srv:done", defaults: defaults))
    }

    // MARK: 19. A finished download is never also Active

    func testAFinishedOrFailedDownloadIsNotActive() {
        XCTAssertFalse(DownloadListSections.isActive(status: .completed))
        XCTAssertFalse(DownloadListSections.isActive(status: .failed))
        XCTAssertTrue(DownloadListSections.isActive(status: .queued))
        XCTAssertTrue(DownloadListSections.isActive(status: .preparing))
        XCTAssertTrue(DownloadListSections.isActive(status: .downloading))
    }

    // MARK: 20. A second toast keeps its full time

    func testAnEarlierToastsTimerDoesNotClearALaterToast() {
        var current: String? = "Second"
        DownloadToastTiming.dismiss("First", from: &current)
        XCTAssertEqual(current, "Second")
        DownloadToastTiming.dismiss("Second", from: &current)
        XCTAssertNil(current)
    }
}
