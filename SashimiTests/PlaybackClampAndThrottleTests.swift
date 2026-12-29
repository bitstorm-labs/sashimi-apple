import MediaPlayer
import XCTest
@testable import Sashimi

/// #998 items whose tests need the fix's own API, or would crash the old
/// code outright (a trapping conversion), so they ship with the fix rather
/// than in the tests-first commit.
@MainActor
final class PlaybackClampAndThrottleTests: XCTestCase {
    // MARK: - Conversions that used to trap

    func testHugeFiniteValuesDoNotTrap() {
        XCTAssertFalse(PlayerTransportText.elapsed(1e300).isEmpty)
        XCTAssertEqual(PlayerTransportText.elapsed(.infinity), "0:00")
        XCTAssertEqual(PlayerTransportText.elapsed(-5), "0:00")

        let huge = ChannelPlaybackContext(channelID: "c", startPositionSeconds: 1e300, endsAt: Date(), nextItemID: nil)
        XCTAssertGreaterThan(huge.startPositionTicks, 0)
        let nan = ChannelPlaybackContext(channelID: "c", startPositionSeconds: .nan, endsAt: Date(), nextItemID: nil)
        XCTAssertEqual(nan.startPositionTicks, 0)
        let normal = ChannelPlaybackContext(channelID: "c", startPositionSeconds: 90, endsAt: Date(), nextItemID: nil)
        XCTAssertEqual(normal.startPositionTicks, 900_000_000)
    }

    func testATrickplayPositionPastIntRangeHasNoTile() throws {
        let info = try JSONDecoder().decode(TrickplayInfo.self, from: Data("""
            {"Width":320,"Height":180,"TileWidth":10,"TileHeight":10,"ThumbnailCount":50,"Interval":10000}
            """.utf8))
        XCTAssertNil(TrickplayTile.locate(seconds: 1e300, info: info))
        XCTAssertEqual(TrickplayTile.locate(seconds: 25, info: info), TrickplayTile(sheetIndex: 0, column: 2, row: 0))
    }

    // MARK: - mpv's per-frame properties

    func testPerFramePropertiesAreHeldToTheWindowAndKeepTheirOrder() {
        var throttle = MPVEventThrottle()
        // The first value goes out at once; the next ones inside the window wait.
        XCTAssertEqual(throttle.admit([(.timePos(1.0), true)], now: 10), [.timePos(1.0)])
        XCTAssertEqual(throttle.admit([(.timePos(1.02), true), (.frameDropCount(1), true)], now: 10.02), [])
        XCTAssertEqual(throttle.admit([(.timePos(1.04), true)], now: 10.04), [])
        XCTAssertTrue(throttle.isHolding)
        // Anything else lets the newest held values out first, in order.
        XCTAssertEqual(
            throttle.admit([(.pause(true), true)], now: 10.05),
            [.timePos(1.04), .frameDropCount(1), .pause(true)]
        )
        // A position read on purpose (a seek landing) is never held.
        XCTAssertEqual(throttle.admit([(.timePos(30), false)], now: 10.06), [.timePos(30)])
    }

    func testAHeldPositionIsFlushedWhenTheWindowCloses() {
        var throttle = MPVEventThrottle()
        _ = throttle.admit([(.timePos(1.0), true)], now: 10)
        _ = throttle.admit([(.timePos(1.05), true)], now: 10.05)
        XCTAssertEqual(throttle.flush(now: 10.06), [], "the window is still open")
        XCTAssertEqual(throttle.flush(now: 10.2), [.timePos(1.05)])
        XCTAssertFalse(throttle.isHolding)

        _ = throttle.admit([(.timePos(2), true)], now: 20)
        _ = throttle.admit([(.timePos(2.01), true)], now: 20.01)
        throttle.reset()
        XCTAssertEqual(throttle.flush(now: 30), [], "a new file drops the old file's values")
    }

    // MARK: - Up Next

    func testThePlayButtonsLabelCarriesNoStaleSeconds() {
        let counting = EpisodeUpNextScreen.playAccessibilityLabel(episode: "S1E2 Pilot", isCountingDown: true)
        XCTAssertFalse(counting.contains("second"), "a countdown read once goes stale")
        XCTAssertTrue(counting.contains("S1E2 Pilot"))
        XCTAssertNotEqual(counting, EpisodeUpNextScreen.playAccessibilityLabel(episode: "S1E2 Pilot", isCountingDown: false))
    }

    // MARK: - Remote commands

    func testAPlayerRemovesOnlyItsOwnRemoteCommandHandlers() {
        let first = PlayerViewModel(client: FakeMediaServerClient(kind: .jellyfin))
        let second = PlayerViewModel(client: FakeMediaServerClient(kind: .jellyfin))
        first.setupRemoteCommands()
        second.setupRemoteCommands()
        XCTAssertEqual(first.remoteCommandRegistration.count, 5)

        // A second install by the same player replaces its handlers, not stacks them.
        first.setupRemoteCommands()
        XCTAssertEqual(first.remoteCommandRegistration.count, 5)

        first.cleanupRemoteCommands()
        XCTAssertEqual(first.remoteCommandRegistration.count, 0)
        XCTAssertEqual(second.remoteCommandRegistration.count, 5, "another player's handlers were taken off")
        second.cleanupRemoteCommands()
    }

    // MARK: - Hero trailer cache

    func testAServerOrUserSwitchAsksForTrailersAgain() async throws {
        var asked: [String] = []
        var scope = "server-a|user-1"
        let controller = HeroTrailerController(timings: HeroTrailerTimings(startDelay: 0, crossFade: 0))
        controller.resolver = { id in
            asked.append(id)
            return nil
        }
        controller.streamBuilder = { _ in nil }
        controller.encodingStopper = { _ in }
        controller.themeIsPlaying = { false }
        controller.themeIsEnding = { false }
        controller.isEligible = { _ in true }
        controller.currentScope = { scope }
        let movie = try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"m1","Name":"M","Type":"Movie"}"#.utf8))

        for owner in [UUID(), UUID()] {
            controller.screenAppeared(owner: owner, item: movie, serverID: nil)
            await controller.waitForStartForTest()
            controller.screenDismissed(owner: owner)
        }
        XCTAssertEqual(asked, ["m1"], "a cached miss is not asked again")

        scope = "server-a|user-2"
        let owner = UUID()
        controller.screenAppeared(owner: owner, item: movie, serverID: nil)
        await controller.waitForStartForTest()
        controller.screenDismissed(owner: owner)
        XCTAssertEqual(asked, ["m1", "m1"], "the last user's miss was reused")
    }

    // MARK: - Bandwidth probe cancellation

    /// Cancelling a probe at any moment, including between its cancellation
    /// check and the download being made, returns cleanly. Invalidating the
    /// session from the cancel handler there raised an uncatchable exception.
    func testCancellingAProbeAtAnyMomentIsSafe() async throws {
        JellyfinRouteStub.reset()
        JellyfinRouteStub.routes["GET /probe"] = (200, String(repeating: "0", count: 10_000))
        defer { JellyfinRouteStub.reset() }
        let request = URLRequest(url: try XCTUnwrap(URL(string: "https://probe-998.example/probe")))
        for round in 0..<200 {
            let probe = SustainedBandwidthProbe(authDelegate: nil, protocolClasses: [JellyfinRouteStub.self])
            let task = Task.detached { await probe.run(request: request) }
            if round.isMultiple(of: 2) { await Task.yield() }
            task.cancel()
            _ = await task.value
        }
    }
}
