import SwiftUI
import UIKit
import XCTest
@testable import SashimiMobile

/// A finished episode's running time, rating and size on an iPhone: the text
/// column beside the thumbnail is about 140 pt wide, and each of them used to
/// be cut ("5… · … · 1…").
@MainActor
final class DownloadMetadataLineTests: XCTestCase {
    /// iPhone 17 (402 pt) and Pro Max (440 pt), minus the list's margins.
    private let phoneRowWidths: [CGFloat] = [362, 400]
    /// Thumbnail, play button, the gaps between them and the row's padding.
    private let besideTheText: CGFloat = 112 + 30 + 3 * 16 + 2 * 16

    func testNothingIsCutOnAPhone() {
        let line = DownloadMetadataLine(item: episode(), communityRating: 7.8)
        let whole = measure(line, width: .infinity)
        for rowWidth in phoneRowWidths where whole.width > rowWidth - besideTheText {
            let size = measure(line, width: rowWidth - besideTheText)
            XCTAssertLessThanOrEqual(size.width, rowWidth - besideTheText)
            XCTAssertGreaterThan(size.height, whole.height * 1.5, "what doesn't fit goes on a second line, whole (\(rowWidth) pt)")
        }
        XCTAssertGreaterThan(whole.width, phoneRowWidths[0] - besideTheText, "else this test proves nothing")
    }

    func testTheLineStaysOneLineWhereItFits() {
        let line = DownloadMetadataLine(item: episode(), communityRating: 7.8)
        let whole = measure(line, width: .infinity)
        XCTAssertEqual(measure(line, width: 300).height, whole.height, accuracy: 0.5)
    }

    /// The second line fits beside the thumbnail: the row's height is the same.
    func testTheRowIsNoTaller() {
        XCTAssertEqual(measure(row(), width: phoneRowWidths[0]).height, 63 + 2 * 10, accuracy: 0.5)
    }

    /// The note adds its own line across the bottom of the row.
    func testTheSubtitlesNoteAddsALine() {
        let without = measure(row(), width: phoneRowWidths[0]).height
        XCTAssertGreaterThan(measure(row(subtitlesWait: true), width: phoneRowWidths[0]).height, without + 16)
    }

    private func row(subtitlesWait: Bool = false) -> some View {
        CompletedDownloadRow(
            item: episode(), isEpisode: true, watchState: .unwatched, communityRating: 7.8,
            isEditing: false, isSelected: false, subtitlesWaitForWiFi: subtitlesWait, onSelect: {}, onPlay: {}
        )
    }

    private func episode() -> DownloadedItem {
        let item = DownloadedItem(
            itemId: "ep", name: "The Keeper of the Light", itemType: .episode, quality: .high, serverID: "srv",
            seriesName: "Marrow Bay Radio", seasonNumber: 2, episodeNumber: 5,
            runTimeTicks: 52 * 60 * 10_000_000, seriesId: "show"
        )
        item.status = .completed
        item.totalBytes = 1_100_000_000
        return item
    }

    private func measure<V: View>(_ view: V, width: CGFloat) -> CGSize {
        UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
    }
}
