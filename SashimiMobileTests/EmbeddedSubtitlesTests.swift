import AVFoundation
import XCTest
@testable import SashimiMobile

/// #1221: a video a Plex server prepared has its subtitles inside. The player
/// reads them from a file, like any other download's.
@MainActor
final class EmbeddedSubtitlesTests: XCTestCase {
    private func video() throws -> URL {
        try XCTUnwrap(Bundle(for: EmbeddedSubtitlesTests.self).url(forResource: "embedded-subtitle", withExtension: "mp4"))
    }

    func testTheTrackInsideBecomesAFileThePlayerReads() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("embedded-\(UUID().uuidString).vtt")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        let isSaved = try await EmbeddedSubtitles.save(from: try video(), to: file)
        XCTAssertTrue(isSaved)

        let player = SubtitleManager()
        let isLoaded = await player.loadSubtitles(fileURL: file)
        XCTAssertTrue(isLoaded)
        XCTAssertEqual(player.cues.map(\.text), ["Hello\nthere", "Second line"])
        XCTAssertEqual(player.cues.map(\.startTime), [0.5, 2])
        XCTAssertEqual(player.cues.map(\.endTime), [1.2, 3.25])
    }

    /// The file's own track would show as well.
    func testTheTrackInsideIsTurnedOffForADownload() async throws {
        let item = AVPlayerItem(url: try video())
        let loaded = try await item.asset.loadMediaSelectionGroup(for: .legible)
        let group = try XCTUnwrap(loaded)
        item.select(try XCTUnwrap(group.options.first), in: group)
        XCTAssertNotNil(item.currentMediaSelection.selectedMediaOption(in: group))

        let viewModel = PlayerViewModel()
        viewModel.isOfflinePlayback = true
        await viewModel.turnOffTracksInside(item)
        XCTAssertNil(item.currentMediaSelection.selectedMediaOption(in: group))
    }

    func testASampleWithoutTextIsAPause() {
        XCTAssertNil(EmbeddedSubtitles.text(in: Data([0, 0])))
        XCTAssertNil(EmbeddedSubtitles.text(in: Data([0, 9, 65])), "cut off")
        XCTAssertEqual(EmbeddedSubtitles.text(in: Data([0, 2, 72, 105, 0, 0, 0, 8])), "Hi")
    }
}
