import XCTest
@testable import SashimiMobile

/// The pure decisions behind the background-session delegate callbacks, the
/// button's progress key and the offline artwork lookup. The delegate wiring
/// itself (task map, SwiftData) needs a live background session and is
/// covered by the helpers it calls.
@MainActor
final class DownloadDelegateAndKeyTests: XCTestCase {
    private func response(status: Int, url: String = "https://example.test/Videos/1/stream.mkv",
                          headers: [String: String]? = nil) -> HTTPURLResponse {
        HTTPURLResponse(url: URL(string: url)!, statusCode: status, httpVersion: nil, headerFields: headers)!
    }

    // MARK: - HTTP guard

    /// Regression guard: a 4xx/5xx page delivered as the "downloaded" file must be
    /// reported as a failure, not moved into place as video.
    func testANonSuccessResponseIsAFailureAndASuccessIsNot() {
        XCTAssertEqual(DownloadManager.failedHTTPStatus(of: response(status: 404)), 404)
        XCTAssertEqual(DownloadManager.failedHTTPStatus(of: response(status: 500)), 500)
        XCTAssertEqual(DownloadManager.failedHTTPStatus(of: response(status: 403)), 403)
        XCTAssertNil(DownloadManager.failedHTTPStatus(of: response(status: 200)))
        XCTAssertNil(DownloadManager.failedHTTPStatus(of: response(status: 206)))
        XCTAssertNil(DownloadManager.failedHTTPStatus(of: nil), "no response yet is not a failure")
        XCTAssertNil(DownloadManager.failedHTTPStatus(of: URLResponse(
            url: URL(string: "file:///x")!, mimeType: nil, expectedContentLength: 0, textEncodingName: nil)))
    }

    func testAHardHTTPFailureIsNotRetriedButAServerErrorIs() {
        XCTAssertEqual(DownloadRetryPolicy.classify(httpStatusCode: 404), .permanent)
        XCTAssertEqual(DownloadRetryPolicy.classify(httpStatusCode: 503), .transient)
    }

    // MARK: - Extension handling

    func testTheFileExtensionComesFromTheServersName() {
        XCTAssertEqual(DownloadManager.fileExtension(of: response(status: 200)), "mkv")
        let named = response(status: 200, url: "https://example.test/Videos/1/stream",
                             headers: ["Content-Disposition": "attachment; filename=\"movie.MP4\""])
        XCTAssertEqual(DownloadManager.fileExtension(of: named), "mp4", "lowercased")
    }

    func testAMissingOrUnsafeExtensionFallsBackToMP4() {
        XCTAssertEqual(DownloadManager.fileExtension(of: nil), "mp4")
        XCTAssertEqual(DownloadManager.fileExtension(of: response(status: 200, url: "https://example.test/Videos/1/stream")), "mp4")
        let hostile = response(status: 200, url: "https://example.test/Videos/1/stream",
                               headers: ["Content-Disposition": "attachment; filename=\"a.mp4/../../x\""])
        let ext = DownloadManager.fileExtension(of: hostile)
        XCTAssertFalse(ext.contains("/"))
        XCTAssertFalse(ext.contains("."))
    }

    // MARK: - Progress key

    /// A button with no server ID asks the manager for the active server's
    /// download, so it must read progress under that server's key. The
    /// "legacy:" form never matches a record queued after the multi-server
    /// migration, and the ring stayed empty.
    func testAnUnscopedButtonReadsProgressUnderTheActiveServer() {
        XCTAssertEqual(DownloadRecordKey.make(itemId: "item", serverID: nil, activeServerID: "srv"), "srv:item")
        XCTAssertEqual(DownloadRecordKey.make(itemId: "item", serverID: "other", activeServerID: "srv"), "other:item")
        XCTAssertEqual(DownloadRecordKey.make(itemId: "item", serverID: nil, activeServerID: nil), "legacy:item")
    }

    /// A legacy record (no server) in flight publishes under "legacy:item"; a
    /// button on a page with no server id resolves the active server and must
    /// still find it.
    func testALegacyRecordsProgressIsStillFound() {
        let legacy = DownloadedItem(itemId: "item", name: "Episode", itemType: .episode, quality: .high)
        legacy.serverID = nil
        XCTAssertEqual(
            DownloadRecordKey.progressKey(record: legacy, itemId: "item", serverID: nil, activeServerID: "srv"),
            "legacy:item"
        )
        let scoped = DownloadedItem(itemId: "item", name: "Episode", itemType: .episode, quality: .high)
        scoped.serverID = "srv"
        XCTAssertEqual(
            DownloadRecordKey.progressKey(record: scoped, itemId: "item", serverID: nil, activeServerID: "srv"),
            "srv:item"
        )
        XCTAssertEqual(
            DownloadRecordKey.progressKey(record: nil, itemId: "item", serverID: nil, activeServerID: "srv"),
            "srv:item"
        )
    }

    // MARK: - Offline artwork

    private func makeItemFolder(itemId: String, serverID: String?, files: [String]) throws -> URL {
        let dir = DownloadFileManager.itemDirectory(for: itemId, serverID: serverID)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for file in files {
            XCTAssertTrue(FileManager.default.createFile(atPath: dir.appendingPathComponent(file).path, contents: Data([1])))
        }
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
            if let serverID {
                try? FileManager.default.removeItem(
                    at: DownloadFileManager.downloadsRoot.appendingPathComponent("server-\(DownloadFileManager.safePathComponent(serverID))"))
            }
        }
        return dir
    }

    func testAnExplicitServerIDNeverReadsAnotherServersFolder() throws {
        let itemId = "artwork-\(UUID().uuidString)"
        _ = try makeItemFolder(itemId: itemId, serverID: "test-server-a-\(itemId)", files: ["poster.jpg"])

        XCTAssertNil(OfflineImageHelper.thumbnailURL(for: itemId, serverID: "test-server-b-\(itemId)"))
        XCTAssertNotNil(OfflineImageHelper.thumbnailURL(for: itemId, serverID: "test-server-a-\(itemId)"))
    }

    func testTheLegacyFolderWinsWhenItExists() throws {
        let itemId = "artwork-\(UUID().uuidString)"
        let legacy = try makeItemFolder(itemId: itemId, serverID: nil, files: ["poster.jpg"])
        _ = try makeItemFolder(itemId: itemId, serverID: "test-server-\(itemId)", files: ["poster.jpg"])

        XCTAssertEqual(OfflineImageHelper.thumbnailURL(for: itemId)?.standardizedFileURL,
                       legacy.appendingPathComponent("poster.jpg").standardizedFileURL)
    }
}
