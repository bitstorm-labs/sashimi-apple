import XCTest
@testable import SashimiMobile

/// #995: work that ran in `body` (a folder walk, free-space and defaults
/// reads, O(n^2) scans) now runs once per change; these cover the helpers
/// that compute what is cached.
@MainActor
final class DownloadsAuditRenderPathTests: XCTestCase {
    func testTheStorageSummaryAddsUpTheDownloadsFolder() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DownloadsAuditRenderPathTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for (path, size) in [("server-srv/a/video.mp4", 1_000), ("server-srv/a/subtitles/1_eng.vtt", 24), ("b/video.mp4", 500)] {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 0, count: size).write(to: url)
        }

        let summary = DownloadStorageSummary.compute(root: root)

        XCTAssertEqual(summary.usedBytes, 1_524)
        XCTAssertGreaterThan(summary.availableBytes, 0)
    }

    private func entry(
        _ itemId: String,
        type: ItemType = .episode,
        series: String? = "show",
        seriesName: String? = "Show",
        server: String? = "srv",
        season: Int? = 1,
        episode: Int? = nil,
        position: Int64 = 0
    ) -> OfflineEntry {
        let record = DownloadedItem(
            itemId: itemId, name: itemId, itemType: type, quality: .high, serverID: server,
            seriesName: type == .episode ? seriesName : nil, seasonNumber: season,
            episodeNumber: episode, runTimeTicks: 1_000, seriesId: type == .episode ? series : nil
        )
        record.lastPlaybackPositionTicks = position
        return OfflineEntry(record)
    }

    func testTheOfflineIndexGroupsAndOrdersShowsOnce() {
        let entries = [
            entry("b3", series: "b", seriesName: "Bravo", episode: 3),
            entry("a2", series: "a", seriesName: "alpha", episode: 2),
            entry("b1", series: "b", seriesName: "Bravo", episode: 1, position: 1_000),
            entry("a1", series: "a", seriesName: "alpha", episode: 1, position: 500),
            entry("bx", series: "b", seriesName: "Bravo", season: nil, episode: nil),
            entry("m", type: .movie),
            entry("b1other", series: "b", seriesName: "Bravo", server: "other", episode: 1)
        ]

        let index = OfflineLibraryIndex(entries: entries)

        XCTAssertEqual(index.shows.map(\.name), ["alpha", "Bravo", "Bravo"])
        XCTAssertEqual(index.showsByKey["srv:b"]?.episodes.map(\.itemId), ["b1", "b3", "bx"])
        XCTAssertEqual(index.showsByKey["other:b"]?.episodes.map(\.itemId), ["b1other"])
        XCTAssertEqual(index.movies.map(\.itemId), ["m"])
        XCTAssertEqual(index.continueWatching.map(\.itemId), ["a1"])
        // Bravo: b1 watched, so b3; alpha is in progress (Continue Watching).
        XCTAssertEqual(index.nextUp.map(\.itemId), ["b3"])
    }

    /// Hundreds of downloads: the index is built in well under a frame's
    /// worth of a second per hundred (the old per-body scans were quadratic).
    func testTheOfflineIndexScalesToHundredsOfDownloads() {
        let entries = (0..<1_000).map { entry("e\($0)", series: "s\($0 % 40)", seriesName: "S\($0 % 40)", episode: $0) }

        let start = Date()
        let index = OfflineLibraryIndex(entries: entries)

        XCTAssertEqual(index.shows.count, 40)
        XCTAssertEqual(index.shows.reduce(0) { $0 + $1.episodes.count }, 1_000)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }
}
