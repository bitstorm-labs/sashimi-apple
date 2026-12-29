import AVFoundation
import XCTest
@testable import Sashimi

/// Where a title goes on from.
@MainActor
final class ResumePlaceTests: XCTestCase {
    private func item(_ id: String) throws -> BaseItemDto {
        try JSONDecoder().decode(BaseItemDto.self, from: Data(#"{"Id":"\#(id)","Name":"Pilot","Type":"Episode"}"#.utf8))
    }

    /// Left while the next one still opens, the place of the one before it
    /// isn't the next one's.
    func testThePlaceOfOneTitleIsNotTheNextOnes() async throws {
        let viewModel = PlayerViewModel(client: JellyfinClient())
        viewModel.setCurrentItem(try item("first"))
        viewModel.overrideResumePosition(ticks: 24_000_000_000)
        viewModel.playbackStartDate = Date()
        // Nobody answers, so it ends before the title has a place of its own.
        await viewModel.loadMedia(item: try item("second"))
        XCTAssertEqual(viewModel.pendingResumeTicks, 0)
        XCTAssertEqual(viewModel.resumePositionTicks, 0)
        XCTAssertNil(viewModel.livePositionTicks())
        XCTAssertNil(viewModel.stoppedReportPositionTicks())
    }

    /// Finished, but not known to be: from there it would end again at once.
    func testADownloadLeftAtItsEndStartsOver() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "hero-trailer-2s", withExtension: "mp4"))
        for isDownload in [true, false] {
            let viewModel = PlayerViewModel(client: JellyfinClient())
            viewModel.setCurrentItem(try item("first"))
            let player = AVPlayer(url: url)
            viewModel.player = player
            for _ in 0..<400 where player.currentItem?.status != .readyToPlay { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(player.currentItem?.status, .readyToPlay)
            viewModel.isOfflinePlayback = isDownload
            viewModel.overrideResumePosition(ticks: 20_000_000)
            viewModel.applyPendingResumeSeekIfNeeded(
                generation: PlayerViewModel.PlaybackGeneration(itemID: "first", attempt: viewModel.playbackAttempt))
            XCTAssertEqual(viewModel.resumePositionTicks, isDownload ? 0 : 20_000_000)
        }
    }

    func testOnlyTheVeryEndStartsOver() {
        XCTAssertTrue(PlaybackPosition.startsOver(resumeTicks: 6_000_000_000, durationSeconds: 600))
        XCTAssertTrue(PlaybackPosition.startsOver(resumeTicks: 6_100_000_000, durationSeconds: 600))
        XCTAssertFalse(PlaybackPosition.startsOver(resumeTicks: 5_900_000_000, durationSeconds: 600))
        for unknown in [nil, 0, Double.nan] { XCTAssertFalse(PlaybackPosition.startsOver(resumeTicks: 6_000_000_000, durationSeconds: unknown)) }
    }

    /// Start Over means it for a download too.
    func testTheKeptPlaceOfADownload() {
        func place(_ local: Int64?, server: Int64? = nil, runTime: Int64? = 1_000, startOver: Bool = false) -> Int64? {
            OfflinePlaybackRules.resumeTicks(local: local, server: server, runTimeTicks: runTime, startsFromBeginning: startOver)
        }
        XCTAssertEqual(place(400), 400)
        XCTAssertEqual(place(400, server: 300), 400)
        XCTAssertEqual(place(400, runTime: nil), 400)
        XCTAssertNil(place(400, server: 500))
        XCTAssertNil(place(950), "watched")
        XCTAssertNil(place(400, startOver: true))
        XCTAssertNil(place(nil))
    }

    /// Going to a chapter past the end would end the title.
    func testAChapterPastTheEndIsNotOffered() {
        let player = AVPlayerItem(url: URL(fileURLWithPath: "/dev/null"))
        let chapters = [0, 10, 30].map { ChapterInfo(startPositionTicks: $0 * 10_000_000, name: nil, imageTag: nil) }
        PlayerViewModel(client: JellyfinClient()).setupChapterMarkers(on: player, chapters: chapters, duration: 25)
        XCTAssertEqual(player.navigationMarkerGroups.first?.timedNavigationMarkers?.count, 2)
    }
}
