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
        let isSaved = try EmbeddedSubtitles.save(try await EmbeddedSubtitles.lines(in: try video()), to: file)
        XCTAssertTrue(isSaved)

        let player = SubtitleManager()
        let isLoaded = await player.loadSubtitles(fileURL: file)
        XCTAssertTrue(isLoaded)
        XCTAssertEqual(player.cues.map(\.text), ["Hello\nthere", "Second line"])
        XCTAssertEqual(player.cues.map(\.startTime), [0.5, 2])
        XCTAssertEqual(player.cues.map(\.endTime), [1.2, 3.25])
    }

    /// The file's own track would show as well. In any other download, such as
    /// one from a Jellyfin server, the tracks inside are left alone.
    func testOnlyATrackThatWasSavedIsTurnedOff() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("inside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let fromInside = folder.appendingPathComponent("inside.vtt")
        XCTAssertTrue(try EmbeddedSubtitles.save([.init(start: 0, end: 1, text: "Hi")], to: fromInside))
        let ofItsOwn = folder.appendingPathComponent("own.vtt")
        try Data("WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHi\n".utf8).write(to: ofItsOwn)

        for (file, staysOn) in [(nil, true), (ofItsOwn, true), (fromInside, false)] {
            let isOn = try await isTrackInsideOn(besides: file)
            XCTAssertEqual(isOn, staysOn, file?.lastPathComponent ?? "no subtitles")
        }
    }

    private func isTrackInsideOn(besides file: URL?) async throws -> Bool {
        let item = AVPlayerItem(url: try video())
        let loaded = try await item.asset.loadMediaSelectionGroup(for: .legible)
        let group = try XCTUnwrap(loaded)
        item.select(try XCTUnwrap(group.options.first), in: group)
        XCTAssertNotNil(item.currentMediaSelection.selectedMediaOption(in: group))

        let viewModel = PlayerViewModel()
        viewModel.isOfflinePlayback = true
        viewModel.offlineSubtitles = file.map { [OfflineSubtitle(index: 2, language: "eng", displayTitle: "English", fileURL: $0)] } ?? []
        await viewModel.turnOffTracksInside(item)
        return item.currentMediaSelection.selectedMediaOption(in: group) != nil
    }

    func testASampleWithoutTextIsAPause() {
        XCTAssertNil(EmbeddedSubtitles.text(in: Data([0, 0])))
        XCTAssertNil(EmbeddedSubtitles.text(in: Data([0, 9, 65])), "cut off")
        XCTAssertEqual(EmbeddedSubtitles.text(in: Data([0, 2, 72, 105, 0, 0, 0, 8])), "Hi")
    }
}
