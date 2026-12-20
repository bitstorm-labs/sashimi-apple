import SwiftData
import XCTest
@testable import SashimiMobile

/// #989: after the downloads store is set aside, the list is rebuilt from
/// the folders on disk. Real temp directories and a real SwiftData store;
/// the app's own Documents and defaults are never touched.
@MainActor
final class DownloadLibraryRebuilderTests: XCTestCase {
    private static let suiteName = "DownloadLibraryRebuilderTests"
    private var defaults: UserDefaults!
    private var root: URL!
    private var container: ModelContainer!

    override func setUpWithError() throws {
        try super.setUpWithError()
        defaults = try XCTUnwrap(UserDefaults(suiteName: Self.suiteName))
        defaults.removePersistentDomain(forName: Self.suiteName)
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DownloadLibraryRebuilderTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        container = try ModelContainer(
            for: DownloadedItem.self, DownloadedSubtitle.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: Self.suiteName)
        try? FileManager.default.removeItem(at: root)
        container = nil
        try super.tearDownWithError()
    }

    private func write(_ path: String, bytes: Int = 10) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: bytes).write(to: url)
    }

    /// Every file under the root with its size: what must survive untouched.
    private func snapshot() -> [String: Int] {
        var files: [String: Int] = [:]
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey])
        while let url = enumerator?.nextObject() as? URL {
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
               (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == false {
                files[url.path.replacingOccurrences(of: root.path, with: "")] = size
            }
        }
        return files
    }

    private func records() throws -> [DownloadedItem] {
        try container.mainContext.fetch(FetchDescriptor<DownloadedItem>()).sorted { $0.recordID < $1.recordID }
    }

    private func makeLayout() throws {
        // A server-scoped episode with artwork and subtitles.
        try write("server-srv/ep1/video.mp4", bytes: 1_000)
        try write("server-srv/ep1/poster.jpg")
        try write("server-srv/ep1/series_poster.jpg")
        try write("server-srv/ep1/backdrop.jpg")
        try write("server-srv/ep1/subtitles/3_eng.vtt")
        try write("server-srv/ep1/subtitles/1_spa.vtt")
        // A transcode saved as .mkv.
        try write("server-srv/mov/video.mkv", bytes: 500)
        // An unfinished download: artwork, no video yet.
        try write("server-srv/partial/poster.jpg")
        // A legacy download from before multi-server.
        try write("old/video.mp4", bytes: 300)
    }

    // MARK: Scanning

    func testTheScanFindsEveryFinishedDownloadServerScopedAndLegacy() throws {
        try makeLayout()

        let found = DownloadLibraryRebuilder.scan(root: root, knownServerIDs: ["srv"])

        XCTAssertEqual(found.map(\.recordID), ["legacy:old", "srv:ep1", "srv:mov"])
        let episode = try XCTUnwrap(found.first { $0.itemId == "ep1" })
        XCTAssertEqual(episode.serverID, "srv")
        XCTAssertEqual(episode.videoFileName, "video.mp4")
        XCTAssertEqual(episode.posterFileName, "poster.jpg")
        XCTAssertEqual(episode.backdropFileName, "backdrop.jpg")
        XCTAssertEqual(episode.subtitles.map(\.index), [1, 3])
        XCTAssertEqual(episode.subtitles.map(\.language), ["spa", "eng"])
        XCTAssertEqual(episode.totalBytes, 1_050)
        XCTAssertEqual(found.first { $0.itemId == "mov" }?.videoFileName, "video.mkv")
        XCTAssertNil(found.first { $0.itemId == "old" }?.serverID)
    }

    func testAServerFolderMapsBackToTheSavedServersId() throws {
        // Folder names are path-safe copies of the server id.
        try write("server-a_b/item/video.mp4")

        XCTAssertEqual(DownloadLibraryRebuilder.scan(root: root, knownServerIDs: ["a/b"]).first?.serverID, "a/b")
        XCTAssertEqual(DownloadLibraryRebuilder.scan(root: root, knownServerIDs: []).first?.serverID, "a_b")
    }

    func testSubtitleFileNamesParse() {
        XCTAssertEqual(DownloadLibraryRebuilder.subtitle(fileName: "12_pt_BR.vtt")?.index, 12)
        XCTAssertEqual(DownloadLibraryRebuilder.subtitle(fileName: "12_pt_BR.vtt")?.language, "pt_BR")
        XCTAssertNil(DownloadLibraryRebuilder.subtitle(fileName: "notes.txt"))
        XCTAssertNil(DownloadLibraryRebuilder.subtitle(fileName: "x_eng.vtt"))
    }

    func testAMissingDownloadsFolderFindsNothing() {
        XCTAssertTrue(DownloadLibraryRebuilder.scan(root: root.appendingPathComponent("nope")).isEmpty)
    }

    // MARK: Rebuilding

    func testTheRebuildRestoresAPlayableRecordForEachDownloadAndMovesNoFile() throws {
        try makeLayout()
        let before = snapshot()

        let created = DownloadLibraryRebuilder.rebuild(
            root: root, knownServerIDs: ["srv"], in: container.mainContext, defaults: defaults
        )

        XCTAssertEqual(created, ["legacy:old", "srv:ep1", "srv:mov"])
        XCTAssertEqual(snapshot(), before, "Nothing on disk is moved, renamed or deleted")
        let rebuilt = try records()
        XCTAssertEqual(rebuilt.map(\.recordID), created)
        for record in rebuilt {
            XCTAssertEqual(record.status, .completed)
            XCTAssertNotNil(record.videoFileName)
            XCTAssertNotNil(record.dateCompleted)
        }
        let episode = try XCTUnwrap(rebuilt.first { $0.itemId == "ep1" })
        XCTAssertEqual(episode.subtitles.map(\.subtitleIndex).sorted(), [1, 3])
        XCTAssertEqual(episode.posterFileName, "poster.jpg")
        XCTAssertEqual(episode.totalBytes, 1_050)
        // The rebuilt record resolves to the file that is really there.
        let video = try XCTUnwrap(rebuilt.first { $0.itemId == "mov" })
        XCTAssertEqual(
            DownloadFileManager.itemDirectory(for: video.itemId, serverID: video.serverID, root: root)
                .appendingPathComponent(try XCTUnwrap(video.videoFileName)).lastPathComponent,
            "video.mkv"
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("server-srv/mov/video.mkv").path))
        // Not offered for re-download as a pre-#585 file, and waiting for metadata.
        XCTAssertFalse(DownloadEncodingAudit.needsRedownload(
            quality: episode.downloadQuality, isComplete: true, recordID: episode.recordID,
            fixedRecordIDs: DownloadEncodingAudit.fixedRecordIDs(defaults: defaults)
        ))
        XCTAssertEqual(Set(defaults.stringArray(forKey: DownloadLibraryRebuilder.needsMetadataKey) ?? []), Set(created))
    }

    func testARecordThatAlreadyExistsIsNotDuplicated() throws {
        try makeLayout()
        let kept = DownloadedItem(itemId: "ep1", name: "Pilot", itemType: .episode, quality: .low, serverID: "srv")
        kept.status = .completed
        container.mainContext.insert(kept)
        try container.mainContext.save()

        let created = DownloadLibraryRebuilder.rebuild(
            root: root, knownServerIDs: ["srv"], in: container.mainContext, defaults: defaults
        )

        XCTAssertEqual(created, ["legacy:old", "srv:mov"])
        let all = try records()
        XCTAssertEqual(all.filter { $0.itemId == "ep1" }.map(\.name), ["Pilot"])
        // Run again: nothing new.
        XCTAssertTrue(DownloadLibraryRebuilder.rebuild(
            root: root, knownServerIDs: ["srv"], in: container.mainContext, defaults: defaults
        ).isEmpty)
        XCTAssertEqual(try records().count, 3)
    }

    // MARK: Metadata

    private static func item(_ id: String, name: String, type: ItemType) -> BaseItemDto {
        BaseItemDto(
            id: id, name: name, type: type,
            seriesName: type == .episode ? "The Show" : nil, seriesId: type == .episode ? "series" : nil,
            seasonId: nil, parentId: nil, indexNumber: 4, parentIndexNumber: 2,
            overview: "o", runTimeTicks: 99, userData: nil,
            imageTags: nil, backdropImageTags: nil, parentBackdropImageTags: nil,
            primaryImageAspectRatio: nil, mediaType: nil, libraryName: nil, productionYear: 2020,
            communityRating: nil, officialRating: nil, genres: nil, taglines: nil,
            people: nil, criticRating: nil, premiereDate: nil, chapters: nil,
            path: nil, remoteTrailers: nil, localTrailerCount: nil, mediaStreams: nil
        )
    }

    func testOnlineTheRealMetadataReplacesThePlaceholder() async throws {
        try makeLayout()
        DownloadLibraryRebuilder.rebuild(root: root, knownServerIDs: ["srv"], in: container.mainContext, defaults: defaults)
        var asked: [String] = []

        await DownloadLibraryRebuilder.fillMetadata(in: container.mainContext, defaults: defaults) { serverID, itemId in
            asked.append(DownloadRecordKey.make(itemId: itemId, serverID: serverID))
            return Self.item(itemId, name: "Real \(itemId)", type: itemId == "ep1" ? .episode : .movie)
        }

        XCTAssertEqual(Set(asked), ["legacy:old", "srv:ep1", "srv:mov"])
        let episode = try XCTUnwrap(try records().first { $0.itemId == "ep1" })
        XCTAssertEqual(episode.name, "Real ep1")
        XCTAssertEqual(episode.itemType, .episode)
        XCTAssertEqual(episode.seriesName, "The Show")
        XCTAssertEqual(episode.seasonNumber, 2)
        XCTAssertEqual(episode.episodeNumber, 4)
        XCTAssertEqual(episode.seriesId, "series")
        XCTAssertEqual(episode.status, .completed)
        XCTAssertNil(defaults.stringArray(forKey: DownloadLibraryRebuilder.needsMetadataKey))
    }

    private struct Offline: Error {}

    /// Offline the record stays as rebuilt (still plays) and waits; an item
    /// the server no longer has keeps its placeholder and stops waiting.
    func testOfflineTheRecordStaysUsableAndKeepsWaiting() async throws {
        try makeLayout()
        DownloadLibraryRebuilder.rebuild(root: root, knownServerIDs: ["srv"], in: container.mainContext, defaults: defaults)

        await DownloadLibraryRebuilder.fillMetadata(in: container.mainContext, defaults: defaults) { _, itemId in
            if itemId == "mov" { throw JellyfinError.httpError(statusCode: 404) }
            throw Offline()
        }

        let all = try records()
        XCTAssertEqual(all.count, 3)
        XCTAssertTrue(all.allSatisfy { $0.isComplete && $0.videoFileName != nil })
        XCTAssertEqual(
            Set(defaults.stringArray(forKey: DownloadLibraryRebuilder.needsMetadataKey) ?? []),
            ["legacy:old", "srv:ep1"]
        )
    }
}
