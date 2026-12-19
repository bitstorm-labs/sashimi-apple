import XCTest
@testable import SashimiMobile

/// Download file paths are built from strings the server sends (item ids, a
/// subtitle track's language or title, the file's suggested name). None of
/// them may place a file outside its item's folder or create folders.
final class DownloadFileManagerPathTests: XCTestCase {
    private func isInside(_ url: URL, _ directory: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix(directory.standardizedFileURL.path + "/")
    }

    func testASubtitleTrackNameCannotLeaveTheSubtitlesFolder() {
        let folder = DownloadFileManager.subtitlesDirectory(for: "abc123", serverID: "srv")
        for language in ["../../../escape", "Spanish / Forced", "..", "a\\b", "日本語"] {
            let path = DownloadFileManager.subtitlePath(for: "abc123", index: 3, language: language, serverID: "srv")
            XCTAssertTrue(isInside(path, folder), language)
            XCTAssertEqual(path.deletingLastPathComponent().standardizedFileURL.path, folder.standardizedFileURL.path,
                           "\(language): no subfolder either")
        }
        XCTAssertEqual(DownloadFileManager.subtitleFileName(index: 2, language: "eng"), "2_eng.vtt")
    }

    func testAnItemIdIsAlwaysExactlyOneFolderUnderItsServer() {
        // Compared as paths: a directory URL may or may not carry a trailing slash.
        let root = DownloadFileManager.downloadsRoot.standardizedFileURL.path
        let serverFolder = DownloadFileManager.downloadsRoot.appendingPathComponent("server-srv").standardizedFileURL.path
        for itemId in ["..", "../..", "a/../../b", ".", "a/b"] {
            let scoped = DownloadFileManager.itemDirectory(for: itemId, serverID: "srv").standardizedFileURL
            XCTAssertEqual(scoped.deletingLastPathComponent().path, serverFolder, itemId)
            let legacy = DownloadFileManager.itemDirectory(for: itemId).standardizedFileURL
            XCTAssertEqual(legacy.deletingLastPathComponent().path, root, itemId)
        }
    }

    func testRealIdsKeepTheirFolderNames() {
        let id = "0123456789abcdef0123456789abcdef"
        XCTAssertEqual(DownloadFileManager.itemDirectory(for: id, serverID: id).path,
                       DownloadFileManager.downloadsRoot.appendingPathComponent("server-\(id)/\(id)").path)
        XCTAssertEqual(DownloadFileManager.itemDirectory(for: "12345").lastPathComponent, "12345")
    }

    func testOnlyAPlainExtensionIsTaken() {
        XCTAssertEqual(DownloadFileManager.safeExtension("mkv"), "mkv")
        XCTAssertEqual(DownloadFileManager.safeExtension("MP4"), "mp4")
        XCTAssertEqual(DownloadFileManager.safeExtension(nil), "mp4")
        XCTAssertEqual(DownloadFileManager.safeExtension(""), "mp4")
        XCTAssertEqual(DownloadFileManager.safeExtension("../../x"), "mp4")
        XCTAssertEqual(DownloadFileManager.safeExtension("averyverylongextension"), "mp4")
        let video = DownloadFileManager.videoPath(for: "abc", container: "../../x", serverID: "srv")
        XCTAssertEqual(video.lastPathComponent, "video.mp4")
    }

    func testAStoredSubtitleNameOutsideTheFolderIsNotUsed() {
        XCTAssertNil(DownloadFileManager.storedSubtitleURL(fileName: "../../../escape.vtt", itemId: "abc", serverID: "srv"))
        // Written by an earlier version: still inside, still played.
        XCTAssertNotNil(DownloadFileManager.storedSubtitleURL(fileName: "3_Spanish / Forced.vtt", itemId: "abc", serverID: "srv"))
        XCTAssertNotNil(DownloadFileManager.storedSubtitleURL(fileName: "2_eng.vtt", itemId: "abc", serverID: "srv"))
    }
}
