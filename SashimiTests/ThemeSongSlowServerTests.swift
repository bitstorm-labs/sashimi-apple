import AVFoundation
import XCTest
@testable import Sashimi

/// A theme must still start promptly from a slow or remote server (#942,
/// review I2). The one-request download gets a short deadline; past it the
/// player streams the server URL as it always did, rather than waiting for
/// the whole file (or staying silent).
@MainActor
final class ThemeSongSlowServerTests: XCTestCase {
    private let themeURL = URL(string: "https://jellyfin.example/Audio/theme-1/stream.mp3")

    override func setUp() {
        super.setUp()
        JellyfinRouteStub.reset()
        PlaybackSettings.shared.playThemeSongs = true
    }

    override func tearDown() {
        JellyfinRouteStub.reset()
        super.tearDown()
    }

    func testASlowServerStillStartsTheThemeByStreamingIt() async throws {
        let url = try XCTUnwrap(themeURL)
        JellyfinRouteStub.routes["GET \(url.path)"] = (200, String(repeating: "x", count: 2048))
        JellyfinRouteStub.delays["GET \(url.path)"] = 8
        let player = ThemeSongPlayer(timings: ThemeSongTimings(startDelay: 0))
        player.isOtherAudioPlaying = { false }
        player.resolver = { _ in "theme-1" }
        player.urlBuilder = { _ in url }
        let session = ThemeSongDownload.makeSession(protocolClasses: [JellyfinRouteStub.self])
        player.localCopy = { await ThemeSongDownload.playableURL(for: $0, session: session) }

        let started = Date()
        player.showAppeared(seriesId: "show-1")
        while player.playerForTest == nil, Date().timeIntervalSince(started) < 6 {
            try await Task.sleep(for: .milliseconds(20))
        }

        XCTAssertLessThan(Date().timeIntervalSince(started), 5.5, "the theme starts within the download deadline")
        let asset = try XCTUnwrap(player.playerForTest?.currentItem?.asset as? AVURLAsset)
        XCTAssertEqual(asset.url, url, "the server URL is streamed")
        player.stopForPlayback()
    }
}
