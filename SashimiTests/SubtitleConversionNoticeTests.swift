import XCTest
@testable import Sashimi

/// "Always Play Original" is on and the subtitle just picked has to be burned
/// into the picture: the viewer is told the video is being converted (#1008).
@MainActor
final class SubtitleConversionNoticeTests: XCTestCase {
    private static let converting = String(localized: "Converting this video to show these subtitles.")
    private static let pgs = #",{"Type":"Subtitle","Index":6,"Codec":"PGSSUB","Language":"eng","DisplayTitle":"English PGS"}"#

    override func setUp() async throws {
        try await super.setUp()
        setPlayerEngine(.apple)
        setTrackSettings()
    }

    private func playOriginals(_ isOn: Bool) {
        let settings = PlaybackSettings.shared
        let saved = settings.forceDirectPlay
        settings.forceDirectPlay = isOn
        addTeardownBlock { @MainActor in settings.forceDirectPlay = saved }
    }

    /// Every message shown from picking `index` until the new stream is in,
    /// and the last request made for it.
    private func pick(
        _ index: Int, kind: ServerKind = .jellyfin, streams: String
    ) async throws -> (notices: [String], request: String) {
        let play = try await MPVTrackPlay.start(kind: kind, streams: streams, expectsEngine: false, arrive: nil)
        let viewModel = play.vm
        // As the player's view does once the video is in.
        viewModel.loadAllTracks()
        let before = await play.playbackInfoCalls().count
        var notices: [String] = []
        let subscription = viewModel.$playbackNotice.sink { notice in
            if let notice, notices.last != notice { notices.append(notice) }
        }
        defer { subscription.cancel() }

        viewModel.selectSubtitleTrack(try XCTUnwrap(viewModel.subtitleTracks.first { $0.index == index }))
        await waitForCondition("the new stream") { await play.playbackInfoCalls().count > before }
        await waitForCondition("the switch to finish") { !viewModel.transitionState.isTransitioning }
        let request = await play.playbackInfoCalls().last
        return (notices, try XCTUnwrap(request))
    }

    func testABurnedInPickSaysTheVideoIsConverted() async throws {
        playOriginals(true)
        let picked = try await pick(6, streams: MPVTrackPlay.jellyfinStreams + Self.pgs)
        XCTAssertTrue(picked.request.contains("forceDirectPlay:false"), picked.request)
        XCTAssertTrue(picked.request.contains("subtitleStreamIndex:6"), picked.request)
        XCTAssertEqual(picked.notices, [Self.converting])
    }

    func testABurnedInPickOnPlexSaysTheVideoIsConverted() async throws {
        playOriginals(true)
        let picked = try await pick(6, kind: .plex, streams: MPVTrackPlay.jellyfinStreams + Self.pgs)
        XCTAssertTrue(picked.request.contains("subtitleStreamIndex:6"), picked.request)
        XCTAssertEqual(picked.notices, [Self.converting])
    }

    /// Nothing is overridden with the setting off: the subtitle's name, as before.
    func testWithTheSettingOffTheSubtitleIsNamed() async throws {
        playOriginals(false)
        let picked = try await pick(6, streams: MPVTrackPlay.jellyfinStreams + Self.pgs)
        XCTAssertFalse(picked.notices.contains(Self.converting), "\(picked.notices)")
        XCTAssertTrue(picked.notices.last?.contains("English PGS") == true, "\(picked.notices)")
    }

    /// Plex sends a text subtitle beside the video, not in the picture.
    func testAPlexTextPickIsNotCalledAConversion() async throws {
        playOriginals(true)
        let picked = try await pick(5, kind: .plex, streams: MPVTrackPlay.jellyfinStreams)
        XCTAssertFalse(picked.notices.contains(Self.converting), "\(picked.notices)")
        XCTAssertTrue(picked.notices.contains { $0.contains("English SRT") }, "\(picked.notices)")
    }
}
