import XCTest
@testable import SashimiMobile

/// `DownloadPoster` shows the poster saved with a download before it asks
/// the server, so the lookup's order is what an offline Downloads list shows.
final class OfflineImageHelperTests: XCTestCase {
    private let itemId = "offline-image-helper-\(UUID().uuidString)"
    private let serverID = "offline-image-helper-server"

    override func tearDown() {
        try? FileManager.default.removeItem(at: DownloadFileManager.itemDirectory(for: itemId, serverID: serverID))
        super.tearDown()
    }

    private func save(_ fileName: String) throws {
        let directory = DownloadFileManager.itemDirectory(for: itemId, serverID: serverID)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data([0]).write(to: directory.appendingPathComponent(fileName))
    }

    func testNoSavedPosterMeansTheServerCopyIsUsed() {
        XCTAssertNil(OfflineImageHelper.posterURL(for: itemId, serverID: serverID))
    }

    func testAnEpisodeShowsTheSeriesPosterOverItsOwnStill() throws {
        try save("poster.jpg")
        try save("series_poster.jpg")
        XCTAssertEqual(
            OfflineImageHelper.posterURL(for: itemId, serverID: serverID)?.lastPathComponent,
            "series_poster.jpg"
        )
    }

    func testAMovieShowsItsOwnPoster() throws {
        try save("poster.jpg")
        XCTAssertEqual(
            OfflineImageHelper.posterURL(for: itemId, serverID: serverID)?.lastPathComponent,
            "poster.jpg"
        )
    }
}
