import SwiftData
import XCTest
@testable import SashimiMobile

/// #995: downloads keyed or looked up under the wrong server, and state that
/// was lost when a legacy download's key changed. Real temp folders, real
/// SwiftData stores and a private UserDefaults suite; nothing touches the
/// app's own Documents or defaults.
@MainActor
final class DownloadsAuditKeyingTests: XCTestCase {
    private static let suiteName = "DownloadsAuditKeyingTests"
    private var defaults: UserDefaults!
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        defaults = try XCTUnwrap(UserDefaults(suiteName: Self.suiteName))
        defaults.removePersistentDomain(forName: Self.suiteName)
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DownloadsAuditKeyingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: Self.suiteName)
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func write(_ path: String, bytes: Int = 4) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: url)
    }

    // MARK: 1. One key, resolved to the active server

    /// A detail page opened from Home has no server id; the manager keys
    /// the download by the active server, so the button must look there.
    func testAScreenWithoutAServerIdUsesTheActiveServersKey() {
        XCTAssertEqual(DownloadRecordKey.make(itemId: "item", serverID: nil, activeServerID: "srv"), "srv:item")
        XCTAssertEqual(DownloadRecordKey.make(itemId: "item", serverID: "other", activeServerID: "srv"), "other:item")
        XCTAssertEqual(DownloadRecordKey.make(itemId: "item", serverID: nil, activeServerID: nil), "legacy:item")
    }

    func testEveryStoreSharesTheOneKey() {
        let record = DownloadedItem(itemId: "item", name: "n", itemType: .movie, quality: .high, serverID: "srv")
        XCTAssertEqual(record.recordID, "srv:item")
        XCTAssertEqual(DownloadRetryStore.key(itemId: "item", serverID: "srv"), record.recordID)
        XCTAssertEqual(DownloadRetryStore.key(itemId: "item", serverID: nil), "legacy:item")
        XCTAssertEqual(DownloadRecordKey.split("srv:item")?.itemId, "item")
        XCTAssertEqual(DownloadRecordKey.split("srv:item")?.serverID, "srv")
        XCTAssertNil(DownloadRecordKey.split("legacy:item")?.serverID)
    }

    // MARK: 2. Offline artwork for an unscoped page

    func testOfflineArtworkOfAnUnscopedPageIsFoundInTheActiveServersFolder() throws {
        try write("server-srv/item/backdrop.jpg")

        let found = DownloadFileManager.existingFile(
            named: ["backdrop.jpg"], itemId: "item", serverID: nil, activeServerID: "srv", root: root
        )

        XCTAssertEqual(found?.standardizedFileURL, root.appendingPathComponent("server-srv/item/backdrop.jpg").standardizedFileURL)
    }

    func testALegacyDownloadsArtworkIsStillFound() throws {
        try write("item/poster.jpg")

        let found = DownloadFileManager.existingFile(
            named: ["poster.jpg"], itemId: "item", serverID: nil, activeServerID: "srv", root: root
        )

        XCTAssertEqual(found?.standardizedFileURL, root.appendingPathComponent("item/poster.jpg").standardizedFileURL)
    }

    // MARK: 3. The Downloads row's poster is the saved one

    func testTheDownloadsRowUsesTheSavedSeriesPosterForAnEpisode() throws {
        try write("server-srv/ep/poster.jpg")
        try write("server-srv/ep/series_poster.jpg")
        try write("server-srv/movie/poster.jpg")

        XCTAssertEqual(
            DownloadArtwork.localPosterURL(itemId: "ep", serverID: "srv", isEpisode: true, root: root)?.lastPathComponent,
            "series_poster.jpg"
        )
        XCTAssertEqual(
            DownloadArtwork.localPosterURL(itemId: "movie", serverID: "srv", isEpisode: false, root: root)?.lastPathComponent,
            "poster.jpg"
        )
        XCTAssertNil(DownloadArtwork.localPosterURL(itemId: "none", serverID: "srv", isEpisode: false, root: root))
    }

    /// An episode's own poster.jpg is its 16:9 still: never shown in the
    /// portrait tile (the server's series poster is used instead).
    func testAnEpisodeNeverShowsItsOwnStillInTheDownloadsTile() throws {
        try write("server-srv/ep/poster.jpg")

        XCTAssertNil(DownloadArtwork.localPosterURL(itemId: "ep", serverID: "srv", isEpisode: true, root: root))
    }

    // MARK: 10. Rebinding a legacy download carries its state over

    /// Migration test: a legacy download's record ID changes when it is bound
    /// to the active server. Its encoding-audit, subtitle, recovery and size
    /// estimate entries move with it, and nothing else is touched.
    func testRebindingALegacyDownloadMovesEveryKeyedStore() {
        defaults.set(["legacy:item", "srv:keep"], forKey: DownloadEncodingAudit.fixedRecordsKey)
        defaults.set(["legacy:item"], forKey: DownloadSubtitleCompletion.defaultsKey)
        defaults.set(["legacy:item"], forKey: DownloadSubtitlesOnServer.defaultsKey)
        defaults.set(["legacy:item"], forKey: DownloadArtworkCompletion.defaultsKey)
        defaults.set(["legacy:item", "legacy:other"], forKey: DownloadManager.recoveredKey)
        let input = DownloadEstimateInput(quality: "high", runTimeTicks: 42, sourceBitrate: 7, sourceVideoBitrate: 6)
        DownloadEstimateStore.set(input, recordID: "legacy:item", defaults: defaults)
        DownloadOwner.set("u1", recordID: "legacy:item", defaults: defaults)

        DownloadKeyMigration.rebindLegacy(itemId: "item", to: "srv", defaults: defaults)

        XCTAssertEqual(Set(defaults.stringArray(forKey: DownloadEncodingAudit.fixedRecordsKey) ?? []), ["srv:item", "srv:keep"])
        XCTAssertEqual(defaults.stringArray(forKey: DownloadSubtitleCompletion.defaultsKey), ["srv:item"])
        XCTAssertEqual(defaults.stringArray(forKey: DownloadSubtitlesOnServer.defaultsKey), ["srv:item"])
        XCTAssertEqual(defaults.stringArray(forKey: DownloadArtworkCompletion.defaultsKey), ["srv:item"])
        XCTAssertEqual(Set(defaults.stringArray(forKey: DownloadManager.recoveredKey) ?? []), ["srv:item", "legacy:other"])
        XCTAssertEqual(DownloadEstimateStore.input(recordID: "srv:item", defaults: defaults), input)
        XCTAssertNil(DownloadEstimateStore.input(recordID: "legacy:item", defaults: defaults))
        XCTAssertEqual(DownloadOwner.userID(recordID: "srv:item", defaults: defaults), "u1")
        XCTAssertNil(DownloadOwner.userID(recordID: "legacy:item", defaults: defaults))
    }

    func testARebindKeepsTheRetryCountAndSchedule() {
        let store = DownloadRetryStore(defaults: defaults)
        let now = Date(timeIntervalSince1970: 1_000)
        store.recordFailure(itemId: "item", serverID: nil, kind: .transient, now: now)
        store.recordFailure(itemId: "item", serverID: nil, kind: .transient, now: now)

        store.rebind(itemId: "item", to: "srv")

        XCTAssertNil(store.entry(itemId: "item", serverID: nil))
        let moved = store.entry(itemId: "item", serverID: "srv")
        XCTAssertEqual(moved?.failures, 2)
        XCTAssertEqual(moved?.serverID, "srv")
        XCTAssertEqual(moved?.nextRetryAt, now.addingTimeInterval(DownloadRetryPolicy.delays[1]))
        // And it is persisted that way.
        XCTAssertEqual(DownloadRetryStore(defaults: defaults).entry(itemId: "item", serverID: "srv")?.failures, 2)
    }

    // MARK: 17. A nil server id is a legacy record, never another server's

    func testAnUnscopedLookupNeverReturnsAnotherServersRecord() throws {
        let container = try ModelContainer(
            for: DownloadedItem.self, DownloadedSubtitle.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        context.insert(DownloadedItem(itemId: "item", name: "B's", itemType: .movie, quality: .low, serverID: "serverB"))
        try context.save()

        XCTAssertNil(DownloadPersistence.record(itemId: "item", serverID: nil, in: context))
        XCTAssertEqual(DownloadPersistence.record(itemId: "item", serverID: "serverB", in: context)?.name, "B's")

        context.insert(DownloadedItem(itemId: "item", name: "legacy", itemType: .movie, quality: .low))
        try context.save()
        XCTAssertEqual(DownloadPersistence.record(itemId: "item", serverID: nil, in: context)?.name, "legacy")
    }

    // MARK: 18. Offline season lists: one show, one server

    func testAnOfflineSeasonListKeepsToItsShowAndServer() {
        func episode(_ id: String, series: String?, name: String?, server: String?) -> DownloadedItem {
            DownloadedItem(
                itemId: id, name: id, itemType: .episode, quality: .high, serverID: server,
                seriesName: name, seasonNumber: 1, episodeNumber: Int(id.dropFirst()) ?? 0, seriesId: series
            )
        }
        let records = [
            episode("e2", series: "show", name: "Show", server: "srv"),
            episode("e1", series: "show", name: "Show", server: "srv"),
            episode("e3", series: "show", name: "Show", server: "otherServer"),
            episode("e4", series: "remake", name: "Show", server: "srv"), // Same name, other show.
            episode("e5", series: nil, name: "Show", server: nil), // Old record: no series id.
            episode("e6", series: nil, name: "Other", server: nil)
        ]

        let shown = OfflineSeriesEpisodes.episodes(in: records, seriesId: "show", seriesName: "Show", serverID: "srv")

        XCTAssertEqual(shown.map(\.itemId), ["e1", "e2", "e5"])
    }
}
