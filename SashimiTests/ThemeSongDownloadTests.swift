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
        ThemeSongDownload.makeSession(protocolClasses: [JellyfinRouteStub.self])
    }

    /// Theme URLs carry a token: the download keeps nothing on disk (#942,
    /// review I3), unlike `URLSession.shared` and its `URLCache.shared`.
    func testTheDownloadSessionCachesNothing() {
        let configuration = ThemeSongDownload.session.configuration
        XCTAssertNil(configuration.urlCache)
        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertEqual(configuration.requestCachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertFalse(ThemeSongDownload.session === URLSession.shared)
    }

    /// The download is one GET to a file of its own, under an extension
    /// AVPlayer can open (Plex theme paths have none).
    func testDownloadIsOneRequestToAPlayableFile() async throws {
        let body = String(repeating: "x", count: 4096)
        JellyfinRouteStub.routes["GET /library/metadata/7/theme/9"] = (200, body)
        let url = try XCTUnwrap(URL(string: "https://plex.example:32400/library/metadata/7/theme/9?X-Plex-Token=t"))

        let downloaded = await ThemeSongDownload.playableURL(for: url, session: stubSession())
        let file = try XCTUnwrap(downloaded)
        defer { ThemeSongDownload.discard(file) }
        XCTAssertTrue(file.isFileURL)
        XCTAssertEqual(file.pathExtension, "mp3")
        XCTAssertEqual(try Data(contentsOf: file), Data(body.utf8))
        XCTAssertEqual(JellyfinRouteStub.requests("GET", "/library/metadata/7/theme/9").count, 1)
    }

    func testHTTPErrorIsSilence() async throws {
        JellyfinRouteStub.routes["GET /theme.mp3"] = (404, "")
        let url = try XCTUnwrap(URL(string: "https://jellyfin.example/theme.mp3"))
        let file = await ThemeSongDownload.playableURL(for: url, session: stubSession())
        XCTAssertNil(file)
    }

    /// Not done by the deadline: the server URL is streamed, promptly.
    func testSlowDownloadStreamsTheServerURL() async throws {
        JellyfinRouteStub.routes["GET /theme.mp3"] = (200, "x")
        JellyfinRouteStub.delays["GET /theme.mp3"] = 3
        let url = try XCTUnwrap(URL(string: "https://jellyfin.example/theme.mp3"))
        let started = Date()
        let playable = await ThemeSongDownload.playableURL(for: url, session: stubSession(), deadline: .milliseconds(200))
        XCTAssertEqual(playable, url)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    /// Larger than the cap: dropped, and the server URL is streamed.
    func testOversizedThemeStreamsTheServerURL() async throws {
        JellyfinRouteStub.routes["GET /theme.mp3"] = (200, String(repeating: "x", count: 4096))
        let url = try XCTUnwrap(URL(string: "https://jellyfin.example/theme.mp3"))
        let playable = await ThemeSongDownload.playableURL(for: url, session: stubSession(), maxBytes: 1024)
        XCTAssertEqual(playable, url)
    }

    /// Two visits never share a file, so one can't delete the other's.
    func testEachDownloadGetsItsOwnFile() async throws {
        JellyfinRouteStub.routes["GET /theme.mp3"] = (200, "x")
        let url = try XCTUnwrap(URL(string: "https://jellyfin.example/theme.mp3"))
        let firstDownload = await ThemeSongDownload.playableURL(for: url, session: stubSession())
        let secondDownload = await ThemeSongDownload.playableURL(for: url, session: stubSession())
        let first = try XCTUnwrap(firstDownload), second = try XCTUnwrap(secondDownload)
        XCTAssertNotEqual(first, second)
        ThemeSongDownload.discard(first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path), "the other visit's file is untouched")
        ThemeSongDownload.discard(second)
    }

    /// The visit ended (its task cancelled): silence, and no file left.
    func testCancelledDownloadIsSilence() async throws {
        JellyfinRouteStub.routes["GET /theme.mp3"] = (200, "x")
        JellyfinRouteStub.delays["GET /theme.mp3"] = 2
        let url = try XCTUnwrap(URL(string: "https://jellyfin.example/theme.mp3"))
        let session = stubSession()
        let visit = Task { await ThemeSongDownload.playableURL(for: url, session: session) }
        visit.cancel()
        let playable = await visit.value
        XCTAssertNil(playable)
    }

    // MARK: No temp file left behind (review R1)

    /// The download task's own temporary files and the theme folder's files.
    private func leftoverFiles() -> Set<String> {
        let fileManager = FileManager.default
        let temporary = (try? fileManager.contentsOfDirectory(atPath: NSTemporaryDirectory())) ?? []
        let themes = (try? fileManager.contentsOfDirectory(atPath: ThemeSongDownload.directory.path)) ?? []
        return Set(temporary.filter { $0.hasPrefix("CFNetworkDownload") } + themes)
    }

    func testAnHTTPErrorLeavesNoFile() async throws {
        JellyfinRouteStub.routes["GET /theme.mp3"] = (404, String(repeating: "x", count: 2048))
        let url = try XCTUnwrap(URL(string: "https://jellyfin.example/theme.mp3"))
        let before = leftoverFiles()
        let playable = await ThemeSongDownload.playableURL(for: url, session: stubSession())
        XCTAssertNil(playable)
        XCTAssertEqual(leftoverFiles().subtracting(before), [])
    }

    func testAnOversizedThemeLeavesNoFile() async throws {
        JellyfinRouteStub.routes["GET /theme.mp3"] = (200, String(repeating: "x", count: 4096))
        let url = try XCTUnwrap(URL(string: "https://jellyfin.example/theme.mp3"))
        let before = leftoverFiles()
        let playable = await ThemeSongDownload.playableURL(for: url, session: stubSession(), maxBytes: 1024)
        XCTAssertEqual(playable, url)
        XCTAssertEqual(leftoverFiles().subtracting(before), [])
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
        let started = Date()
        while player.playerForTest == nil, Date().timeIntervalSince(started) < 5 {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(downloads.count, 1)
        let asset = try XCTUnwrap(player.playerForTest?.currentItem?.asset as? AVURLAsset)
        XCTAssertEqual(asset.url, local, "the player opens the downloaded file, not the server URL")
        player.stopForPlayback()
    }
}
