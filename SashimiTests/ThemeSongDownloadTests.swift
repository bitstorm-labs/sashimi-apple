import AVFoundation
import XCTest
@testable import Sashimi

/// A theme costs one request per visit (#942). Handed the server URL,
/// AVPlayer fetched it three times (a two-byte probe, the whole file, then
/// its tail), so the player now downloads it once and plays a local file.
@MainActor
final class ThemeSongDownloadTests: XCTestCase {
    override func setUp() {
        super.setUp()
        JellyfinRouteStub.reset()
        PlaybackSettings.shared.playThemeSongs = true
    }

    override func tearDown() {
        JellyfinRouteStub.reset()
        super.tearDown()
    }

    private func stubSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [JellyfinRouteStub.self]
        return URLSession(configuration: configuration)
    }

    /// The download is one GET, and the file holds the whole theme under an
    /// extension AVPlayer can open (Plex theme paths have none).
    func testDownloadIsOneRequestToAPlayableFile() async throws {
        let body = String(repeating: "x", count: 4096)
        JellyfinRouteStub.routes["GET /library/metadata/7/theme/9"] = (200, body)
        let url = try XCTUnwrap(URL(string: "https://plex.example:32400/library/metadata/7/theme/9?X-Plex-Token=t"))

        let downloaded = await ThemeSongDownload.localCopy(of: url, session: stubSession())
        let file = try XCTUnwrap(downloaded)
        XCTAssertTrue(file.isFileURL)
        XCTAssertEqual(file.pathExtension, "mp3")
        XCTAssertEqual(try Data(contentsOf: file), Data(body.utf8))
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/library/metadata/7/theme/9").count, 1)
    }

    func testFailedDownloadIsSilence() async throws {
        JellyfinRouteStub.routes["GET /theme.mp3"] = (404, "")
        let url = try XCTUnwrap(URL(string: "https://jellyfin.example/theme.mp3"))
        let file = await ThemeSongDownload.localCopy(of: url, session: stubSession())
        XCTAssertNil(file)
    }

    func testFileExtensionFollowsTheResponseType() throws {
        let plexPath = try XCTUnwrap(URL(string: "https://plex.example/library/metadata/7/theme/9"))
        let jellyfinPath = try XCTUnwrap(URL(string: "https://jellyfin.example/Audio/1/stream.mp3"))
        func response(_ mime: String?) -> URLResponse {
            URLResponse(url: plexPath, mimeType: mime, expectedContentLength: 0, textEncodingName: nil)
        }
        XCTAssertEqual(ThemeSongDownload.fileExtension(response("audio/mpeg"), plexPath), "mp3")
        XCTAssertEqual(ThemeSongDownload.fileExtension(response("audio/x-m4a"), plexPath), "m4a")
        XCTAssertEqual(ThemeSongDownload.fileExtension(response(nil), jellyfinPath), "mp3")
        XCTAssertEqual(ThemeSongDownload.fileExtension(response(nil), plexPath), "mp3")
    }

    /// One visit, drilling into a season (a second detail screen for the same
    /// show): one download, and the player opens the local copy.
    func testOneVisitDownloadsTheThemeOnceAndPlaysTheLocalCopy() async throws {
        let player = ThemeSongPlayer(timings: ThemeSongTimings(startDelay: 0))
        player.isOtherAudioPlaying = { false }
        player.resolver = { _ in "theme-id" }
        player.urlBuilder = { _ in URL(string: "https://plex.example/library/metadata/7/theme/9") }
        let local = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("theme-test.mp3")
        var downloads: [URL] = []
        player.localCopy = { url in downloads.append(url); return local }

        player.showAppeared(seriesId: "show-1")
        player.showAppeared(seriesId: "show-1") // the season screen, same visit
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(downloads.count, 1)
        let asset = try XCTUnwrap(player.playerForTest?.currentItem?.asset as? AVURLAsset)
        XCTAssertEqual(asset.url, local, "the player opens the downloaded file, not the server URL")
        player.stopForPlayback()
    }
}
