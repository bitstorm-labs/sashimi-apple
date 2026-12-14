import AVFoundation
import XCTest
@testable import Sashimi

// Task 20b (Bedroom device check): AVPlayer drops a legible selection made
// before the item is ready to play, while reading it back as applied. Every
// mid-play pick (a rebuilt item, selected ~0.6 s before ready) failed that way.
extension PlexInStreamSubtitleTests {
    private static var englishRendition: String {
        playlist(rendition: #"NAME="English",LANGUAGE="eng",DEFAULT=NO,AUTOSELECT=NO,"#)
    }

    private func selectedType(_ item: AVPlayerItem) async throws -> AVMediaCharacteristic? {
        let loaded = try await item.asset.loadMediaSelectionGroup(for: .legible)
        let group = try XCTUnwrap(loaded)
        return item.currentMediaSelection.selectedMediaOption(in: group).map {
            $0.mediaType == .subtitle ? .legible : .visual
        }
    }

    /// A pick on an item that isn't ready yet selects nothing then.
    func testNothingIsSelectedOnAnItemThatIsNotReady() async throws {
        let picked = try await pickEmbeddedEnglish(on: Self.englishRendition, becomeReady: false)
        XCTAssertNotEqual(picked.item.status, .readyToPlay)
        let selected = try await selectedType(picked.item)
        XCTAssertNotEqual(selected, .legible, "selected before ready: AVPlayer would drop it")
        XCTAssertNil(picked.viewModel.playbackNotice)
        XCTAssertEqual(picked.viewModel.selectedSubtitleTrackId, "442532", "the pick stands, waiting")
    }

    /// The item's readyToPlay selects the rendition that was waiting.
    func testReadyToPlayAppliesTheWaitingRendition() async throws {
        let picked = try await pickEmbeddedEnglish(on: Self.englishRendition, becomeReady: false)
        XCTAssertNotNil(picked.viewModel.pendingInStreamSubtitle)
        picked.viewModel.applyPendingInStreamSubtitle(on: picked.item)
        let selected = try await selectedType(picked.item)
        XCTAssertEqual(selected, .legible)
        XCTAssertNil(picked.viewModel.pendingInStreamSubtitle, "applied once")
        XCTAssertNil(picked.viewModel.playbackNotice)
    }

    /// Turned off (or another track picked) while loading: nothing applies.
    func testANewerPickCancelsTheWaitingRendition() async throws {
        let picked = try await pickEmbeddedEnglish(on: Self.englishRendition, becomeReady: false)
        picked.viewModel.disableSubtitles()
        picked.viewModel.applyPendingInStreamSubtitle(on: picked.item)
        let selected = try await selectedType(picked.item)
        XCTAssertNotEqual(selected, .legible)
    }

    /// A mid-play pick rebuilds the stream: a rendition chosen for the
    /// outgoing item never lands on the one that replaced it, and the new
    /// item's own readyToPlay doesn't take it either.
    func testWaitingRenditionBelongsToItsOwnItem() async throws {
        let picked = try await pickEmbeddedEnglish(on: Self.englishRendition, becomeReady: false)
        let loader = try XCTUnwrap(HLSPlaylistResourceLoader(playlist: Self.englishRendition))
        let replacement = AVPlayerItem(asset: loader.makeAsset())
        picked.viewModel.player = AVPlayer(playerItem: replacement)

        picked.viewModel.applyPendingInStreamSubtitle(on: replacement)
        picked.viewModel.applyPendingInStreamSubtitle(on: picked.item)
        withExtendedLifetime(loader) {}

        let onReplacement = try await selectedType(replacement)
        let onOld = try await selectedType(picked.item)
        XCTAssertNotEqual(onReplacement, .legible)
        XCTAssertNotEqual(onOld, .legible, "not the item playing any more")
    }
}
